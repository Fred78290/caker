//
//  ProvisionHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 07/08/2026.
//
import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPC
import GRPCLib
import NIOCore
import NIOPortForwarding
import Semaphore
import Shout
import SystemConfiguration

typealias Caked_ResponseProvisionStreamReply = GRPCAsyncResponseStreamWriter<Caked_ProvisionStreamReply>

/// Turns provisioning progress into the replies of the Provision RPC. A progress update is only sent when its whole
/// percentage changes. Used by the service when it provisions in its own process, and by `caked provision` when the
/// service runs it in a child process (`--reply-fd`).
final class ProvisionStreamEncoder: @unchecked Sendable {
	private let lock = NSLock()
	private var lastSentCompleted = -1

	/// Progress callbacks can come from different threads.
	func reply(for progress: CakedLib.ProvisionHandler.ProgressValue) -> Caked_ProvisionStreamReply? {
		self.lock.withLock {
			self.encode(progress)
		}
	}

	private func encode(_ progress: CakedLib.ProvisionHandler.ProgressValue) -> Caked_ProvisionStreamReply? {
		switch progress {
		case .progress(let context, let fractionCompleted):
			let completed = Int(100 * fractionCompleted)

			guard completed != self.lastSentCompleted else {
				return nil
			}

			self.lastSentCompleted = completed

			if completed % 10 == 0 {
				if completed - context.lastCompleted10 >= 10 || completed == 0 || completed == 100 {
					context.lastCompleted10 = completed
				}
			} else if completed % 2 == 0 {
				if completed - context.lastCompleted2 >= 2 {
					context.lastCompleted2 = completed
				}
			}

			return .with {
				$0.progress = .with {
					$0.fractionCompleted = Double(fractionCompleted)
					$0.oldFractionCompleted = context.oldFractionCompleted
					$0.lastCompleted10 = Int32(context.lastCompleted10)
					$0.lastCompleted2 = Int32(context.lastCompleted2)
				}
			}
		case .provisioned(let result):
			return .with {
				$0.provisioned = result.caked
			}
		case .step(let message):
			return .with {
				$0.step = message
			}
		case .substep(let message):
			return .with {
				$0.substep = message
			}
		case .infos(let message):
			guard let message else {
				return nil
			}

			return .with {
				$0.infos = message.caked
			}
		}
	}

	/// The final reply of a provisioning that failed before it could report its own end.
	static func failure(name: String, reason: String) -> Caked_ProvisionStreamReply {
		.with {
			$0.provisioned = .with {
				$0.name = name
				$0.provisioned = false
				$0.reason = reason
			}
		}
	}
}

struct ProvisionHandler: CakedCommandAsync {
	static let provisionQueue = DispatchQueue(label: "caked.provision-queue")

	let request: Caked_ProvisionRequest
	let responseStream: Caked_ResponseProvisionStreamReply

	init(provider: CakedProvider, request: Caked_ProvisionRequest, responseStream: Caked_ResponseProvisionStreamReply, runMode: Utils.RunMode) throws {
		self.request = request
		self.responseStream = responseStream
	}

	mutating func run(on: any EventLoop, runMode: Utils.RunMode) async -> Caked_Reply {
		let logger = Logger(self)

		defer {
			logger.debug("Leave Provision for VM: \(request.name)")
		}

		// The VM is provisioned in a child `caked provision`, so a crash or hang can't take the service down
		guard IsolatedCommand.isAvailable else {
			return await self.runInProcess(on: on, runMode: runMode)
		}

		return await self.runIsolated(runMode: runMode)
	}

	/// Runs `caked provision --reply-fd` and relays the replies it sends. Cancelling sends it its Ctrl-C: it stops the
	/// VM and reports the cancellation itself.
	private func runIsolated(runMode: Utils.RunMode) async -> Caked_Reply {
		var privateFiles: [URL] = []

		defer {
			privateFiles.forEach {
				try? FileManager.default.removeItem(at: $0)
			}
		}

		/// A file only this user can read, for what must not appear on the child's command line, which is logged and
		/// visible to every local user (`ps`): the template and the variables can hold credentials.
		func privateFile(_ name: String, contents: Data) throws -> URL {
			let url = try Home(runMode: runMode).temporaryDirectory.appendingPathComponent("provision-\(UUID().uuidString)-\(name)")

			guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: contents, attributes: [.posixPermissions: 0o600]) else {
				throw ServiceError(String(localized: "Unable to write a provisioning file"))
			}

			privateFiles.append(url)

			return url
		}

		do {
			var arguments = ["provision", request.name]

			if request.hasProvisionTemplate {
				arguments.append("--template=\(try privateFile("template.yaml", contents: request.provisionTemplate).path(percentEncoded: false))")
			}

			if request.provisionVars.vars.isEmpty == false {
				let variables = try JSONEncoder().encode(request.provisionVars.vars.map { "\($0.key)=\($0.value)" })

				arguments.append("--vars-file=\(try privateFile("vars.json", contents: variables).path(percentEncoded: false))")
			}

			if let macosVersion = try MacOSVersion(request.macosVersion) {
				arguments.append("--macos-version=\(macosVersion.rawValue)")
			}

			if request.foreground {
				arguments.append("--foreground")
			}

			var ended = false
			let exit = try await IsolatedCommand.run(arguments, runMode: runMode) { (reply: Caked_ProvisionStreamReply) in
				if case .provisioned = reply.current {
					ended = true
				}

				try await responseStream.send(reply)
			}

			if ended == false {
				let reason = exit.failureReason(cancelled: Task.isCancelled)

				try? await responseStream.send(ProvisionStreamEncoder.failure(name: request.name, reason: reason))

				return replyError(error: ServiceError(reason))
			}

			return Caked_Reply()
		} catch {
			try? await responseStream.send(ProvisionStreamEncoder.failure(name: request.name, reason: error.reason))

			return replyError(error: error)
		}
	}

	/// Provisions in this process, when a child can't be used (`IsolatedCommand.isAvailable`).
	private func runInProcess(on: any EventLoop, runMode: Utils.RunMode) async -> Caked_Reply {
		let (stream, continuation) = AsyncStream.makeStream(of: CakedLib.ProvisionHandler.ProgressValue.self)
		let promise = on.makePromise(of: Void.self)
		let encoder = ProvisionStreamEncoder()
		var ended = false

		promise.futureResult.whenComplete { result in
			continuation.finish()
		}

		do {
			let storageLocation = StorageLocation(runMode: runMode)
			let location: VMLocation = try storageLocation.find(request.name)
			var templateName: String? = nil
			var templateContent: String? = nil

			if request.hasProvisionTemplateName {
				templateName = request.provisionTemplateName
			}

			if request.hasProvisionTemplate {
				// request.provisionTemplate is Data; decode to String (UTF-8)
				templateContent = String(data: request.provisionTemplate, encoding: .utf8)
			}

			let provision = try await CakedLib.ProvisionHandler.provision(
				location: location,
				storageLocation: storageLocation,
				display: request.foreground ? .vnc : .none,
				templateName: templateName,
				templateContent: templateContent,
				macosVersion: MacOSVersion(request.macosVersion),
				variables: request.provisionVars.vars.map { value in
					"\(value.key)=\(value.value)"
				},
				runMode: runMode,
				queue: ProvisionHandler.provisionQueue,
				promise: promise
			) { progress in
				continuation.yield(progress)
			}

			try await withTaskCancellationHandler {
				for await progress in stream {
					if case .provisioned = progress {
						ended = true
					}

					if let reply = encoder.reply(for: progress) {
						try await responseStream.send(reply)
					}
				}

				if Task.isCancelled {
					throw CancellationError()
				}
			} onCancel: {
				provision.cancellable.cancel()
			}
		} catch {
			promise.fail(error)

			let reason = error is CancellationError ? TemporaryVMCancellation.cancelledReason : error.reason

			// Unless the provisioning already reported its end (its own "Cancelled", for one)
			if ended == false {
				try? await responseStream.send(ProvisionStreamEncoder.failure(name: request.name, reason: reason))
			}

			return replyError(error: ServiceError(reason))
		}

		return Caked_Reply()
	}

	func replyError(error: any Error) -> Caked_Reply {
		return Caked_Reply.with { reply in
			reply.vms = Caked_VirtualMachineReply.with {
				$0.provisioned = .with {
					$0.provisioned = .with {
						$0.name = request.name
						$0.provisioned = false
						$0.reason = error.reason
					}
				}
			}
		}
	}
}
