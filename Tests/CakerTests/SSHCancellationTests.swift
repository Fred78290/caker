import Foundation
import Socket
import XCTest

@testable import CakedLib

/// The guest's SSH server is replaced by a local listener that accepts the connection and never answers, like a guest whose
/// sshd is still starting: the handshake blocks until it is cancelled or times out.
final class SSHCancellationTests: XCTestCase {
	/// The connection the listener accepted, set from the thread that accepts it
	private final class AcceptedConnection: @unchecked Sendable {
		private let lock = NSLock()
		private var accepted: Socket?

		var socket: Socket? {
			get {
				lock.lock()
				defer { lock.unlock() }

				return accepted
			}
			set {
				lock.lock()
				defer { lock.unlock() }

				accepted = newValue
			}
		}
	}

	private func makeSilentListener() throws -> Socket {
		let listener = try Socket.create()

		try listener.listen(on: 0, maxBacklogSize: 4)

		return listener
	}

	/// Cancelling stops `createSSH` at once: it is not taken for a failed attempt and retried until the timeout.
	func testCancellingCreateSSHStopsRetrying() async throws {
		let listener = try makeSilentListener()
		defer { listener.close() }

		let location = VMLocation(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
		let port = listener.listeningPort
		let accepted = AcceptedConnection()

		Thread.detachNewThread {
			accepted.socket = try? listener.acceptClientConnection()
		}

		// Kept open until the end, so the handshake stays blocked
		defer { accepted.socket?.close() }

		let task = Task {
			try await location.createSSH(host: "127.0.0.1", port: port, timeout: 60)
		}

		// Once the connection is accepted, the handshake is waiting for a banner that never comes: cancel it then, not
		// before it started
		let deadline = Date().addingTimeInterval(5)

		while accepted.socket == nil && Date() < deadline {
			try await Task.sleep(nanoseconds: 20_000_000)
		}

		XCTAssertNotNil(accepted.socket, "createSSH never connected")

		let start = Date()

		task.cancel()

		do {
			_ = try await task.value
			XCTFail("connected to a server that never answers")
		} catch is CancellationError {
			XCTAssertLessThan(Date().timeIntervalSince(start), 5)
		} catch {
			XCTFail("expected CancellationError, got \(error)")
		}
	}
}
