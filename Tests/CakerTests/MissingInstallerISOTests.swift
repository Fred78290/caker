//
//  MissingInstallerISOTests.swift
//  CakerTests
//

import Foundation
import XCTest

@testable import CakedLib
@testable import GRPCLib

/// A local installer ISO that doesn't exist used to give a "VM created" reply and a VM with a blank disk.
final class MissingInstallerISOTests: XCTestCase {
	private var home: URL!
	private var previousHome: String?

	override func setUpWithError() throws {
		// Short on purpose: the longest VM name is derived from the home's length and cached for the whole process.
		self.home = URL(fileURLWithPath: "/tmp/ck-\(UUID().uuidString.prefix(8))", isDirectory: true)
		self.previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]

		try FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)

		setenv("CAKE_HOME", self.home.path(percentEncoded: false), 1)
		Utils.resetHomeCache()
	}

	override func tearDownWithError() throws {
		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(at: self.home)
	}

	/// The options `caked build <name> <image> --password … --clear-password` produces.
	private func options(image: String) throws -> BuildOptions {
		var options = try BuildOptions.parse(["missing-iso", image, "--password", "secret", "--clear-password"])

		try options.validate(remote: false)

		return options
	}

	private func entries(of directory: URL) -> [String] {
		(try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
	}

	private func assertBuildFails(image: String, missingPath: String, file: StaticString = #filePath, line: UInt = #line) async throws {
		// Never build anywhere but in the temporary home.
		let cakeHome = try Utils.getHome(runMode: .user)
		try XCTSkipUnless(cakeHome.lastPathComponent == self.home.lastPathComponent, "CAKE_HOME is not the temporary one")

		let options = try self.options(image: image)

		XCTAssertEqual(options.imageSource, .iso, file: file, line: line)

		let reply = await BuildHandler.build(options: options, runMode: .user) { _ in }

		XCTAssertFalse(reply.builded, reply.reason, file: file, line: line)
		XCTAssertTrue(reply.reason.contains(missingPath), reply.reason, file: file, line: line)
		XCTAssertFalse(StorageLocation(runMode: .user).exists(options.name), file: file, line: line)
		XCTAssertEqual(entries(of: try Home(runMode: .user).temporaryDirectory), [], "a temporary VM was left behind", file: file, line: line)
	}

	func testMissingISOGivenAsURLFailsTheBuild() async throws {
		let path = self.home.appendingPathComponent("nope.iso").path(percentEncoded: false)

		try await assertBuildFails(image: "iso://\(path)", missingPath: "nope.iso")
	}

	func testMissingISOGivenAsBarePathFailsTheBuild() async throws {
		let path = self.home.appendingPathComponent("my nope.iso").path(percentEncoded: false)

		try await assertBuildFails(image: path, missingPath: "my nope.iso")
	}

	func testDirectoryGivenAsISOFailsTheBuild() async throws {
		let directory = self.home.appendingPathComponent("folder.iso", isDirectory: true)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		try await assertBuildFails(image: directory.path(percentEncoded: false), missingPath: "folder.iso")
	}

	func testExistingLocalISOIsAccepted() async throws {
		let iso = self.home.appendingPathComponent("my installer.iso")

		FileManager.default.createFile(atPath: iso.path(percentEncoded: false), contents: Data("iso".utf8))

		let location = try VMLocation.tempDirectory(UUID(), runMode: .user)
		let options = try self.options(image: iso.path(percentEncoded: false))
		let cloned = try await VMBuilder.cloneImage(vmName: options.name, location: location, options: options, runMode: .user) { _ in }

		XCTAssertEqual(cloned.image, options.image)
	}
}
