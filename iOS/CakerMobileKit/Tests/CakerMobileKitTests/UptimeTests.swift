import XCTest

@testable import CakerMobileKit

final class UptimeTests: XCTestCase {
	func testNanosecondsBecomeSeconds() {
		XCTAssertEqual(VirtualMachineDetails.uptime(nanoseconds: 90_000_000_000), 90)
	}

	func testAValueFromTheSubSecondPartsIsNotShown() {
		// What the Linux agent sent for a VM shown as up for 9,371 days.
		XCTAssertNil(VirtualMachineDetails.uptime(nanoseconds: 809_687_220))
		// The same subtraction the other way round, wrapped around.
		XCTAssertNil(VirtualMachineDetails.uptime(nanoseconds: UInt64.max - 500_000_000))
	}
}
