import Foundation
import XCTest

@testable import CakedLib

final class LaunchStubTests: XCTestCase {
	private var root: URL!
	private var stub: URL!

	override func setUpWithError() throws {
		// A space and a quote, as the script has to cope with any path
		root = FileManager.default.temporaryDirectory.appendingPathComponent("launch \"stub\" \(UUID().uuidString)")
		stub = root.appendingPathComponent(Bundle.launchStubName)

		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: root)
	}

	@discardableResult
	private func run(_ executable: String, _ arguments: [String]) throws -> String {
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(fileURLWithPath: executable)
		process.arguments = arguments
		process.standardOutput = output

		try process.run()

		let data = output.fileHandleForReading.readDataToEndOfFile()

		process.waitUntilExit()

		XCTAssertEqual(process.terminationStatus, 0)

		return String(decoding: data, as: UTF8.self)
	}

	/// What the sandboxed app gives to an AppleScript task, run here by `osascript`.
	private func install() throws {
		try run("/usr/bin/osascript", ["-e", Bundle.launchStubInstallScript(at: stub)])
	}

	func testInstallScriptMakesAUsableStub() throws {
		XCTAssertFalse(Bundle.isLaunchStubUsable(at: stub))

		try install()

		XCTAssertEqual(try String(contentsOf: stub, encoding: .utf8), Bundle.launchStubContent)
		XCTAssertTrue(Bundle.isLaunchStubUsable(at: stub))
	}

	func testStubPassesTheArgumentsUnchanged() throws {
		try install()

		let output = try run(stub.path(percentEncoded: false), ["/usr/bin/printf", "[%s]\\n", "a b", "c*", "d;e", "$HOME", ""])

		XCTAssertEqual(output, "[a b]\n[c*]\n[d;e]\n[$HOME]\n[]\n")
	}

	func testStartingATaskDoesNotWaitForItToEnd() throws {
		try install()

		let ended = expectation(description: "the command ended")
		let failed = expectation(description: "the failure is reported")
		let started = Date()

		try NSUserUnixTask(url: stub).execute(withArguments: ["/bin/sleep", "2"]) { error in
			XCTAssertNil(error)
			XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 2)
			ended.fulfill()
		}

		XCTAssertLessThan(Date().timeIntervalSince(started), 1)

		try NSUserUnixTask(url: stub).execute(withArguments: ["/usr/bin/false"]) { error in
			XCTAssertNotNil(error)
			failed.fulfill()
		}

		wait(for: [ended, failed], timeout: 20)
	}

	func testQuarantinedStubIsNotUsableAndIsMadeAgain() throws {
		try install()

		let value = "0086;00000000;Caker;"
		XCTAssertEqual(setxattr(stub.path(percentEncoded: false), "com.apple.quarantine", value, value.utf8.count, 0, 0), 0)
		XCTAssertFalse(Bundle.isLaunchStubUsable(at: stub))

		try install()

		XCTAssertTrue(Bundle.isLaunchStubUsable(at: stub))
	}

	func testStubWithAnotherContentOrNotExecutableIsNotUsable() throws {
		try install()
		try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stub.path(percentEncoded: false))
		XCTAssertFalse(Bundle.isLaunchStubUsable(at: stub))

		try Data("#!/bin/sh\n".utf8).write(to: stub)
		try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path(percentEncoded: false))
		XCTAssertFalse(Bundle.isLaunchStubUsable(at: stub))
	}
}
