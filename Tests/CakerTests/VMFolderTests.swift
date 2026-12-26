import Foundation
import XCTest

@testable import CakedLib
@testable import GRPCLib

/// VM folders carry a digest of the VM's name, in a cake home of their own.
final class VMFolderTests: XCTestCase {
	private let longName = "compose-a-project-with-a-long-name-and-a-service-with-a-long-name-too"
	private var root: URL!
	private var home: Home!
	private var storage: StorageLocation!

	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory.appendingPathComponent("vmfolder-\(UUID().uuidString.prefix(8))", isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		// Without what a real home gets, SSH keys included, which these tests don't need
		home = try Home(root, runMode: .user, createItIfNotExists: false)
		storage = StorageLocation(home, runMode: .user)
	}

	override func tearDown() {
		try? FileManager.default.removeItem(at: root)
	}

	/// The files that make a directory a VM.
	@discardableResult
	private func makeVM(at location: VMLocation? = nil) throws -> VMLocation {
		let location = location ?? VMLocation(rootURL: root.appendingPathComponent("tmp-\(UUID().uuidString)", isDirectory: true))

		try FileManager.default.createDirectory(at: location.rootURL, withIntermediateDirectories: true)
		try "{\"version\": 1}".write(to: location.configURL, atomically: true, encoding: .utf8)
		try "{\"vncPassword\": \"vnc\"}".write(to: location.cakeURL, atomically: true, encoding: .utf8)
		try Data().write(to: location.diskURL)
		try Data().write(to: location.nvramURL)

		return location
	}

	private func folder(of location: VMLocation) -> String {
		location.rootURL.deletingPathExtension().lastPathComponent
	}

	func testANewNameGetsADigestFolder() {
		let folder = folder(of: storage.location(longName))

		XCTAssertTrue(VMFolder.isDigest(folder), folder)
		XCTAssertEqual(folder, VMFolder.digest(of: longName, length: folder.count))
		XCTAssertNotEqual(folder, self.folder(of: storage.location("other")))
		// Case doesn't make two names, as before
		XCTAssertEqual(storage.location(longName.uppercased()).rootURL, storage.location(longName).rootURL)
	}

	func testAVMKeepsItsNameThroughItsFolder() throws {
		try storage.relocate(longName, from: try makeVM())

		let location = try storage.find(longName)

		XCTAssertEqual(location.name, longName)
		XCTAssertEqual(location.rootURL.vmName, longName)
		XCTAssertEqual(try Array(storage.list().keys), [longName])
		XCTAssertEqual(try location.config().vmName, longName)
		XCTAssertEqual(VMFolder.names(storage: storage.rootURL), [folder(of: location): longName])

		// cake.json gives the name back without the registry
		try FileManager.default.removeItem(at: root.appendingPathComponent(VMFolder.registryName))

		XCTAssertEqual(storage.location(folder: folder(of: location)).name, longName)
	}

	func testAVMCreatedBeforeKeepsTheFolderWithItsName() throws {
		let location = try makeVM(at: storage.location(folder: "compose-myapp-db"))

		XCTAssertEqual(try storage.find("compose-myapp-db").rootURL, location.rootURL)
		XCTAssertEqual(try Array(storage.list().keys), ["compose-myapp-db"])
	}

	func testTheNameOfADeletedVMIsStillKnown() throws {
		try storage.relocate(longName, from: try makeVM())

		let location = try storage.find(longName)
		let folder = folder(of: location)

		try location.delete()

		XCTAssertFalse(storage.exists(longName))
		// What a directory watcher needs to say which VM went
		XCTAssertEqual(storage.location(folder: folder).name, longName)
	}

	func testARenamedVMMovesToTheFolderOfItsNewName() throws {
		try storage.relocate("first", from: try makeVM())
		try storage.relocate("second", from: try storage.find("first"))

		XCTAssertFalse(storage.exists("first"))
		XCTAssertEqual(try storage.find("second").name, "second")
		XCTAssertEqual(try storage.find("second").config().vmName, "second")
	}

	func testACopyInAnotherFolderDoesNotTakeTheName() throws {
		try storage.relocate(longName, from: try makeVM())

		let templates = StorageLocation(home, runMode: .user, name: "templates")
		let template = templates.location("base")

		try FileManager.default.copyItem(at: try storage.find(longName).rootURL, to: template.rootURL)

		XCTAssertEqual(template.rootURL.lastPathComponent, "base.cakedvm")
		XCTAssertEqual(template.name, "base")
	}

	func testAHostNameIsCutToWhatAHostAccepts() {
		XCTAssertEqual(URL.hostName(for: "compose-myapp-phpmyadmin"), "compose-myapp-phpmyadmin")
		XCTAssertEqual(URL.hostName(for: String(repeating: "a", count: 70)).count, URL.maxHostNameLength)
		XCTAssertEqual(URL.hostName(for: String(repeating: "a", count: 62) + "-bcd"), String(repeating: "a", count: 62))
	}
}
