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
		XCTAssertNil(details(agent: "v1.0.356", installer: "v1.0.347").availableAgentVersion, "never a downgrade")
		XCTAssertTrue(details(agent: "v1.0.1000", installer: "v1.0.999").agentIsCurrent, "compared by number")
		XCTAssertTrue(details(agent: "v1.0.356", installer: "v1.0.347").agentIsNewer, "an install would downgrade it")
		XCTAssertFalse(details(agent: "v1.0.347", installer: "v1.0.347").agentIsNewer, "a reinstall")
		XCTAssertFalse(details(agent: "v1.0.340", installer: "v1.0.347").agentIsNewer, "an update")
		XCTAssertEqual(details(agent: "v0.0.0-unset", installer: "v1.0.347").availableAgentVersion, "v1.0.347", "a development build")
		XCTAssertNil(details(agent: "v1.0.347", installer: "").availableAgentVersion, "a caked that doesn't say")
	}

	func testTheInstallIsAReinstallOnlyWhenTheVersionsMatch() {
		XCTAssertTrue(details(agent: "v1.0.347", installer: "v1.0.347").agentIsCurrent)
		XCTAssertFalse(details(agent: "v1.0.340", installer: "v1.0.347").agentIsCurrent)
		XCTAssertFalse(details(agent: "", installer: "").agentIsCurrent, "no version known on either side")
		XCTAssertFalse(details(agent: "", installer: "v1.0.347").agentIsCurrent, "an agent that didn't answer")
		XCTAssertFalse(details(agent: "v1.0.347", installer: "").agentIsCurrent, "a caked that doesn't say")
	}
}
