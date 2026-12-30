import CakeAgentLib
import CakedLib
//
//  GrandCentralDispatch.swift
//  Caker
//
//  Created by Frederic BOLTZ on 21/02/2026.
//
import Foundation
import GRPC
import GRPCLib
import NIO
import Synchronization

typealias AsyncThrowingStreamCakedReply = (
	stream: AsyncThrowingStream<Caked_Reply, Error>,
	continuation: AsyncThrowingStream<Caked_Reply, Error>.Continuation
)

typealias AsyncThrowingStreamCakedStatus = (
	stream: AsyncThrowingStream<Caked_CurrentStatus, Error>,
	continuation: AsyncThrowingStream<Caked_CurrentStatus, Error>.Continuation
)

typealias AsyncThrowingStreamCakedReplyContinuation = AsyncThrowingStream<Caked_Reply, Error>.Continuation
typealias AsyncThrowingStreamCakedReplyContinuations = [AsyncThrowingStreamCakedReplyContinuation]
typealias AsyncThrowingStreamCakedStatusReplyContinuation = AsyncThrowingStream<Caked_CurrentStatusReply, Error>.Continuation

final class GrandCentralDispatch {
	typealias ListenerID = UUID

	let runMode: Utils.RunMode
	let group: EventLoopGroup
	let listeners: Mutex<[ListenerID: AsyncThrowingStreamCakedReplyContinuation]>
	let logger = Logger("GrandCentralDispatch")
	let shutdown = Mutex<Bool>(false)
	let storage: StorageLocation
	var vmNames: [String]
	var taskQueue: TaskQueue = TaskQueue(label: "GrandCentralDispatch")
	var stream: AsyncThrowingStreamCakedStatus?
	var filesWatcher: DirWatcher? = nil
	/// Apart from `filesWatcher`: it also sees what this process does, as `compose` removes and builds VMs in it.
	var virtualMachinesWatcher: DirWatcher? = nil
	var lock = NSLock()
	/// Start and stop requests to the VMs' updaters are chained here (async promises), one at a time and in order: on separate event loops,
	/// the stop sent when the last listener left could reach a VM after the start sent for the next listener.
	let updaterControlTail = Mutex<Task<Void, Never>?>(nil)
	/// Whether the VMs' updaters should run, set under the listeners lock with each first-listener/last-listener
	/// transition. Those transitions submit their requests after releasing the lock, so two of them can be queued
	/// in the reverse order: a queued request that no longer matches this state is skipped.
	let updatersWanted = Mutex(false)
	var haveListeners: Bool {
		self.listeners.withLock { dict in
			dict.isEmpty == false
		}
	}

	deinit {
		stopGrandCentralDispatch()
	}

	init(group: EventLoopGroup, runMode: Utils.RunMode) {
		self.group = group
		self.runMode = runMode
		self.listeners = .init([:])
		self.storage = StorageLocation(runMode: runMode)
		self.vmNames = (try? self.storage.list().keys.sorted()) ?? []
	}

	func addListener(_ continuation: AsyncThrowingStreamCakedReplyContinuation) -> ListenerID {
		var startUpdates = false
		let id = self.listeners.withLock { dict in
			let empty = dict.isEmpty
			let id = ListenerID()

			self.logger.info("Adding listener: \(id)")

			dict[id] = continuation

			if empty {
				startUpdates = true
				self.updatersWanted.withLock { $0 = true }
			}

			return id
		}

		if startUpdates {
			do {
				let runningVirtualMachines = try self.storage.list().values.compactMap {
					if case .running = $0.status {
						return $0
					}

					return nil
				}

				runningVirtualMachines.forEach {
					self.startGrandCentralUpdate(location: $0, onlyIfWanted: true)
				}
			} catch {
				self.logger.error("Unable to list virtual machines before adding listener: \(error)")
			}

		}

		return id
	}

	@discardableResult
	func removeListener(_ id: ListenerID) -> AsyncThrowingStreamCakedReplyContinuation? {
		var shouldStop = false

		let value = self.listeners.withLock { (dict) -> AsyncThrowingStreamCakedReplyContinuation? in
			self.logger.info("Removing listener: \(id)")

			guard let value = dict.removeValue(forKey: id) else {
				return nil
			}

			if self.shutdown.withLock({ !$0 }) && dict.isEmpty {
				self.logger.info("No more listeners, stop all Grand Central Updates")
				shouldStop = true
				self.updatersWanted.withLock { $0 = false }
			}

			return value
		}

		let stopFuture = shouldStop ? self.stopGrandCentralUpdate(onlyIfUnwanted: true) : nil

		if let stopFuture {
			stopFuture.whenComplete { result in
				if case .failure(let error) = result {
					self.logger.error("Failed to stop Grand Central update after removing listener: \(error)")
				}
			}
		}

		return value
	}

	func updateStatus(_ status: Caked_CurrentStatus) throws {
		guard let stream else {
			return
		}

		lock.withLock {
			// Avoid flooding the stream with duplicate status updates for the same VM. Only update the stream when the status changes.
			if case .status(let value) = status.message {
				if value == .new {
					guard self.vmNames.contains(status.name) == false else {
						return
					}

					self.vmNames.append(status.name)
					self.vmNames.sort()
				} else if value == .deleted {
					guard let index = self.vmNames.firstIndex(of: status.name) else {
						// Also the second report of a removal: the `delete` call says it, and so does the folder watcher
						self.logger.debug("Discard status for dangling VM \(status.name), state: \(value)")
						return
					}
					self.vmNames.remove(at: index)
				}

				#if DEBUG
					self.logger.debug("Updating status for \(status.name), state: \(value)")
				#endif

			}

			stream.continuation.yield(status)
		}
	}

	func stopGrandCentralDispatch() {
		self.stopFilesMonitor()

		guard let stream else {
			return
		}

		func shutdownStream() {
			stream.continuation.finish()

			self.stream = nil
		}

		self.shutdown.withLock { $0 = true }

		self.listeners.withLock { listeners in
			listeners.values.forEach {
				$0.finish()
			}
		}

		if let future = self.stopGrandCentralUpdate() {
			future.whenComplete { _ in
				shutdownStream()
			}
		} else {
			shutdownStream()
		}
	}

	/// `onlyIfUnwanted`: skip it when a listener was added since the request was made.
	func stopGrandCentralUpdate(location: VMLocation, onlyIfUnwanted: Bool = false) -> EventLoopFuture<(success: Bool, reason: String)> {
		self.logger.info("Stop Grand Central Update for \(location.name)")

		let future = self.submitToUpdaters {
			if onlyIfUnwanted && self.updatersWanted.withLock({ $0 }) {
				return (success: true, reason: "skipped, a listener was added since")
			}

			guard let client = try VMRunHandler.serviceMode.client(location: location, runMode: self.runMode) else {
				return (success: false, reason: String(format: String(localized: "No client for %@"), location.name))
			}

			return try client.stopGrandCentralUpdate()
		}

		future.whenComplete { result in
			switch result {
			case .success((let success, let reason)):
				if success {
					self.logger.debug("Grand Central Update stopped for \(location.name)")
				} else {
					self.logger.error("Failed to stop Grand Central Update for \(location.name): \(reason)")
				}
			case .failure(let error):
				self.logger.error("Failed to stop Grand Central Update for \(location.name): \(error)")
			}
		}

		return future
	}

	func stopGrandCentralUpdate(onlyIfUnwanted: Bool = false) -> EventLoopFuture<Void>? {
		guard let vms = try? self.storage.list() else {
			return nil
		}

		let futures = vms.values.compactMap {
			if case .running = $0.status {
				return self.stopGrandCentralUpdate(location: $0, onlyIfUnwanted: onlyIfUnwanted)
			}

			return nil
		}

		guard futures.isEmpty == false else {
			return nil
		}

		return EventLoopFuture.andAllComplete(futures, on: self.group.next())
	}

	private func submitToUpdaters(_ body: @escaping @Sendable () async throws -> (success: Bool, reason: String)) -> EventLoopFuture<(success: Bool, reason: String)> {
		let promise = self.group.next().makePromise(of: (success: Bool, reason: String).self)

		self.updaterControlTail.withLock { tail in
			let previous = tail

			tail = Task {
				await previous?.value

				do {
					promise.succeed(try await body())
				} catch {
					promise.fail(error)
				}
			}
		}

		return promise.futureResult
	}

	/// `onlyIfWanted`: skip it when the last listener left since the request was made.
	func startGrandCentralUpdate(location: VMLocation, onlyIfWanted: Bool = false) {
		self.logger.info("Start Grand Central Update for \(location.name)")

		let future = self.submitToUpdaters {
			if onlyIfWanted && self.updatersWanted.withLock({ $0 }) == false {
				return (success: true, reason: "skipped, the last listener left since")
			}

			guard let client = try VMRunHandler.serviceMode.client(location: location, runMode: self.runMode) else {
				return (success: false, reason: String(format: String(localized: "No client for %@"), location.name))
			}

			return try client.startGrandCentralUpdate(frequency: 1)
		}

		future.whenComplete { result in
			switch result {
			case .success((let success, let reason)):
				if success {
					self.logger.debug("Grand Central Update started for \(location.name)")
				} else {
					self.logger.error("Failed to start Grand Central Update for \(location.name): \(reason)")
				}
			case .failure(let error):
				self.logger.error("Failed to start Grand Central Update for \(location.name): \(error)")
			}
		}
	}

	func startGrandCentralDispatch() async throws {
		guard self.stream == nil else {
			return
		}

		self.vmNames = (try? self.storage.list().keys.sorted()) ?? []

		self.startFilesMonitor()

		self.logger.info("Starting Grand Central Dispatch")

		let stream = AsyncThrowingStream.makeStream(of: Caked_CurrentStatus.self)

		self.stream = stream

		self.taskQueue.dispatchSync {
			defer {
				self.logger.info("Stopping Grand Central Dispatch")
				self.stream = nil
			}

			do {
				for try await status in stream.stream {
					let reply = Caked_Reply.with {
						$0.status = .with {
							$0.statuses = [
								status
							]
						}
					}

					self.listeners.withLock {
						$0.values.forEach { continuation in
							continuation.yield(reply)
						}
					}
				}

				self.listeners.withLock {
					$0.values.forEach { continuation in
						continuation.finish()
					}

					$0.removeAll()
				}
			} catch {
				self.listeners.withLock {
					$0.values.forEach { continuation in
						continuation.finish(throwing: error)
					}

					$0.removeAll()
				}
			}
		}
	}

	func processDispatch(responseStream: GRPCAsyncResponseStreamWriter<Caked_Reply>) async throws {
		guard self.shutdown.withLock({ !$0 }) else {
			throw ServiceError(String(localized: "Service is shutting down"))
		}

		self.logger.info("Processing Grand Central Dispatch")

		try await self.startGrandCentralDispatch()

		let (stream, continuation) = AsyncThrowingStream.makeStream(of: Caked_Reply.self)
		let id = self.addListener(continuation)

		defer {
			continuation.finish()
			self.removeListener(id)
		}

		let vms = try self.storage.list().map { (name: String, location: VMLocation) in
			(name: name, status: location.status, screenshotURL: location.screenshotURL)
		}

		for reply in Self.connectReplies(vms) {
			try await responseStream.send(reply)
		}

		for try await reply in stream {
			try await responseStream.send(reply)
		}
	}

	/// What a client gets when it subscribes: the status of every VM, then the last screenshot of each running VM.
	/// A VM's updater only sends a screenshot when the picture changes, so a client connecting to a VM with a still
	/// screen would otherwise wait for one forever. The updater keeps the last one in the VM's `screenshot.png`.
	static func connectReplies(_ vms: [(name: String, status: VMLocation.Status, screenshotURL: URL)]) -> [Caked_Reply] {
		let sorted = vms.sorted { $0.name < $1.name }
		let statuses = sorted.map { vm in
			Caked_CurrentStatus.with {
				$0.name = vm.name
				$0.status = .init(vm.status)
			}
		}
		let screenshots = sorted.compactMap { vm -> Caked_CurrentStatus? in
			guard case .running = vm.status, let png = try? Data(contentsOf: vm.screenshotURL), png.isEmpty == false else {
				return nil
			}

			return Caked_CurrentStatus.with {
				$0.name = vm.name
				$0.screenshot = png
			}
		}
		var replies = [
			Caked_Reply.with {
				$0.status = .with {
					$0.statuses = statuses
				}
			}
		]

		if screenshots.isEmpty == false {
			replies.append(
				Caked_Reply.with {
					$0.status = .with {
						$0.statuses = screenshots
					}
				})
		}

		return replies
	}

	func processUpdate(requestStream: GRPCAsyncRequestStream<Caked_CurrentStatus>) async throws -> Caked_Empty {
		guard self.shutdown.withLock({ !$0 }) else {
			throw ServiceError(String(localized: "Service is shutting down"))
		}

		// Consume the VM's stream for as long as the VM keeps it open, even while nobody listens: ending the call
		// stops the VM's updater, which then sends nothing until it is restarted. Without listeners the updates are dropped.
		for try await status in requestStream {
			try self.updateStatus(status)
		}

		return Caked_Empty()
	}
}

extension GrandCentralDispatch {
	func stopFilesMonitor() {
		guard let filesWatcher else {
			return
		}

		self.filesWatcher = nil
		filesWatcher.stop()
		self.virtualMachinesWatcher?.stop()
		self.virtualMachinesWatcher = nil
	}

	func updateStatusNetworks() {
		try? self.updateStatus(
			.with {
				$0.name = Home.networksFilename
				$0.networkInfos = .with {
					$0.networks = CakedLib.NetworksHandler.networks(runMode: self.runMode).caked.networks
				}
			})
	}

	func updateStatusRemotes() {
		let list = CakedLib.RemoteHandler.listRemote(runMode: self.runMode)

		if list.success {
			try? self.updateStatus(
				.with {
					$0.name = "remote"
					$0.remotesInfos = .with {
						$0.remotes = list.remotes.map(\.caked)
					}
				})
		}
	}

	func updateStatusTemplates() {
		let list = CakedLib.TemplateHandler.listTemplate(runMode: self.runMode)

		if list.success {
			try? self.updateStatus(
				.with {
					$0.name = "templates"
					$0.templateInfos = .with {
						$0.templates = list.templates.map(\.caked)
					}
				})
		}
	}

	/// What a change of a VM's folder means. FSEvents merges what happened to a path into one event, which can say
	/// both created and removed, so the folder itself tells.
	static func virtualMachineFolderStatus(_ folder: URL) -> Caked_VirtualMachineStatus? {
		guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
			return .deleted
		}

		// Not a VM yet: a macOS guest is built in its final folder, and its build announces it once done
		return VMLocation(rootURL: folder, template: false).inited ? .new : nil
	}

	func updateVirtualMachineFolder(_ folder: URL) {
		guard let status = Self.virtualMachineFolderStatus(folder) else {
			return
		}

		do {
			try self.updateStatus(
				.with {
					$0.name = folder.lastPathComponent.deletingPathExtension
					$0.status = status
				})
		} catch {
			self.logger.error("Failed to update VM status for \(folder.path): \(error)")
		}
	}

	func updateStatusVM(_ event: DirWatcherEvent, name: String, fileURL: URL) {

		do {
			if event.fileChange {
				guard let location = try? self.storage.find(name) else {
					return
				}

				if event.fileRemoved {
					if fileURL.lastPathComponent == location.restartURL.lastPathComponent {
						try self.updateStatus(
							.with {
								$0.name = name
								$0.status = location.pidFile.isPIDRunning().running ? .running : .stopped
							})
					} else if fileURL.lastPathComponent == location.pidFile.lastPathComponent && location.restartURL.fileExists == false {
						// While the restart marker exists the PID file is removed by the stop half of the restart:
						// the marker's own removal reports the outcome.
						try self.updateStatus(
							.with {
								$0.name = name
								$0.status = .stopped
							})
					}
				} else {
					if fileURL.lastPathComponent == location.provisionningURL.lastPathComponent {
						try self.updateStatus(
							.with {
								$0.name = name
								$0.status = .provisioning
							})
					} else if fileURL.lastPathComponent == location.restartURL.lastPathComponent {
						try self.updateStatus(
							.with {
								$0.name = name
								$0.status = .restarting
							})
					} else if fileURL.lastPathComponent == location.pidFile.lastPathComponent && location.provisionningURL.fileExists == false && location.restartURL.fileExists == false {
						try self.updateStatus(
							.with {
								$0.name = location.name
								$0.status = .running
							})
					}
				}
			}
		} catch {
			self.logger.error("Failed to update VM status for \(fileURL.path): \(error)")
		}
	}

	func updateStatusNetwork(_ fileURL: URL) {
		let networkName = fileURL.deletingLastPathComponent().lastPathComponent

		try? self.updateStatus(
			.with {
				$0.name = networkName
				$0.network = .with {
					$0.name = networkName
					$0.running = fileURL.isPIDRunning().running
				}
			})
	}

	func startFilesMonitor() {
		guard self.filesWatcher == nil else {
			return
		}

		guard let home = try? Home(runMode: self.runMode) else {
			return
		}

		let root = self.storage.rootURL.lastPathComponent
		let templateStorage = StorageLocation(runMode: self.runMode, template: true)
		let templatesRoot = templateStorage.rootURL.lastPathComponent
		let logger = self.logger
		let watcher = DirWatcher([
			self.storage.rootURL.path(percentEncoded: false),
			home.remoteDb.path(percentEncoded: false),
			home.networkDirectory.path(percentEncoded: false),
			templateStorage.rootURL.path(percentEncoded: false),
		])

		self.filesWatcher = watcher

		watcher.queue = DispatchQueue(label: "com.caker.filesWatcher", qos: .utility)
		watcher.callback = { [weak self] event in
			guard let self else { return }

			let fileURL = URL(filePath: event.path).resolvingSymlinksInPath()

			/// Ignore finder flags
			guard event.flags.changeType != .none else {
				return
			}

			/// Don't track screenshot.png changes, as they are generated by the VM and can be frequent
			guard fileURL.lastPathComponent != "screenshot.png" else {
				return
			}

			#if DEBUG
				logger.debug("\(event.description): \(fileURL)")
			#endif

			if event.dirChange {
				if fileURL.pathExtension == Home.vmExtension {
					let storagePath = fileURL.deletingLastPathComponent().lastPathComponent

					/// Watch templates directory
					if storagePath == templatesRoot {
						self.updateStatusTemplates()
					}
				}
			} else if event.fileChange {
				// Watch remote.json
				if fileURL.lastPathComponent == Home.remoteFilename {
					self.updateStatusRemotes()
				}
				// Watch networks/networks.json
				else if fileURL.lastPathComponent == Home.networksFilename {
					self.updateStatusNetworks()
					// Watch networks/<network dir>/pid
				} else if fileURL.lastPathComponent == "pid" {
					self.updateStatusNetwork(fileURL)
				} else {
					let path = fileURL.deletingLastPathComponent()

					if path.pathExtension == Home.vmExtension {
						let name = path.deletingPathExtension().lastPathComponent.deletingPathExtension

						/// Watch vms directory
						self.updateStatusVM(event, name: name, fileURL: fileURL)
					}
				}
			}
		}

		watcher.start()

		let virtualMachines = DirWatcher([self.storage.rootURL.path(percentEncoded: false)], ignoreSelf: false)

		self.virtualMachinesWatcher = virtualMachines

		virtualMachines.queue = watcher.queue
		virtualMachines.callback = { [weak self] event in
			guard let self, event.dirCreated || event.dirRemoved || event.dirRenamed else {
				return
			}

			let folder = URL(filePath: event.path).resolvingSymlinksInPath()

			guard folder.pathExtension == Home.vmExtension, folder.deletingLastPathComponent().lastPathComponent == root else {
				return
			}

			self.updateVirtualMachineFolder(folder)
		}

		virtualMachines.start()
	}

}
