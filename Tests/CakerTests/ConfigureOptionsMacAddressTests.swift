import ArgumentParser
import GRPCLib
import XCTest

final class ConfigureOptionsMacAddressTests: XCTestCase {
	func testMacAddressIsParsedAndValidated() throws {
		let options = try ConfigureOptions.parse(["vm", "--mac-address", "52:54:00:12:34:56"])

		XCTAssertEqual(options.macAddress, "52:54:00:12:34:56")
		XCTAssertFalse(options.randomMAC)
	}

	func testInvalidMacAddressIsRejected() {
		XCTAssertThrowsError(try ConfigureOptions.parse(["vm", "--mac-address", "not-a-mac"]))
	}

	func testMacAddressAndRandomMacAreExclusive() {
		XCTAssertThrowsError(try ConfigureOptions.parse(["vm", "--mac-address", "52:54:00:12:34:56", "--random-mac"]))
	}

	func testMacAddressCrossesTheWire() {
		let options = ConfigureOptions(name: "vm", macAddress: "52:54:00:12:34:56")
		let request = Caked_ConfigureRequest(options: options)

		XCTAssertTrue(request.hasMacAddress)
		XCTAssertEqual(ConfigureOptions(request: request).macAddress, "52:54:00:12:34:56")
	}

	func testUnsetMacAddressStaysUnsetOnTheWire() {
		let request = Caked_ConfigureRequest(options: ConfigureOptions(name: "vm"))

		XCTAssertFalse(request.hasMacAddress)
		XCTAssertNil(ConfigureOptions(request: request).macAddress)
	}

	func testSocketsDoNotOverwriteNetworksOnTheWire() throws {
		let socket = try XCTUnwrap(SocketDevice(argument: "bind://vsock:1234/tmp/test.sock"))
		let request = Caked_ConfigureRequest(options: ConfigureOptions(name: "vm", sockets: [socket]))

		XCTAssertTrue(request.hasSockets)
		XCTAssertFalse(request.hasNetworks)
	}
}
