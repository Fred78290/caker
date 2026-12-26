import Foundation
import XCTest

@testable import CakedLib

final class LaunchLinkTests: XCTestCase {
	private var root: URL!
	private var scripts: URL!
	private var executable: URL!

	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory.appendingPathComponent("launch-link-\(UUID().uuidString)")
		scripts = root.appendingPathComponent("Library/Application Scripts/com.example.app")
		executable = root.appendingPathComponent("caked")

		try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
		try Data("binary".utf8).write(to: executable)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: root)
	}

	private func resolved(_ url: URL) -> String {
		url.resolvingSymlinksInPath().path(percentEncoded: false)
	}

	func testLaunchLinkIsALinkAndNotAFileTheAppWrote() throws {
		let link = try Bundle.createLaunchLink(to: executable, in: scripts)
		let destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))

		XCTAssertEqual(destination, executable.path(percentEncoded: false))
		XCTAssertEqual(link.deletingLastPathComponent().path(percentEncoded: false), scripts.path(percentEncoded: false) + "/")
		XCTAssertEqual(link.lastPathComponent, "caked")
	}

	/// The link itself, not what it points to: a link made again gets another number.
	private func fileNumber(_ url: URL) throws -> Int {
		try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.systemFileNumber] as? Int)
	}

	func testExistingLaunchLinkIsKept() throws {
		let link = try Bundle.createLaunchLink(to: executable, in: scripts)
		let number = try fileNumber(link)

		XCTAssertEqual(try Bundle.createLaunchLink(to: executable, in: scripts), link)
		XCTAssertEqual(try fileNumber(link), number)
	}

	private func destination(_ link: URL) throws -> String {
		try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))
	}

	func testDeadLaunchLinkIsReplaced() throws {
		let link = scripts.appendingPathComponent("caked")

		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("moved/caked"))

		XCTAssertEqual(try Bundle.createLaunchLink(to: executable, in: scripts), link)
		XCTAssertEqual(try destination(link), executable.path(percentEncoded: false))
	}

	func testLaunchLinkToAnotherCopyIsKept() throws {
		let link = scripts.appendingPathComponent("caked")
		let other = root.appendingPathComponent("other-caked")

		try Data("binary".utf8).write(to: other)
		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)

		XCTAssertEqual(try Bundle.createLaunchLink(to: executable, in: scripts), link)
		XCTAssertEqual(try destination(link), other.path(percentEncoded: false))
	}

	/// Through the function `runCaked` uses, with its links in the test's own folder: waiting for the program in there is
	/// the fault this guards against.
	func testStartingATaskDoesNotWaitForItToEnd() throws {
		let ended = expectation(description: "the command ended")
		let failed = expectation(description: "the failure is reported")
		let started = Date()

		try Bundle.runExecutableWithUnixTask(
			URL(fileURLWithPath: "/bin/sleep"), with: ["2"], standardInput: nil, standardOutput: nil, standardError: nil, linkDirectory: scripts
		) { error in
			XCTAssertNil(error)
			XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 2)
			ended.fulfill()
		}

		XCTAssertLessThan(Date().timeIntervalSince(started), 1)

		try Bundle.runExecutableWithUnixTask(
			URL(fileURLWithPath: "/usr/bin/false"), with: [], standardInput: nil, standardOutput: nil, standardError: nil, linkDirectory: scripts
		) { error in
			XCTAssertNotNil(error)
			failed.fulfill()
		}

		wait(for: [ended, failed], timeout: 20)
	}

	func testTargetOfALaunchLink() throws {
		let link = try Bundle.createLaunchLink(to: executable, in: scripts)
		let target = try XCTUnwrap(Bundle.launchLinkTarget(of: link.path(percentEncoded: false)))

		XCTAssertEqual(resolved(URL(fileURLWithPath: target)), resolved(executable))
		XCTAssertNil(Bundle.launchLinkTarget(of: target), "The executable itself must not be executed again")
	}

	func testNoTargetOutsideTheScriptsFolder() throws {
		let link = root.appendingPathComponent("caked-link")

		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: executable)

		XCTAssertNil(Bundle.launchLinkTarget(of: link.path(percentEncoded: false)))
	}

	func testNoTargetForAFileOrABrokenLink() throws {
		let file = scripts.appendingPathComponent("script.sh")

		try Data("#!/bin/sh\n".utf8).write(to: file)
		XCTAssertNil(Bundle.launchLinkTarget(of: file.path(percentEncoded: false)))

		let broken = try Bundle.createLaunchLink(to: root.appendingPathComponent("missing"), in: scripts)

		XCTAssertNil(Bundle.launchLinkTarget(of: broken.path(percentEncoded: false)))
	}
}
