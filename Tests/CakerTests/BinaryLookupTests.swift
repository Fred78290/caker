//
//  BinaryLookupTests.swift
//  CakerTests
//

import Foundation
import XCTest

@testable import CakedLib

final class BinaryLookupTests: XCTestCase {
	private let key = "CAKER_BINARY_PATH"

	// CI sets CAKER_BINARY_PATH to the binaries it just built, which must win over the
	// installed copy /etc/paths.d/com.aldunelabs.caker names.
	func testCakerBinaryPathIsSearchedFirst() throws {
		let name = "caker-binary-lookup-\(UUID().uuidString)"
		let first = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		let previous = ProcessInfo.processInfo.environment[key]

		defer {
			if let previous {
				setenv(key, previous, 1)
			} else {
				unsetenv(key)
			}

			try? FileManager.default.removeItem(at: first)
			try? FileManager.default.removeItem(at: second)
		}

		for directory in [first, second] {
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data(), attributes: [.posixPermissions: 0o755])
		}

		unsetenv(key)
		XCTAssertNil(URL.binary(name))

		setenv(key, "\(first.path):\(second.path)", 1)
		XCTAssertEqual(URL.binary(name)?.path, first.appendingPathComponent(name).resolvingSymlinksInPath().path)

		setenv(key, "\(second.path):\(first.path)", 1)
		XCTAssertEqual(URL.binary(name)?.path, second.appendingPathComponent(name).resolvingSymlinksInPath().path)
	}

	func testCakedResolvesToCakerBinaryPath() throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		let previous = ProcessInfo.processInfo.environment[key]

		defer {
			if let previous {
				setenv(key, previous, 1)
			} else {
				unsetenv(key)
			}

			try? FileManager.default.removeItem(at: directory)
		}

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		FileManager.default.createFile(atPath: directory.appendingPathComponent(Home.cakedCommandName).path, contents: Data(), attributes: [.posixPermissions: 0o755])

		setenv(key, directory.path, 1)
		XCTAssertEqual(URL.binary(Home.cakedCommandName)?.path, directory.appendingPathComponent(Home.cakedCommandName).resolvingSymlinksInPath().path)
	}
}
