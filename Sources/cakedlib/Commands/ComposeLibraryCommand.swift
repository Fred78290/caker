//
//  ComposeLibraryCommand.swift
//  CakedLib
//
//  `compose library` — shared by caked and cakectl (registered under their `compose` command).
//
//  Unlike the rest of `cakectl compose`, it works on the machine the command is typed on and never
//  talks to caked: the library is a set of files in `<CAKE_HOME>` (see `ComposeLibrary`), and `clone`
//  writes a compose.yml into the *caller's* directory, which is where `cakectl compose up` reads it.
//

import ArgumentParser
import CakeAgentLib
import Foundation
import GRPCLib

public struct ComposeLibraryCommand: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "library",
		abstract: String(localized: "Browse and clone ready-to-use compose templates"),
		discussion: String(localized: "A library of compose.yml templates for what developers set up most often (databases, web stacks, a Docker host…). It ships with Caker and `library sync` updates it from the GitHub repository into the cake home. You can also make your own libraries (`library create`) and add, edit or remove templates in them; --library selects one."),
		subcommands: [
			ComposeLibraryList.self, ComposeLibraryShow.self, ComposeLibraryClone.self, ComposeLibrarySync.self,
			ComposeLibraryLibraries.self, ComposeLibraryCreate.self, ComposeLibraryDelete.self,
			ComposeLibraryAdd.self, ComposeLibraryEdit.self, ComposeLibraryRemove.self,
		],
		defaultSubcommand: ComposeLibraryList.self
	)

	public init() {}
}

/// Options every `compose library` subcommand takes.
public struct ComposeLibraryOptions: ParsableArguments {
	@Option(name: [.customLong("log-level")], help: ArgumentHelp(String(localized: "Log level")))
	var logLevel: CakeAgentLib.Logger.LogLevel = .info

	// An option rather than the usual `--text`/`--json` flags: caked's and cakectl's own global
	// options claim those before a shared command can see them.
	@Option(name: [.customLong("format")], help: ArgumentHelp(String(localized: "Output format: text or json"), valueName: "format"))
	var format: Format = .text

	public init() {}

	func apply() {
		Logger.setLevel(self.logLevel)
	}
}

/// One row of `compose library list`.
struct ComposeLibraryEntry: Codable {
	/// Only set by `list --all`, so the usual table keeps its columns.
	let library: String?
	let id: String
	let name: String
	let category: String
	let services: String
	let summary: String

	init(_ template: ComposeLibraryTemplate, library: String? = nil) {
		self.library = library
		self.id = template.id
		self.name = template.name
		self.category = template.category
		self.services = template.serviceNames.joined(separator: ", ")
		self.summary = template.summary
	}
}

// MARK: - List

public struct ComposeLibraryList: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "list",
		abstract: String(localized: "List the templates of the library"),
		discussion: String(localized: "Lists the templates, optionally only those of a category or matching every search word (in the id, name, summary, category or tags).")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@Option(name: [.customLong("category"), .customShort("c")], help: ArgumentHelp(String(localized: "Only the templates of this category"), valueName: "category"))
	var category: String? = nil

	@Option(name: [.customLong("library"), .customShort("l")], help: ArgumentHelp(String(localized: "List a custom library instead of the bundled one"), valueName: "library"))
	var library: String? = nil

	@Flag(name: [.customLong("all"), .customShort("a")], help: ArgumentHelp(String(localized: "List the bundled library and every custom library")))
	var all: Bool = false

	@Argument(help: ArgumentHelp(String(localized: "Words to search for"), valueName: "search"))
	var search: [String] = []

	public init() {}

	public func validate() throws {
		self.options.apply()

		if self.all && self.library != nil {
			throw ValidationError(String(localized: "--all and --library can't be used together"))
		}
	}

	public func run() throws {
		let query = self.search.joined(separator: " ")
		let entries: [ComposeLibraryEntry]

		if self.all {
			entries = ComposeLibrary.reloadIfChanged().search(query, category: self.category).map { ComposeLibraryEntry($0, library: ComposeLibraryCommand.bundledLibraryLabel) }
				+ ComposeUserLibrary.all().flatMap { library in
					library.library.search(query, category: self.category).map { ComposeLibraryEntry($0, library: library.name) }
				}
		} else if let library = self.library {
			entries = try ComposeUserLibrary.named(library).library.search(query, category: self.category).map { ComposeLibraryEntry($0) }
		} else {
			entries = ComposeLibrary.reloadIfChanged().search(query, category: self.category).map { ComposeLibraryEntry($0) }
		}

		if entries.isEmpty {
			Logger.appendNewLine(self.options.format == .json ? self.options.format.renderList([ComposeLibraryEntry]()) : String(localized: "No template matches."))
		} else {
			Logger.appendNewLine(self.options.format.renderList(entries))
		}
	}
}

// MARK: - Show

public struct ComposeLibraryShow: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "show",
		abstract: String(localized: "Print a template"),
		discussion: String(localized: "Prints the compose.yml of a template without writing anything, to read it before cloning it.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@Option(name: [.customLong("library"), .customShort("l")], help: ArgumentHelp(String(localized: "Custom library holding the template"), valueName: "library"))
	var library: String? = nil

	@Argument(help: ArgumentHelp(String(localized: "Id of the template, as listed by `library list`"), valueName: "id"))
	var id: String

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		let template = try ComposeLibraryCommand.template(self.id, library: self.library)

		Logger.appendNewLine(self.options.format == .json ? self.options.format.renderSingle(template) : ((try? template.composeText(projectName: nil)) ?? template.compose))
	}
}

// MARK: - Clone

public struct ComposeLibraryClone: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "clone",
		abstract: String(localized: "Create a compose.yml from a template"),
		discussion: String(localized: "Writes the template as compose.yml in the current directory (or at --output). Edit it, then run `compose up`. With --name the project is renamed, including the compose DNS names its services use to find each other.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@Option(name: [.customLong("name"), .customShort("n")], help: ArgumentHelp(String(localized: "Name of the compose project"), valueName: "name"))
	var name: String? = nil

	@Option(name: [.customLong("output"), .customShort("o")], help: ArgumentHelp(String(localized: "File to write, or directory to write compose.yml into"), valueName: "path"))
	var output: String? = nil

	@Flag(name: [.customLong("force"), .customShort("f")], help: ArgumentHelp(String(localized: "Overwrite an existing file")))
	var force: Bool = false

	@Option(name: [.customLong("library"), .customShort("l")], help: ArgumentHelp(String(localized: "Custom library holding the template"), valueName: "library"))
	var library: String? = nil

	@Argument(help: ArgumentHelp(String(localized: "Id of the template, as listed by `library list`"), valueName: "id"))
	var id: String

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		let template = try ComposeLibraryCommand.template(self.id, library: self.library)
		let destination = ComposeLibrary.destination(output: self.output)

		try ComposeLibrary.clone(template, projectName: self.name, to: destination, force: self.force)

		Logger.appendNewLine(String(format: String(localized: "Created %@"), destination.path(percentEncoded: false)))
		Logger.appendNewLine(String(localized: "Edit it, then run `compose up` to start your services."))
	}
}

// MARK: - Sync

public struct ComposeLibrarySync: AsyncParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "sync",
		abstract: String(localized: "Update the library from the GitHub repository"),
		discussion: String(localized: "Downloads the library published on the main branch of the Caker repository into the cake home, where it replaces the copy bundled with this version. Until the templates are published there, the bundled copy stays in use."),
		aliases: ["update"]
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() async throws {
		let result = try await ComposeLibrary.refreshFromGitHub()

		if self.options.format == .json {
			Logger.appendNewLine(self.options.format.renderSingle(result))
			return
		}

		guard result.changed else {
			Logger.appendNewLine(String(format: String(localized: "The compose library is up to date (%d templates)."), result.templates))
			return
		}

		Logger.appendNewLine(String(format: String(localized: "The compose library was updated (%d templates)."), result.templates))

		for (label, ids) in [(String(localized: "added"), result.added), (String(localized: "updated"), result.updated), (String(localized: "removed"), result.removed)] where ids.isEmpty == false {
			Logger.appendNewLine("  \(label): \(ids.joined(separator: ", "))")
		}
	}
}

extension ComposeLibraryCommand {
	/// How `list --all` names the library that ships with Caker.
	static let bundledLibraryLabel = "bundled"

	/// The template with this id: in `library` when given, else in the bundled library, else in the one
	/// custom library that has it. An error names what is available.
	static func template(_ id: String, library: String? = nil, root: URL? = nil) throws -> ComposeLibraryTemplate {
		if let library {
			return try ComposeUserLibrary.named(library, root: root).template(id: id)
		}

		let bundled = ComposeLibrary.reloadIfChanged()

		if let template = bundled.template(id: id) {
			return template
		}

		let matches = ComposeUserLibrary.all(root: root).compactMap { library in
			library.library.template(id: id).map { (library.name, $0) }
		}

		if matches.count == 1 {
			return matches[0].1
		}

		if matches.count > 1 {
			throw ValidationError(String(format: String(localized: "The template '%@' is in several compose libraries (%@): choose one with --library"), id, matches.map(\.0).joined(separator: ", ")))
		}

		throw ValidationError(String(format: String(localized: "No template '%@' in the compose library. Available: %@"), id, bundled.templates.map(\.id).joined(separator: ", ")))
	}
}

// MARK: - Custom libraries

/// One row of `compose library libraries`.
struct ComposeUserLibraryEntry: Codable {
	let name: String
	let templates: Int
	let path: String

	init(_ library: ComposeUserLibrary) {
		self.name = library.name
		self.templates = library.library.templates.count
		self.path = library.directory.path(percentEncoded: false)
	}
}

public struct ComposeLibraryLibraries: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "libraries",
		abstract: String(localized: "List your custom libraries"),
		discussion: String(localized: "Lists the compose libraries you created with `library create`, with the number of templates each one holds.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		let libraries = ComposeUserLibrary.all().map(ComposeUserLibraryEntry.init)

		if libraries.isEmpty && self.options.format == .text {
			Logger.appendNewLine(String(localized: "No custom compose library. Create one with `compose library create <name>`."))
		} else {
			Logger.appendNewLine(self.options.format.renderList(libraries))
		}
	}
}

public struct ComposeLibraryCreate: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "create",
		abstract: String(localized: "Create a custom library"),
		discussion: String(localized: "Creates an empty compose library in the cake home. Add templates to it with `library add`.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@Argument(help: ArgumentHelp(String(localized: "Name of the library: lowercase letters, digits and hyphens"), valueName: "library"))
	var name: String

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		let library = try ComposeUserLibrary.create(named: self.name)

		Logger.appendNewLine(String(format: String(localized: "Created the compose library '%@' in %@"), library.name, library.directory.path(percentEncoded: false)))
	}
}

public struct ComposeLibraryDelete: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "delete",
		abstract: String(localized: "Delete a custom library"),
		discussion: String(localized: "Deletes a compose library you created. A library that still holds templates is only deleted with --force, which deletes its templates too.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@Flag(name: [.customLong("force"), .customShort("f")], help: ArgumentHelp(String(localized: "Delete the library even when it holds templates")))
	var force: Bool = false

	@Argument(help: ArgumentHelp(String(localized: "Name of the library"), valueName: "library"))
	var name: String

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		try ComposeUserLibrary.delete(named: self.name, force: self.force)

		Logger.appendNewLine(String(format: String(localized: "Deleted the compose library '%@'"), self.name))
	}
}

/// The metadata options of `library add` and `library edit`.
public struct ComposeLibraryMetadataOptions: ParsableArguments {
	@Option(name: [.customLong("id")], help: ArgumentHelp(String(localized: "Id of the template: lowercase letters, digits and hyphens"), valueName: "id"))
	var id: String? = nil

	@Option(name: [.customLong("name")], help: ArgumentHelp(String(localized: "Display name of the template"), valueName: "name"))
	var name: String? = nil

	@Option(name: [.customLong("category"), .customShort("c")], help: ArgumentHelp(String(localized: "Category of the template"), valueName: "category"))
	var category: String? = nil

	@Option(name: [.customLong("summary")], help: ArgumentHelp(String(localized: "One-line description of the template"), valueName: "text"))
	var summary: String? = nil

	@Option(name: [.customLong("tags")], help: ArgumentHelp(String(localized: "Comma-separated search tags"), valueName: "tags"))
	var tags: String? = nil

	public init() {}

	var isEmpty: Bool {
		self.id == nil && self.name == nil && self.category == nil && self.summary == nil && self.tags == nil
	}

	func apply(to template: ComposeLibraryTemplate, compose: String? = nil) -> ComposeLibraryTemplate {
		template.with(
			id: self.id,
			name: self.name,
			category: self.category,
			summary: self.summary,
			tags: self.tags.map { $0.split(separator: ",").map(String.init) },
			compose: compose
		)
	}
}

extension ComposeLibraryCommand {
	/// The text of a compose file given on the command line, or of the compose.yml of the current directory.
	static func composeText(_ path: String?) throws -> String {
		if let path {
			return try String(contentsOfFile: path.expandingTildeInPath, encoding: .utf8)
		}

		let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

		for name in [ComposeFile.filename] + ComposeFile.legacyFilenames {
			let url = directory.appendingPathComponent(name)

			if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
				return try String(contentsOf: url, encoding: .utf8)
			}
		}

		throw ValidationError(String(format: String(localized: "No compose.yml found in %@"), directory.path(percentEncoded: false)))
	}
}

public struct ComposeLibraryAdd: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "add",
		abstract: String(localized: "Add a template to a custom library"),
		discussion: String(localized: "Adds a compose file (the compose.yml of the current directory by default) to a custom library, or copies a template of another library with --from. The id defaults to the project name, the category to Custom; the options set them.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@OptionGroup(title: String(localized: "Template options"))
	var metadata: ComposeLibraryMetadataOptions

	@Option(name: [.customLong("from")], help: ArgumentHelp(String(localized: "Copy this template instead of reading a file"), valueName: "id"))
	var from: String? = nil

	@Option(name: [.customLong("from-library")], help: ArgumentHelp(String(localized: "Custom library holding the --from template"), valueName: "library"))
	var fromLibrary: String? = nil

	@Flag(name: [.customLong("force"), .customShort("f")], help: ArgumentHelp(String(localized: "Replace a template with the same id")))
	var force: Bool = false

	@Argument(help: ArgumentHelp(String(localized: "Name of the custom library"), valueName: "library"))
	var library: String

	@Argument(help: ArgumentHelp(String(localized: "Compose file to add"), valueName: "file"))
	var file: String? = nil

	public init() {}

	public func validate() throws {
		self.options.apply()

		if self.from != nil && self.file != nil {
			throw ValidationError(String(localized: "Give either a file or --from, not both"))
		}

		if self.fromLibrary != nil && self.from == nil {
			throw ValidationError(String(localized: "--from-library needs --from"))
		}
	}

	public func run() throws {
		let library = try ComposeUserLibrary.named(self.library)
		let source: ComposeLibraryTemplate

		if let from = self.from {
			source = try ComposeLibraryCommand.template(from, library: self.fromLibrary)
		} else {
			source = try ComposeLibraryTemplate.fromComposeText(try ComposeLibraryCommand.composeText(self.file))
		}

		let template = self.metadata.apply(to: source)

		try library.save(template, overwrite: self.force)

		Logger.appendNewLine(String(format: String(localized: "Added the template '%@' to the compose library '%@'"), template.id, library.name))
	}
}

public struct ComposeLibraryEdit: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "edit",
		abstract: String(localized: "Edit a template of a custom library"),
		discussion: String(localized: "Without options, opens the template file (its `# library-*` metadata lines and its compose text) in $VISUAL/$EDITOR and saves it when it changed. With --file the compose text is replaced by that file; the metadata options change the metadata.")
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@OptionGroup(title: String(localized: "Template options"))
	var metadata: ComposeLibraryMetadataOptions

	@Option(name: [.customLong("file")], help: ArgumentHelp(String(localized: "Replace the compose text with this file"), valueName: "path"))
	var file: String? = nil

	@Argument(help: ArgumentHelp(String(localized: "Name of the custom library"), valueName: "library"))
	var library: String

	@Argument(help: ArgumentHelp(String(localized: "Id of the template"), valueName: "id"))
	var id: String

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		let library = try ComposeUserLibrary.named(self.library)
		let template = try library.template(id: self.id)

		if self.file != nil || self.metadata.isEmpty == false {
			let edited = self.metadata.apply(to: template, compose: try self.file.map { try ComposeLibraryCommand.composeText($0) })

			try library.save(edited, replacing: template.id)
			Logger.appendNewLine(String(format: String(localized: "Saved the template '%@' of the compose library '%@'"), edited.id, library.name))
			return
		}

		guard let edited = try ComposeFile.editInEditor(template.fileText) else {
			Logger.appendNewLine(String(localized: "No changes"))
			return
		}

		do {
			let newTemplate = try ComposeLibraryTemplate.parse(edited.text)

			try library.save(newTemplate, replacing: template.id)
			try? FileManager.default.removeItem(at: edited.file)
			Logger.appendNewLine(String(format: String(localized: "Saved the template '%@' of the compose library '%@'"), newTemplate.id, library.name))
		} catch {
			throw ValidationError(String(format: String(localized: "%@\nYour edit was kept in %@"), error.reason, edited.file.path))
		}
	}
}

public struct ComposeLibraryRemove: ParsableCommand {
	public static let configuration = CommandConfiguration(
		commandName: "remove",
		abstract: String(localized: "Remove a template from a custom library"),
		aliases: ["rm"]
	)

	@OptionGroup(title: String(localized: "Library options"))
	var options: ComposeLibraryOptions

	@Argument(help: ArgumentHelp(String(localized: "Name of the custom library"), valueName: "library"))
	var library: String

	@Argument(help: ArgumentHelp(String(localized: "Id of the template"), valueName: "id"))
	var id: String

	public init() {}

	public func validate() throws {
		self.options.apply()
	}

	public func run() throws {
		let library = try ComposeUserLibrary.named(self.library)

		try library.remove(id: self.id)
		Logger.appendNewLine(String(format: String(localized: "Removed the template '%@' from the compose library '%@'"), self.id.lowercased(), library.name))
	}
}
