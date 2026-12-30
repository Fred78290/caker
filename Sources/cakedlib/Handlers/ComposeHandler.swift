//
//  ComposeHandler.swift
//  CakedLib
//
//  Created by Frederic BOLTZ on 22/06/2026.
//

import CakeAgentLib
import Foundation
import GRPC
import GRPCLib
import Yams

public struct ComposeHandler {
	public static let defaultTimeout: Int = 300
	/// How long `up` lets the cloud-init of one service run: it installs packages, and may upgrade the whole guest.
	static let cloudInitTimeout: TimeInterval = 1800

	// "default" is deliberately not in this set — see `provisionNetworks` below, it now needs to
	// resolve/validate to caker's own default bridged interface rather than being skipped outright.
	private static let builtinNetworks: Set<String> = ["nat", "host", "none"]
	// MARK: - Up

	/// What `up` does with a VM. Building and starting real ones takes minutes, so tests replace them.
	struct VirtualMachineOperations {
		var build: (BuildOptions, Utils.RunMode, @escaping ProgressObserver.BuildProgressHandler) async -> BuildedReply
		/// `built` is true for a VM this `up` has just built.
		var start: (_ location: VMLocation, _ built: Bool, _ waitIPTimeout: Int, _ runMode: Utils.RunMode) -> StartedReply
		/// Returns once the cloud-init of a started VM has ended. `unansweredTimeout` is how long its agent may stay silent.
		var waitCloudInit: (_ location: VMLocation, _ unansweredTimeout: Int, _ runMode: Utils.RunMode) async -> CloudInitOutcome = { location, unansweredTimeout, runMode in
			await ComposeHandler.waitCloudInit(location: location, unansweredTimeout: unansweredTimeout, runMode: runMode)
		}
		// What undoing a cancelled `up` does with a VM
		var isRunning: (_ location: VMLocation) -> Bool = { $0.status.isRunning }
		var stop: (_ name: String, _ force: Bool, _ runMode: Utils.RunMode) -> StoppedObject = { name, force, runMode in
			StopHandler.stopVM(name: name, force: force, runMode: runMode)
		}
		var delete: (_ name: String, _ runMode: Utils.RunMode) -> DeleteReply = { name, runMode in
			DeleteHandler.delete(all: false, names: [name], runMode: runMode)
		}

		static let live = VirtualMachineOperations(
			build: { options, runMode, progressHandler in
				await BuildHandler.build(options: options, runMode: runMode, progressHandler: progressHandler)
			},
			start: { location, built, waitIPTimeout, runMode in
				// A VM that is already running never fulfills the promise `startVM(on:)` makes, so only one just built gets it.
				if built {
					Logger("ComposeHandler").info("Start compose service: \(location.name)")

					// A cancelled `up` deletes this VM, so there is no reason to let it finish booting.
					return VMLocation.$stopsIPWaitWhenCancelled.withValue(true) {
						StartHandler.startVM(on: Utilities.group.next(), location: location, screenSize: nil, vncPassword: nil, vncPort: nil, waitIPTimeout: waitIPTimeout, startMode: .service, gcd: false, recoveryMode: false, runMode: runMode)
					}
				}

				return StartHandler.startVM(location: location, screenSize: nil, vncPassword: nil, vncPort: nil, waitIPTimeout: waitIPTimeout, startMode: .service, gcd: false, recoveryMode: false, runMode: runMode)
			}
		)
	}

	// MARK: - Cloud-init

	enum CloudInitOutcome: Equatable {
		/// Ended, or there is none to wait for.
		case finished
		/// Ended, but reported errors.
		case failed
		/// Its agent didn't tell.
		case unreachable
		case timedOut
		case stopped
		case cancelled
	}

	/// What the guest is asked: `running`, `done`, `error` or `none`. `cloud-init status` alone can report `done`
	/// between two stages, so only the result file written at the end of the last one means this boot is over, and its
	/// list of errors says how it went: a status read apart from it could still be the one of the running boot.
	static func cloudInitProbe(resultPath: String = "/run/cloud-init/result.json") -> String {
		"""
		command -v cloud-init >/dev/null 2>&1 || { echo none; exit 0; }
		if [ -f '\(resultPath)' ]; then
			if tr -d ' \\n' < '\(resultPath)' | grep -q '"errors":\\[\\]'; then echo done; else echo error; fi
		elif cloud-init status 2>/dev/null | grep -q '^status: *disabled'; then echo none
		else echo running
		fi
		"""
	}

	/// Asks `probe` until cloud-init has ended. It throws while the agent doesn't answer.
	static func waitCloudInit(unansweredTimeout: TimeInterval, timeout: TimeInterval = cloudInitTimeout, interval: TimeInterval = 3, isRunning: () -> Bool, probe: () async throws -> String) async -> CloudInitOutcome {
		let start = Date()
		var answered = start

		while Task.isCancelled == false {
			if isRunning() == false {
				return .stopped
			}

			do {
				let state = try await probe().trimmingCharacters(in: .whitespacesAndNewlines)

				answered = Date()

				switch state {
				case "done", "none":
					return .finished
				case "error":
					return .failed
				default:
					break
				}
			} catch {
				Logger("ComposeHandler").debug("Cloud-init state not read: \(error)")

				if Date().timeIntervalSince(answered) >= unansweredTimeout {
					return .unreachable
				}
			}

			if Date().timeIntervalSince(start) >= timeout {
				return .timedOut
			}

			try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
		}

		return .cancelled
	}

	private static func waitCloudInit(location: VMLocation, unansweredTimeout: Int, runMode: Utils.RunMode) async -> CloudInitOutcome {
		guard let config = try? location.loadConfig() else {
			return .unreachable
		}

		// Neither macOS nor Windows guests have it, nor an ISO installed by hand
		guard config.os == .linux && config.isWindowsGuest == false && config.useCloudInit else {
			return .finished
		}

		guard config.agent else {
			return .unreachable
		}

		let script = cloudInitProbe()

		return await waitCloudInit(unansweredTimeout: TimeInterval(unansweredTimeout), isRunning: { location.status.isRunning }) {
			// The call blocks its thread until the guest answers
			try await withCheckedThrowingContinuation { continuation in
				DispatchQueue.global().async {
					continuation.resume(
						with: Result {
							let connection = try CakeAgentConnection.createCakeAgentConnection(on: Utilities.group.next(), location: location, timeout: 10, runMode: runMode, retries: .upTo(1))
							let reply = try connection.run(command: script, callOptions: CallOptions(timeLimit: .timeout(.seconds(10))))

							guard reply.exitCode == 0 else {
								throw ServiceError(String(decoding: reply.stderr, as: UTF8.self))
							}

							return String(decoding: reply.stdout, as: UTF8.self)
						})
				}
			}
		}
	}

	/// Provisions missing compose networks, builds every service's VM that doesn't exist yet, then starts them
	/// all in depends_on order: nothing starts until everything is built, and a service only once the cloud-init
	/// of the previous one has ended.
	///
	/// Cancelling the task that runs it undoes what it did: the VMs it built are stopped and deleted, the ones it
	/// only started are stopped and kept.
	///
	/// `changedServices` names services whose definition just changed but whose VM already exists: `up` only
	/// ever *starts* such a VM (its hardware, disk, network and cloud-init are fixed when it is built), so each
	/// gets a warning saying the edit did not take effect rather than silently doing nothing.
	public static func up(compose: inout ComposeFileDatabase.ComposeFileStatus, services: [String], waitIPTimeout: Int, changedServices: Set<String> = [], runMode: Utils.RunMode, recorded: (ComposeFileDatabase.ComposeFileStatus) -> Void = { _ in }, progressHandler: @escaping ProgressObserver.BuildProgressHandler = ProgressObserver.progressHandler) async -> ComposeReplyUp {
		await up(compose: &compose, services: services, waitIPTimeout: waitIPTimeout, changedServices: changedServices, runMode: runMode, recorded: recorded, operations: .live, progressHandler: progressHandler)
	}

	/// What a cancelled `up` could not undo is left in the registry entry, so that `rm` can still reach it.
	struct Rollback {
		var deleted: [String] = []
		var stopped: [String] = []
		var failures: [String] = []
		/// VMs that took the name of one of this `up` since: they are not its to stop or delete.
		var leftAlone: [String] = []

		var complete: Bool {
			self.failures.isEmpty
		}

		var reason: String {
			var lines = [String(localized: "Cancelled")]

			if self.deleted.isEmpty == false {
				lines.append(String(format: String(localized: "Deleted VMs: %@"), self.deleted.joined(separator: ", ")))
			}

			if self.stopped.isEmpty == false {
				lines.append(String(format: String(localized: "Stopped VMs: %@"), self.stopped.joined(separator: ", ")))
			}

			return (lines + self.leftAlone + self.failures).joined(separator: "\n")
		}
	}

	/// Stops the VMs in `started`, then stops and deletes the ones in `built`, each in reverse start order. Every
	/// stop is forced: a cancel doesn't wait for guests that are still booting. A VM is only touched while it still
	/// has the instance ID `up` saw.
	private static func rollback(built: [(serviceName: String, vmName: String, instanceID: String)], started: [(vmName: String, instanceID: String)], compose: inout ComposeFileDatabase.ComposeFileStatus, runMode: Utils.RunMode, operations: VirtualMachineOperations, progressHandler: ProgressObserver.BuildProgressHandler) -> Rollback {
		let storage = StorageLocation(runMode: runMode)
		var rollback = Rollback()

		func isRunning(_ name: String) -> Bool {
			guard let location = try? storage.find(name) else {
				return false
			}

			return operations.isRunning(location)
		}

		// Gone only once its folder is: a VM that is there but can't be read is reported, and stays for `rm`
		func isGone(_ name: String) -> Bool {
			FileManager.default.fileExists(atPath: storage.location(name).rootURL.path(percentEncoded: false)) == false
		}

		// Whether the VM of that name is still the one of `up`. What was done about one that isn't is in `rollback`.
		func isOurs(_ name: String, _ instanceID: String) -> Bool {
			guard isGone(name) == false else {
				return false
			}

			guard let location = try? storage.find(name), let config = try? location.loadConfig() else {
				rollback.failures.append(String(format: String(localized: "Failed to read VM %@, it was left as it is"), name))

				return false
			}

			guard config.instanceID == instanceID else {
				rollback.leftAlone.append(String(format: String(localized: "VM %@ was replaced, it was left as it is"), name))

				return false
			}

			return true
		}

		// Returns why the VM is still running, nil once it isn't
		func stop(_ name: String) -> String? {
			guard isRunning(name) else {
				return nil
			}

			progressHandler(.step(String(format: String(localized: "Cancelling: stopping %@"), name)))

			let result = operations.stop(name, true, runMode)

			if result.stopped && waitUntilStopped([name], timeout: 15, isRunning: isRunning).isEmpty {
				return nil
			}

			return isRunning(name) ? String(format: String(localized: "Failed to stop VM %@, %@"), name, result.reason) : nil
		}

		for (name, instanceID) in started.reversed() {
			guard isOurs(name, instanceID) else {
				continue
			}

			if let failure = stop(name) {
				rollback.failures.append(failure)
			} else {
				rollback.stopped.append(name)
			}
		}

		for (serviceName, vmName, instanceID) in built.reversed() {
			guard isGone(vmName) == false else {
				// Removed by someone else: nothing left to undo
				compose.installed[serviceName] = nil
				continue
			}

			guard isOurs(vmName, instanceID) else {
				// A record that doesn't match the VM is no use to anyone, one that can't be checked stays for `rm`
				if (try? storage.find(vmName).loadConfig()) != nil {
					compose.installed[serviceName] = nil
				}

				continue
			}

			if let failure = stop(vmName) {
				rollback.failures.append(failure)
				continue
			}

			// Stopping takes a while: check again right before what can't be undone
			guard isOurs(vmName, instanceID) else {
				continue
			}

			progressHandler(.step(String(format: String(localized: "Cancelling: deleting %@"), vmName)))

			let result = operations.delete(vmName, runMode)

			if result.success && result.objects.allSatisfy({ $0.deleted }) {
				compose.installed[serviceName] = nil
				rollback.deleted.append(vmName)
			} else {
				let reason = result.objects.first(where: { $0.deleted == false })?.reason ?? result.reason

				rollback.failures.append(String(format: String(localized: "Failed to delete VM %@, %@"), vmName, reason))
			}
		}

		return rollback
	}

	static func up(compose: inout ComposeFileDatabase.ComposeFileStatus, services: [String], waitIPTimeout: Int, changedServices: Set<String> = [], runMode: Utils.RunMode, recorded: (ComposeFileDatabase.ComposeFileStatus) -> Void = { _ in }, operations: VirtualMachineOperations, progressHandler: @escaping ProgressObserver.BuildProgressHandler = ProgressObserver.progressHandler) async -> ComposeReplyUp {
		var rollback: Rollback? = nil

		return await up(compose: &compose, services: services, waitIPTimeout: waitIPTimeout, changedServices: changedServices, runMode: runMode, recorded: recorded, operations: operations, rollback: &rollback, progressHandler: progressHandler)
	}

	/// `rollback` is set when the `up` was cancelled.
	private static func up(compose: inout ComposeFileDatabase.ComposeFileStatus, services: [String], waitIPTimeout: Int, changedServices: Set<String>, runMode: Utils.RunMode, recorded: (ComposeFileDatabase.ComposeFileStatus) -> Void, operations: VirtualMachineOperations, rollback: inout Rollback?, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async -> ComposeReplyUp {
		let appName = compose.composeFile.name
		let storage = StorageLocation(runMode: runMode)
		var warning: [String] = []
		// What a cancel undoes: the VMs this `up` created, and the ones it started that already existed
		var created: [(serviceName: String, vmName: String, instanceID: String)] = []
		var started: [(vmName: String, instanceID: String)] = []

		func cancelled(_ compose: inout ComposeFileDatabase.ComposeFileStatus) -> ComposeReplyUp {
			let undone = Self.rollback(built: created, started: started, compose: &compose, runMode: runMode, operations: operations, progressHandler: progressHandler)

			rollback = undone

			return ComposeReplyUp(name: appName, success: false, reason: undone.reason)
		}

		do {
			try provisionNetworks(compose: compose.composeFile, runMode: runMode)

			let toStart = try compose.composeFile.startOrder(filter: services)

			// Fail on an unknown `image: alias:<id>` before any VM is built, not partway through the stack.
			for (_, serviceSpec) in toStart {
				_ = try serviceSpec.validatedImageAlias()
			}

			// The VMs to start, in depends_on order, once every one of them exists.
			var toBoot: [(serviceName: String, vmName: String, location: VMLocation, built: Bool)] = []

			for (index, (serviceName, serviceSpec)) in toStart.enumerated() {
				let vmName = "compose-\(appName)-\(serviceName)"

				if Task.isCancelled {
					return cancelled(&compose)
				}

				// Check if already installed
				if let installed = compose.installed[serviceName] {
					// Find associated VM
					if let location = try? storage.find(vmName), let config = try? location.config() {

						// Check if owned by compose
						if installed.instanceIdentifier == config.instanceID {
							// Idempotent, and also backfills the tag on a VM built before it existed —
							// see `CakeConfig.composeProject`/`composeService`.
							config.composeProject = appName
							config.composeService = serviceName
							try? config.save()

							toBoot.append((serviceName, vmName, location, false))
						} else {
							warning.append(String(format: String(localized: "VM %@ not matched in compose name %@"), vmName, appName))
						}

						continue
					}
				}

				var buildOpts = try serviceSpec.toBuildOptions(name: vmName, composeNetworks: compose.composeFile.networks, defaultAutostart: compose.composeFile.defaultAutostart)

				// Registered before `validate(remote:)` can throw: `toBuildOptions` has already written the
				// cloud-init user-data file by now (which can carry `environment:` secrets), and a `defer`
				// placed after the throwing call would leak it in the temporary directory on that path.
				defer {
					buildOpts.cleanup.forEach {
						try? $0.delete()
					}
				}

				try buildOpts.options.validate(remote: false)

				// Never build over, or adopt, a VM that was already there: a name clash with someone else's VM.
				if storage.exists(vmName) {
					return buildFailure(appName: appName, vmName: vmName, reason: String(localized: "VM already exists"))
				}

				progressHandler(.step(String(format: String(localized: "Building service %@ (%ld of %ld)"), serviceName, index + 1, toStart.count)))

				let build = await operations.build(buildOpts.options, runMode, progressHandler)

				// Recorded as soon as it exists, built completely or not: if it isn't, a later failure (of this build,
				// of another one or of a start) leaves a VM that the next `up` tries to build again and refuses with
				// "VM already exists" forever, while `down`/`rm` (which only act on recorded VMs) can't clean it up.
				if let location = try? storage.find(vmName), let config = try? location.config() {
					// Tagged before any start: `StartHandler` fires `VMLifecycleHooks.notify(.started(...))`, and
					// `ComposeDNSCoordinator` reads `composeProject`/`composeService` straight back off the on-disk
					// `CakeConfig` in response to that event.
					if build.builded {
						config.composeProject = appName
						config.composeService = serviceName
						try? config.save()
					}

					compose.installed[serviceName] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: config.instanceID)
					created.append((serviceName, vmName, config.instanceID))
					// Now, not only when `up` returns: an `up` that is interrupted must leave VMs that `rm` knows.
					recorded(compose)
				}

				if Task.isCancelled {
					return cancelled(&compose)
				}

				if build.builded == false {
					return buildFailure(appName: appName, vmName: vmName, reason: build.reason)
				}

				try toBoot.append((serviceName, vmName, storage.find(vmName), true))
			}

			for (serviceName, vmName, location, built) in toBoot {
				// The builds take minutes: the VM may have been removed or replaced since it was queued
				guard let config = try? location.loadConfig(), compose.installed[serviceName]?.instanceIdentifier == config.instanceID else {
					warning.append(String(format: String(localized: "VM %@ not matched in compose name %@"), vmName, appName))
					continue
				}

				if Task.isCancelled {
					return cancelled(&compose)
				}

				progressHandler(.step(String(format: String(localized: "Starting service %@"), serviceName)))

				// One that already runs is left running by a cancel
				if built == false && operations.isRunning(location) == false {
					started.append((vmName, config.instanceID))
				}

				let reply = operations.start(location, built, waitIPTimeout, runMode)

				if Logger.LoggingLevel() > .info {
					print(Format.text.render(reply))
				}

				if Task.isCancelled {
					return cancelled(&compose)
				}

				if reply.started == false {
					return ComposeReplyUp(name: appName, success: false, reason: String(format: String(localized: "Compose failed to start %@, %@"), serviceName, reply.reason))
				}

				// An IP only says the guest has booted: what it installs and configures is done when cloud-init ends
				progressHandler(.step(String(format: String(localized: "Waiting for cloud-init of service %@"), serviceName)))

				let cloudInit = await operations.waitCloudInit(location, waitIPTimeout, runMode)

				if Task.isCancelled {
					return cancelled(&compose)
				}

				let failure: String?

				switch cloudInit {
				case .finished, .cancelled:
					failure = nil
				case .failed:
					warning.append(String(format: String(localized: "Service %@: cloud-init ended with errors, see /var/log/cloud-init-output.log in the VM %@"), serviceName, vmName))
					failure = nil
				case .unreachable:
					let reason = String(format: String(localized: "Service %@: the agent of the VM %@ didn't answer, the end of cloud-init is unknown"), serviceName, vmName)

					// A VM that already existed was set up before: it isn't a reason to hold the others back
					if built {
						failure = reason
					} else {
						warning.append(reason)
						failure = nil
					}
				case .timedOut:
					failure = String(format: String(localized: "Service %@: cloud-init of the VM %@ is still running after %ld minutes"), serviceName, vmName, Int(Self.cloudInitTimeout / 60))
				case .stopped:
					failure = String(format: String(localized: "Service %@: the VM %@ stopped before the end of cloud-init"), serviceName, vmName)
				}

				if let failure {
					return ComposeReplyUp(name: appName, success: false, reason: (warning + [failure]).joined(separator: "\n"))
				}

				if built == false && changedServices.contains(serviceName) {
					warning.append(String(format: String(localized: "Service %@ changed in the compose file, but its VM %@ already exists: it was only started, not rebuilt. Remove it (compose rm) and run compose up again to apply the change."), serviceName, vmName))
				}
			}

			if Task.isCancelled {
				return cancelled(&compose)
			}

			return ComposeReplyUp(name: appName, success: true, reason: String(warning.joined(by: "\n")))
		} catch {
			if Task.isCancelled {
				return cancelled(&compose)
			}

			return ComposeReplyUp(name: appName, success: false, reason: error.reason)
		}
	}

	/// Whether `up` would only start the service: its VM exists and is the project's.
	public static func isBuilt(service: String, of project: String, runMode: Utils.RunMode) -> Bool {
		guard let installed = (try? Home(runMode: runMode).composeFileDatabase())?.get(project)?.installed[service],
			let config = try? StorageLocation(runMode: runMode).find("compose-\(project)-\(service)").config()
		else {
			return false
		}

		return installed.instanceIdentifier == config.instanceID
	}

	/// `up` against the project registry: picks the entry to run against (`statusForUp`), runs it, and
	/// persists whatever was built — even on partial failure, so the next `up` doesn't try to re-create
	/// VMs that now exist. The single implementation behind `caked compose up`, the daemon's `Up` RPC and
	/// the app's local mode, which used to each carry their own copy of this sequence.
	///
	/// `replaceDefinition` is `true` for a definition the user authored (a compose file, the editor's
	/// "Save & Start") and `false` for the lossy reconstruction behind the app's "Start" action — see
	/// `statusForUp`. Replacing it is what lets `up` *build* a service added since the project was first
	/// registered; before, the registered definition was kept unconditionally, so it never knew about it.
	public static func up(database: ComposeFileDatabase, compose: ComposeFile, replaceDefinition: Bool, services: [String], waitIPTimeout: Int, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler = ProgressObserver.progressHandler) async throws -> ComposeReplyUp {
		try await up(database: database, compose: compose, replaceDefinition: replaceDefinition, services: services, waitIPTimeout: waitIPTimeout, runMode: runMode, operations: .live, progressHandler: progressHandler)
	}

	static func up(database: ComposeFileDatabase, compose: ComposeFile, replaceDefinition: Bool, services: [String], waitIPTimeout: Int, runMode: Utils.RunMode, operations: VirtualMachineOperations, progressHandler: @escaping ProgressObserver.BuildProgressHandler = ProgressObserver.progressHandler) async throws -> ComposeReplyUp {
		guard let lock = try lock(project: compose.name, runMode: runMode) else {
			return alreadyStarting(compose.name)
		}

		defer {
			try? lock.unlock()
		}

		let registered = database.get(compose.name)
		let previous = replaceDefinition ? database.get(compose.name) : nil
		var status = statusForUp(database: database, compose: compose, replaceDefinition: replaceDefinition)
		let storage = StorageLocation(runMode: runMode)

		var notes: [String] = []
		var changed: Set<String> = []

		if let previous {
			changed = changedServices(previous: previous.composeFile, current: status.composeFile, installed: status.installed)

			// A service dropped from the file keeps its VM and its record, but `down`/`rm`/`ps` only walk the
			// current definition, so from now on they can't reach it: say so, once, instead of leaving it
			// running unmentioned.
			for serviceName in status.installed.keys.sorted() where status.composeFile.services[serviceName] == nil {
				let vmName = "compose-\(compose.name)-\(serviceName)"

				if storage.exists(vmName) {
					notes.append(String(format: String(localized: "Service %@ is no longer defined in the compose file: its VM %@ was left untouched."), serviceName, vmName))
				}
			}
		}

		var rollback: Rollback? = nil
		var reply = await self.up(compose: &status, services: services, waitIPTimeout: waitIPTimeout, changedServices: changed, runMode: runMode, recorded: { try? database.upsert(compose.name, $0) }, operations: operations, rollback: &rollback, progressHandler: progressHandler)

		if let rollback {
			try record(cancelled: status, rollback: rollback, registered: registered, name: compose.name, in: database)

			return reply
		}

		if reply.success || status.installed.isEmpty == false {
			try database.upsert(compose.name, status)
		}

		if notes.isEmpty == false {
			reply.reason = ([reply.reason] + notes).filter { $0.isEmpty == false }.joined(separator: "\n")
		}

		return reply
	}

	/// Starts an already-registered project by name, leaving its stored definition untouched, and persists
	/// what was launched exactly like `up(database:compose:replaceDefinition:…)` does — even on partial
	/// failure, so the next `up` doesn't try to re-create VMs that now exist. Behind the app's "Start" action
	/// and `compose up -n <name>`; throws if no project is registered under `name`.
	public static func up(database: ComposeFileDatabase, name: String, services: [String], waitIPTimeout: Int, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler = ProgressObserver.progressHandler) async throws -> ComposeReplyUp {
		guard let lock = try lock(project: name, runMode: runMode) else {
			return alreadyStarting(name)
		}

		defer {
			try? lock.unlock()
		}

		guard var status = database.get(name) else {
			throw ServiceError(String(format: String(localized: "compose %@ not found"), name))
		}

		let registered = status
		var rollback: Rollback? = nil
		let reply = await self.up(compose: &status, services: services, waitIPTimeout: waitIPTimeout, changedServices: [], runMode: runMode, recorded: { try? database.upsert(name, $0) }, operations: .live, rollback: &rollback, progressHandler: progressHandler)

		if let rollback {
			try record(cancelled: status, rollback: rollback, registered: registered, name: name, in: database)

			return reply
		}

		if reply.success || status.installed.isEmpty == false {
			try database.upsert(name, status)
		}

		return reply
	}

	/// Held for as long as a project comes up: two `up` of one project would undo and overwrite each other's work.
	/// Nil when one already runs, in this process or another.
	static func lock(project name: String, runMode: Utils.RunMode) throws -> FileLock? {
		// Beside the registry it protects, not in `tmp`: the lock files stay
		let directory = try Home(runMode: runMode).composeFileDb.deletingLastPathComponent().appendingPathComponent("compose-locks", isDirectory: true)

		return try BuildHandler.tryLock(name.replacingOccurrences(of: "/", with: "%2F"), in: directory)
	}

	private static func alreadyStarting(_ name: String) -> ComposeReplyUp {
		ComposeReplyUp(name: name, success: false, reason: String(format: String(localized: "\"%@\" is already starting"), name))
	}

	/// The registry after a cancelled `up`: as it was before, or with what could not be undone.
	private static func record(cancelled status: ComposeFileDatabase.ComposeFileStatus, rollback: Rollback, registered: ComposeFileDatabase.ComposeFileStatus?, name: String, in database: ComposeFileDatabase) throws {
		if rollback.complete == false {
			try database.upsert(name, status)
		} else if let registered {
			try database.upsert(name, registered)
		} else {
			_ = try database.remove(name)
		}
	}

	/// Services already built (`installed`) that `current` still defines but whose definition differs from
	/// `previous`. Compared through sorted-key JSON: `ComposeService` isn't `Equatable`, and its
	/// dictionary-valued fields (`environment`, `networks`…) don't encode in a stable order otherwise.
	static func changedServices(previous: ComposeFile, current: ComposeFile, installed: [String: ComposeFileDatabase.ServiceStatus]) -> Set<String> {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys]

		return Set(
			installed.keys.filter { name in
				guard let before = previous.services[name], let after = current.services[name] else {
					return false
				}

				guard let lhs = try? encoder.encode(before), let rhs = try? encoder.encode(after) else {
					return false
				}

				// The root `autostart` is part of the definition of a service that has none of its own.
				return lhs != rhs || (after.autostart == nil && previous.defaultAutostart != current.defaultAutostart)
			})
	}

	// MARK: - Down

	/// Stops services in reverse depends_on order.
	public static func down(compose: ComposeFileDatabase.ComposeFileStatus, services: [String], force: Bool, runMode: Utils.RunMode) -> ComposeReplyDown {
		let appName = compose.composeFile.name
		var warning: [String] = []

		do {
			let toStop = try compose.composeFile.downOrder(filter: services)
			let storage = StorageLocation(runMode: runMode)
			var vmToStop: [String] = []

			for (serviceName, _) in toStop {
				let vmName = "compose-\(appName)-\(serviceName)"

				if let location = try? storage.find(vmName), let config = try? location.config() {
					if compose.installed[serviceName]?.instanceIdentifier == config.instanceID {
						vmToStop.append(vmName)
					} else {
						warning.append(String(format: String(localized: "VM %@ not matched in compose name %@"), vmName, appName))
					}
				} else {
					warning.append(String(format: String(localized: "VM %@ not found in compose name %@"), vmName, appName))
				}
			}

			if vmToStop.isEmpty == false {
				let result = StopHandler.stopVMs(all: false, names: vmToStop, force: force, runMode: runMode)

				if Logger.LoggingLevel() > .info {
					print(Format.text.render(result.objects))
				}

				if result.success == false {
					return ComposeReplyDown(name: appName, success: false, reason: result.reason)
				}

				// `stopVMs` succeeds as a call even when an individual VM refused to stop (still
				// provisioning, owned by the Caker app, `stopVirtualMachine` throwing…): that is only
				// visible in its per-VM results, so `down` used to report success — and the GUI "Stop"
				// action a clean stop — while services were still running.
				let failures = Self.stopFailures(in: result.objects) { name in
					(try? storage.find(name))?.status.isRunning ?? false
				}

				if failures.isEmpty == false {
					let reasons = failures.map { String(format: String(localized: "Failed to stop VM %@, %@"), $0.name, $0.reason) }

					return ComposeReplyDown(name: appName, success: false, reason: reasons.joined(separator: "\n"))
				}
			}

			return ComposeReplyDown(name: appName, success: true, reason: String(warning.joined(by: "\n")))
		} catch {
			return ComposeReplyDown(name: appName, success: false, reason: error.reason)
		}
	}

	// MARK: - Ps

	/// Lists provisioned status of each service (tab-separated: name, status, image).
	public static func ps(compose: ComposeFile, services: [String], runMode: Utils.RunMode) -> ComposeReplyPs {
		do {
			let resolved = try compose.resolvedServices(filter: services)
			let storage = StorageLocation(runMode: runMode)
			var serviceInfos: [ComposeServiceInfo] = []

			for (serviceName, svc) in resolved {
				let vmName = "compose-\(compose.name)-\(serviceName)"
				let image = svc.image ?? "-"

				if let location = try? storage.find(vmName) {
					serviceInfos.append(ComposeServiceInfo(name: serviceName, image: image, status: "provisioned", running: location.status.isRunning))
				} else {
					serviceInfos.append(ComposeServiceInfo(name: serviceName, image: image, status: "not found", running: false))
				}
			}

			return ComposeReplyPs(name: compose.name, services: serviceInfos, success: true, reason: "")
		} catch {
			return ComposeReplyPs(name: compose.name, services: [], success: false, reason: error.reason)
		}
	}

	// MARK: - Rm

	/// Removes services in reverse depends_on order, optionally stopping them first.
	public static func rm(compose: inout ComposeFileDatabase.ComposeFileStatus, services: [String], stop: Bool, force: Bool, runMode: Utils.RunMode) -> ComposeReplyDelete {
		let appName = compose.composeFile.name
		var warning: [String] = []

		do {
			let toRemove = try compose.composeFile.downOrder(filter: services)
			let storage = StorageLocation(runMode: runMode)
			var vmToDelete: [String:String] = [:]

			for (serviceName, _) in toRemove {
				let vmName = "compose-\(appName)-\(serviceName)"

				// A record whose VM no longer exists (deleted by hand, or replaced by a different VM that
				// now holds the name) is stale: pruned here, because `installed` only ever shrinks when a
				// delete succeeds — a project with one such leftover would never become empty, so `rm`
				// could never unregister it and it would stay listed forever.
				guard let location = try? storage.find(vmName) else {
					warning.append(String(format: String(localized: "VM %@ not found in compose name %@"), vmName, appName))
					compose.installed[serviceName] = nil
					continue
				}

				// Config unreadable: can't tell whose VM this is, so the record is kept.
				guard let config = try? location.config() else {
					warning.append(String(format: String(localized: "VM %@ not matched in compose name %@"), vmName, appName))
					continue
				}

				if compose.installed[serviceName]?.instanceIdentifier == config.instanceID {
					vmToDelete[vmName] = serviceName
				} else {
					warning.append(String(format: String(localized: "VM %@ not matched in compose name %@"), vmName, appName))
					compose.installed[serviceName] = nil
				}
			}
			
			if vmToDelete.isEmpty == false {
				if stop {
					let result = StopHandler.stopVMs(all: false, names: vmToDelete.map { $0.key }, force: force, runMode: runMode)

					if Logger.LoggingLevel() > .info {
						print(Format.text.render(result.objects))
					}

					// A stop is only a request: a graceful one returns as soon as the guest is told to shut
					// down, and a VM that is still running can't be deleted (`DeleteHandler` leaves it in
					// place, "VM is running"). Without waiting, `rm --stop` deleted nothing and the project
					// and its VMs stayed. Only VMs the stop actually reached are worth waiting for.
					let requested = result.objects.filter { $0.stopped }.map { $0.name }
					let stillRunning = Self.waitUntilStopped(requested, timeout: force ? 15 : 120) { name in
						(try? storage.find(name))?.status.isRunning ?? false
					}

					if stillRunning.isEmpty == false {
						warning.append(String(format: String(localized: "VM %@ is still running after the stop request"), stillRunning.joined(separator: ", ")))
					}
				}

				let result = DeleteHandler.delete(all: false, names: vmToDelete.map { $0.key }, runMode: runMode)

				result.objects.forEach {
					if $0.deleted, let serviceName = vmToDelete[$0.name] {
						compose.installed[serviceName] = nil
					}
				}

				if Logger.LoggingLevel() > .info {
					print(Format.text.render(result.objects))
				}

				if result.success == false {
					return ComposeReplyDelete(name: appName, success: false, reason: result.reason)
				}

				// `delete(all:names:)` succeeds as a call even when a VM was left in place — a running
				// one without `--stop` reports `deleted: false, "VM is running"` — which is only visible
				// per object: without this `rm` claimed success while deleting nothing.
				let notDeleted = result.objects.filter { $0.deleted == false }

				if notDeleted.isEmpty == false {
					var reasons = notDeleted.map { String(format: String(localized: "Failed to delete VM %@, %@"), $0.name, $0.reason) }

					if stop == false && notDeleted.contains(where: { (try? storage.find($0.name))?.status.isRunning ?? false }) {
						reasons.append(String(localized: "rm only removes stopped VMs: use compose rm --stop to stop and delete them"))
					}

					return ComposeReplyDelete(name: appName, success: false, reason: reasons.joined(separator: "\n"))
				}
			}
		} catch {
			return ComposeReplyDelete(name: appName, success: false, reason: error.reason)
		}

		return ComposeReplyDelete(name: appName, success: true, reason: String(warning.joined(by: "\n")))
	}

	// MARK: - List
	public static func list(database: ComposeFileDatabase, runMode: Utils.RunMode) -> ComposeReplyList {
		let storage = StorageLocation(runMode: runMode)
		var composeFiles: [ComposeReplyList.ComposeInfo] = []

		// Assuming database.files is a dictionary-like collection: [String: ComposeFile]
		for (fileName, app) in database.applications {
			var services: [ComposeServiceInfo] = []
			let appName = app.composeFile.name

			// Assuming app.services is a dictionary-like collection: [String: ComposeFile]
			for (serviceName, compose) in app.composeFile.services {
				let image = compose.image ?? "-"
				let vmName = "compose-\(appName)-\(serviceName)"

				if let location = try? storage.find(vmName) {
					services.append(ComposeServiceInfo(name: serviceName, image: image, status: "provisioned", running: location.status.isRunning))
				} else {
					services.append(ComposeServiceInfo(name: serviceName, image: image, status: "not found", running: false))
				}
			}

			// The registry keeps the whole definition; ship it so a client can rebuild the original
			// compose.yml (Compose Editor) instead of the names-and-images reconstruction.
			let composeDatas = (try? YAMLEncoder().encode(app.composeFile)).map { Data($0.utf8) } ?? Data()

			composeFiles.append(ComposeReplyList.ComposeInfo(name: fileName, services: services, composeDatas: composeDatas))
		}

		return ComposeReplyList(composeFiles: composeFiles, success: true, reason: "")
	}

	// MARK: - Helpers

	/// The registry entry `up` should run against for `compose`: a fresh one for an unregistered
	/// project, otherwise the registered one — keeping its `installed` bookkeeping either way.
	///
	/// `replaceDefinition` decides whether a registered project also takes on `compose`'s definition.
	/// It must be `false` for a caller whose `compose` is only the *lossy* reconstruction the registry
	/// can offer (`ComposeReplyList.ComposeInfo.reconstructedComposeFile()`: names and images, nothing
	/// else) — the GUI's "Start" action — because replacing the stored definition with it would
	/// permanently drop every service's `depends_on`, ports, volumes, environment, packages… (and the
	/// next `up` would then build any missing service from that image-only stub, in alphabetical
	/// rather than dependency order).
	public static func statusForUp(database: ComposeFileDatabase, compose: ComposeFile, replaceDefinition: Bool) -> ComposeFileDatabase.ComposeFileStatus {
		guard var status = database.get(compose.name) else {
			return ComposeFileDatabase.ComposeFileStatus(composeFile: compose)
		}

		if replaceDefinition {
			status.composeFile = compose
		}

		return status
	}

	/// The VMs `StopHandler.stopVMs` could not stop: reported as not stopped **and** still running
	/// afterwards (`isRunning` looks that up by VM name). A VM that merely wasn't running — reported
	/// as not stopped too — is not a failure.
	static func stopFailures(in objects: [StoppedObject], isRunning: (String) -> Bool) -> [StoppedObject] {
		objects.filter { $0.stopped == false && isRunning($0.name) }
	}

	/// Polls until none of `names` is running any more, or `timeout` seconds have passed; returns the ones
	/// still running (empty when they all stopped).
	static func waitUntilStopped(_ names: [String], timeout: TimeInterval, interval: TimeInterval = 0.5, isRunning: (String) -> Bool) -> [String] {
		let deadline = Date().addingTimeInterval(timeout)
		var remaining = names.filter(isRunning)

		while remaining.isEmpty == false {
			let now = Date()
			guard now < deadline else { break }

			let nextWake = min(now.addingTimeInterval(interval), deadline)
			RunLoop.current.run(until: nextWake)
			remaining = remaining.filter(isRunning)
		}

		return remaining
	}

	// MARK: - Private

	private static func buildFailure(appName: String, vmName: String, reason: String) -> ComposeReplyUp {
		if Logger.LoggingLevel() > .info {
			print(Format.text.render(LaunchReply(name: vmName, ip: String.empty, launched: false, reason: reason)))
		}

		return ComposeReplyUp(name: appName, success: false, reason: reason)
	}

	/// Validates that every declared compose network actually resolves to something a VM can
	/// attach to. `driver: bridge` here always means a real bridged/physical network attachment
	/// (Apple's Virtualization.framework sense of "bridged"), never a caker-managed shared/hosted
	/// vmnet network — there is nothing to *create*: a physical interface, or caker's configured
	/// default bridged interface, either already exists on the host or it doesn't. Failing fast
	/// here, before any VM is built, replaces what used to be a silent no-op for the reserved
	/// `"default"` network name (and, for a non-builtin name, fabricating an unrelated caker
	/// "shared" vmnet network under that name instead) — either way the VM previously came up with
	/// no working network device for it at all, since nothing at attach time
	/// (`CakeConfig.collectNetworks`) ever resolves a bare compose network name to caker's default
	/// bridged interface; it only logs a warning and drops the device.
	private static func provisionNetworks(compose: ComposeFile, runMode: Utils.RunMode) throws {
		guard let composeNetworks = compose.networks else { return }

		for (networkName, networkConfig) in composeNetworks.sorted(by: { $0.key < $1.key }) {
			guard let networkConfig else {
				continue
			}

			guard (networkConfig.external ?? false) == false else {
				continue
			}

			guard builtinNetworks.contains(networkName) == false else {
				continue
			}

			guard networkConfig.driver == .bridge else {
				throw ServiceError(String(format: String(localized: "Only bridge driver is supported for network '%@'"), networkName))
			}

			let attachmentName = networkConfig.bridgedAttachmentName(networkKey: networkName)

			if attachmentName == "bridged" {
				guard CakedKeyConfig.bridgedNetwork.string() != nil else {
					throw ServiceError(String(format: String(localized: "Network '%@' resolves to the default bridged interface, but any bridged network is not configured"), networkName))
				}
			} else {
				guard NetworksHandler.isPhysicalInterface(name: attachmentName) else {
					throw ServiceError(String(format: String(localized: "Network '%@' must be bridged or a physical interface name (resolved to '%@', which was not found)"), networkName, attachmentName))
				}
			}
		}
	}
}
