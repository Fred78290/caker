import ArgumentParser
import XCTest

@testable import GRPCLib

final class BuildOptionsTests: XCTestCase {
	func testProvisionVarsDictHandlesDuplicateKeys() {
		var options = BuildOptions()
		options.provisionVars = [
			"username=first",
			"role=admin",
			"username=second",
		]

		XCTAssertEqual(options.provisionVarsDict["username"], "second")
		XCTAssertEqual(options.provisionVarsDict["role"], "admin")
	}

	// MARK: - VM image catalog alias (--alias <id>)
	//
	// These build their `BuildOptions` via real `BuildOptions.parse([...])` parsing, exactly what
	// `caked build`/`cakectl build` do under the hood, so this exercises the real parsing path.

	func testNoAliasLeavesImageIdUnset() throws {
		var options = try BuildOptions.parse(["vm"])

		try options.validate(remote: false)

		XCTAssertNil(options.imageId)
	}

	func testAliasResolvesIntoImageId() throws {
		var options = try BuildOptions.parse(["--alias", "macos12", "vm"])

		try options.validate(remote: false)

		XCTAssertEqual(options.imageId, "macos12")
	}

	// MARK: - Local installer images

	func testBareLocalISOPathResolvesToISOSource() throws {
		var options = try BuildOptions.parse(["--password", "secret", "--clear-password", "vm", "/tmp/installer.iso"])

		try options.validateImageSource(remote: false)

		XCTAssertEqual(options.imageSource, .iso)
		XCTAssertEqual(options.image, "file:///tmp/installer.iso")
	}

	func testFileURLISOResolvesToISOSource() throws {
		var options = try BuildOptions.parse(["--password", "secret", "--clear-password", "vm", "file:///tmp/installer.iso"])

		try options.validateImageSource(remote: false)

		XCTAssertEqual(options.imageSource, .iso)
	}

	func testBareLocalISOPathRequiresPassword() throws {
		var options = try BuildOptions.parse(["vm", "/tmp/installer.iso"])

		XCTAssertThrowsError(try options.validateImageSource(remote: false))
	}

	func testBareLocalDebianISORejectsAdminUser() throws {
		var options = try BuildOptions.parse(["--password", "secret", "--clear-password", "vm", "/tmp/debian-13-arm64-netinst.iso"])

		XCTAssertThrowsError(try options.validateImageSource(remote: false))
	}

	func testBareLocalDiskImageStaysRaw() throws {
		var options = try BuildOptions.parse(["vm", "/tmp/disk.img"])

		try options.validateImageSource(remote: false)

		XCTAssertNil(options.imageSource)
		XCTAssertEqual(options.diskFormat, .raw)
	}

	func testHTTPISOStaysHTTP() throws {
		var options = try BuildOptions.parse(["--password", "secret", "--clear-password", "vm", "http://mirror.example/installer.iso"])

		try options.validateImageSource(remote: false)

		XCTAssertEqual(options.imageSource, .iso)
		XCTAssertEqual(options.image, "http://mirror.example/installer.iso")
	}

	func testHTTPSISOStaysHTTPS() throws {
		var options = try BuildOptions.parse(["--password", "secret", "--clear-password", "vm", "https://mirror.example/installer.iso"])

		try options.validateImageSource(remote: false)

		XCTAssertEqual(options.imageSource, .iso)
		XCTAssertEqual(options.image, "https://mirror.example/installer.iso")
	}

	func testUppercaseFileURLISOResolvesToISOSource() throws {
		var options = try BuildOptions.parse(["--password", "secret", "--clear-password", "vm", "file:///tmp/installer.ISO"])

		try options.validateImageSource(remote: false)

		XCTAssertEqual(options.imageSource, .iso)
	}

	func testUppercaseFileURLISORequiresPassword() throws {
		var options = try BuildOptions.parse(["vm", "file:///tmp/installer.ISO"])

		XCTAssertThrowsError(try options.validateImageSource(remote: false))
	}
}
