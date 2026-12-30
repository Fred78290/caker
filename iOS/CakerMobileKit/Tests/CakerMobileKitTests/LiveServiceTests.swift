import Foundation
import GRPC
import XCTest

@testable import CakerMobileKit

/// Runs against a real caked service, only when `CAKER_MOBILE_TEST_SERVER` holds its address, e.g.
///
///     CAKE_HOME=$(mktemp -d) caked service listen --address tcp://127.0.0.1:6101 --pass-phrase test123 --disable-tls &
///     CAKER_MOBILE_TEST_SERVER=tcp://:test123@127.0.0.1:6101 swift test --filter LiveServiceTests
///
/// For TLS, `CAKER_MOBILE_TEST_CA`, `CAKER_MOBILE_TEST_CLIENT_CERT` and `CAKER_MOBILE_TEST_CLIENT_KEY` may name PEM files
/// (`~/.cake/certs/ca.pem`, `client.pem`, `client.key`); `tcps://` without a password is mutual TLS and needs the last two.
final class LiveServiceTests: XCTestCase {
	private func server() throws -> (ServerProfile, String?) {
		guard let address = ProcessInfo.processInfo.environment["CAKER_MOBILE_TEST_SERVER"], let parsed = ServerProfile.parse(address) else {
			throw XCTSkip("CAKER_MOBILE_TEST_SERVER is not set")
		}

		return parsed
	}

	private func secrets(password: String?) throws -> ServerSecrets {
		func pem(_ variable: String) throws -> String? {
			guard let path = ProcessInfo.processInfo.environment[variable] else {
				return nil
			}

			return try String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
		}

		return ServerSecrets(
			password: password,
			caCertificatePEM: try pem("CAKER_MOBILE_TEST_CA"),
			clientCertificatePEM: try pem("CAKER_MOBILE_TEST_CLIENT_CERT"),
			clientKeyPEM: try pem("CAKER_MOBILE_TEST_CLIENT_KEY")
		)
	}

	func testListsVirtualMachines() async throws {
		let (profile, password) = try server()
		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password))

		_ = try await connection.listVirtualMachines()
		_ = try await connection.networks()
		_ = try await connection.tasks()
		_ = try await connection.cachedImages()
		_ = try await connection.composeProjects()

		let catalog = try await connection.imageCatalog()

		XCTAssertFalse(catalog.isEmpty, "caked's catalog has images")

		await connection.close()
	}

	/// Also needs `CAKER_MOBILE_TEST_SLOW_IMAGE`, the URL of an image whose download doesn't end: nothing is built.
	func testCancellingComposeUp() async throws {
		let (profile, password) = try server()

		guard let image = ProcessInfo.processInfo.environment["CAKER_MOBILE_TEST_SLOW_IMAGE"] else {
			throw XCTSkip("CAKER_MOBILE_TEST_SLOW_IMAGE is not set")
		}

		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password))
		let definition = "name: cancel-test\nservices:\n  web:\n    image: \(image)\n"
		let up = Task {
			try await connection.composeUp(definition: definition)
		}

		// Also when an assertion throws: the service keeps an `up` going after its client is gone
		addTeardownBlock {
			up.cancel()
			_ = await up.result
			await connection.close()
		}

		try await Task.sleep(for: .seconds(5))

		let running = try await connection.tasks()

		XCTAssertTrue(running.contains { $0.title == "compose up cancel-test" }, "\(running)")

		up.cancel()

		do {
			try await up.value
			XCTFail("a cancelled up must not succeed")
		} catch {
			XCTAssertEqual(error as? CakedClientError, .cancelled("Cancelled"))
		}

		let projects = try await connection.composeProjects()

		XCTAssertFalse(projects.contains { $0.name == "cancel-test" })
	}

	func testWrongPasswordIsRefused() async throws {
		let (profile, password) = try server()

		guard password != nil else {
			throw XCTSkip("the test service has no password")
		}

		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: "definitely-not-it"))

		do {
			_ = try await connection.listVirtualMachines()
			XCTFail("a wrong password must be refused")
		} catch {
			XCTAssertEqual(ErrorText.describe(error), "The password was refused")
		}

		await connection.close()
	}

	/// With `CAKER_MOBILE_TEST_EXPECT_TLS_FAILURE=1` (wrong CA or client certificate), the call fails and says why.
	func testTLSFailureIsExplained() async throws {
		guard ProcessInfo.processInfo.environment["CAKER_MOBILE_TEST_EXPECT_TLS_FAILURE"] == "1" else {
			throw XCTSkip("CAKER_MOBILE_TEST_EXPECT_TLS_FAILURE is not set")
		}

		let (profile, password) = try server()
		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password), connectionTimeout: 2)

		do {
			_ = try await connection.listVirtualMachines()
			XCTFail("the call should fail")
		} catch {
			// What the service's refusal looks like, to write ErrorText against (CAKER_MOBILE_TEST_EXPECT_TLS_FAILURE=1 swift test -v).

			let text = connection.describe(error)

			XCTAssertTrue(text.hasPrefix("The TLS handshake failed") || text.hasPrefix("The service refused this client certificate") || text.hasPrefix("The service requires a client certificate"), text)
		}

		await connection.close()
	}

	/// With `CAKER_MOBILE_TEST_REVOKE_COMMAND` (a shell command that deletes the client certificate in use, e.g.
	/// `CAKE_HOME=… caked auth delete phone`): a connection that is already open stops working once the certificate is deleted.
	func testOpenConnectionIsClosedWhenTheCertificateIsDeleted() async throws {
		guard let command = ProcessInfo.processInfo.environment["CAKER_MOBILE_TEST_REVOKE_COMMAND"] else {
			throw XCTSkip("CAKER_MOBILE_TEST_REVOKE_COMMAND is not set")
		}

		let (profile, password) = try server()
		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password))

		_ = try await connection.listVirtualMachines()

		let process = Process()

		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-c", command]
		try process.run()
		process.waitUntilExit()
		XCTAssertEqual(process.terminationStatus, 0, "the revoke command failed")

		// The service looks again every couple of seconds.
		try await Task.sleep(for: .seconds(6))

		do {
			_ = try await connection.listVirtualMachines()
			XCTFail("the connection must be closed once its certificate is deleted")
		} catch {
			// The service closed the connection: gRPC reports it as unavailable.
			XCTAssertNotNil(error)
		}

		await connection.close()
	}

	/// Creates a client certificate on the service, finds it in the list, and deletes it again (`auth create`, `list`, `delete`).
	func testClientCertificateLifecycle() async throws {
		let (profile, password) = try server()
		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password))
		let name = "kit-test-\(UUID().uuidString.prefix(8).lowercased())"

		let issued = try await connection.createClientCertificate(name: name, days: 1)

		XCTAssertEqual(issued.entry.name, name)
		XCTAssertNotNil(ClientAuthBundle.fingerprint(ofCertificatePEM: issued.certificatePEM))
		XCTAssertTrue(issued.entry.isCertificate(pem: issued.certificatePEM))
		XCTAssertTrue(issued.keyPEM.contains("PRIVATE KEY"))

		let listed = try await connection.clientCertificates()

		XCTAssertTrue(listed.contains { $0.fingerprint == issued.entry.fingerprint })

		try await connection.deleteClientCertificate(issued.entry)

		let after = try await connection.clientCertificates()

		XCTAssertFalse(after.contains { $0.fingerprint == issued.entry.fingerprint })

		await connection.close()
	}

	/// The service reports its limits, and judges the Mac side of a socket the way the form does.
	func testCapabilitiesAndSocketPathVerdicts() async throws {
		let (profile, password) = try server()
		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password))

		let long = "/tmp/" + String(repeating: "x", count: 120)
		let result = try await connection.capabilities(checking: ["/tmp/ok.sock", "relative.sock", long])
		let (capabilities, sockets) = try XCTUnwrap(result, "this caked predates the Capabilities call")

		XCTAssertFalse(capabilities.version.isEmpty)
		XCTAssertGreaterThan(capabilities.maxVirtualMachineNameLength, 0)
		XCTAssertGreaterThan(capabilities.maxNetworkNameLength, 0)
		XCTAssertEqual(capabilities.maxSocketPathLength, 103)
		XCTAssertFalse(capabilities.cakeHome.isEmpty)
		XCTAssertEqual(sockets.map(\.path), ["/tmp/ok.sock", "relative.sock", long])
		XCTAssertFalse(sockets[1].isValid)
		XCTAssertFalse(sockets[2].isValid)

		// The local check says the same as the service for every path.
		for verdict in sockets {
			XCTAssertEqual(capabilities.problem(hostSocketPath: verdict.path) == nil, verdict.isValid, verdict.path)
		}

		await connection.close()
	}

	func testEventStreamOpensAndCancels() async throws {
		let (profile, password) = try server()
		let connection = try CakedConnection(profile: profile, secrets: try secrets(password: password))

		let reader = Task {
			for try await _ in connection.events() {}
		}

		try await Task.sleep(for: .seconds(1))
		reader.cancel()
		_ = await reader.result

		await connection.close()
	}
}
