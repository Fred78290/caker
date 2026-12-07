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
}
