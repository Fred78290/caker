import CakeAgentLib
import GRPC
import XCTest

@testable import CakedLib
@testable import GRPCLib

/// The host's connection code against a real agent built for this Mac, with certificates made for the test:
/// `go build -o /tmp/cakeagent-host .` in cakeagent's `linux/`, then
/// `CAKER_AGENT_INTEROP_BINARY=/tmp/cakeagent-host swift test --filter AgentMagicKeyInteropTests`.
final class AgentMagicKeyInteropTests: XCTestCase {
	private var home: URL!
	private var previousHome: String?
	private var agent: Process?
	private var binary: String!

	override func setUpWithError() throws {
		guard let binary = ProcessInfo.processInfo.environment["CAKER_AGENT_INTEROP_BINARY"] else {
			throw XCTSkip("set CAKER_AGENT_INTEROP_BINARY to a cakeagent built for this Mac")
		}

		self.binary = binary
		// `/tmp`: a unix socket path is limited to 103 bytes.
		self.home = URL(fileURLWithPath: "/tmp/magic-\(UUID().uuidString.prefix(8))", isDirectory: true)
		try FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)

		self.previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		setenv("CAKE_HOME", self.home.path(percentEncoded: false), 1)
		Utils.resetHomeCache()

		// This test replaces the agent certificates of the home it runs in: never go on with another one
		let used = try Utils.getHome(runMode: .user).lastPathComponent

		_ = try XCTUnwrap(used == self.home.lastPathComponent ? used : nil, "The test would write its certificates into \(used)")
	}

	override func tearDown() {
		guard self.home != nil else {
			return
		}

		self.stopAgent()

		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(at: self.home)
	}

	private var vm: URL { self.home.appendingPathComponent("vm", isDirectory: true) }
	private var guest: URL { self.home.appendingPathComponent("guest", isDirectory: true) }
	private var socket: URL { URL(string: "unix://\(self.vm.path(percentEncoded: false))")!.appendingPathComponent("agent") }

	private func stopAgent() {
		self.agent?.terminate()
		self.agent?.waitUntilExit()
		self.agent = nil
		try? FileManager.default.removeItem(at: self.vm.appendingPathComponent("agent"))
	}

	private func startAgent() throws {
		self.stopAgent()

		let process = Process()

		process.executableURL = URL(fileURLWithPath: self.binary)
		process.currentDirectoryURL = self.guest
		process.arguments = [
			"serve", "--listen=\(self.socket.absoluteString)", "--ca-cert=\(self.guest.appendingPathComponent("ca.pem").path)",
			"--tls-cert=\(self.guest.appendingPathComponent("server.pem").path)", "--tls-key=\(self.guest.appendingPathComponent("server.key").path)",
		]
		process.standardOutput = FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice

		try process.run()

		self.agent = process

		for _ in 0..<50 where FileManager.default.fileExists(atPath: self.vm.appendingPathComponent("agent").path) == false {
			Thread.sleep(forTimeInterval: 0.1)
		}
	}

	/// What the VM's config says about its agent: with a password, the guest's own authority unless told otherwise.
	private func configure(magicKey: String?, agentCA: URL? = nil) throws {
		var cake: [String: Any] = [:]

		if let magicKey {
			cake["magicKey"] = magicKey
			cake["agentCA"] = try String(contentsOf: agentCA ?? self.guest.appendingPathComponent("ca.pem"), encoding: .ascii)
		}

		try JSONSerialization.data(withJSONObject: cake).write(to: self.vm.appendingPathComponent("cake.json"))
	}

	private func reachesAgent() throws -> Bool {
		let connection = try CakeAgentConnection.createCakeAgentConnection(on: Utilities.group.next(), location: VMLocation(rootURL: self.vm, template: false), timeout: 3, runMode: .user, retries: .none)
		let result = try? connection.info(callOptions: CallOptions(timeLimit: .timeout(.seconds(5)))).wait()

		if case .success? = result {
			return true
		}

		return false
	}

	func testThePasswordAndTheCertificatesAgainstARealAgent() throws {
		try FileManager.default.createDirectory(at: self.vm, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: self.guest, withIntermediateDirectories: true)

		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)

		for url in [certificates.caCertURL, certificates.serverCertURL, certificates.serverKeyURL] {
			try FileManager.default.copyItem(at: url, to: self.guest.appendingPathComponent(url.lastPathComponent))
		}

		// An agent installed before passwords
		try self.startAgent()
		try self.configure(magicKey: nil)
		XCTAssertTrue(try self.reachesAgent(), "mutual TLS, as before")
		try self.configure(magicKey: "s3cret")
		XCTAssertTrue(try self.reachesAgent(), "an older agent ignores the password and takes the client certificate")

		// A migrated agent
		try CakeConfig.magicKeyHash("s3cret").write(to: self.guest.appendingPathComponent("magic.sha256"), atomically: true, encoding: .ascii)
		try self.startAgent()
		try self.configure(magicKey: nil)
		XCTAssertTrue(try self.reachesAgent(), "an older host still gets in with its certificate")
		try self.configure(magicKey: "s3cret")
		XCTAssertTrue(try self.reachesAgent(), "the password")
		try self.configure(magicKey: "wrong")
		XCTAssertTrue(try self.reachesAgent(), "a wrong password falls back to the certificate")

		// The host gets brand new certificates
		let renewed = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)

		try self.configure(magicKey: "s3cret")
		XCTAssertTrue(try self.reachesAgent(), "the password and the recorded CA are enough")
		try self.configure(magicKey: "s3cret", agentCA: renewed.caCertURL)
		XCTAssertFalse(try self.reachesAgent(), "the right password is not sent to a guest the recorded CA didn't certify")
		try self.configure(magicKey: "wrong")
		XCTAssertFalse(try self.reachesAgent(), "wrong password and foreign certificate")
		try self.configure(magicKey: nil)
		XCTAssertFalse(try self.reachesAgent(), "without a password, new certificates still break the VM")
	}
}
