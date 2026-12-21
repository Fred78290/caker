import GRPC
import NIOCore
import NIOPosix
import XCTest

@testable import GRPCLib
@testable import caked

/// A VNC viewer behind a tunnel to a service must see the connection close when the service can't (or no longer can)
/// reach the VM's VNC server. It used to wait for ever on a connection nobody would answer: the window of a VM stopped
/// from a remote client stayed on "Connecting to VNC".
final class VNCTunnelClosureTests: XCTestCase {
	let testCase = GrpcTestCase()

	func testLocalConnectionClosesWhenServiceEndsTheTunnel() throws {
		let address = URL(string: "tcp://127.0.0.1:\(Int.random(in: 9700..<9800))")
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

		defer {
			XCTAssertNoThrow(try group.syncShutdownGracefully())
		}

		let server = try testCase.createServer(listeningAddress: address, on: group, tls: false)

		defer {
			XCTAssertNoThrow(try server.close().wait())
		}

		let client = try testCase.createClient(listeningAddress: address, on: group, tls: false)

		defer {
			XCTAssertNoThrow(try client.channel.close().wait())
		}

		// No such VM: the service ends the call at once, there is no VNC server to reach
		let tunnel = try client.createVNCTunnel(eventLoopGroup: group, vmName: "vnc-tunnel-closure-\(UUID().uuidString)")

		defer {
			XCTAssertNoThrow(try tunnel.close().wait())
		}

		let viewer = try ClientBootstrap(group: group).connect(host: "127.0.0.1", port: tunnel.localPort).wait()
		let closed = expectation(description: "the viewer's connection is closed")

		viewer.closeFuture.whenComplete { _ in
			closed.fulfill()
		}

		wait(for: [closed], timeout: 15)
	}
}
