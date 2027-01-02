import CakedProtocol
import Foundation
import GRPC
import XCTest

@testable import CakerMobileKit

final class ServerProfileTests: XCTestCase {
	func testParsesTheAddressCakedPrints() throws {
		let parsed = try XCTUnwrap(ServerProfile.parse("tcps://:secret@mac.local:6000"))

		XCTAssertEqual(parsed.profile.host, "mac.local")
		XCTAssertEqual(parsed.profile.port, 6000)
		XCTAssertEqual(parsed.profile.security, .tls)
		XCTAssertEqual(parsed.password, "secret")
		XCTAssertEqual(parsed.profile.name, "mac.local")
	}

	func testTLSWithoutPasswordIsMutualTLS() throws {
		let parsed = try XCTUnwrap(ServerProfile.parse("https://10.0.0.2"))

		XCTAssertEqual(parsed.profile.security, .mutualTLS)
		XCTAssertEqual(parsed.profile.port, ServerProfile.defaultPort)
		XCTAssertNil(parsed.password)
	}

	func testPlainSchemesAndBareHosts() throws {
		XCTAssertEqual(ServerProfile.parse("tcp://host:1234")?.profile.security, .plain)
		XCTAssertEqual(ServerProfile.parse("http://host")?.profile.security, .plain)
		// No scheme: TLS, the safe default.
		XCTAssertEqual(ServerProfile.parse("host:7000")?.profile.port, 7000)
		XCTAssertEqual(ServerProfile.parse("host:7000")?.profile.security, .mutualTLS)
	}

	func testRefusesOtherSchemesAndMissingHosts() {
		XCTAssertNil(ServerProfile.parse("unix:///tmp/caked.sock"))
		XCTAssertNil(ServerProfile.parse("ftp://host"))
		XCTAssertNil(ServerProfile.parse(""))
	}

	func testSecurityFromBonjourTXT() {
		func txt(_ values: [String: String]) -> [String: Data] {
			values.mapValues { Data($0.utf8) }
		}

		XCTAssertEqual(ServerSecurity(bonjourTXT: txt(["tls": "false", "secure": "true"])), .plain)
		XCTAssertEqual(ServerSecurity(bonjourTXT: txt(["tls": "true", "secure": "true"])), .tls)
		XCTAssertEqual(ServerSecurity(bonjourTXT: txt(["tls": "true", "secure": "false"])), .mutualTLS)
		XCTAssertEqual(ServerSecurity(bonjourTXT: [:]), .tls)
	}

	func testDisplayAddressNeverShowsThePassword() {
		let profile = ServerProfile(name: "mac", host: "mac.local", port: 5101, security: .tls)

		XCTAssertEqual(profile.displayAddress, "tcps://mac.local:5101")
	}

	func testValidity() {
		XCTAssertTrue(ServerProfile(name: "a", host: "h").isValid)
		XCTAssertFalse(ServerProfile(name: "a", host: "  ").isValid)
		XCTAssertFalse(ServerProfile(name: "a", host: "h", port: 0).isValid)
		XCTAssertFalse(ServerProfile(name: "a", host: "h", port: 70000).isValid)
	}

	func testAuthorizationHeaderMatchesTheServerInterceptor() {
		// The server lowercases the value, drops "bearer " and base64-decodes the rest.
		let header = cakedAuthorizationHeader(password: "pässword")

		XCTAssertTrue(header.hasPrefix("bearer "))
		XCTAssertEqual(Data(base64Encoded: String(header.dropFirst("bearer ".count))).flatMap { String(data: $0, encoding: .utf8) }, "pässword")
	}
}

final class ServerStoreTests: XCTestCase {
	private func makeStore() -> (ServerStore, UserDefaults, String) {
		let suite = "CakerMobileKitTests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!

		return (ServerStore(defaults: defaults, secrets: InMemorySecretStorage()), defaults, suite)
	}

	func testSaveUpdateMoveAndRemove() throws {
		let (store, defaults, suite) = makeStore()
		defer { defaults.removePersistentDomain(forName: suite) }

		var a = ServerProfile(name: "a", host: "a.local")
		let b = ServerProfile(name: "b", host: "b.local")

		try store.save(a, secrets: ServerSecrets(password: "pa"))
		try store.save(b, secrets: ServerSecrets())

		XCTAssertEqual(store.profiles().map(\.name), ["a", "b"])
		XCTAssertEqual(try store.secrets(for: a.id).password, "pa")

		a.name = "renamed"
		try store.save(a, secrets: ServerSecrets(password: "new"))

		XCTAssertEqual(store.profiles().map(\.name), ["renamed", "b"])
		XCTAssertEqual(try store.secrets(for: a.id).password, "new")

		try store.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
		XCTAssertEqual(store.profiles().map(\.name), ["b", "renamed"])

		try store.remove(a.id)
		XCTAssertEqual(store.profiles().map(\.name), ["b"])
		XCTAssertNil(try store.secrets(for: a.id).password)
	}

	func testPasswordsAreNotInTheProfileList() throws {
		let (store, defaults, suite) = makeStore()
		defer { defaults.removePersistentDomain(forName: suite) }

		try store.save(ServerProfile(name: "a", host: "a.local"), secrets: ServerSecrets(password: "topsecret"))

		let data = try XCTUnwrap(defaults.data(forKey: ServerStore.defaultsKey))

		XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("topsecret"))
	}
}

final class ModelTests: XCTestCase {
	func testListEntryMapping() {
		let info = Caked_Caked.Reply.VirtualMachineReply.VirtualMachineInfoReply.VirtualMachineInfo.with {
			$0.name = "ubuntu"
			$0.state = "Running"
			$0.ip = "192.168.32.4"
			$0.diskSize = 10
			$0.configuration = .with {
				$0.cpuCount = 4
				$0.memorySize = 4_294_967_296
				$0.os = .darwin
			}
		}

		let summary = VirtualMachineSummary(info)

		XCTAssertEqual(summary.name, "ubuntu")
		XCTAssertEqual(summary.state, .running)
		XCTAssertEqual(summary.ipAddress, "192.168.32.4")
		XCTAssertEqual(summary.cpuCount, 4)
		XCTAssertEqual(summary.memorySize, 4_294_967_296)
		XCTAssertTrue(summary.isMacOS)
		XCTAssertFalse(summary.isContainer)
		XCTAssertNil(summary.created)
	}

	func testAContainerIsTold() {
		let info = Caked_Caked.Reply.VirtualMachineReply.VirtualMachineInfoReply.VirtualMachineInfo.with {
			$0.name = "box"
			$0.type = "container"
		}

		XCTAssertTrue(VirtualMachineSummary(info).isContainer)
	}

	func testUnknownStatesAndActions() {
		XCTAssertEqual(VirtualMachineState(listState: "whatever"), .unknown)
		XCTAssertTrue(VirtualMachineState.stopped.canStart)
		XCTAssertFalse(VirtualMachineState.running.canStart)
		XCTAssertTrue(VirtualMachineState.paused.canStop)
		XCTAssertFalse(VirtualMachineState.paused.canSuspend)
		XCTAssertNil(VirtualMachineState(.deleted))
		XCTAssertEqual(VirtualMachineState(.agentReady), .running)
	}

	func testEventMapping() {
		let screenshot = Caked_Caked.Reply.CurrentStatusReply.CurrentStatus.with {
			$0.name = "vm"
			$0.screenshot = Data([1, 2, 3])
		}
		let deleted = Caked_Caked.Reply.CurrentStatusReply.CurrentStatus.with {
			$0.name = "vm"
			$0.status = .deleted
		}
		let paused = Caked_Caked.Reply.CurrentStatusReply.CurrentStatus.with {
			$0.name = "vm"
			$0.status = .paused
		}
		let network = Caked_Caked.Reply.CurrentStatusReply.CurrentStatus.with {
			$0.network = .with { $0.name = "default" }
		}

		XCTAssertEqual(VirtualMachineEvent(screenshot), .screenshot(name: "vm", Data([1, 2, 3])))
		XCTAssertEqual(VirtualMachineEvent(deleted), .deleted(name: "vm"))
		XCTAssertEqual(VirtualMachineEvent(paused), .state(name: "vm", .paused))
		XCTAssertEqual(VirtualMachineEvent(network), .other)
	}

	func testShellOutputMapping() {
		XCTAssertEqual(ShellSession.output(.with { $0.stdout = Data("hi".utf8) }), .data(Data("hi".utf8)))
		XCTAssertEqual(ShellSession.output(.with { $0.stderr = Data("err".utf8) }), .data(Data("err".utf8)))
		XCTAssertEqual(ShellSession.output(.with { $0.exitCode = 3 }), .exit(3))
		XCTAssertNil(ShellSession.output(.init()))

		let size = ShellSession.sizeRequest(rows: 40, cols: 120)

		XCTAssertEqual(size.size.rows, 40)
		XCTAssertEqual(size.size.cols, 120)
	}
}

final class TLSConfigurationTests: XCTestCase {
	func testPlainHasNoTLS() throws {
		XCTAssertNil(try CakedConnection.tlsConfiguration(.plain, secrets: ServerSecrets()))
	}

	func testTLSWithPasswordNeedsNoCertificate() throws {
		XCTAssertNotNil(try CakedConnection.tlsConfiguration(.tls, secrets: ServerSecrets(password: "p")))
	}

	func testMutualTLSRequiresAClientCertificate() {
		XCTAssertThrowsError(try CakedConnection.tlsConfiguration(.mutualTLS, secrets: ServerSecrets()))
		XCTAssertThrowsError(
			try CakedConnection.tlsConfiguration(.mutualTLS, secrets: ServerSecrets(clientCertificatePEM: "not a pem", clientKeyPEM: "not a key"))
		)
	}

	func testBadCAIsReported() {
		XCTAssertThrowsError(try CakedConnection.tlsConfiguration(.tls, secrets: ServerSecrets(caCertificatePEM: "garbage"))) { error in
			guard case CakedClientError.configuration = error else {
				return XCTFail("unexpected error \(error)")
			}
		}
	}

	func testUnreachableServerFailsInsteadOfHanging() async throws {
		// Port 9 (discard) on localhost: nothing listens, the call must fail within the time limit.
		let connection = try CakedConnection(
			profile: ServerProfile(name: "nowhere", host: "127.0.0.1", port: 9, security: .plain),
			secrets: ServerSecrets(),
			connectionTimeout: 1
		)

		connection.callTimeout = .seconds(5)

		do {
			_ = try await connection.listVirtualMachines()
			XCTFail("listing should fail")
		} catch {
			// expected
		}

		await connection.close()
	}
}

final class ErrorTextTests: XCTestCase {
	func testFriendlyMessages() {
		XCTAssertEqual(ErrorText.describe(GRPCStatus(code: .unauthenticated, message: "Unauthorized access")), "The password was refused")
		XCTAssertEqual(ErrorText.describe(GRPCStatus(code: .deadlineExceeded, message: nil)), "The service did not answer in time")
		XCTAssertEqual(ErrorText.describe(GRPCStatus(code: .notFound, message: "VM foo not found")), "VM foo not found")
		XCTAssertEqual(ErrorText.describe(CakedClientError.failed("nope")), "nope")
	}
}

final class OSIconTests: XCTestCase {
	func testNamesFollowCakerApp() {
		XCTAssertEqual(OSIcon.name(for: "ubuntu"), "ubuntu")
		XCTAssertEqual(OSIcon.name(for: "Ubuntu-Server"), "ubuntu")
		XCTAssertEqual(OSIcon.name(for: "redhat"), "red-hat")
		XCTAssertEqual(OSIcon.name(for: "popos"), "pop-os")
		XCTAssertEqual(OSIcon.name(for: "darwin"), "darwin")
		XCTAssertEqual(OSIcon.name(for: "openSUSE"), "suse")
		XCTAssertEqual(OSIcon.name(for: "plan9"), "linux")
	}

	func testVirtualMachineIcon() {
		XCTAssertEqual(OSIcon.name(for: VirtualMachineSummary(name: "m", state: .stopped, osName: "macos26", isMacOS: true)), "darwin")
		XCTAssertEqual(OSIcon.name(for: VirtualMachineSummary(name: "f", state: .stopped, osName: "fedora")), "fedora")
		XCTAssertEqual(OSIcon.name(for: VirtualMachineSummary(name: "x", state: .stopped)), "linux")
	}

	func testEveryIconIsBundled() throws {
		let icons = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Resources/icons").standardizedFileURL

		for name in OSIcon.knownNames {
			XCTAssertTrue(FileManager.default.fileExists(atPath: icons.appendingPathComponent("\(name).png").path), name)
		}
	}
}

final class ConsoleDisplayFitTests: XCTestCase {
	func testKeepsTheShapeOfTheViewAndGrowsItForADesktop() throws {
		// An iPhone in landscape, under its navigation bar.
		let landscape = try XCTUnwrap(ConsoleDisplayFit.size(for: CGSize(width: 852, height: 330), screenScale: 3))

		XCTAssertEqual(landscape.height, 600, accuracy: 2)
		XCTAssertEqual(landscape.width / landscape.height, 852 / 330, accuracy: 0.01)

		// In portrait: the short side reaches 600 (the long one then passes 1024).
		let portrait = try XCTUnwrap(ConsoleDisplayFit.size(for: CGSize(width: 393, height: 700), screenScale: 3))

		XCTAssertEqual(portrait.width, 600, accuracy: 4)
		XCTAssertGreaterThanOrEqual(portrait.height, 1024)
		XCTAssertEqual(portrait.width / portrait.height, 393 / 700, accuracy: 0.01)
	}

	func testALargeViewIsOnePixelPerPoint() {
		XCTAssertEqual(ConsoleDisplayFit.size(for: CGSize(width: 1366, height: 980), screenScale: 2), CGSize(width: 1364, height: 980))
	}

	func testNeverMoreThanTheScreenScale() throws {
		let size = try XCTUnwrap(ConsoleDisplayFit.size(for: CGSize(width: 300, height: 120), screenScale: 2))

		XCTAssertEqual(size, CGSize(width: 600, height: 240))
	}

	func testAlignedForEveryGuestAndNilWhileLaidOut() throws {
		let size = try XCTUnwrap(ConsoleDisplayFit.size(for: CGSize(width: 851, height: 331), screenScale: 3))

		XCTAssertEqual(Int(size.width) % 4, 0)
		XCTAssertEqual(Int(size.height) % 2, 0)
		XCTAssertNil(ConsoleDisplayFit.size(for: .zero, screenScale: 3))
	}
}
