//
//  IsolatedCommandTests.swift
//  CakerTests
//

import Foundation
import GRPCLib
import XCTest

@testable import CakedLib
@testable import caked

final class IsolatedCommandTests: XCTestCase {
	private func messages(_ handle: FileHandle) async throws -> [Data] {
		var result: [Data] = []

		for try await message in ReplyPipeReader.messages(from: handle) {
			result.append(message)
		}

		return result
	}

	func testRepliesRoundTripThroughThePipe() async throws {
		let pipe = Pipe()
		let sent: [Caked_ProvisionStreamReply] = [
			.with { $0.step = "Booting" },
			.with { $0.provisioned = .with { $0.name = "vm"; $0.provisioned = true; $0.reason = "done" } },
		]

		do {
			// The writer owns (and closes) its own copy of the descriptor, as the child does
			let writer = ReplyPipeWriter(fileDescriptor: dup(pipe.fileHandleForWriting.fileDescriptor))

			sent.forEach { writer.send($0) }
		}

		try pipe.fileHandleForWriting.close()

		let received = try await messages(pipe.fileHandleForReading).map { try Caked_ProvisionStreamReply(serializedBytes: $0) }

		XCTAssertEqual(received, sent)
	}

	func testATruncatedReplyIsAnError() async throws {
		let pipe = Pipe()

		// A header announcing 10 bytes, followed by 3
		try pipe.fileHandleForWriting.write(contentsOf: Data([0, 0, 0, 10, 1, 2, 3]))
		try pipe.fileHandleForWriting.close()

		do {
			_ = try await messages(pipe.fileHandleForReading)
			XCTFail("a truncated reply must throw")
		} catch {
		}
	}

	func testAnEmptyPipeHasNoReply() async throws {
		let pipe = Pipe()

		try pipe.fileHandleForWriting.close()

		let received = try await messages(pipe.fileHandleForReading)

		XCTAssertTrue(received.isEmpty)
	}

	/// The `caked` this test run was built with, next to the test bundle.
	private func builtCaked() throws -> URL {
		let url = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("caked")

		guard FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) else {
			throw XCTSkip("caked is not built next to the tests")
		}

		return url
	}

	/// The real child: `caked duplicate` on a VM that doesn't exist replies with its usual failure through the pipe.
	func testTheChildRepliesThroughThePipe() async throws {
		let caked = try builtCaked()
		var replies: [Caked_Reply] = []

		let exit = try await IsolatedCommand.run(["duplicate", "isolated-test-\(UUID().uuidString)", "isolated-copy"], runMode: .user, executable: caked) { (reply: Caked_Reply) in
			replies.append(reply)
		}

		XCTAssertEqual(exit.status, 0)
		XCTAssertEqual(replies.count, 1)
		XCTAssertEqual(replies.first?.vms.duplicated.duplicated, false)
		XCTAssertEqual(replies.first?.vms.duplicated.reason, String(localized: "Source vm not found"))
	}

	/// A child that fails before replying (here, its arguments) is reported with the last line it wrote on stderr.
	func testAChildWithoutReplyReportsItsLastError() async throws {
		let caked = try builtCaked()
		var replies: [Caked_Reply] = []

		let exit = try await IsolatedCommand.run(["duplicate"], runMode: .user, executable: caked) { (reply: Caked_Reply) in
			replies.append(reply)
		}

		XCTAssertTrue(replies.isEmpty)
		XCTAssertNotEqual(exit.status, 0)
		XCTAssertTrue(exit.failureReason(cancelled: false).contains("Missing expected argument"), exit.failureReason(cancelled: false))
		XCTAssertEqual(exit.failureReason(cancelled: true), TemporaryVMCancellation.cancelledReason)
	}
}
