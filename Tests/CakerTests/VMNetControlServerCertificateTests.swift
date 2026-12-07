import CakeAgentLib
import Foundation
import GRPC
import GRPCLib
import NIO
import XCTest

@testable import CakedLib

/// A network process keeps running across rebuilds and certificate regenerations, and its control server used to read the agent
/// certificates once: after a regeneration it refused every new client (`unavailable (14)`, the exit code 14 of `caked vmrun`) until
/// the network was killed by hand. The server now watches the certificates and restarts itself.
final class VMNetControlServerCertificateTests: XCTestCase {
	private var home: URL!
	private var previousHome: String?

	override func setUpWithError() throws {
		// `/tmp` rather than the per-user temporary directory: a unix socket path is limited to 103 bytes.
		self.home = URL(fileURLWithPath: "/tmp/vmnet-\(UUID().uuidString.prefix(8))", isDirectory: true)
		try FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)

		self.previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		setenv("CAKE_HOME", self.home.path(percentEncoded: false), 1)
		Utils.resetHomeCache()

		// These tests regenerate the agent certificates and leave a broken pair behind: without the reset the home an earlier test
		// cached would get them, and the network running there could not be stopped any more. Never go on with another home.
		let used = try Utils.getHome(runMode: .user).lastPathComponent

		_ = try XCTUnwrap(used == self.home.lastPathComponent ? used : nil, "The test would write its certificates into \(used)")
	}

	override func tearDown() {
		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(at: self.home)
	}

	func testCertificateSignatureChangesWhenAFileIsRegenerated() throws {
		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)
		let before = VZVMNetCommon.certificateSignature(certificates)

		XCTAssertEqual(before, VZVMNetCommon.certificateSignature(certificates))

		_ = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)

		XCTAssertNotEqual(before, VZVMNetCommon.certificateSignature(certificates))
	}

	func testMissingFileIsPartOfTheSignature() throws {
		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)

		try FileManager.default.removeItem(at: certificates.serverCertURL)

		XCTAssertTrue(VZVMNetCommon.certificateSignature(certificates).contains { $0.hasSuffix(":missing") })
	}

	func testServerTLSValidationRefusesAKeyThatDoesNotMatchItsCertificate() throws {
		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)

		XCTAssertNoThrow(try VZVMNetCommon.validateServerTLS(certificates))

		// The key of another generation with the certificate of this one: both files parse, they don't belong together.
		let oldKey = try Data(contentsOf: certificates.serverKeyURL)

		_ = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)
		try oldKey.write(to: certificates.serverKeyURL)

		XCTAssertThrowsError(try VZVMNetCommon.validateServerTLS(certificates))
	}

	func testControlServerServesNewClientsAfterTheAgentCertificatesAreRegenerated() async throws {
		_ = try CertificatesLocation.createAgentCertificats(runMode: .user)
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

		defer { group.shutdownGracefully { _ in } }

		let network = VZSharedNetwork(mode: .shared, netmask: "255.255.255.0", dhcpStart: "192.168.99.1", dhcpEnd: "192.168.99.254", dhcpLease: nil, interfaceID: UUID().uuidString, nat66Prefix: nil)
		let socket = self.home.appending(path: "ctrl", directoryHint: .notDirectory)
		let vmnet = VZVMNetCommon(
			on: group.next(), socketGroup: getegid(), networkName: "test", networkConfig: network,
			socketPath: self.home.appending(path: "net.sock", directoryHint: .notDirectory), socketControl: socket,
			pidFile: self.home.appending(path: "pid", directoryHint: .notDirectory), runMode: .user)

		let started = expectation(description: "network started")
		let finished = expectation(description: "network stopped")

		DispatchQueue.global().async {
			do {
				try vmnet.start { _ in started.fulfill() }
			} catch {
				XCTFail("The network failed to start: \(error)")
				started.fulfill()
			}

			finished.fulfill()
		}

		await fulfillment(of: [started], timeout: 20)

		defer { vmnet.stop() }

		// A client with the certificates the server started with is served.
		let servedBefore = try await self.serves(socket)

		XCTAssertTrue(servedBefore)

		// A client with the regenerated ones is refused by the server that still has the old ones, then served once it restarted.
		_ = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)

		var served = false

		for _ in 0..<40 where served == false {
			try await Task.sleep(for: .milliseconds(500))
			served = (try? await self.serves(socket)) ?? false
		}

		XCTAssertTrue(served, "The control server never picked up the regenerated agent certificates")

		vmnet.stop()
		await fulfillment(of: [finished], timeout: 20)
	}

	/// A restart that can't bind (here the socket's directory can't be written) is retried at the next ticks, although the server it
	/// replaced is already closed.
	func testControlServerRebindsAfterAFailedRestart() async throws {
		_ = try CertificatesLocation.createAgentCertificats(runMode: .user)
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

		defer { group.shutdownGracefully { _ in } }

		let network = VZSharedNetwork(mode: .shared, netmask: "255.255.255.0", dhcpStart: "192.168.98.1", dhcpEnd: "192.168.98.254", dhcpLease: nil, interfaceID: UUID().uuidString, nat66Prefix: nil)
		let socket = self.home.appending(path: "ctrl", directoryHint: .notDirectory)
		let vmnet = VZVMNetCommon(
			on: group.next(), socketGroup: getegid(), networkName: "test", networkConfig: network,
			socketPath: self.home.appending(path: "net.sock", directoryHint: .notDirectory), socketControl: socket,
			pidFile: self.home.appending(path: "pid", directoryHint: .notDirectory), runMode: .user)

		let started = expectation(description: "network started")
		let finished = expectation(description: "network stopped")

		DispatchQueue.global().async {
			do {
				try vmnet.start { _ in started.fulfill() }
			} catch {
				XCTFail("The network failed to start: \(error)")
				started.fulfill()
			}

			finished.fulfill()
		}

		await fulfillment(of: [started], timeout: 20)

		let servedBefore = try await self.serves(socket)

		XCTAssertTrue(servedBefore)

		// The agent certificates live in a subdirectory, so they can still be regenerated while the socket can't be recreated.
		chmod(self.home.path(percentEncoded: false), 0o500)

		defer {
			chmod(self.home.path(percentEncoded: false), 0o700)
			vmnet.stop()
		}

		_ = try CertificatesLocation.createAgentCertificats(runMode: .user, force: true)

		// Long enough for the watch to see the change twice and for the restart to fail.
		try await Task.sleep(for: .seconds(7))

		let servedWhileBroken = (try? await self.serves(socket)) ?? false

		XCTAssertFalse(servedWhileBroken)

		chmod(self.home.path(percentEncoded: false), 0o700)

		var served = false

		for _ in 0..<40 where served == false {
			try await Task.sleep(for: .milliseconds(500))
			served = (try? await self.serves(socket)) ?? false
		}

		XCTAssertTrue(served, "The control server never bound again after the failed restart")

		vmnet.stop()
		await fulfillment(of: [finished], timeout: 20)
	}

	/// Whether a client built now (with the agent certificates on disk now) gets an answer from the control server.
	private func serves(_ socket: URL) async throws -> Bool {
		let client = try NetworksHandler.getVMNetControlClient(socket, runMode: .user)

		defer { _ = try? client.channel.close().wait() }

		let reply = try await client.getSerialization(Vmnet_Empty()).response.get()

		// No vmnet interface here: the reply says the serialization isn't available, which still proves the TLS handshake went through.
		return reply.success == false
	}
}
