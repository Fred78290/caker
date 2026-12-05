//
//  RemoteServerCredentials.swift
//  CakedLib
//
//  The client certificate a remote caked service is reached with (`caked auth create`, imported from the files or from the
//  `.cakerauth` bundle in iCloud). One set per service address, so each remote service can have its own certificate; a service
//  without one is reached with the certificate of this Mac's own `certs` folder, as before.
//
import Foundation
import GRPCLib

public enum RemoteServerCredentials {
	/// The folder of the credentials of the service at `serviceURL`: `<cake home>/remote-credentials/<host>-<port>`.
	public static func directory(for serviceURL: URL, home: URL) -> URL {
		home.appendingPathComponent("remote-credentials", isDirectory: true).appendingPathComponent(key(for: serviceURL), isDirectory: true)
	}

	public static func directory(for serviceURL: URL, runMode: Utils.RunMode) throws -> URL {
		directory(for: serviceURL, home: try Utils.getHome(runMode: runMode))
	}

	/// `<host>-<port>`, safe as a folder name (the host is lowercased, anything but letters, digits, `.`, `-` becomes `_`).
	public static func key(for serviceURL: URL) -> String {
		let host = (serviceURL.host(percentEncoded: false) ?? "localhost").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
		let port = serviceURL.port ?? Caked.defaultServicePort
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
		let safe = String(host.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })

		return "\(safe)-\(port)"
	}

	/// Where the credentials of this service are, nil when none were saved.
	public static func location(for serviceURL: URL, home: URL) -> ClientCertificatesLocation? {
		let location = ClientCertificatesLocation(certHome: directory(for: serviceURL, home: home))

		return location.exists() ? location : nil
	}

	public static func location(for serviceURL: URL, runMode: Utils.RunMode) -> ClientCertificatesLocation? {
		guard let home = try? Utils.getHome(runMode: runMode) else {
			return nil
		}

		return location(for: serviceURL, home: home)
	}

	/// Saves the files for this service (mode 0600 in a 0700 folder), replacing what was there. The key is never logged.
	public static func save(_ contents: ClientAuthBundle.Contents, for serviceURL: URL, home: URL) throws {
		let directory = directory(for: serviceURL, home: home)
		let location = ClientCertificatesLocation(certHome: directory)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

		for (url, text) in [(location.caCertURL, contents.caCertificatePEM), (location.clientCertURL, contents.clientCertificatePEM), (location.clientKeyURL, contents.clientKeyPEM)] {
			try Data(text.utf8).write(to: url, options: .atomic)
			try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
		}
	}

	public static func save(_ contents: ClientAuthBundle.Contents, for serviceURL: URL, runMode: Utils.RunMode) throws {
		try save(contents, for: serviceURL, home: try Utils.getHome(runMode: runMode))
	}

	/// The saved certificate of this service, as text (to show its name and validity), nil when none was saved.
	public static func credentials(for serviceURL: URL, home: URL) -> ClientCredentials? {
		guard let location = location(for: serviceURL, home: home), let certificate = try? String(contentsOf: location.clientCertURL, encoding: .utf8) else {
			return nil
		}

		let ca = try? String(contentsOf: location.caCertURL, encoding: .utf8)
		let key = try? String(contentsOf: location.clientKeyURL, encoding: .utf8)

		return ClientCredentials(caCertificatePEM: ca, clientCertificatePEM: certificate, clientKeyPEM: key)
	}

	public static func credentials(for serviceURL: URL, runMode: Utils.RunMode) -> ClientCredentials? {
		guard let home = try? Utils.getHome(runMode: runMode) else {
			return nil
		}

		return credentials(for: serviceURL, home: home)
	}

	/// Forgets the credentials of this service.
	public static func remove(for serviceURL: URL, home: URL) {
		try? FileManager.default.removeItem(at: directory(for: serviceURL, home: home))
	}

	public static func remove(for serviceURL: URL, runMode: Utils.RunMode) {
		guard let home = try? Utils.getHome(runMode: runMode) else {
			return
		}

		remove(for: serviceURL, home: home)
	}
}

/// A `<name>.cakerauth` bundle `caked auth create` left in iCloud, as the Mac lists it before the user picks one.
public struct AuthBundleFile: Identifiable, Equatable, Sendable {
	public let url: URL
	/// The header, readable without the pairing code. Nil while the file is only a placeholder of iCloud, or unreadable.
	public let header: ClientAuthBundle?
	/// Whether the file's content is on this Mac (iCloud lists a file it hasn't downloaded yet by a placeholder).
	public let isDownloaded: Bool

	public init(url: URL, header: ClientAuthBundle?, isDownloaded: Bool) {
		self.url = url
		self.header = header
		self.isDownloaded = isDownloaded
	}

	/// A `.cakerauth` file picked by hand, read from `url`. Throws when it isn't a bundle.
	public init(contentsOf url: URL) throws {
		self.init(url: url, header: try ClientAuthBundle.decode(Data(contentsOf: url)), isDownloaded: true)
	}

	public var id: String { url.path(percentEncoded: false) }

	public var name: String {
		header?.name ?? String(url.lastPathComponent.drop { $0 == "." }.dropLast(ClientAuthBundle.fileExtension.count + 1 + (isDownloaded ? 0 : ".icloud".count)))
	}

	public var isEncrypted: Bool { header?.encryption != nil }
	public var expiresAt: Date? { header?.expiresAt }
	public var service: ClientAuthBundle.ServiceHint? { header?.service }

	/// How well the bundle fits the service at `host`: 1 when the host is the one the bundle was made for.
	public func relevance(host: String?) -> Int {
		guard let host, let hint = service?.host else {
			return 0
		}

		return hint.caseInsensitiveCompare(host.trimmingCharacters(in: CharacterSet(charactersIn: "."))) == .orderedSame ? 1 : 0
	}
}

public enum AuthBundleLibrary {
	/// Where `caked auth create` leaves the bundles on this Mac (the app's iCloud container, else iCloud Drive/Caker), nil when
	/// iCloud isn't available. Creates nothing.
	public static func directory(override: String? = nil) -> URL? {
		try? ICloudAuthLocation.resolve(override: override, create: false).directory
	}

	/// Every folder a bundle may be waiting in: the app's iCloud container and `iCloud Drive/Caker` (a `caked` without the iCloud
	/// entitlement writes to the second, a signed one to the first), or only the directory given or named by the environment. Only
	/// the ones that exist; empty when iCloud isn't available.
	public static func directories(override: String? = nil) -> [URL] {
		if let first = directory(override: override), override != nil || ProcessInfo.processInfo.environment[ICloudAuthLocation.environmentOverride]?.isEmpty == false {
			return [first]
		}

		let fileManager = FileManager.default
		var candidates: [URL] = []

		if let container = fileManager.url(forUbiquityContainerIdentifier: ICloudAuthLocation.containerIdentifier) {
			candidates.append(container.appending(path: "Documents/Auth", directoryHint: .isDirectory))
		}

		candidates.append(fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Caker", directoryHint: .isDirectory))

		return candidates.filter {
			var isDirectory: ObjCBool = false

			return fileManager.fileExists(atPath: $0.path(percentEncoded: false), isDirectory: &isDirectory) && isDirectory.boolValue
		}
	}

	/// The bundles of several folders, newest first.
	public static func list(in directories: [URL]) -> [AuthBundleFile] {
		directories.flatMap { list(in: $0) }.sorted { ($0.header?.createdAt ?? .distantPast) > ($1.header?.createdAt ?? .distantPast) }
	}

	/// The bundles of `directory`, newest first. A file iCloud hasn't downloaded yet is listed (its download is started) with no
	/// header, so the user sees it arriving.
	public static func list(in directory: URL) -> [AuthBundleFile] {
		let fileManager = FileManager.default
		let names = (try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
		let suffix = ".\(ClientAuthBundle.fileExtension)"
		var files: [AuthBundleFile] = []

		for name in names.sorted() {
			let url = directory.appending(path: name, directoryHint: .notDirectory)

			if name.hasSuffix(suffix), name.hasPrefix(".") == false {
				let header = (try? Data(contentsOf: url)).flatMap { try? ClientAuthBundle.decode($0) }

				files.append(AuthBundleFile(url: url, header: header, isDownloaded: true))
			} else if name.hasPrefix("."), name.hasSuffix(suffix + ".icloud") {
				let real = directory.appending(path: String(name.dropFirst().dropLast(".icloud".count)), directoryHint: .notDirectory)

				try? fileManager.startDownloadingUbiquitousItem(at: real)
				files.append(AuthBundleFile(url: url, header: nil, isDownloaded: false))
			}
		}

		return files.sorted { ($0.header?.createdAt ?? .distantPast) > ($1.header?.createdAt ?? .distantPast) }
	}

	/// Opens a bundle with its pairing code (nil for an unencrypted one).
	public static func open(_ file: AuthBundleFile, code: String?) throws -> ClientAuthBundle.Contents {
		guard file.isDownloaded else {
			throw ServiceError(String(localized: "The file is still downloading from iCloud. Try again in a moment"))
		}

		return try ClientAuthBundle.decode(Data(contentsOf: file.url)).open(code: code)
	}
}
