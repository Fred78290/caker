import Foundation
import XCTest

@testable import CakedLib
@testable import GRPCLib

/// The name that stands for a VM in the path of a socket its folder can't hold.
final class VMShortNameTests: XCTestCase {
	private let longName = String(repeating: "compose-a-long-name-", count: 6)
	private var root: URL!

	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory.appendingPathComponent("short-\(UUID().uuidString.prefix(8))", isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
	}

	override func tearDown() {
		try? FileManager.default.removeItem(at: root)
	}

	/// A VM as created before short names.
	private func makeVM(_ name: String) throws -> VMLocation {
		let location = VMLocation(rootURL: root.appendingPathComponent("\(name).cakedvm", isDirectory: true))

		try FileManager.default.createDirectory(at: location.rootURL, withIntermediateDirectories: true)
		try "{\"version\": 1}".write(to: location.configURL, atomically: true, encoding: .utf8)
		try "{\"vncPassword\": \"vnc\", \"imdsMacAddress\": \"02:00:00:00:00:01\"}".write(to: location.cakeURL, atomically: true, encoding: .utf8)
		try Data().write(to: location.diskURL)
		try Data().write(to: location.nvramURL)

		return location
	}

	private func shortName(of location: VMLocation) -> String? {
		CakeConfig.storedShortName(directory: location.rootURL)
	}

	func testASocketThatFitsStaysInItsFolder() {
		let folder = URL(fileURLWithPath: "/tmp/vm.cakedvm", isDirectory: true)

		XCTAssertEqual(folder.socketPath(name: "agent", shortenedName: "abcd1234").path(percentEncoded: false), "/tmp/vm.cakedvm/agent")
	}

	func testASocketTooLongForItsFolderGoesByTheShortName() {
		let folder = root.appendingPathComponent("\(longName).cakedvm", isDirectory: true)

		XCTAssertTrue(folder.socketPath(name: "agent", shortenedName: "abcd1234").path(percentEncoded: false).hasSuffix("/abcd1234.agent"))
		// Without one, as before
		XCTAssertTrue(folder.socketPath(name: "agent").path(percentEncoded: false).hasSuffix("/\(longName).agent"))
	}

	func testANameIsOnlyLimitedByWhatAFolderCanBeCalled() {
		XCTAssertEqual(URL.maxVirtualMachineNameLength, 247)
		XCTAssertEqual(URL.hostName(for: "compose-myapp-phpmyadmin"), "compose-myapp-phpmyadmin")
		XCTAssertEqual(URL.hostName(for: String(repeating: "a", count: 62) + "-bcd"), String(repeating: "a", count: 62))
	}

	func testAVMCreatedBeforeGetsAShortNameOnce() throws {
		let location = try makeVM(longName)

		XCTAssertNil(shortName(of: location))
		try location.assignShortName()

		let given = try XCTUnwrap(shortName(of: location))

		XCTAssertEqual(given.count, 8)
		XCTAssertTrue(given.allSatisfy(\.isHexDigit))
		XCTAssertTrue(location.agentURL.path(percentEncoded: false).hasSuffix("/\(given).agent"))
		XCTAssertTrue(location.serviceURL.path(percentEncoded: false).hasSuffix("/\(given).svc"))

		try location.assignShortName()

		XCTAssertEqual(shortName(of: location), given)
	}

	func testARunningVMKeepsItsSockets() throws {
		let location = try makeVM(longName)
		// The process is found by its name, which a link would not change
		let source = root.appendingPathComponent("caked.c")
		let executable = root.appendingPathComponent("caked")

		try "#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)

		let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path(percentEncoded: false), source.path(percentEncoded: false)])

		compiler.waitUntilExit()
		try XCTSkipIf(compiler.terminationStatus != 0, "No C compiler")

		let vmrun = try Process.run(executable, arguments: [])

		defer {
			vmrun.terminate()
			vmrun.waitUntilExit()
		}

		try "\(vmrun.processIdentifier)".write(to: location.pidFile, atomically: true, encoding: .utf8)
		try location.assignShortName()

		XCTAssertNil(shortName(of: location))
		XCTAssertTrue(location.agentURL.path(percentEncoded: false).hasSuffix("/\(longName).agent"))
	}

	func testAnOlderCopyOfTheConfigDoesNotEraseIt() throws {
		let location = try makeVM("vm")
		let older = try CakeConfig(location: location.rootURL)

		try location.assignShortName()

		let given = try XCTUnwrap(shortName(of: location))

		older.autostart = true
		try older.save()

		XCTAssertEqual(shortName(of: location), given)
	}

	func testACopyHasItsOwn() throws {
		let source = try makeVM("source")

		try source.assignShortName()

		let target = VMLocation(rootURL: root.appendingPathComponent("target.cakedvm", isDirectory: true))

		try FileManager.default.createDirectory(at: target.rootURL, withIntermediateDirectories: true)
		try source.copyTo(target)

		XCTAssertNotNil(shortName(of: target))
		XCTAssertNotEqual(shortName(of: target), shortName(of: source))
	}
}
