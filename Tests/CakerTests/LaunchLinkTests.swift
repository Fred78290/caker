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
		XCTAssertNotEqual(link, try Bundle.createLaunchLink(to: executable, in: scripts))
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
