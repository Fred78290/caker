import Foundation
import Socket
import XCTest

@testable import CakedLib

/// The guest's SSH server is replaced by a local listener that accepts the connection and never answers, like a guest whose
/// sshd is still starting: the handshake blocks until it is cancelled or times out.
final class SSHCancellationTests: XCTestCase {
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
		let task = Task {
			try await location.createSSH(host: "127.0.0.1", port: port, timeout: 60)
		}

		try await Task.sleep(nanoseconds: 500_000_000)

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
