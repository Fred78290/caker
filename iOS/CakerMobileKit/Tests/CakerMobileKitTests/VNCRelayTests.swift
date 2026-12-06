import CakedProtocol
import Foundation
import NIOCore
import NIOPosix
import XCTest

@testable import CakerMobileKit

final class VNCRelayTests: XCTestCase {
	func testEndpointReadsPasswordAndSize() throws {
		let reply = Caked_Caked.Reply.with {
			$0.vms.vncURL = .with {
				$0.urls = ["vnc://:s%40cret@127.0.0.1:5901"]
				$0.screenSize = .with {
					$0.width = 1280
					$0.height = 800
				}
			}
		}

		let endpoint = try XCTUnwrap(VNCEndpoint(reply))

		XCTAssertEqual(endpoint.password, "s@cret")
		XCTAssertEqual(endpoint.width, 1280)
		XCTAssertEqual(endpoint.height, 800)
	}

	func testEndpointWithoutURLOrPassword() throws {
		XCTAssertNil(VNCEndpoint(Caked_Caked.Reply()))

		let reply = Caked_Caked.Reply.with { $0.vms.vncURL = .with { $0.urls = ["vnc://127.0.0.1:5901"] } }

		XCTAssertNil(try XCTUnwrap(VNCEndpoint(reply)).password)
	}

	/// Nothing answers on the service side: the relay must close the VNC client's connection, not leave it hanging.
	func testRelayClosesTheClientWhenTheTunnelFails() async throws {
		let connection = try CakedConnection(
			profile: ServerProfile(name: "nowhere", host: "127.0.0.1", port: 9, security: .plain),
			secrets: ServerSecrets(),
			connectionTimeout: 1
		)
		let relay = connection.vncRelay(name: "vm")

		try await relay.start()
		XCTAssertGreaterThan(relay.port, 0)

		let client = try await ClientBootstrap(group: CakedConnection.eventLoopGroup).connect(host: "127.0.0.1", port: relay.port).get()

		let closed = expectation(description: "client connection closed")

		client.closeFuture.whenComplete { _ in closed.fulfill() }

		await fulfillment(of: [closed], timeout: 20)

		await relay.stop()
		XCTAssertEqual(relay.activeTunnels, 0)
		await connection.close()
	}
}
