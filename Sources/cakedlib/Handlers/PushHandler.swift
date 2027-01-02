//
//  PushHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 14/11/2025.
//
import Containerization
import ContainerizationOCI
import GRPCLib
import Synchronization
import CakeAgentLib

public struct PushHandler {
	public static func push(localName: String, remoteNames: [String], insecure: Bool, chunkSizeInMB: Int, concurrency: UInt, startMode: StartHandler.StartMode, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async -> PushReply {
		do {
			let home = try Home(runMode: runMode)
			let storage = StorageLocation(runMode: runMode)
			let chunkSize = chunkSizeInMB == 0 ? RawDisk.bufferSizeBytes : chunkSizeInMB * Int(MoB)

			if storage.exists(localName) == false {
				return PushReply(success: false, message: String(localized: "VM not found"))
			}

			let context = ProgressObserver.ProgressHandlerContext()
			let currentItems = Atomic(0)
			var location = try storage.find(localName)
			var delete = false
			let config = try location.config()

			if case .running = location.status {
				return PushReply(success: false, message: String(localized: "VM is running"))
			}

			// A pushed image holds the disk alone, and this one can't boot without its kernel
			if config.isDirectBoot {
				return PushReply(success: false, message: String(localized: "A VM built from a container image can't be pushed"))
			}

			let references = try remoteNames.map {
				let ref = try Reference.parse($0)

				ref.normalize()

				return ref.description
			}

			if config.os == .linux && config.useCloudInit {
				progressHandler(.step(String(localized: "Clean cloud-init")))

				let source = location

				// Cancelling the push kills and deletes the temporary VM this boots.
				location = try await TemporaryVMCancellation.run(runMode: runMode) { cancellation in
					try TemplateHandler.cleanCloudInit(source: source, startMode: startMode, runMode: runMode, cancellation: cancellation)
				}
				delete = true
			}

			defer {
				if delete {
					location.destroyTemporaryVirtualMachine(runMode: runMode)
				}
			}

			try Task.checkCancellation()

			progressHandler(.step(String(localized: "Build image")))

			try await InitImage.create(references: references, location: location, labels: [:], imageStore: home.imageStore, contentStore: home.contentStore, chunkSize: Int64(chunkSize), concurrency: concurrency) { events in
				var addItems: Int? = nil
				var numberOfItems: Int? = nil

				events.forEach {
					if $0.event == "add-item" {
						addItems = $0.value as? Int
					} else if $0.event == "add-total-items" {
						numberOfItems = $0.value as? Int
					}
				}

				if let addItems, let numberOfItems {
					let count = currentItems.add(addItems, ordering: .relaxed)
					let fractionCompleted = (Double(count.newValue) / Double(numberOfItems))

					if context.oldFractionCompleted != fractionCompleted {
						progressHandler(.progress(context, fractionCompleted))
						context.oldFractionCompleted = fractionCompleted
					}
				}
			}

			for normalizedReference in references {
				try Task.checkCancellation()

				progressHandler(.step(String(localized: "Push image to \(normalizedReference)")))

				let totalSize: Atomic<Int64> = Atomic(0)
				let currentSize: Atomic<Int64> = Atomic(0)

				try await PullHandler.withAuthentication(ref: normalizedReference) { auth in
					try await home.imageStore.push(reference: normalizedReference, platform: .current, insecure: insecure, auth: auth) { events in
						var addSize: Int64? = nil

						events.forEach {
							if $0.event == "add-total-size" {
								if let addTotalSize = $0.value as? Int64 {
									totalSize.add(addTotalSize, ordering: .relaxed)
								}
							} else if $0.event == "add-size" {
								addSize = $0.value as? Int64
							}

							if let addSize {
								let count = currentSize.add(addSize, ordering: .relaxed)
								let fractionCompleted = (Double(count.newValue) / Double(totalSize.load(ordering: .relaxed)))

								if context.oldFractionCompleted != fractionCompleted {
									progressHandler(.progress(context, fractionCompleted))
									context.oldFractionCompleted = fractionCompleted
								}
							}
						}
					}
				}
			}

			// An upload that finished although the push was cancelled meanwhile: report the cancellation
			try Task.checkCancellation()

			progressHandler(.terminated(.success(location.rootURL), String(localized: "Push complete")))

			return PushReply(success: true, message: String(localized: "Success"))
		} catch {
			// A reference already pushed stays in the registry: cancelling only stops what is left.
			if error is CancellationError || Task.isCancelled {
				progressHandler(.terminated(.failure(CancellationError()), String(localized: "Push cancelled")))

				return PushReply(success: false, message: TemporaryVMCancellation.cancelledReason)
			}

			progressHandler(.terminated(.failure(error), String(localized: "Push failed")))

			return PushReply(success: false, message: error.reason)
		}
	}
}
