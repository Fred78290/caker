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
	private func configure(magicKey: String?, agentCA: URL? = nil, extra: [String: Any] = [:]) throws {
		var cake: [String: Any] = extra

		if let magicKey {
			cake["magicKey"] = magicKey
			cake["agentCA"] = try String(contentsOf: agentCA ?? self.guest.appendingPathComponent("ca.pem"), encoding: .ascii)
		}

		try JSONSerialization.data(withJSONObject: cake).write(to: self.vm.appendingPathComponent("cake.json"))
	}

	/// The check made before a shell: `false` when it reports refused credentials.
	private func passesAuthenticationCheck() async -> Bool {
		do {
			try await AgentAuthentication.check(location: VMLocation(rootURL: self.vm, template: false), runMode: .user)

			return true
		} catch {
			XCTAssertTrue(error.reason.contains("agent install"), "unexpected failure: \(error.reason)")

			return false
		}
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

	private func assertCheck(_ passes: Bool, _ message: String, line: UInt = #line) async {
		let started = Date()
		let passed = await self.passesAuthenticationCheck()

		XCTAssertEqual(passed, passes, message, line: line)
		XCTAssertLessThan(Date().timeIntervalSince(started), 2, "too slow: \(message)", line: line)
	}

	func testRefusedCredentialsAreReportedBeforeAShell() async throws {
		try FileManager.default.createDirectory(at: self.vm, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: self.guest, withIntermediateDirectories: true)

		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)

		for url in [certificates.caCertURL, certificates.serverCertURL, certificates.serverKeyURL] {
			try FileManager.default.copyItem(at: url, to: self.guest.appendingPathComponent(url.lastPathComponent))
		}

		try self.configure(magicKey: nil)
		await self.assertCheck(true, "no agent socket yet: the shell waits for it as before")

		try self.startAgent()
		await self.assertCheck(true, "mutual TLS")

		try CakeConfig.magicKeyHash("s3cret").write(to: self.guest.appendingPathComponent("magic.sha256"), atomically: true, encoding: .ascii)
		try self.startAgent()

		let renewed = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)

		try self.configure(magicKey: "s3cret")
		await self.assertCheck(true, "the password")
		try self.configure(magicKey: "wrong")
		await self.assertCheck(false, "the agent refuses both the password and the certificate")
		try self.configure(magicKey: "s3cret", agentCA: renewed.caCertURL)
		await self.assertCheck(false, "this host refuses the guest's certificate")
		try self.configure(magicKey: nil)
		await self.assertCheck(false, "new host certificates and no password")

		// An agent without password refusing the host's new client certificate, by a TLS alert
		try FileManager.default.removeItem(at: self.guest.appendingPathComponent("magic.sha256"))
		try self.startAgent()
		try self.configure(magicKey: "unused")
		await self.assertCheck(false, "mutual TLS with a certificate the agent doesn't know")

		// What the VM's socket does while the guest's agent is not listening: accepts, then closes
		self.stopAgent()

		let proxy = Process()

		proxy.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
		proxy.arguments = [
			"-c", "import socket,sys\ns=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(8)\nwhile True:\n c,_=s.accept(); c.close()",
			self.vm.appendingPathComponent("agent").path,
		]
		try proxy.run()

		defer {
			proxy.terminate()
			proxy.waitUntilExit()
		}

		for _ in 0..<50 where FileManager.default.fileExists(atPath: self.vm.appendingPathComponent("agent").path) == false {
			try await Task.sleep(nanoseconds: 100_000_000)
		}

		await self.assertCheck(true, "an agent that isn't up yet is not an authentication failure")
	}

	func testAStartStopsWaitingForAnAgentThatRefusesTheHost() throws {
		#if !USE_DHCP_SERVER
			// Only these builds read the lease table of a network, the one a test can write
			throw XCTSkip("build with USE_DHCP_SERVER=1")
		#endif

		try FileManager.default.createDirectory(at: self.vm, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: self.guest, withIntermediateDirectories: true)

		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)

		for url in [certificates.caCertURL, certificates.serverCertURL, certificates.serverKeyURL] {
			try FileManager.default.copyItem(at: url, to: self.guest.appendingPathComponent(url.lastPathComponent))
		}

		try CakeConfig.magicKeyHash("s3cret").write(to: self.guest.appendingPathComponent("magic.sha256"), atomically: true, encoding: .ascii)
		try self.startAgent()
		_ = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)

		// A VM that looks running, with a lease in the table of its network
		let mac = "02:aa:bb:cc:dd:ee"
		let config: [String: Any] = [
			"version": 1, "os": "linux", "arch": "arm64", "cpuCount": 1, "cpuCountMin": 1, "memorySize": 536_870_912, "memorySizeMin": 536_870_912,
			"macAddress": mac, "display": ["width": 1024, "height": 768],
		]
		let network = self.home.appendingPathComponent("net/default", isDirectory: true)

		try JSONSerialization.data(withJSONObject: config).write(to: self.vm.appendingPathComponent("config.json"))
		try "\(getpid())".write(to: self.vm.appendingPathComponent("run.pid"), atomically: true, encoding: .ascii)
		try FileManager.default.createDirectory(at: network, withIntermediateDirectories: true)
		try "{\n\tname=probe\n\tip_address=192.168.32.77\n\thw_address=1,\(mac)\n\tidentifier=1,\(mac)\n\tlease=0xf0000000\n}\n"
			.write(to: network.appendingPathComponent("dhcpd_leases"), atomically: true, encoding: .ascii)

		let location = VMLocation(rootURL: self.vm, template: false)

		try self.configure(magicKey: "wrong", extra: ["macAddress": mac])
		XCTAssertTrue(AgentAuthentication.isRefused(location: location, runMode: .user))

		let started = Date()

		XCTAssertEqual(try location.waitIPWithAgent(wait: 60, runMode: .user, refusalGrace: 3), "192.168.32.77")
		XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 3, "the refusal has to last")
		XCTAssertLessThan(Date().timeIntervalSince(started), 15, "not the whole wait")

		// Accepted credentials: the address is the agent's own (this Mac's, here)
		try self.configure(magicKey: "s3cret", extra: ["macAddress": mac])
		XCTAssertFalse(AgentAuthentication.isRefused(location: location, runMode: .user))
		XCTAssertNotEqual(try location.waitIPWithAgent(wait: 10, runMode: .user, refusalGrace: 0), "192.168.32.77")

		// An agent that isn't up is waited for, lease or not
		self.stopAgent()
		XCTAssertThrowsError(try location.waitIPWithAgent(wait: 3, runMode: .user, refusalGrace: 0))
	}
}
