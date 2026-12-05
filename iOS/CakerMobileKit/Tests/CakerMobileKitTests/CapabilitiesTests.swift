import XCTest

@testable import CakerMobileKit

final class CapabilitiesTests: XCTestCase {
	private let free = ServerCapabilities(userHome: "/Users/me", maxVirtualMachineNameLength: 20, maxNetworkNameLength: 12)
	private let sandboxed = ServerCapabilities(
		sandboxed: true, cakeHome: "/Users/me/Library/Group Containers/group.x", userHome: "/Users/me/Library/Containers/x/Data",
		maxVirtualMachineNameLength: 20, maxNetworkNameLength: 12, socketDirectories: ["/Users/me/Library/Group Containers/group.x"])

	private func draft(name: String) -> VirtualMachineDraft {
		VirtualMachineDraft(name: name, image: "https://example.com/a.img")
	}

	func testNameLimitsComeFromTheService() {
		XCTAssertNil(free.problem(virtualMachineName: String(repeating: "a", count: 20)))
		XCTAssertNotNil(free.problem(virtualMachineName: String(repeating: "a", count: 21)))
		XCTAssertNil(free.problem(networkName: String(repeating: "n", count: 12)))
		XCTAssertNotNil(free.problem(networkName: String(repeating: "n", count: 13)))
	}

	func testVirtualMachineDraftUsesTheServiceLimit() {
		let long = draft(name: String(repeating: "a", count: 21))

		XCTAssertNil(long.problem(existingNames: [], capabilities: nil), "without capabilities only the app's own rule applies")
		XCTAssertNotNil(long.problem(existingNames: [], capabilities: free))
		XCTAssertNil(draft(name: String(repeating: "a", count: 20)).problem(existingNames: [], capabilities: free))
	}

	func testNetworkDraftUsesTheServiceLimit() {
		XCTAssertNil(NetworkDraft(name: "short").problem(capabilities: free))
		XCTAssertNotNil(NetworkDraft(name: "a-very-long-name").problem(capabilities: free))
		XCTAssertNil(NetworkDraft(name: "a-very-long-name").problem(capabilities: nil))
	}

	func testHostSocketPathRules() {
		XCTAssertNil(free.problem(hostSocketPath: "/tmp/a.sock"))
		XCTAssertNil(free.problem(hostSocketPath: "~/a.sock"))
		XCTAssertNotNil(free.problem(hostSocketPath: ""))
		XCTAssertNotNil(free.problem(hostSocketPath: "relative.sock"))
		XCTAssertNotNil(free.problem(hostSocketPath: "/tmp/" + String(repeating: "x", count: 103)))
		// The tilde counts at its expanded length.
		XCTAssertNotNil(free.problem(hostSocketPath: "~/" + String(repeating: "x", count: 100)))
		XCTAssertEqual(free.resolve(hostPath: "~/a.sock"), "/Users/me/a.sock")
		XCTAssertEqual(free.resolve(hostPath: "~other/a.sock"), "~other/a.sock")
	}

	func testSandboxedServiceOnlyAllowsItsOwnFolder() {
		XCTAssertNotNil(sandboxed.problem(hostSocketPath: "/tmp/a.sock"))
		XCTAssertNotNil(sandboxed.problem(hostSocketPath: "~/a.sock"))
		XCTAssertNil(sandboxed.problem(hostSocketPath: "/Users/me/Library/Group Containers/group.x/a.sock"))
		// A sibling folder with the same prefix is not inside it.
		XCTAssertNotNil(sandboxed.problem(hostSocketPath: "/Users/me/Library/Group Containers/group.xyz/a.sock"))
	}

	func testPortForwardSocketChecksTheService() {
		let forward = PortForward(hostPath: "/tmp/a.sock", guestPath: "/var/run/a.sock")

		XCTAssertNil(forward.problem(capabilities: free))
		XCTAssertNotNil(forward.problem(capabilities: sandboxed))
		XCTAssertNil(forward.problem(capabilities: nil))
	}

	func testDraftRefusesAGuestTypeTheServiceCannotInstall() {
		let noWindows = ServerCapabilities(supportsWindowsGuests: false)
		let windows = VirtualMachineDraft(name: "w", image: "https://example.com/Win11_arm64.iso", imageSource: .iso)

		XCTAssertTrue(windows.isWindows)
		XCTAssertNotNil(windows.problem(existingNames: [], capabilities: noWindows))
	}
}
