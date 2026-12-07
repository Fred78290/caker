import XCTest

@testable import CakedLib
@testable import GRPCLib

/// The per-VM password of the agent. Everything lives in temporary folders: no cake home is read or written.
final class AgentMagicKeyTests: XCTestCase {
	private var directory: URL!

	override func setUpWithError() throws {
		self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("magic-\(UUID().uuidString.prefix(8))", isDirectory: true)

		try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
		try "{\"version\": 1}".write(to: self.directory.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
		try "{\"vncPassword\": \"vnc\"}".write(to: self.directory.appendingPathComponent("cake.json"), atomically: true, encoding: .utf8)
	}

	override func tearDown() {
		try? FileManager.default.removeItem(at: self.directory)
	}

	func testKeysAreRandomAndTheirHashIsSHA256() {
		let key = CakeConfig.generateMagicKey()

		XCTAssertEqual(key.count, 64)
		XCTAssertNotEqual(key, CakeConfig.generateMagicKey())
		// echo -n s3cret | shasum -a 256: what the agent compares with
		XCTAssertEqual(CakeConfig.magicKeyHash("s3cret"), "1ec1c26b50d5d3c58d9583181af8076655fe00756bf7285940ba3670f99fcba0")
	}

	func testAVMWithoutAPasswordHasNoCredentials() throws {
		XCTAssertNil(CakeConfig.agentCredentials(directory: self.directory))
	}

	func testCredentialsAreReadFromTheVMFolder() throws {
		let config = try CakeConfig(location: self.directory)

		config.magicKey = "s3cret"
		config.agentCA = "CA PEM"
		try config.save()

		XCTAssertEqual(CakeConfig.agentCredentials(directory: self.directory), AgentCredentials(magicKey: "s3cret", ca: "CA PEM"))
	}

	/// A running `vmrun` holds its own copy of the config and saves it as a whole.
	func testAnOlderCopyOfTheConfigDoesNotEraseThePassword() throws {
		let older = try CakeConfig(location: self.directory)
		let installer = try CakeConfig(location: self.directory)

		installer.magicKey = "s3cret"
		installer.agentCA = "CA PEM"
		try installer.save()

		older.runningIP = "192.168.32.3"
		older.agentInstalledFlags = ""
		try older.save()

		XCTAssertEqual(CakeConfig.agentCredentials(directory: self.directory), AgentCredentials(magicKey: "s3cret", ca: "CA PEM"))
	}

	/// A reinstall keeps the password and may change the authority: an older copy must not put the previous one back.
	func testAnOlderCopyOfTheConfigDoesNotRestoreThePreviousAuthority() throws {
		let installer = try CakeConfig(location: self.directory)

		installer.magicKey = "s3cret"
		installer.agentCA = "CA A"
		try installer.save()

		let older = try CakeConfig(location: self.directory)

		installer.agentCA = "CA B"
		try installer.save()

		older.runningIP = "192.168.32.3"
		older.agentInstalledFlags = ""
		try older.save()

		XCTAssertEqual(CakeConfig.agentCredentials(directory: self.directory), AgentCredentials(magicKey: "s3cret", ca: "CA B"))

		// Nor the copy that wrote them first, once it is the older one
		let other = try CakeConfig(location: self.directory)

		other.magicKey = "another"
		other.agentCA = "CA C"
		try other.save()

		installer.runningIP = "192.168.32.4"
		try installer.save()

		XCTAssertEqual(CakeConfig.agentCredentials(directory: self.directory), AgentCredentials(magicKey: "another", ca: "CA C"))
	}

	/// Two VMs of the same name, too deep for a socket in their own folders, share one socket path.
	func testVMsSharingASocketPathKeepTheirOwnCredentials() throws {
		let name = "magic-\(UUID().uuidString.prefix(8))"

		func connection(_ parent: String, key: String) throws -> (CakeAgentConnection, URL) {
			let root = self.directory.appendingPathComponent(parent + String(repeating: "d", count: 100), isDirectory: true).appendingPathComponent("\(name).cakedvm", isDirectory: true)

			try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
			try "{\"magicKey\": \"\(key)\", \"agentCA\": \"CA \(key)\"}".write(to: root.appendingPathComponent("cake.json"), atomically: true, encoding: .utf8)

			let location = VMLocation(rootURL: root, template: false)

			return (CakeAgentConnection(eventLoop: Utilities.group, location: location, caCert: nil, tlsCert: nil, tlsKey: nil, runMode: .user), location.agentURL)
		}

		// The second one is set up before the first reads its credentials
		let (first, firstSocket) = try connection("a", key: "first")
		let (second, secondSocket) = try connection("b", key: "second")

		XCTAssertEqual(firstSocket, secondSocket, "the paths must be too long for this test to mean anything")
		XCTAssertEqual(first.agentCredentials, AgentCredentials(magicKey: "first", ca: "CA first"))
		XCTAssertEqual(second.agentCredentials, AgentCredentials(magicKey: "second", ca: "CA second"))
	}
}
