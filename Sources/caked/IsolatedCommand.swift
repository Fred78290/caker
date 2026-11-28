//
//  IsolatedCommand.swift
//  Caker
//
//  `caked service listen` runs its heaviest operations (provision, template create, duplicate) in a child
//  `caked` process: a VM that crashes or hangs while being provisioned, or a temporary VM booted to reset
//  cloud-init, can't take the service down with it. The child is the ordinary `caked` command, given the
//  hidden `--reply-fd` option: instead of (only) printing, it writes the gRPC replies the service would have
//  sent on that inherited descriptor, and the service relays them to its client.
//
import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib
import SwiftProtobuf

/// The hidden option of a `caked` command the service runs in a child process.
struct ReplyPipeOptions: ParsableArguments {
	@Option(name: .customLong("reply-fd"), help: ArgumentHelp(visibility: .private))
	var replyFD: Int32? = nil

	/// Where the command writes its replies, nil when it was run by hand.
	func writer() -> ReplyPipeWriter? {
		self.replyFD.map { ReplyPipeWriter(fileDescriptor: $0) }
	}
}

/// Writes protobuf messages on the pipe the service reads, each as a 4-byte big-endian length followed by the
/// serialized message.
final class ReplyPipeWriter: @unchecked Sendable {
	private let handle: FileHandle
	private let lock = NSLock()

	init(fileDescriptor: Int32) {
		// The service may be gone: a write must fail, not kill this command (and the cleanup it is doing) with SIGPIPE
		signal(SIGPIPE, SIG_IGN)

		self.handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
	}

	func send(_ message: some SwiftProtobuf.Message) {
		do {
			let payload: Data = try message.serializedBytes()
			var frame = Data(capacity: 4 + payload.count)

			withUnsafeBytes(of: UInt32(payload.count).bigEndian) {
				frame.append(contentsOf: $0)
			}

			frame.append(payload)

			try self.lock.withLock {
				try self.handle.write(contentsOf: frame)
			}
		} catch {
			Logger(self).error("Unable to send a reply to the service: \(error)")
		}
	}
}

/// Reads what a `ReplyPipeWriter` wrote.
enum ReplyPipeReader {
	/// A message larger than this is a corrupted stream, not a reply.
	static let maximumMessageSize = 64 * 1024 * 1024

	/// The serialized messages in `handle`, until end of file. The reads block, so they run on a thread of their own.
	static func messages(from handle: FileHandle) -> AsyncThrowingStream<Data, Error> {
		AsyncThrowingStream { continuation in
			let thread = Thread {
				do {
					while let header = try Self.read(handle, count: 4) {
						let length = Int(header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })

						guard length <= Self.maximumMessageSize else {
							throw ServiceError(String(format: String(localized: "Invalid reply from the isolated command: %d bytes"), length))
						}

						guard let payload = try Self.read(handle, count: length) else {
							throw ServiceError(String(localized: "The reply of the isolated command is truncated"))
						}

						continuation.yield(payload)
					}

					continuation.finish()
				} catch {
					continuation.finish(throwing: error)
				}
			}

			thread.start()
		}
	}

	/// Exactly `count` bytes, or nil at end of file before the first of them.
	static func read(_ handle: FileHandle, count: Int) throws -> Data? {
		var data = Data()

		while data.count < count {
			guard let chunk = try handle.read(upToCount: count - data.count), chunk.isEmpty == false else {
				if data.isEmpty {
					return nil
				}

				throw ServiceError(String(localized: "The reply of the isolated command is truncated"))
			}

			data.append(chunk)
		}

		return data
	}
}

/// Runs a `caked` command in a child process and relays the replies it writes on its `--reply-fd`.
enum IsolatedCommand {
	/// How the child ended.
	struct Exit {
		let status: Int32
		/// The last error it wrote on stderr (an argument error, for example).
		let lastError: String

		/// What to report when the child exited without its final reply.
		func failureReason(cancelled: Bool) -> String {
			if cancelled {
				return TemporaryVMCancellation.cancelledReason
			}

			if self.lastError.isEmpty {
				return String(format: String(localized: "The isolated command exited with status %d"), self.status)
			}

			return self.lastError
		}
	}

	/// How long a child has to cancel and clean up after its SIGINT before it is killed: a child that hangs must not
	/// keep the RPC (and its client) waiting for ever. A provisioned VM runs inside the child and dies with it; a
	/// temporary VM of a duplicate or a template creation may then be left behind.
	static let interruptGracePeriod: TimeInterval = 120

	/// Whether a child process can be used. The service always can, sandboxed (App Store build) or not: a sandboxed
	/// process may spawn a child, pass it a descriptor and send it SIGINT, a child being the only other process it may
	/// signal (checked with a sandboxed test program). Only code running inside the Caker app can't: it launches `caked`
	/// through NSUserUnixTask, whose processes aren't its children. The service never runs there, so this is a safeguard.
	static var isAvailable: Bool {
		Bundle.mustUseUnixTask == false
	}

	/// Runs `caked <arguments>` (the command and its own arguments) with its replies going to a pipe, calls `onReply`
	/// for each of them in order, and returns once the child has exited. Cancelling the calling task sends the child
	/// SIGINT, its Ctrl-C: the command cancels, cleans up and sends its own "Cancelled" reply. If `onReply` throws
	/// (the client went away), the child is interrupted the same way. `executable` and `gracePeriod` are for tests: the
	/// service runs its own `caked` and waits `interruptGracePeriod`.
	static func run<Reply: SwiftProtobuf.Message>(
		_ arguments: [String], runMode: Utils.RunMode, executable: URL? = nil, gracePeriod: TimeInterval = interruptGracePeriod,
		onReply: (Reply) async throws -> Void
	) async throws -> Exit {
		let replies = Pipe()
		let errors = Pipe()
		let errorOutput = ErrorOutput()
		let exit = ProcessExit()
		let process = try Bundle.createProcessWithSharedFileHandle()
		let interruption = Interruption(process: process, gracePeriod: gracePeriod)
		let writer = replies.fileHandleForWriting
		var commandLine = arguments

		commandLine.append("--reply-fd=\(writer.fileDescriptor)")
		commandLine.append("--log-level=\(Logger.LoggingLevel().rawValue)")

		if runMode == .system {
			commandLine.append("--system")
		}

		process.executableURL = try executable ?? Bundle.main.caked()
		process.arguments = commandLine
		process.environment = try Utilities.environment(runMode: runMode)
		process.standardInput = FileHandle.nullDevice
		process.standardOutput = FileHandle.standardOutput
		process.standardError = errors
		process.sharedFileHandles = [writer]
		process.terminationHandler = { process in
			interruption.markExited()
			exit.finish(process.terminationStatus)
		}

		// The child's logs stay in the service's log, and its last line is kept for a failure without a reply
		errors.fileHandleForReading.readabilityHandler = { handle in
			let data = handle.availableData

			if data.isEmpty == false {
				FileHandle.standardError.write(data)
				errorOutput.append(data)
			}
		}

		Logger("IsolatedCommand").debug("Run caked \(commandLine.joined(separator: " "))")

		try process.run()

		// The child has its own copy: closing this one is what lets the reader see end of file once the child exits
		try? writer.close()

		var failure: Error? = nil

		do {
			try await withTaskCancellationHandler {
				for try await payload in ReplyPipeReader.messages(from: replies.fileHandleForReading) {
					try await onReply(try Reply(serializedBytes: payload))
				}
			} onCancel: {
				interruption.interrupt()
			}
		} catch {
			// Nothing reads the replies any more: stop the command rather than let it run unobserved
			interruption.interrupt()
			failure = error
		}

		let status = await exit.wait()

		Self.drain(errors.fileHandleForReading, into: errorOutput)
		try? replies.fileHandleForReading.close()

		if let failure {
			throw failure
		}

		return Exit(status: status, lastError: errorOutput.lastError)
	}
}

extension IsolatedCommand {
	/// Stops watching the child's stderr and keeps what it wrote just before exiting, which the handler may not have read
	/// yet. Non-blocking: a process the child started (a network service) can still hold this stderr open.
	fileprivate static func drain(_ handle: FileHandle, into errorOutput: ErrorOutput) {
		handle.readabilityHandler = nil

		let fd = handle.fileDescriptor
		var buffer = [UInt8](repeating: 0, count: 64 * 1024)

		_ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

		while case let count = read(fd, &buffer, buffer.count), count > 0 {
			let data = Data(buffer[0..<count])

			FileHandle.standardError.write(data)
			errorOutput.append(data)
		}
	}
}

/// The child's SIGINT, sent once: the command takes a second one as "quit now" and would skip its cleanup. If the child
/// is still there after the grace period, it is killed.
private final class Interruption: @unchecked Sendable {
	private let lock = NSLock()
	private let process: ProcessWithSharedFileHandle
	private let gracePeriod: TimeInterval
	private var sent = false
	private var exited = false

	init(process: ProcessWithSharedFileHandle, gracePeriod: TimeInterval) {
		self.process = process
		self.gracePeriod = gracePeriod
	}

	func interrupt() {
		let send = self.lock.withLock {
			guard self.sent == false, self.exited == false else {
				return false
			}

			self.sent = true

			return true
		}

		guard send else {
			return
		}

		self.process.interrupt()

		DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + self.gracePeriod) {
			// Checked under the lock: once the child has exited, its pid may belong to another process
			let kill = self.lock.withLock { self.exited == false }

			if kill {
				Logger(self).warn("The isolated command \(self.process.processIdentifier) did not stop \(Int(self.gracePeriod)) s after its interrupt, killing it")
				Darwin.kill(self.process.processIdentifier, SIGKILL)
			}
		}
	}

	func markExited() {
		self.lock.withLock {
			self.exited = true
		}
	}
}

/// The end of what the child wrote on stderr.
private final class ErrorOutput: @unchecked Sendable {
	private static let keep = 8 * 1024
	private let lock = NSLock()
	private var data = Data()

	func append(_ chunk: Data) {
		self.lock.withLock {
			self.data.append(chunk)

			if self.data.count > Self.keep {
				self.data.removeFirst(self.data.count - Self.keep)
			}
		}
	}

	/// The last `Error: ` line (what `caked` prints for an error it exits with, followed by a usage hint for an argument
	/// error), without that prefix; else the last line.
	var lastError: String {
		let text = self.lock.withLock { String(decoding: self.data, as: UTF8.self) }
		let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.isEmpty == false }

		if let error = lines.last(where: { $0.hasPrefix("Error: ") }) {
			return String(error.dropFirst("Error: ".count))
		}

		return lines.last ?? String.empty
	}
}

/// The child's exit status, waited for asynchronously.
private final class ProcessExit: @unchecked Sendable {
	private let lock = NSLock()
	private var status: Int32? = nil
	private var waiter: CheckedContinuation<Int32, Never>? = nil

	func finish(_ status: Int32) {
		let waiter: CheckedContinuation<Int32, Never>? = self.lock.withLock {
			self.status = status

			defer {
				self.waiter = nil
			}

			return self.waiter
		}

		waiter?.resume(returning: status)
	}

	func wait() async -> Int32 {
		await withCheckedContinuation { continuation in
			let status: Int32? = self.lock.withLock {
				if let status = self.status {
					return status
				}

				self.waiter = continuation

				return nil
			}

			if let status {
				continuation.resume(returning: status)
			}
		}
	}
}
