import Foundation
import GRPCLib
import Testing

@testable import CakedLib

struct CapabilitiesTests {
	@Test func limitsComeFromTheCakeHome() {
		let reply = CapabilitiesHandler.capabilities(socketPaths: [], runMode: .user)

		#expect(reply.maxSocketPathLength == UInt32(URL.maxSocketPathLength))
		#expect(Int(reply.maxVirtualMachineNameLength) == max(0, URL.maxVirtualMachineNameLength))
		#expect(Int(reply.maxNetworkNameLength) == max(0, URL.maxNetworkNameLength))
		#expect(reply.diskFormats.contains("raw"))
		#expect(reply.cakeHome.isEmpty == false)
		#expect(reply.socketPaths.isEmpty)
	}

	@Test func eachRequestedPathGetsAVerdictInOrder() {
		let paths = ["/tmp/a.sock", "", "relative.sock", "/tmp/" + String(repeating: "x", count: 120)]
		let reply = CapabilitiesHandler.capabilities(socketPaths: paths, runMode: .user)

		#expect(reply.socketPaths.map(\.path) == paths)
		#expect(reply.socketPaths.map(\.valid).count == 4)
	}

	@Test func rejectsEmptyRelativeAndTooLongPaths() {
		#expect(CapabilitiesHandler.checkSocketPath("", runMode: .user).valid == false)
		#expect(CapabilitiesHandler.checkSocketPath("relative.sock", runMode: .user).valid == false)

		let long = CapabilitiesHandler.checkSocketPath("/tmp/" + String(repeating: "x", count: URL.maxSocketPathLength), runMode: .user)

		#expect(long.valid == false)
		#expect(long.reason.isEmpty == false)
	}

	@Test func expandsTheTilde() {
		let verdict = CapabilitiesHandler.checkSocketPath("~/s.sock", runMode: .user)

		#expect(verdict.resolved == NSHomeDirectory() + "/s.sock")
		#expect(verdict.resolved.hasPrefix("/"))
	}

	@Test func acceptsAnAbsoluteShortPathOutsideTheSandbox() throws {
		try #require(Bundle.isApplicationSandboxed == false, "the sandboxed build only allows its own folder")

		let verdict = CapabilitiesHandler.checkSocketPath("/tmp/ok.sock", runMode: .user)

		#expect(verdict.valid)
		#expect(verdict.reason.isEmpty)
	}
}
