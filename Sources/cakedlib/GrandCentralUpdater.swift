//
//  GrandCentralUpdater.swift
//  Caker
//
//  Created by Frederic BOLTZ on 21/02/2026.
//

import AppKit
import CakeAgentLib
import Combine
import Foundation
import GRPC
import GRPCLib
import NIO

typealias AsyncThrowingStreamCurrentStatusReply = (
	stream: AsyncThrowingStream<CurrentStatusHandler.CurrentStatusReply, Error>,
	continuation: AsyncThrowingStream<CurrentStatusHandler.CurrentStatusReply, Error>.Continuation
)

public class GrandCentralUpdater: VirtualMachineDelegate {
	private let name: String
	private let vm: VirtualMachine
	private let runMode: Utils.RunMode
	private let client: CakedServiceClient
	private var taskQueue: TaskQueue?
	private var stream: AsyncThrowingStreamCurrentStatusReply?
	private let logger = Logger("GrandCentralUpdater")
	private var lastStatus: VMLocation.Status? = nil
	private var lastScreenshotData: Data?
	/// Guards `stopRequested`, `stream` and `taskQueue`: a stop can arrive while `start` awaits the status stream.
	private let stateLock = NSLock()
	/// Set by `stop`, even before the updater is active, so a `start` still awaiting doesn't activate it afterwards.
	private var stopRequested = false

	public init(vm: VirtualMachine, runMode: Utils.RunMode) throws {
		self.vm = vm
		self.runMode = runMode
		self.name = vm.location.name
		self.client = try ServiceHandler.createCakedServiceClient(tls: true, runMode: runMode)
	}

	public func start(frequency: Int32, onclose: @escaping () -> Void) async throws {
		let alreadyStarted = self.stateLock.withLock {
			self.taskQueue != nil || self.stopRequested
		}

		guard alreadyStarted == false else {
			onclose()
			return
		}

		self.logger.info("Starting Grand Central Updater for VM: \(self.name)")

		var cancellable: Cancellable? = nil
		let vm = self.vm
		let logger = self.logger
		let vmName = self.name
		let grpcStream = client.grandCentralUpdate(callOptions: .init(timeLimit: .none))
		let asyncStream = AsyncThrowingStream.makeStream(of: CurrentStatusHandler.CurrentStatusReply.self)

		grpcStream.status.whenComplete { result in
			switch result {
			case .failure(let error):
				asyncStream.continuation.finish(throwing: error)
				logger.info("Grand Central Updater failed for VM: \(vmName), with error: \(error)")

			case .success(let status):
				if status.isOk == false {
					asyncStream.continuation.finish(throwing: status)
					logger.info("Grand Central Updater completed for VM: \(vmName), with status: \(status)")
				} else {
					// The service ended the call: stop now rather than at the next message, which would fail.
					asyncStream.continuation.finish()
					logger.info("Grand Central Updater completed for VM: \(vmName)")
				}
			}
		}

		// Don't start the current status stream if the VM is in provisioning mode
		if vm.mode == .normal {
			cancellable = try await CurrentStatusHandler.currentStatus(location: self.vm.location, frequency: frequency, statusStream: asyncStream.continuation, runMode: self.runMode)
		}

		// A stop that came while awaiting the status stream: don't activate an updater nobody can reach any more.
		let stopped = self.stateLock.withLock {
			guard self.stopRequested == false else {
				return true
			}

			self.vm.delegate = self
			self.stream = asyncStream
			self.taskQueue = self.makeTaskQueue(asyncStream: asyncStream, grpcStream: grpcStream, cancellable: cancellable, onclose: onclose)

			return false
		}

		if stopped {
			self.logger.info("Grand Central Updater stopped while starting for VM: \(vmName)")
			cancellable?.cancel()
			asyncStream.continuation.finish()
			grpcStream.cancel(promise: nil)
			onclose()
			return
		}
	}

	private func makeTaskQueue(
		asyncStream: AsyncThrowingStreamCurrentStatusReply,
		grpcStream: ClientStreamingCall<Caked_CurrentStatus, Caked_Empty>,
		cancellable: Cancellable?,
		onclose: @escaping () -> Void
	) -> TaskQueue {
		let vm = self.vm
		let logger = self.logger
		let vmName = self.name
		var sendEnd = true

		return TaskQueue.dispatch {
			defer {
				if sendEnd {
					if vm.mode == .provisioning {
						Task.sync {
							try? await grpcStream.sendMessage(
								.with {
									$0.name = self.name
									$0.status = .stopped
								}
							).get()
						}
					}

                    Task.sync {
                        try? await grpcStream.sendEnd().get()
                    }
				}
				onclose()
				cancellable?.cancel()

				self.stateLock.withLock {
					self.taskQueue = nil
					self.stream = nil
				}
				self.logger.info("Grand Central Updater stopped for VM: \(vmName)")
			}

			self.logger.debug("Grand Central Updater started for VM: \(vmName)")

			self.updateStatus(self.vm.status)

			do {
				var firstMessage = true

				for try await status in asyncStream.stream {
					if firstMessage {
						if case .usage = status {
							firstMessage = false
							self.logger.debug("Grand Central Updater agent ready for VM: \(vmName)")
							try await grpcStream.sendMessage(
								.with {
									$0.name = self.name
									$0.status = .agentReady
								}
							).get()
						}
					}

					try await grpcStream.sendMessage(
						.with {
							$0.name = self.name

							switch status {
							case .usage(let usage):
								$0.usage = usage
							case .error(let error):
								$0.failure = error.reason
							case .status(let status):
								self.logger.debug("Grand Central Updater status changed for VM: \(vmName) to \(status)")
								$0.status = .init(status)
							case .screenshot(let png):
								$0.screenshot = png
							}
						}
					).get()
				}

			} catch is CancellationError {
				// Silent
				self.logger.error("Grand Central Updater cancelled")
			} catch is GRPCStatusTransformable {
				// Silent
				sendEnd = false
			} catch {
				self.logger.error("Unexpected error: \(error)")
			}

			logger.info("Grand Central Updater terminated for VM: \(vmName)")
		}
	}

	public func stop() {
		let (stream, taskQueue) = self.stateLock.withLock {
			let current = (self.stream, self.taskQueue)

			self.stopRequested = true
			self.stream = nil
			self.taskQueue = nil

			return current
		}

		guard let stream, let taskQueue else {
			// Still starting: `start` sees `stopRequested` and doesn't activate the updater.
			return
		}

		self.logger.info("Stopping Grand Central Updater for VM: \(self.name)")

		stream.continuation.finish(throwing: CancellationError())
		taskQueue.close()

		self.vm.delegate = nil
	}

	private func updateStatus(_ status: VMLocation.Status) {
		if status != self.lastStatus {
			self.lastStatus = status

			if let stream {
				self.logger.debug("VM \(self.name) send status: \(status)")

				stream.continuation.yield(.status(status))
			} else {
				self.logger.debug("VM \(self.name) can't send status: \(status), stream closed")
			}
		}
	}

	public func didChangedState(_ vm: VirtualMachine) {
		updateStatus(vm.status)
	}

	public func didScreenshot(_ vm: VirtualMachine, screenshot: NSImage) {
		if let pngData = screenshot.pngData {
			if self.lastScreenshotData != pngData {
				do {
					try pngData.write(to: self.vm.location.screenshotURL)
					self.lastScreenshotData = pngData
				} catch {
					self.logger.error("Failed to write VM \(self.name) screenshot: \(error)")
				}

				if let stream {
					self.logger.trace("VM \(self.name) send screenshot")

					stream.continuation.yield(.screenshot(pngData))
				} else {
					self.logger.trace("VM \(self.name) can't send screenshot, stream closed")
				}
			}
		}
	}
}
