import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib
import XCTest

final class NetworkServicesStartTests: XCTestCase {
	private var home: String!
	private var previousHome: String?

	override func setUp() {
		previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		home = FileManager.default.temporaryDirectory.appendingPathComponent(".cake-networks-\(UUID().uuidString)").path(percentEncoded: false)

		setenv("CAKE_HOME", home, 1)
		Utils.resetHomeCache()
	}

	override func tearDown() {
		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(atPath: home)
	}

	/// What the sandboxed app relies on: the networks are chosen as usual, its own function starts them.
	func testKnownNetworksAreStartedWithTheGivenFunction() throws {
		var started: [String] = []
		let networks = [BridgeAttachement(network: BridgeAttachement.defaultNetworkName), BridgeAttachement(network: "no-such-network")]

		try NetworksHandler.startNetworkServices(networks: networks, runMode: .user) { networkName, _ in
			started.append(networkName)
		}

		XCTAssertEqual(started, [BridgeAttachement.defaultNetworkName])
	}

	func testAFailureToStartIsReported() throws {
		let networks = [BridgeAttachement(network: BridgeAttachement.defaultNetworkName)]

		XCTAssertThrowsError(
			try NetworksHandler.startNetworkServices(networks: networks, runMode: .user) { _, _ in
				throw ServiceError("not started")
			})
	}
}
