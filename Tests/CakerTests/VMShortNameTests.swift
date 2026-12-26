import Foundation
import XCTest

@testable import CakedLib
@testable import GRPCLib

/// The name that stands for a VM in the path of a socket its folder can't hold.
final class VMShortNameTests: XCTestCase {
	private let longName = String(repeating: "x", count: URL.maxVirtualMachineNameLength)
	private var root: URL!
	private var previousHome: String?

	override func setUpWithError() throws {
		previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		root = FileManager.default.temporaryDirectory.appendingPathComponent("short-\(UUID().uuidString.prefix(8))", isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

		// A new short name is checked against the VMs of the current home: never the user's
		setenv("CAKE_HOME", root.appendingPathComponent("home").path(percentEncoded: false), 1)
		Utils.resetHomeCache()
	}

	override func tearDown() {
		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(at: root)
	}

	/// A VM as created before short names.
	private func makeVM(_ name: String, in folder: URL? = nil) throws -> VMLocation {
		let location = VMLocation(rootURL: (folder ?? root).appendingPathComponent("\(name).cakedvm", isDirectory: true))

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

	/// The folder of `location` copied as Finder or `cp` would.
	private func copyByHand(_ location: VMLocation, to name: String, in folder: URL? = nil) throws -> VMLocation {
		let directory = folder ?? root!
		let copy = VMLocation(rootURL: directory.appendingPathComponent("\(name).cakedvm", isDirectory: true))

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		try FileManager.default.copyItem(at: location.rootURL, to: copy.rootURL)

		return copy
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

		// Not even to tell it apart from a copy
		let config = try CakeConfig(location: location.rootURL)

		config.shortName = "abcd1234"
		try config.save()
		_ = try copyByHand(location, to: "copy")
		try location.assignShortName()

		XCTAssertEqual(shortName(of: location), "abcd1234")
	}

	func testAFolderCopiedByHandGetsItsOwn() throws {
		let original = try makeVM("original")

		try original.assignShortName()

		let given = try XCTUnwrap(shortName(of: original))
		let copy = try copyByHand(original, to: "copy")

		XCTAssertEqual(shortName(of: copy), given)

		try copy.assignShortName()

		XCTAssertNotEqual(shortName(of: copy), given)
		XCTAssertEqual(shortName(of: original), given)
	}

	func testACopyOutsideTheHomeIsToldApartFromItsVMs() throws {
		let original = try makeVM("original", in: root.appendingPathComponent("home/vms", isDirectory: true))

		try original.assignShortName()

		let copy = try copyByHand(original, to: "copy", in: root.appendingPathComponent("elsewhere", isDirectory: true))

		try copy.assignShortName()

		XCTAssertNotEqual(shortName(of: copy), shortName(of: original))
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

	func testAnOlderCopyOfTheConfigDoesNotRestoreAReplacedOne() throws {
		let original = try makeVM("original")

		try original.assignShortName()

		let copy = try copyByHand(original, to: "copy")
		let older = try CakeConfig(location: copy.rootURL)
		let cached = try copy.config()

		try copy.assignShortName()

		let given = try XCTUnwrap(shortName(of: copy))

		XCTAssertNotEqual(given, shortName(of: original))
		XCTAssertEqual(cached.shortName, given)

		for config in [older, cached] {
			config.autostart = true
			try config.save()

			XCTAssertEqual(shortName(of: copy), given)
		}
	}

	func testAConfigMadeFromSettingsKeepsIt() throws {
		let location = VMLocation(rootURL: root.appendingPathComponent("built.cakedvm", isDirectory: true))

		try FileManager.default.createDirectory(at: location.rootURL, withIntermediateDirectories: true)

		let built = CakeConfig(
			location: location.rootURL, rootDisk: nil, diskFormat: .raw, os: .linux, autostart: false, configuredUser: "admin",
			configuredPassword: nil, configuredGroup: "adm", configuredGroups: nil, configuredPlatform: .ubuntu, clearPassword: false,
			displayRefit: true, ifname: true, cpuCountMin: 1, memorySize: 512, memorySizeMin: 512, screenSize: ViewSize(width: 800, height: 600))

		try built.save()

		let given = try XCTUnwrap(shortName(of: location))
		let rebuilt = CakeConfig(config: built)

		rebuilt.refreshShortName(directory: location.rootURL)

		let written = try XCTUnwrap(rebuilt.fileWrapper().fileWrappers?["cake.json"]?.regularFileContents)
		let cake = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])

		XCTAssertEqual(cake["shortName"] as? String, given)
	}

	func testTwoCopiesKeptOutsideTheHomeAreToldApart() throws {
		let original = try makeVM("original", in: root.appendingPathComponent("here", isDirectory: true))

		try FileManager.default.createDirectory(at: original.rootURL.deletingLastPathComponent(), withIntermediateDirectories: true)
		try original.assignShortName()

		let given = try XCTUnwrap(shortName(of: original))
		let copy = try copyByHand(original, to: "copy", in: root.appendingPathComponent("there", isDirectory: true))

		try copy.assignShortName()

		XCTAssertNotEqual(shortName(of: copy), given)

		// Each keeps the one it has from then on
		try original.assignShortName()

		XCTAssertEqual(shortName(of: original), given)
	}

	func testAMovedVMKeepsItsName() throws {
		let location = try makeVM("before")

		try location.assignShortName()

		let given = try XCTUnwrap(shortName(of: location))
		let moved = VMLocation(rootURL: root.appendingPathComponent("after.cakedvm", isDirectory: true))

		try FileManager.default.moveItem(at: location.rootURL, to: moved.rootURL)
		try moved.assignShortName()

		XCTAssertEqual(shortName(of: moved), given)
	}

	/// The claim of `name`, held by a folder that isn't there any more.
	private func leaveClaim(of name: String) throws -> URL {
		let claims = root.appendingPathComponent("home/shortnames", isDirectory: true)

		try FileManager.default.createDirectory(at: claims, withIntermediateDirectories: true)
		try root.appendingPathComponent("gone.cakedvm").path(percentEncoded: false).write(to: claims.appendingPathComponent(name), atomically: true, encoding: .utf8)

		return claims
	}

	private func store(_ shortName: String, in location: VMLocation) throws {
		try "{\"shortName\": \"\(shortName)\", \"vncPassword\": \"vnc\"}".write(to: location.cakeURL, atomically: true, encoding: .utf8)
	}

	func testALeftOverClaimGoesToOnlyOneOfTwoStarts() throws {
		let claims = try leaveClaim(of: "abcd1234")
		let locations = try ["one", "two"].map { try makeVM($0) }
		let lock = try FileLock(lockURL: claims)
		let done = DispatchGroup()

		for location in locations {
			try store("abcd1234", in: location)
		}

		// Neither is judged while another claim is being made
		try lock.lock()

		for location in locations {
			DispatchQueue.global().async(group: done) {
				try? location.assignShortName()
			}
		}

		XCTAssertEqual(done.wait(timeout: .now() + 0.3), .timedOut)

		try lock.unlock()

		XCTAssertEqual(done.wait(timeout: .now() + 10), .success)

		let names = locations.compactMap { shortName(of: $0) }

		XCTAssertEqual(Set(names).count, 2)
		XCTAssertTrue(names.contains("abcd1234"))
	}

	func testAClaimThatCannotBeReadIsNotTaken() throws {
		let location = try makeVM("vm")

		try store("abcd1234", in: location)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("home/shortnames/abcd1234"), withIntermediateDirectories: true)
		try location.assignShortName()

		XCTAssertNotEqual(try XCTUnwrap(shortName(of: location)), "abcd1234")
	}

	func testAStoredNameThatIsNotAShortNameIsIgnored() throws {
		let location = try makeVM(longName)

		for stored in ["../../escape", "ABCD1234", "abcd12345", ""] {
			try "{\"shortName\": \"\(stored)\", \"vncPassword\": \"vnc\"}".write(to: location.cakeURL, atomically: true, encoding: .utf8)

			XCTAssertNil(shortName(of: location), stored)
			XCTAssertTrue(location.agentURL.path(percentEncoded: false).hasSuffix("/\(longName).agent"), stored)
		}

		try location.assignShortName()

		XCTAssertNotNil(shortName(of: location))
	}

	func testASaveWaitsForWhoeverIsWritingTheName() throws {
		let location = try makeVM("vm")

		try location.assignShortName()

		let config = try CakeConfig(location: location.rootURL)
		let lock = try FileLock(lockURL: location.cakeURL)
		let saved = DispatchSemaphore(value: 0)

		config.autostart = true
		try lock.lock()

		DispatchQueue.global().async {
			try? config.save()
			saved.signal()
		}

		XCTAssertEqual(saved.wait(timeout: .now() + 0.3), .timedOut)

		try lock.unlock()

		XCTAssertEqual(saved.wait(timeout: .now() + 10), .success)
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
