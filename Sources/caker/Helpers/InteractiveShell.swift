import CakeAgentLib
import CakedLib
//
//  InteractiveShell.swift
//  Caker
//
//  Created by Frederic BOLTZ on 13/01/2026.
//
import Foundation
import GRPC
import GRPCLib
import SwiftUI

class InteractiveShell {
	let name: String
	let vmURL: URL
	let connectionManager: ConnectionManager

	var terminalView: VirtualMachineTerminalView! = nil

	private var shellStream: (any ShellHandler.ShellHandlerProtocol)! = nil
	private var cancelled = false
	/// The shell was established at least once in this session: losing it afterwards is worth telling the user about.
	private var establishedOnce = false
	/// The "waiting for reconnection" notice is already in the terminal, so a retry loop doesn't repeat it.
	private var announcedReconnection = false
	private let logger = Logger("InteractiveShell")
	private var task: Task<Void, Error>?

	deinit {
		self.closeShell()
	}

	init(_ vmURL: URL, connectionManager: ConnectionManager) {
		self.vmURL = vmURL
		self.name = vmURL.lastPathComponent.deletingPathExtension
		self.connectionManager = connectionManager
	}

	func buildTerminalView(frame: CGRect) -> VirtualMachineTerminalView {
		guard let terminalView else {
			let terminalView = VirtualMachineTerminalView(interactiveShell: self, frame: frame, font: Defaults.currentTerminalFont(), color: Defaults.currentTerminalFontColor())
			self.terminalView = terminalView

			return terminalView
		}

		terminalView.bounds = CGRect(origin: .zero, size: frame.size)

		return terminalView
	}

	/// The shell is up: say so if it was announced as lost.
	func shellEstablished() {
		self.establishedOnce = true

		if self.announcedReconnection {
			self.announcedReconnection = false
			self.terminalView?.displayStatus(String(localized: "Reconnected."))
		}
	}

	private func announceReconnection() {
		guard self.establishedOnce, self.announcedReconnection == false else {
			return
		}

		self.announcedReconnection = true
		self.terminalView?.displayStatus(String(localized: "Connection lost, waiting for reconnection…"))
	}

	func sendTerminalSize(rows: Int, cols: Int) {
		if let shellStream = self.shellStream {
			self.logger.debug("Terminal size: \(rows)x\(cols) for VM: \(self.name)")

			shellStream.sendTerminalSize(rows: rows, cols: cols)
		} else {
			self.logger.debug("Terminal size no shell: \(rows)x\(cols) for VM: \(self.name)")
		}
	}

	func sendDatas(data: ArraySlice<UInt8>) {
		if let shellStream = self.shellStream {
			shellStream.sendDatas(data: data)
		}
	}

	/// The run that owns the shell stream and the terminal view.
	private var activeOperation: UUID?

	private func cancelledShell() {
		// Cancelling clears `self.task` at once, so startShell() may start a replacement while the cancelled run is still
		// suspended in the handler. Revoke the cancelled run's ownership first: otherwise its cleanup would still match
		// `activeOperation` and wipe the replacement's task and terminal view.
		self.activeOperation = nil

		if let shellStream {
			shellStream.closeShell()
		}

		self.shellStream = nil
		self.task = nil
	}

	func cancelShell() {
		guard let task else {
			return
		}

		self.logger.debug("Cancel shell for VM: \(self.name)")
		self.cancelled = true

		task.cancel()
	}

	func closeShell(_ completionHandler: (@MainActor () -> Void)? = nil) {
		// The terminal view is kept for as long as this object: the reconnection loop goes on writing into the view that
		// started it, so a new view built after a view switch would stay empty and look stuck.
		defer {
			// Even if there is no active shell stream, honor the completion handler contract.
			if let completionHandler {
				Task { @MainActor in
					completionHandler()
				}
			}
		}

		guard let shellStream else {
			return
		}

		self.shellStream = nil

		shellStream.closeShell()
	}

	func startShell(rows: Int, cols: Int, handler: @MainActor @escaping (ShellHandler.ExecuteResponse) -> Void) {
		guard self.task == nil else {
			return
		}

		// Reset cancellation state when starting a new shell session
		self.cancelled = false
		self.establishedOnce = false
		self.announcedReconnection = false

		self.task = Task { [weak self] in
			guard let self else { return }

			await self.runShell(rows: rows, cols: cols, handler: handler)
			self.logger.debug("Shell exited for \(self.name)")
		}
	}

	private func runShell(rows: Int, cols: Int, handler: @MainActor @escaping (ShellHandler.ExecuteResponse) -> Void) async {
		guard self.shellStream == nil else {
			return
		}

		// Cancelling this task clears `self.task` at once, so startShell() can start another while this one is still
		// unwinding (suspended in the handler). What it releases and clears at the end belongs to the run that owns
		// the token, not to the one that replaced it.
		let operation = UUID()

		self.activeOperation = operation

		await withTaskCancellationHandler(
			operation: {
				defer {
					if self.activeOperation == operation {
						// Always reset the task, otherwise startShell() would never be able to start a new shell
						self.task = nil

						self.closeShell {
							self.logger.debug("Shell ended, VM: \(self.name)")
						}
					}
				}

				while Task.isCancelled == false && self.cancelled == false {
					do {
						let shellStream = try ShellHandler.shell(
							vmURL: self.vmURL,
							shellUser: nil,
							terminalSize: ShellHandler.TerminalSize(rows: Int32(rows), cols: Int32(cols)),
							connectionTimeout: 5,
							runMode: AppState.shared.connectionMode.runMode)
						self.shellStream = shellStream

						for try await message in shellStream {
							await handler(message)
						}
						self.logger.debug("Shell stream closed, VM: \(self.name)")
					} catch {
						// Whatever the error is (agent updated/restarted, connection refused, ...) keep trying to reconnect
						self.handleAgentHealthCheckFailure(error: error)
					}

					// The stream is over (normally or not): release it and reconnect
					guard self.activeOperation == operation else {
						break
					}

					self.releaseShellStream()

					guard Task.isCancelled == false && self.cancelled == false else {
						break
					}

					self.logger.debug("Shell not ready, VM: \(self.name), waiting...")
					self.announceReconnection()

					try? await Task.sleep(nanoseconds: 1_000_000_000)
				}

				self.logger.debug("Leave shell run loop, VM: \(self.name)")
			},
			onCancel: {
				self.logger.debug("Shell cancelled, VM: \(self.name)")

				self.cancelledShell()
			})
	}

	/// Close the current shell stream without touching the terminal view, so a reconnection keeps displaying in it.
	private func releaseShellStream() {
		guard let shellStream else {
			return
		}

		self.shellStream = nil
		shellStream.closeShell()
	}

	@discardableResult
	private func handleAgentHealthCheckFailure(error: Error) -> Bool {
		self.logger.debug("VM \(self.name) shell is not ready \(error)")

		func handleGrpcStatus(_ grpcError: GRPCStatus) {
			switch grpcError.code {
			case .unavailable:
				// These could be temporary - continue monitoring
				self.logger.debug("VM \(self.name) agent unvailable")
				break
			case .cancelled:
				// These could be temporary - continue monitoring
				self.logger.debug("VM \(self.name) agent cancelled")
				break
			case .deadlineExceeded:
				// Timeout - VM might be under heavy load
				self.logger.debug("VM \(self.name) agent timeout")
			case .unimplemented:
				// unimplemented - Agent is too old, need update
				self.logger.warn("Agent monitoring: VM \(self.name) agent is too old, need update")
			default:
				// Other errors might indicate serious issues
				self.logger.error("VM \(self.name) agent error: \(grpcError)")
			}
		}

		if let grpcError = error as? any GRPCStatusTransformable {
			handleGrpcStatus(grpcError.makeGRPCStatus())
		} else if let grpcError = error as? GRPCStatus {
			handleGrpcStatus(grpcError)
		} else {
			// Agent is not responding - could indicate VM issues
			self.logger.error("VM \(self.name) agent not responding: \(error)")  // Check if it's a permanent failure (connection refused, etc.)
			return false
		}

		return true
	}
}
