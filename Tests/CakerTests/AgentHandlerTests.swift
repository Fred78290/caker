//
//  AgentHandlerTests.swift
//  CakerTests
//

import Foundation
import GRPCLib
import XCTest

@testable import CakedLib

final class AgentHandlerTests: XCTestCase {
	private let installed = CakeAgentRelease.minimumVersion

	func testSameVersionIsUpToDate() {
		let reply = AgentVersionReply(name: "vm", running: true, version: self.installed, expected: self.installed)

		XCTAssertTrue(reply.upToDate)
		XCTAssertFalse(AgentHandler.updateIsNeeded(reply, force: false))
	}

	func testOtherVersionNeedsUpdate() {
		let reply = AgentVersionReply(name: "vm", running: true, version: "v0.0.1", expected: "v1.0.2")

		XCTAssertFalse(reply.upToDate)
		XCTAssertTrue(AgentHandler.updateIsNeeded(reply, force: false))
	}

	func testNewerAgentIsNotDowngraded() {
		let reply = AgentVersionReply(name: "vm", running: true, version: "v1.0.1000", expected: "v1.0.999")

		XCTAssertTrue(reply.upToDate)
		XCTAssertFalse(AgentHandler.updateIsNeeded(reply, force: false))
	}

	func testMissingOrEmptyVersionNeedsUpdate() {
		XCTAssertNil(AgentVersionReply(name: "vm", running: true, version: "", expected: self.installed).version)
		XCTAssertTrue(AgentHandler.updateIsNeeded(AgentVersionReply(name: "vm", running: true, version: nil, expected: self.installed), force: false))
		XCTAssertTrue(AgentHandler.updateIsNeeded(AgentVersionReply(name: "vm", running: true, version: "", expected: self.installed), force: false))
	}

	func testForceInstallsEvenWhenCurrent() {
		let reply = AgentVersionReply(name: "vm", running: true, version: self.installed, expected: self.installed)

		XCTAssertTrue(AgentHandler.updateIsNeeded(reply, force: true))
	}

	func testUpToDateOutcomeIsASuccessThatInstalledNothing() {
		let outcome = AgentHandler.upToDate(AgentVersionReply(name: "vm", running: true, version: self.installed, expected: self.installed))

		XCTAssertTrue(outcome.success)
		XCTAssertTrue(outcome.skipped)
		XCTAssertFalse(outcome.installed)
	}

	func testFailedInstallIsNotASuccess() {
		let outcome = AgentInstallReply(InstalledAgentReply(name: "vm", installed: false, reason: "VM is not running"))

		XCTAssertFalse(outcome.success)
		XCTAssertEqual(outcome.reason, "VM is not running")
	}

	func testInstalledReplyWithoutReasonStillExplainsItself() {
		let outcome = AgentInstallReply(InstalledAgentReply(name: "vm", installed: true, reason: ""))

		XCTAssertTrue(outcome.success)
		XCTAssertTrue(outcome.reason.contains("vm"))
		// Which release the installing process took isn't reported back, so none is claimed
		XCTAssertFalse(outcome.reason.contains(self.installed))
	}

	func testVersionOfAnUnknownVMReportsNotRunningInsteadOfThrowing() {
		let reply = AgentHandler.version(name: "no-such-vm-\(UUID().uuidString)", runMode: .user, expected: self.installed)

		XCTAssertFalse(reply.running)
		XCTAssertNil(reply.version)
		XCTAssertFalse(reply.upToDate)
	}
}
