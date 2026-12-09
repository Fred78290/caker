import CakedProtocol
import XCTest

@testable import CakerMobileKit

final class AgentUpdateTests: XCTestCase {
	private func details(agent: String, installer: String) -> VirtualMachineDetails {
		VirtualMachineDetails(.with {
			$0.agentVersion = agent
			$0.installerAgentVersion = installer
		})
	}

	func testAnUpdateIsOfferedOnlyForAnotherVersion() {
		XCTAssertEqual(details(agent: "v1.0.340", installer: "v1.0.347").availableAgentVersion, "v1.0.347")
		XCTAssertNil(details(agent: "v1.0.347", installer: "v1.0.347").availableAgentVersion)
		XCTAssertNil(details(agent: "", installer: "v1.0.347").availableAgentVersion, "an agent that didn't answer")
		XCTAssertNil(details(agent: "v1.0.347", installer: "").availableAgentVersion, "a caked that doesn't say")
	}
}
