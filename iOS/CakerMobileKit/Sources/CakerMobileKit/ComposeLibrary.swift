//
//  ComposeLibrary.swift
//  CakerMobileKit
//
//  The compose templates library (`compose library` on the Mac): the same files, read the same way.
//
import Foundation

public enum ComposeLibraryError: Error, LocalizedError, Equatable {
	case missingField(template: String, field: String)
	case invalidProjectName(String)

	public var errorDescription: String? {
		switch self {
		case .missingField(let template, let field):
			return String(localized: "Compose library template '\(template)' has no '# library-\(field):' line")
		case .invalidProjectName(let name):
			return String(localized: "'\(name)' is not a valid project name: use lowercase letters, digits and hyphens")
		}
	}
}

/// One template: `# library-<key>: value` header lines (id, name, category, summary, tags), then a compose file.
/// Mirrors `CakedLib.ComposeLibraryTemplate`.
public struct ComposeTemplate: Identifiable, Hashable, Sendable {
	public var id: String
	public var name: String
	public var category: String
	public var summary: String
	public var tags: [String]
	/// The compose file, without the header.
	public var compose: String

	public static func parse(_ text: String) throws -> ComposeTemplate {
		let prefix = "# library-"
		var meta: [String: String] = [:]
		var body: [Substring] = []

		for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
			if body.isEmpty, line.hasPrefix(prefix), let colon = line.firstIndex(of: ":") {
				let key = String(line[line.index(line.startIndex, offsetBy: prefix.count)..<colon])

				meta[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
			} else {
				body.append(line)
			}
		}

		for field in ["id", "name", "category", "summary", "tags"] where meta[field] == nil {
			throw ComposeLibraryError.missingField(template: meta["id"] ?? "?", field: field)
		}

		return ComposeTemplate(
			id: meta["id"]!,
			name: meta["name"]!,
			category: meta["category"]!,
			summary: meta["summary"]!,
			tags: meta["tags"]!.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.isEmpty == false },
			compose: body.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
		)
	}

	/// The `name:` of the compose file.
	public var projectName: String {
		Self.projectName(in: compose) ?? id
	}

	public static func projectName(in compose: String) -> String? {
		guard let range = compose.range(of: #"(?m)^name:[ \t]*(\S+)"#, options: .regularExpression) else {
			return nil
		}

		return compose[range].dropFirst("name:".count).trimmingCharacters(in: .whitespaces)
	}

	public static func isValidProjectName(_ name: String) -> Bool {
		name.range(of: #"^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$"#, options: .regularExpression) != nil
	}

	/// The compose file for a project named `newName`: its `name:` and the names the template uses to reach its own
	/// services (`<service>.<project>.` DNS names, `compose-<project>-<service>` VM names), like `compose library clone --name`.
	public func composeText(projectName newName: String?) throws -> String {
		var text = compose

		guard let newName, newName != projectName else {
			return text
		}

		guard Self.isValidProjectName(newName) else {
			throw ComposeLibraryError.invalidProjectName(newName)
		}

		let oldName = projectName

		if let range = text.range(of: #"(?m)^name:[ \t]*.*$"#, options: .regularExpression) {
			text.replaceSubrange(range, with: "name: \(newName)")
		} else {
			text = "name: \(newName)\n" + text
		}

		text = text.replacingOccurrences(of: ".\(oldName).", with: ".\(newName).")
		text = text.replacingOccurrences(of: "compose-\(oldName)-", with: "compose-\(newName)-")

		return text
	}
}

public enum ComposeLibrary {
	/// Reads every `*.yml` template of a folder (the app bundles the Mac's `compose-library` folder). A file that
	/// isn't a template is skipped.
	public static func load(from directory: URL) -> [ComposeTemplate] {
		let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []

		return files
			.filter { $0.pathExtension == "yml" }
			.compactMap { url in
				(try? String(contentsOf: url, encoding: .utf8)).flatMap { try? ComposeTemplate.parse($0) }
			}
			.sorted { ($0.category, $0.name) < ($1.category, $1.name) }
	}
}
