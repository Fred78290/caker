//
//  Compose.swift
//  caked
//
//  Created by Frederic BOLTZ on 22/06/2026.
//

import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib

// MARK: - Parent command

struct Compose: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "compose",
		abstract: String(localized: "Manage VMs from a compose.yml file"),
		discussion: String(localized: "Reads compose.yml (or docker-compose.yml) and manages VMs as services."),
		subcommands: [ComposeUp.self, ComposeDown.self, ComposePs.self, ComposeRm.self, ComposeEdit.self, ComposeInit.self, ComposeLibraryCommand.self]
	)
}

/// Where Caker.app reads the result of a `compose` command it runs as a child process: stdout carries more than that.
struct ComposeReplyFileOptions: ParsableArguments {
	@Option(name: .customLong("reply-file"), help: ArgumentHelp(visibility: .private))
	var replyFile: String? = nil

	func write(_ reply: some Encodable) throws {
		if let replyFile {
			try JSONEncoder().encode(reply).write(to: URL(fileURLWithPath: replyFile), options: .atomic)
		}
	}
}

// MARK: - Up

struct ComposeUp: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "up",
		abstract: String(localized: "Create and start services"),
		discussion: String(localized: "Starts services defined in compose.yml in depends_on order. Creates VMs that do not yet exist.")
	)

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@OptionGroup(title: String(localized: "Compose options"))
	var compose: ComposeOptions

	@Option(
		help: ArgumentHelp(String(localized: "Max time to wait for IP"), valueName: "seconds"))
	var waitIPTimeout: Int = CakedLib.ComposeHandler.defaultTimeout

	@OptionGroup
	var replyTo: ComposeReplyFileOptions

	/// Where Caker.app follows what `up` is doing: one `ComposeProgress` in JSON per line.
	@Option(name: .customLong("progress-file"), help: ArgumentHelp(visibility: .private))
	var progressFile: String? = nil

	/// Caker.app creates this file to cancel `up`: in the sandbox it can't signal the process.
	@Option(name: .customLong("cancel-file"), help: ArgumentHelp(visibility: .private))
	var cancelFile: String? = nil

	mutating func validate() throws {
		Logger.setLevel(common.logLevel)
	}

	/// `up` in a task that Ctrl-C and the cancel file cancel, which undoes what it did.
	private func cancellableUp() async throws -> ComposeReplyUp {
		let up = Task { try await self.up() }
		let interrupt = Root.cancelOnInterrupt { up.cancel() }
		let watcher = Task {
			guard let cancelFile else {
				return
			}

			while Task.isCancelled == false {
				if FileManager.default.fileExists(atPath: cancelFile) {
					up.cancel()
					return
				}

				try? await Task.sleep(for: .milliseconds(200))
			}
		}

		defer {
			watcher.cancel()
			interrupt.cancel()
		}

		return try await up.value
	}

	private func progressHandler() throws -> ProgressObserver.BuildProgressHandler {
		guard let progressFile else {
			return ProgressObserver.progressHandler
		}

		let file = try FileHandle(forWritingTo: URL(fileURLWithPath: progressFile))
		let reporter = ComposeProgressReporter { progress in
			if let data = try? JSONEncoder().encode(progress) {
				try? file.write(contentsOf: data + Data("\n".utf8))
			}
		}

		return { value in
			ProgressObserver.progressHandler(value)
			reporter.report(value)
		}
	}

	func run() async throws {
		do {
			let reply = try await cancellableUp()

			try replyTo.write(reply)
			Logger.appendNewLine(self.common.format.render(reply))
		} catch {
			try? replyTo.write(ComposeReplyUp(name: self.compose.name ?? String.empty, success: false, reason: error.reason))

			throw error
		}
	}

	private func up() async throws -> ComposeReplyUp {
		let composeFileDatabase = try Home(runMode: common.runMode).composeFileDatabase()
		let progressHandler = try progressHandler()

		if let name = self.compose.name {
			return try await CakedLib.ComposeHandler.up(
				database: composeFileDatabase,
				name: name,
				services: self.compose.services,
				waitIPTimeout: waitIPTimeout,
				runMode: common.runMode,
				progressHandler: progressHandler
			)
		}

		let compose = try loadCompose()

		guard compose.name.isEmpty == false else {
			throw ServiceError(String(localized: "compose name must not be empty"))
		}

		// The file on disk is the user's own definition, so it replaces whatever is registered under
		// its name — that is what lets `up` build a service added to the file since the last run.
		return try await CakedLib.ComposeHandler.up(
			database: composeFileDatabase,
			compose: compose,
			replaceDefinition: true,
			services: self.compose.services,
			waitIPTimeout: waitIPTimeout,
			runMode: common.runMode,
			progressHandler: progressHandler
		)
	}

	private func loadCompose() throws -> ComposeFile {
		// A VM already built is only started, so the key file it was built with may be gone
		let isBuilt = { (project: String, service: String) in CakedLib.ComposeHandler.isBuilt(service: service, of: project, runMode: self.common.runMode) }

		if let path = self.compose.file { return try ComposeFile.load(fromFile: path, isBuilt: isBuilt) }
		return try ComposeFile.load(isBuilt: isBuilt)
	}
}

// MARK: - Down

struct ComposeDown: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "down",
		abstract: String(localized: "Stop services"),
		discussion: String(localized: "Stops services in reverse depends_on order.")
	)

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@OptionGroup(title: String(localized: "Compose options"))
	var compose: ComposeOptions

	@Flag(
		name: [.customLong("force")],
		help: ArgumentHelp(String(localized: "Force stop without graceful shutdown")))
	var force: Bool = false

	@OptionGroup
	var replyTo: ComposeReplyFileOptions

	mutating func validate() throws {
		Logger.setLevel(common.logLevel)
	}

	func run() throws {
		do {
			let composeFileDatabase = try Home(runMode: common.runMode).composeFileDatabase()
			let appName = try appName()

			guard let compose = composeFileDatabase.get(appName) else {
				throw ServiceError(String(localized: "Composition is not registered"))
			}

			let reply = CakedLib.ComposeHandler.down(compose: compose, services: self.compose.services, force: force, runMode: common.runMode)

			try replyTo.write(reply)
			Logger.appendNewLine(self.common.format.render(reply))
		} catch {
			try? replyTo.write(ComposeReplyDown(name: self.compose.name ?? String.empty, success: false, reason: error.reason))

			throw error
		}
	}

	private func appName() throws -> String {
		if let name = self.compose.name { return name }
		return try loadCompose().name
	}

	private func loadCompose() throws -> ComposeFile {
		if let path = self.compose.file { return try ComposeFile.load(fromFile: path) }
		return try ComposeFile.load()
	}
}

// MARK: - Ps

struct ComposePs: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "ps",
		abstract: String(localized: "List service status"),
		discussion: String(localized: "Shows which services defined in compose.yml are provisioned on this host.")
	)

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@OptionGroup(title: String(localized: "Compose options"))
	var compose: ComposeOptions

	mutating func validate() throws {
		Logger.setLevel(common.logLevel)
	}

	func run() throws {
		let composeDatabase = try Home(runMode: common.runMode).composeFileDatabase()
		
		if let appName = self.compose.name {
			guard let compose = composeDatabase.get(appName) else {
				throw ServiceError(String(localized: "Composition is not registered"))
			}

			Logger.appendNewLine(self.common.format.render(CakedLib.ComposeHandler.ps(compose: compose.composeFile, services: self.compose.services, runMode: common.runMode)))
		} else {
			let compose = try loadCompose()

			guard composeDatabase.get(compose.name) != nil else {
				throw ServiceError(String(localized: "Composition is not registered"))
			}

			Logger.appendNewLine(self.common.format.render(CakedLib.ComposeHandler.ps(compose: compose, services: self.compose.services, runMode: common.runMode)))
		}
	}

	private func loadCompose() throws -> ComposeFile {
		if let path = self.compose.file { return try ComposeFile.load(fromFile: path) }
		return try ComposeFile.load()
	}
}

// MARK: - Rm

struct ComposeRm: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "rm",
		abstract: String(localized: "Remove stopped services"),
		discussion: String(localized: "Deletes VMs for services defined in compose.yml, in reverse depends_on order. Use --stop to stop running services first.")
	)

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@OptionGroup(title: String(localized: "Compose options"))
	var compose: ComposeOptions

	@Flag(
		name: [.customLong("stop")],
		help: ArgumentHelp(String(localized: "Stop running services before removing")))
	var stop: Bool = false

	@Flag(
		name: [.customLong("force")],
		help: ArgumentHelp(String(localized: "Force stop without graceful shutdown")))
	var force: Bool = false

	@OptionGroup
	var replyTo: ComposeReplyFileOptions

	mutating func validate() throws {
		Logger.setLevel(common.logLevel)
	}

	func run() throws {
		do {
			let composeFileDatabase = try Home(runMode: common.runMode).composeFileDatabase()
			let appName = try appName()

			guard var compose = composeFileDatabase.get(appName) else {
				throw ServiceError(String(localized: "Composition is not registered"))
			}

			let reply = CakedLib.ComposeHandler.rm(compose: &compose, services: self.compose.services, stop: stop, force: force, runMode: common.runMode)

			// Persist partial deletions even on failure. If all tracked services are gone,
			// remove the app entry; otherwise update it with the remaining installed set.
			if compose.installed.isEmpty {
				try composeFileDatabase.remove(appName)
			} else {
				try composeFileDatabase.upsert(appName, compose)
			}

			try replyTo.write(reply)
			Logger.appendNewLine(self.common.format.render(reply))
		} catch {
			try? replyTo.write(ComposeReplyDelete(name: self.compose.name ?? String.empty, success: false, reason: error.reason))

			throw error
		}
	}

	private func appName() throws -> String {
		if let name = self.compose.name { return name }
		return try loadCompose().name
	}

	private func loadCompose() throws -> ComposeFile {
		if let path = self.compose.file { return try ComposeFile.load(fromFile: path) }
		return try ComposeFile.load()
	}
}

// MARK: - Edit

struct ComposeEdit: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "edit",
		abstract: String(localized: "Edit a registered compose project"),
		discussion: String(localized: "Rebuilds the project's definition from the registry (compose.json), opens it in $VISUAL/$EDITOR and applies it with `compose up` when it changed. With --output the definition is only written to a file. The original compose.yml and its comments are not kept by the registry.")
	)

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@Option(
		name: [.customLong("output"), .customShort("o")],
		help: ArgumentHelp(String(localized: "Write the definition to this file instead of editing it"), valueName: "path"))
	var output: String? = nil

	@Option(
		help: ArgumentHelp(String(localized: "Max time to wait for IP"), valueName: "seconds"))
	var waitIPTimeout: Int = 180

	@Argument(help: ArgumentHelp(String(localized: "Name of the registered compose project"), valueName: "name"))
	var name: String

	mutating func validate() throws {
		Logger.setLevel(common.logLevel)
	}

	func run() async throws {
		let composeFileDatabase = try Home(runMode: common.runMode).composeFileDatabase()

		guard let status = composeFileDatabase.get(name) else {
			throw ServiceError(String(format: String(localized: "compose %@ not found"), name))
		}

		let yaml = try ComposeFile.editableYAML(for: status.composeFile)

		if let output {
			try yaml.write(toFile: output.expandingTildeInPath, atomically: true, encoding: .utf8)
			Logger.appendNewLine(String(format: String(localized: "Created %@"), output))
			return
		}

		guard let edited = try ComposeFile.editInEditor(yaml) else {
			Logger.appendNewLine(String(localized: "No changes"))
			return
		}

		let compose: ComposeFile

		do {
			compose = try ComposeFile.decodeEdited(edited.text, expectedName: name)
		} catch {
			throw ServiceError(String(format: String(localized: "%@\nYour edit was kept in %@"), error.reason, edited.file.path))
		}

		try? FileManager.default.removeItem(at: edited.file)

		let reply = try await CakedLib.ComposeHandler.up(
			database: composeFileDatabase,
			compose: compose,
			replaceDefinition: true,
			services: [],
			waitIPTimeout: waitIPTimeout,
			runMode: common.runMode
		)
		Logger.appendNewLine(self.common.format.render(reply))
	}
}

// MARK: - Init

struct ComposeInit: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "init",
		abstract: String(localized: "Create a compose.yml template"),
		discussion: String(localized: "Writes a commented compose.yml with example services. Edit it then run `caked compose up`.")
	)

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@Flag(
		name: [.customLong("force"), .customShort("f")],
		help: ArgumentHelp(String(localized: "Overwrite an existing compose.yml")))
	var force: Bool = false

	mutating func validate() throws {
		Logger.setLevel(common.logLevel)
	}

	func run() throws {
		let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
		let dest = cwd.appendingPathComponent(ComposeFile.filename)

		if FileManager.default.fileExists(atPath: dest.path(percentEncoded: false)) && !force {
			throw ValidationError(String(format: String(localized: "%@ already exists — use --force to overwrite."), ComposeFile.filename))
		}

		try ComposeFile.template.write(to: dest, atomically: true, encoding: .utf8)
		Logger.appendNewLine(String(format: String(localized: "Created %@"), dest.path(percentEncoded: false)))
		Logger.appendNewLine(String(localized: "Edit compose.yml then run `caked compose up` to start your services."))
	}
}
