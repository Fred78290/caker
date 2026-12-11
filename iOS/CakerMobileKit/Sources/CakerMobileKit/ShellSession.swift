//
//  ShellSession.swift
//  CakerMobileKit
//
//  An interactive shell in a VM, over caked's Execute stream.
//
import CakedProtocol
import Foundation
import GRPC

public enum ShellOutput: Sendable, Equatable {
	/// The agent opened (or refused to open) the shell.
	case established(success: Bool, reason: String)
	/// Bytes for the terminal (stdout and stderr both go there).
	case data(Data)
	/// The shell exited.
	case exit(Int32)
}

/// What `ReconnectingShell` needs of a shell.
public protocol ShellChannel: Sendable {
	var output: AsyncThrowingStream<ShellOutput, Error> { get }

	func send(_ data: Data)
	func resize(rows: Int, cols: Int)
	func close()
}

/// One shell. Messages to the VM are sent in order by a single task; output arrives on `output`.
public final class ShellSession: ShellChannel, @unchecked Sendable {
	public typealias Request = Caked_Caked.VMRequest.ExecuteRequest
	public typealias Response = Caked_Caked.VMRequest.ExecuteResponse

	private let call: GRPCAsyncBidirectionalStreamingCall<Request, Response>
	private let outgoing: AsyncStream<Request>.Continuation
	private let sender: Task<Void, Never>

	public let output: AsyncThrowingStream<ShellOutput, Error>

	init(call: GRPCAsyncBidirectionalStreamingCall<Request, Response>, rows: Int, cols: Int) {
		let (requests, outgoing) = AsyncStream<Request>.makeStream()

		self.call = call
		self.outgoing = outgoing

		// caked expects the terminal size first, then the command (`CakedChannelStreamer`).
		outgoing.yield(Self.sizeRequest(rows: rows, cols: cols))
		outgoing.yield(.with { $0.command = .with { $0.shell = true } })

		self.sender = Task {
			for await request in requests {
				do {
					try await call.requestStream.send(request)
				} catch {
					break
				}
			}

			call.requestStream.finish()
		}

		let responses = call.responseStream

		self.output = AsyncThrowingStream { continuation in
			let reader = Task {
				do {
					for try await response in responses {
						if let output = ShellSession.output(response) {
							continuation.yield(output)

							if case .exit = output {
								break
							}
						}
					}

					continuation.finish()
				} catch {
					continuation.finish(throwing: error)
				}
			}

			continuation.onTermination = { _ in
				reader.cancel()
			}
		}
	}

	deinit {
		close()
	}

	static func sizeRequest(rows: Int, cols: Int) -> Request {
		.with {
			$0.size = .with {
				$0.rows = Int32(clamping: rows)
				$0.cols = Int32(clamping: cols)
			}
		}
	}

	static func output(_ response: Response) -> ShellOutput? {
		switch response.response {
		case .established(let established):
			return .established(success: established.success, reason: established.reason)
		case .stdout(let data), .stderr(let data):
			return .data(data)
		case .exitCode(let code):
			return .exit(code)
		case .none:
			return nil
		}
	}

	/// Keyboard input.
	public func send(_ data: Data) {
		guard data.isEmpty == false else {
			return
		}

		outgoing.yield(.with { $0.input = data })
	}

	public func resize(rows: Int, cols: Int) {
		outgoing.yield(Self.sizeRequest(rows: rows, cols: cols))
	}

	/// Closes the input, then the call once what was queued has been sent (or after 2 seconds).
	public func close() {
		outgoing.yield(.with { $0.eof = true })
		outgoing.finish()

		let call = self.call
		let sender = self.sender

		Task {
			let timeout = Task {
				try await Task.sleep(for: .seconds(2))
				sender.cancel()
			}

			_ = await sender.value
			timeout.cancel()
			call.cancel()
		}
	}
}
