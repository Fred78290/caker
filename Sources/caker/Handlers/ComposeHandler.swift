//
//  ComposeHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 27/09/2026.
//

import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib
import os
import Yams

/// Thin client-side wrapper around the `compose` RPC, mirroring `RemoteHandler.swift`'s dual
/// local/remote calling convention (`guard let client else { ... local CakedLib call ... }`) —
/// **not** `TasksHandler.swift`'s gRPC-only, no-local-fallback one.
///
/// This distinction matters: `CakedProvider.runningTasks` only exists inside a running `caked`
/// process's memory, so `TasksHandler` has no `.app`-mode story at all. Compose is architecturally
/// different — `ComposeFileDatabase`/`CakedLib.ComposeHandler`'s functions are plain functions that
/// take a `runMode:` directly and read/write `Home(runMode:).composeFileDatabase()` on disk, exactly
/// like `CakedLib.RemoteHandler.listRemote(runMode:)`/`Home(runMode:).remoteDatabase()` already do.
/// So Compose must keep working when `ConnectionManager.connectionMode == .app` (VMs embedded
/// in-process, no separate `caked`), unlike the Tasks sidebar category. There, only `list` and `ps`, which
/// just read, are done in this process: `up`, `down` and `rm` run `caked compose …` as a child process.
///
/// Named `ComposeHandler` to match this codebase's `<Foo>Handler.swift` convention — this collides
/// with the server-side `Sources/caked/Handlers/ComposeHandler.swift` and the plain-logic
/// `Sources/cakedlib/Handlers/ComposeHandler.swift`, but harmlessly: those live in the `caked`
/// module (never imported here) and the `CakedLib` module respectively, and this file only ever
/// extends the latter — exactly the same shape as `RemoteHandler.swift`'s `extension RemoteHandler`.
extension ComposeHandler {
	/// Called, off the main thread, with what `up` is doing.
	public typealias ProgressCallback = @Sendable (ComposeProgress) -> Void

	/// Lists every compose project currently registered with `caked` (or, in `.app` mode, this
	/// process's own `ComposeFileDatabase`).
	public static func list(client: CakedServiceClient?, runMode: Utils.RunMode) throws -> ComposeReplyList {
		guard let client else {
			let database = try Home(runMode: runMode).composeFileDatabase()

			return self.list(database: database, runMode: runMode)
		}

		return try ComposeReplyList(client.compose(.with { $0.ls = .init() }).response.wait().compose.ls)
	}

	/// Registers (if new) and starts/updates a compose project from an in-memory `ComposeFile` —
	/// the Compose Editor's "Save & Start" action, and the moral equivalent of `cakectl compose up`
	/// without requiring a file on disk.
	///
	/// `replaceDefinition` says whether `compose` also replaces an
	/// already-registered project's stored definition: `true` for a user-authored definition (the
	/// editor), `false` to keep the registered one — see `statusForUp(database:compose:replaceDefinition:)`.
	/// It is sent to `caked` too (`replaceDefinition` on the request), which applies the same rule.
	public static func up(client: CakedServiceClient?, compose: ComposeFile, services: [String] = [], waitIPTimeout: Int = ComposeHandler.defaultTimeout, replaceDefinition: Bool = true, runMode: Utils.RunMode, progress: ProgressCallback? = nil) async throws -> ComposeReplyUp {
		guard let client else {
			return try await upWithCaked(compose: compose, services: services, waitIPTimeout: waitIPTimeout, replaceDefinition: replaceDefinition, runMode: runMode, progress: progress)
		}

		let composeDatas = try Data(YAMLEncoder().encode(compose).utf8)

		return try await up(
			client: client,
			request: .with {
				$0.datas = composeDatas
				$0.waitIptimeout = Int32(waitIPTimeout)
				$0.services = services
				$0.replaceDefinition = replaceDefinition
			}, progress: progress)
	}

	/// `up` through `caked`. Cancelling the calling task cancels it there, and still returns its reply.
	private static func up(client: CakedServiceClient, request: Caked_ComposeRequest.ComposeRequestUp, progress: ProgressCallback?) async throws -> ComposeReplyUp {
		var request = request
		let taskID = UUID().uuidString
		let finished = OSAllocatedUnfairLock(initialState: false)

		request.taskID = taskID

		return try await withTaskCancellationHandler {
			defer {
				finished.withLock { $0 = true }
			}

			return try await send(client: client, request: request, progress: progress)
		} onCancel: {
			Task.detached {
				// Retried: the cancel can arrive before caked has registered the task
				for _ in 0..<20 where finished.withLock({ $0 }) == false {
					if let reply = try? await client.cancelTask(.with { $0.id = taskID }).response.get(), reply.tasks.cancelled.success {
						return
					}

					try? await Task.sleep(for: .milliseconds(500))
				}
			}
		}
	}

	/// With its progress when asked. A `caked` that predates `ComposeUp` only has the silent `Compose` call.
	private static func send(client: CakedServiceClient, request: Caked_ComposeRequest.ComposeRequestUp, progress: ProgressCallback?) async throws -> ComposeReplyUp {
		if let progress {
			let result = OSAllocatedUnfairLock<ComposeReplyUp?>(initialState: nil)
			let call = client.composeUp(request) { message in
				if let value = ComposeProgress(message) {
					progress(value)
				} else if case .up(let reply) = message.current {
					result.withLock { $0 = ComposeReplyUp(reply) }
				}
			}
			let status = try await call.status.get()

			if status.code != .unimplemented {
				guard status.isOk, let reply = result.withLock({ $0 }) else {
					throw status
				}

				return reply
			}
		}

		return try await ComposeReplyUp(client.compose(.with { $0.up = request }).response.get().compose.up)
	}

	/// `up` of a definition in `.app` mode: `caked compose up --file` on a copy of it written to the cake home
	/// (which the sandboxed `caked` can read too). `executable` is for tests; the app runs the `caked` it embeds.
	static func upWithCaked(compose: ComposeFile, services: [String], waitIPTimeout: Int, replaceDefinition: Bool, runMode: Utils.RunMode, executable: URL? = nil, progress: ProgressCallback? = nil) async throws -> ComposeReplyUp {
		let home = try Home(runMode: runMode)

		// `up --file` always replaces the registered definition with the file's, so a caller that must keep the
		// registered one starts it by name.
		if try replaceDefinition == false && home.composeFileDatabase().get(compose.name) != nil {
			return try await upWithCaked(name: compose.name, services: services, waitIPTimeout: waitIPTimeout, runMode: runMode, executable: executable, progress: progress)
		}

		let composeFile = home.temporaryDirectory.appendingPathComponent("compose-\(UUID().uuidString).yml")

		defer {
			try? FileManager.default.removeItem(at: composeFile)
		}

		// Only the user can read it: a definition can carry passwords.
		let data = try Data(YAMLEncoder().encode(compose).utf8)

		guard FileManager.default.createFile(atPath: composeFile.path(percentEncoded: false), contents: data, attributes: [.posixPermissions: 0o600]) else {
			throw ServiceError(String(format: String(localized: "Unable to write %@"), composeFile.path(percentEncoded: false)))
		}

		return try await runCompose("up", ["--file=\(composeFile.path(percentEncoded: false))", "--wait-ip-timeout=\(waitIPTimeout)"], services: services, runMode: runMode, executable: executable, progress: progress)
	}

	/// `up` of a registered project in `.app` mode: `caked compose up --name`.
	static func upWithCaked(name: String, services: [String], waitIPTimeout: Int, runMode: Utils.RunMode, executable: URL? = nil, progress: ProgressCallback? = nil) async throws -> ComposeReplyUp {
		try await runCompose("up", ["--name=\(name)", "--wait-ip-timeout=\(waitIPTimeout)"], services: services, runMode: runMode, executable: executable, progress: progress)
	}

	/// `down` in `.app` mode: `caked compose down`.
	static func downWithCaked(name: String, services: [String], force: Bool, runMode: Utils.RunMode, executable: URL? = nil) async throws -> ComposeReplyDown {
		var options = ["--name=\(name)"]

		if force {
			options.append("--force")
		}

		return try await runCompose("down", options, services: services, runMode: runMode, executable: executable)
	}

	/// `rm` in `.app` mode: `caked compose rm`, which also updates the registry.
	static func rmWithCaked(name: String, services: [String], stop: Bool, force: Bool, runMode: Utils.RunMode, executable: URL? = nil) async throws -> ComposeReplyDelete {
		var options = ["--name=\(name)"]

		if stop {
			options.append("--stop")
		}

		if force {
			options.append("--force")
		}

		return try await runCompose("rm", options, services: services, runMode: runMode, executable: executable)
	}

	/// The services whose VM this app runs itself: one started from its window. Only the project's own VMs, not
	/// one that has since taken the name of one.
	static func servicesRunByTheApp(_ status: ComposeFileDatabase.ComposeFileStatus, services: [String], runMode: Utils.RunMode) -> [String] {
		let storage = StorageLocation(runMode: runMode)

		return status.composeFile.services.keys.filter { service in
			guard services.isEmpty || services.contains(service),
				let location = try? storage.find("compose-\(status.composeFile.name)-\(service)"),
				location.status == .running(.caker),
				let config = try? location.config()
			else {
				return false
			}

			return status.installed[service]?.instanceIdentifier == config.instanceID
		}.sorted()
	}

	/// `caked` refuses to stop a VM the app runs itself, so the app stops those before it hands the rest to
	/// `caked`. Nil when it runs none.
	private static func stopServicesRunByTheApp(_ status: ComposeFileDatabase.ComposeFileStatus, services: [String], force: Bool, runMode: Utils.RunMode) -> ComposeReplyDown? {
		let own = servicesRunByTheApp(status, services: services, runMode: runMode)

		// An empty list would mean every service
		return own.isEmpty ? nil : self.down(compose: status, services: own, force: force, runMode: runMode)
	}

	/// Runs `caked compose <command>` as a child process. Its result comes back in a file.
	private static func runCompose<Reply: Decodable>(_ command: String, _ options: [String], services: [String], runMode: Utils.RunMode, executable: URL?, progress: ProgressCallback? = nil) async throws -> Reply {
		let replyFile = try Home(runMode: runMode).temporaryDirectory.appendingPathComponent("compose-\(UUID().uuidString).reply.json")

		defer {
			try? FileManager.default.removeItem(at: replyFile)
		}

		var arguments = ["compose", command] + options + [
			"--log-level=\(Logger.LoggingLevel().rawValue)",
			"--reply-file=\(replyFile.path(percentEncoded: false))",
		]

		if runMode == .system {
			arguments.append("--system")
		}

		var follower: Task<Void, Never>? = nil
		var progressFile: URL? = nil

		if let progress {
			let file = replyFile.deletingPathExtension().appendingPathExtension("progress")

			// Only the user can read it, like the definition.
			if FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600]) {
				progressFile = file
				follower = Task.detached { await follow(file, progress: progress) }
				arguments.append("--progress-file=\(file.path(percentEncoded: false))")
			}
		}

		defer {
			follower?.cancel()

			if let progressFile {
				try? FileManager.default.removeItem(at: progressFile)
			}
		}

		if services.isEmpty == false {
			arguments.append("--")
			arguments.append(contentsOf: services)
		}

		// Cancelling `up` is asking the child to, then waiting for it to have undone what it did
		let cancelFile = replyFile.deletingPathExtension().appendingPathExtension("cancel")

		if command == "up" {
			arguments.insert("--cancel-file=\(cancelFile.path(percentEncoded: false))", at: 2)
		}

		defer {
			try? FileManager.default.removeItem(at: cancelFile)
		}

		var launchError: Error? = nil

		do {
			try await withTaskCancellationHandler {
				try await run(executable ?? Bundle.main.caked(), command: command, arguments: arguments, runMode: runMode)
			} onCancel: {
				if command == "up" {
					_ = FileManager.default.createFile(atPath: cancelFile.path(percentEncoded: false), contents: nil)
				}
			}
		} catch {
			launchError = error
		}

		// The child has exited: let the last lines be read before the result is shown.
		follower?.cancel()
		await follower?.value

		// A reply is the result even when `caked` then exited with an error: it says why.
		if let data = try? Data(contentsOf: replyFile), let reply = try? JSONDecoder().decode(Reply.self, from: data) {
			return reply
		}

		throw launchError ?? ServiceError(String(format: String(localized: "caked compose %@ ended without a reply"), command))
	}

	/// Reports the `ComposeProgress` lines the child appends to `file`, until cancelled; then what is left.
	private static func follow(_ file: URL, progress: ProgressCallback) async {
		guard let handle = try? FileHandle(forReadingFrom: file) else {
			return
		}

		defer {
			try? handle.close()
		}

		var buffer = Data()
		var last = false

		while last == false {
			last = Task.isCancelled

			if last == false {
				try? await Task.sleep(for: .milliseconds(200))
			}

			if let data = try? handle.readToEnd() {
				buffer.append(data)
			}

			while let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
				if let value = try? JSONDecoder().decode(ComposeProgress.self, from: buffer[buffer.startIndex..<end]) {
					progress(value)
				}

				buffer = Data(buffer[buffer.index(after: end)...])
			}
		}
	}

	/// Waits for `executable` to exit; its output goes to the app's own.
	private static func run(_ executable: URL, command: String, arguments: [String], runMode: Utils.RunMode) async throws {
		if Bundle.mustUseUnixTask {
			try await Bundle.runExecutableWithUnixTask(executable, with: arguments, standardInput: FileHandle.nullDevice, standardOutput: FileHandle.standardOutput, standardError: FileHandle.standardError)

			return
		}

		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			do {
				try Bundle.runExecutable(executable, with: arguments, standardInput: FileHandle.nullDevice, runMode: runMode) { error in
					if let error {
						// Not `error` itself: the description `runExecutable` puts in it isn't a string.
						continuation.resume(throwing: ServiceError(String(format: String(localized: "caked compose %@ exited with status %ld"), command, (error as NSError).code)))
					} else {
						continuation.resume()
					}
				}
			} catch {
				continuation.resume(throwing: error)
			}
		}
	}

	/// Starts an already-registered compose project by name (sidebar/menu-bar "Start" action, and
	/// the moral equivalent of `compose up -n <name>`), without loading a compose file on disk.
	///
	/// This path intentionally keeps the stored project definition (`replaceDefinition = false`) and
	/// only requests "start what is already registered under this name".
	public static func up(client: CakedServiceClient?, name: String, services: [String] = [], waitIPTimeout: Int = 180, runMode: Utils.RunMode, progress: ProgressCallback? = nil) async throws -> ComposeReplyUp {
		guard let client else {
			return try await upWithCaked(name: name, services: services, waitIPTimeout: waitIPTimeout, runMode: runMode, progress: progress)
		}

		return try await up(
			client: client,
			request: .with {
				$0.appName = name
				$0.waitIptimeout = Int32(waitIPTimeout)
				$0.services = services
				$0.replaceDefinition = false
			}, progress: progress)
	}

	/// Stops a registered project's services (all, or just `services`) in reverse `depends_on` order.
	public static func down(client: CakedServiceClient?, name: String, services: [String] = [], force: Bool = false, runMode: Utils.RunMode) throws -> ComposeReplyDown {
		guard let client else {
			let database = try Home(runMode: runMode).composeFileDatabase()

			guard let status = database.get(name) else {
				return ComposeReplyDown(name: name, success: false, reason: String(format: String(localized: "compose %@ not found"), name))
			}

			if let reply = stopServicesRunByTheApp(status, services: services, force: force, runMode: runMode), reply.success == false {
				return reply
			}

			return try Task.sync {
				try await downWithCaked(name: name, services: services, force: force, runMode: runMode)
			}
		}

		return try ComposeReplyDown(
			client.compose(.with {
				$0.down = .with {
					$0.name = name
					$0.services = services
					$0.force = force
				}
			}).response.wait().compose.down)
	}

	/// Per-service status for one registered project — used to populate a detail pane.
	public static func ps(client: CakedServiceClient?, name: String, services: [String] = [], runMode: Utils.RunMode) throws -> ComposeReplyPs {
		guard let client else {
			let database = try Home(runMode: runMode).composeFileDatabase()

			guard let status = database.get(name) else {
				return ComposeReplyPs(name: name, services: [], success: false, reason: String(format: String(localized: "compose %@ not found"), name))
			}

			return self.ps(compose: status.composeFile, services: services, runMode: runMode)
		}

		return try ComposeReplyPs(
			client.compose(.with {
				$0.ps = .with {
					$0.name = name
					$0.services = services
				}
			}).response.wait().compose.ps)
	}

	/// Stops (if `stop`) and deletes a registered project's services, then unregisters it once
	/// nothing tracked remains installed.
	public static func rm(client: CakedServiceClient?, name: String, services: [String] = [], stop: Bool = false, force: Bool = false, runMode: Utils.RunMode) throws -> ComposeReplyDelete {
		guard let client else {
			let database = try Home(runMode: runMode).composeFileDatabase()

			guard let status = database.get(name) else {
				return ComposeReplyDelete(name: name, success: false, reason: String(format: String(localized: "compose %@ not found"), name))
			}

			if stop, let reply = stopServicesRunByTheApp(status, services: services, force: force, runMode: runMode), reply.success == false {
				return ComposeReplyDelete(name: name, success: false, reason: reply.reason)
			}

			return try Task.sync {
				try await rmWithCaked(name: name, services: services, stop: stop, force: force, runMode: runMode)
			}
		}

		return try ComposeReplyDelete(
			client.compose(.with {
				$0.delete = .with {
					$0.name = name
					$0.services = services
					$0.force = force
					$0.stop = stop
				}
			}).response.wait().compose.delete)
	}
}
