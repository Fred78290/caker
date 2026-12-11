//
//  ReconnectingShell.swift
//  CakerMobileKit
//
//  A shell that is opened again when the link to it is lost.
//
import Foundation

/// Whether a lost shell can be opened again now.
public enum ShellAvailability: Sendable, Equatable {
	case ready
	/// `Execute` starts a stopped VM, so a lost shell waits for the VM to run again, and tells the service not to start it
	/// if it stopped meanwhile.
	case notRunning
	case unreachable(String)
}

public enum ShellState: Sendable, Equatable {
	case connecting
	case connected
	/// The link was lost: the shell is opened again as soon as it can be. The reason is what the last attempt met.
	case reconnecting(ShellAvailability?)
	/// No shell, and none coming by itself.
	case failed(String?)
	case exited(Int32)
}

public enum ShellUpdate: Sendable, Equatable {
	case state(ShellState)
	case data(Data)
}

/// The shell of one terminal. A shell that ends without an exit code, after it had opened, lost its link: a new one
/// is opened once the VM can be reached again (a new shell, what ran in the old one is not resumed).
@MainActor
public final class ReconnectingShell {
	public nonisolated static let defaultDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(3), .seconds(5)]

	private let open: (_ rows: Int, _ cols: Int, _ recovering: Bool) -> (any ShellChannel)?
	private let availability: () async -> ShellAvailability
	private let describe: (Error) -> String
	private let onUpdate: (ShellUpdate) -> Void
	private let delays: [Duration]
	private var channel: (any ShellChannel)?
	private var task: Task<Void, Never>?
	private var rows: Int
	private var cols: Int

	public private(set) var state: ShellState = .connecting

	public init(
		rows: Int, cols: Int, delays: [Duration] = ReconnectingShell.defaultDelays,
		open: @escaping (_ rows: Int, _ cols: Int, _ recovering: Bool) -> (any ShellChannel)?,
		availability: @escaping () async -> ShellAvailability,
		describe: @escaping (Error) -> String = ErrorText.describe,
		onUpdate: @escaping (ShellUpdate) -> Void
	) {
		self.rows = rows
		self.cols = cols
		self.delays = delays.isEmpty ? Self.defaultDelays : delays
		self.open = open
		self.availability = availability
		self.describe = describe
		self.onUpdate = onUpdate
	}

	/// Opens the first shell.
	public func start() {
		run(reopening: false)
	}

	/// Tries again now, waiting for the VM to be reachable and running.
	public func reconnect() {
		run(reopening: true)
	}

	/// Keyboard input; dropped while there is no shell.
	public func send(_ data: Data) {
		channel?.send(data)
	}

	public func resize(rows: Int, cols: Int) {
		self.rows = rows
		self.cols = cols
		channel?.resize(rows: rows, cols: cols)
	}

	public func close() {
		task?.cancel()
		task = nil
		closeChannel()
	}

	private func closeChannel() {
		channel?.close()
		channel = nil
	}

	private func run(reopening: Bool) {
		close()

		task = Task { [weak self] in
			await self?.follow(reopening: reopening)
		}
	}

	private func update(_ new: ShellState) {
		guard state != new else {
			return
		}

		state = new
		onUpdate(.state(new))
	}

	// Every wait is followed by a cancellation check: a closed or restarted shell must not report anything.
	private func follow(reopening: Bool) async {
		var reopening = reopening
		var obstacle: ShellAvailability?
		var attempt = 0

		if reopening == false {
			update(.connecting)
		}

		while Task.isCancelled == false {
			if reopening {
				update(.reconnecting(obstacle))
				try? await Task.sleep(for: delays[min(attempt, delays.count - 1)])
				attempt += 1

				if Task.isCancelled {
					return
				}

				let available = await availability()

				if Task.isCancelled {
					return
				}

				if available != .ready {
					obstacle = available
					continue
				}
			}

			guard let channel = open(rows, cols, reopening) else {
				if reopening {
					obstacle = nil
					continue
				}

				update(.failed(nil))
				return
			}

			self.channel = channel

			var reason: String?

			do {
				reading: for try await output in channel.output {
					if Task.isCancelled {
						return
					}

					switch output {
					case .established(let success, let refusal):
						guard success else {
							reason = refusal
							break reading
						}

						reopening = false
						obstacle = nil
						attempt = 0
						update(.connected)

					case .data(let data):
						reopening = false
						obstacle = nil
						attempt = 0
						update(.connected)
						onUpdate(.data(data))

					case .exit(let code):
						closeChannel()
						update(.exited(code))
						return
					}
				}
			} catch is CancellationError {
				return
			} catch {
				reason = describe(error)
			}

			if Task.isCancelled {
				return
			}

			closeChannel()

			if state == .connected {
				reopening = true
			} else if reopening == false {
				// It never opened: trying again by itself would repeat the same refusal.
				update(.failed(reason))
				return
			}

			obstacle = reason.map { .unreachable($0) }
		}
	}
}
