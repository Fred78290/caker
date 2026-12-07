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

	private var socket: URL {
		URL(string: "unix://\(self.directory.path(percentEncoded: false))")!.appendingPathComponent("agent")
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
		XCTAssertNil(CakeConfig.agentCredentials(listeningAddress: self.socket, runMode: .user))
	}

	func testCredentialsAreReadThroughTheAgentSocketOnly() throws {
		let config = try CakeConfig(location: self.directory)

		config.magicKey = "s3cret"
		config.agentCA = "CA PEM"
		try config.save()

		XCTAssertEqual(CakeConfig.agentCredentials(listeningAddress: self.socket, runMode: .user), AgentCredentials(magicKey: "s3cret", ca: "CA PEM"))
		XCTAssertNil(CakeConfig.agentCredentials(listeningAddress: URL(string: "tcp://127.0.0.1:5000")!, runMode: .user), "the password goes to the VM's own socket")
		XCTAssertNil(CakeConfig.agentCredentials(listeningAddress: URL(string: "unix:///tmp/agent.sock")!, runMode: .user))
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

	/// A VM outside of the cake home, too deep for a socket in its own folder.
	func testCredentialsAreFoundForAVMWhoseSocketIsElsewhere() throws {
		let name = "magic-\(UUID().uuidString.prefix(8))"
		let root = self.directory.appendingPathComponent(String(repeating: "d", count: 100), isDirectory: true).appendingPathComponent("\(name).cakedvm", isDirectory: true)

		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		try "{\"magicKey\": \"s3cret\", \"agentCA\": \"CA PEM\"}".write(to: root.appendingPathComponent("cake.json"), atomically: true, encoding: .utf8)

		let socket = VMLocation(rootURL: root, template: false).agentURL

		XCTAssertEqual(socket.lastPathComponent, "\(name).agent", "the path must be too long for this test to mean anything")
		XCTAssertEqual(CakeConfig.agentCredentials(listeningAddress: socket, runMode: .user), AgentCredentials(magicKey: "s3cret", ca: "CA PEM"))
	}
}
