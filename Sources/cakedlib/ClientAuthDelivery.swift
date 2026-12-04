//
//  ClientAuthDelivery.swift
//  CakedLib
//
//  `auth create`: puts the new client certificate in iCloud, when it is available (`--no-icloud` opts out), as a `<name>.cakerauth` bundle
//  (see `ClientAuthBundle`) that the iOS app lists and imports, instead of (or besides) the three PEM files. One implementation for `caked auth` and `cakectl auth`.
//
import ArgumentParser
import CakeAgentLib
import Foundation
import GRPCLib

/// Where the `.cakerauth` bundles go: the app's iCloud container when this process may use it, else the iCloud Drive folder.
public struct ICloudAuthLocation: Sendable {
	public enum Kind: String, Codable, Sendable {
		/// `iCloud.com.aldunelabs.caker`, the container the iOS app reads. Needs the iCloud entitlement of a signed `caked`/`cakectl`.
		case container
		/// `iCloud Drive/Caker`, which works without any entitlement: the app reads it through a folder picked once.
		case drive
		/// A directory given with `--icloud-dir` or `CAKER_ICLOUD_AUTH_DIR` (tests, or a folder synced some other way).
		case custom
	}

	public static let containerIdentifier = "iCloud.com.aldunelabs.caker"
	/// Read when `--icloud-dir` is not given: lets a test or a script choose the directory without a flag on every command.
	public static let environmentOverride = "CAKER_ICLOUD_AUTH_DIR"

	public let directory: URL
	public let kind: Kind

	public func bundleURL(name: String) -> URL {
		self.directory.appending(path: "\(name).\(ClientAuthBundle.fileExtension)", directoryHint: .notDirectory)
	}

	/// The folder to write to, created when `create` is true and it doesn't exist. Throws when iCloud is not available.
	public static func resolve(override: String? = nil, create: Bool = true) throws -> ICloudAuthLocation {
		let fileManager = FileManager.default

		if let custom = override ?? ProcessInfo.processInfo.environment[environmentOverride], custom.isEmpty == false {
			let directory = URL(fileURLWithPath: NSString(string: custom).expandingTildeInPath).standardizedFileURL

			if create {
				try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
			}

			return ICloudAuthLocation(directory: directory, kind: .custom)
		}

		if let container = fileManager.url(forUbiquityContainerIdentifier: containerIdentifier) {
			let directory = container.appending(path: "Documents/Auth", directoryHint: .isDirectory)

			if create {
				try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
			}

			return ICloudAuthLocation(directory: directory, kind: .container)
		}

		let drive = fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)

		var isDirectory: ObjCBool = false

		guard fileManager.fileExists(atPath: drive.path(percentEncoded: false), isDirectory: &isDirectory), isDirectory.boolValue else {
			throw ServiceError(String(localized: "iCloud is not available: sign in to iCloud and turn iCloud Drive on in System Settings, or pass --icloud-dir"))
		}

		let directory = drive.appending(path: "Caker", directoryHint: .isDirectory)

		if create {
			try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
		}

		return ICloudAuthLocation(directory: directory, kind: .drive)
	}

	/// Writes through `NSFileCoordinator`. A plain write into the iCloud container is not noticed by the iCloud daemon until
	/// something looks at the folder (Finder opening it), so the upload would not start by itself.
	public static func writeCoordinated(_ data: Data, to url: URL) throws {
		var coordinationError: NSError?
		var writeError: Error?

		NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
			do {
				try data.write(to: target, options: .atomic)
			} catch {
				writeError = error
			}
		}

		if let error = coordinationError ?? writeError {
			throw error
		}
	}

	/// Whether `auth create` can put a bundle in iCloud on this Mac. Creates nothing.
	public static func isAvailable(override: String? = nil) -> Bool {
		(try? resolve(override: override, create: false)) != nil
	}

	/// The first eight hex digits of a `sha256:<hex>` fingerprint, to tell bundles of the same name apart in a file name.
	static func shortFingerprint(_ fingerprint: String) -> String {
		String(fingerprint.split(separator: ":").last?.prefix(8) ?? "")
	}

	/// Where the bundle of a certificate called `name`, issued by the service whose CA is `caFingerprint`, goes. Two services can each
	/// issue a certificate with the same name, and they share the iCloud folder: `<name>.cakerauth` is kept for the first one, the
	/// other gets `<name>-<CA fingerprint>.cakerauth` rather than replacing it (even with `--force`, which is about the same service
	/// issuing the name again). A bundle with no CA in its header, or an unreadable one, is taken to be the same service's.
	public func deliveryURL(name: String, caFingerprint: String?) -> URL {
		let plain = self.bundleURL(name: name)

		guard
			let caFingerprint,
			let data = try? Data(contentsOf: plain),
			let other = (try? ClientAuthBundle.decode(data))?.service?.caFingerprint,
			other != caFingerprint
		else {
			return plain
		}

		return self.bundleURL(name: "\(name)-\(Self.shortFingerprint(caFingerprint))")
	}

	/// The bundles in `directory` that belong to the certificate called `name` whose fingerprint is `fingerprint`: the ones whose
	/// header carries that fingerprint, and, for a bundle without one (or when `fingerprint` is nil), the one whose name is `name`.
	static func bundles(name: String, fingerprint: String?, in directory: URL) -> [URL] {
		let wanted = fingerprint?.lowercased()

		return AuthBundleLibrary.list(in: directory).compactMap { file in
			guard file.isDownloaded, let header = file.header else {
				return nil
			}

			if let known = header.certificateFingerprint, let wanted {
				return known.lowercased() == wanted ? file.url : nil
			}

			// No fingerprint to compare (an old bundle, or the caller doesn't have one): the name decides.
			return header.name == name ? file.url : nil
		}
	}

	/// Deletes the bundle `auth create` left for the certificate `name` (`fingerprint` tells it from another service's certificate of
	/// the same name), when there is one. Never throws: a Mac without iCloud simply has nothing to remove. Returns the file that was removed.
	@discardableResult
	public static func removeBundle(name: String, fingerprint: String? = nil, override: String? = nil) -> URL? {
		guard ClientCertificateStore.isValid(name: name), let location = try? resolve(override: override, create: false) else {
			return nil
		}

		var removed: URL?

		for url in bundles(name: name, fingerprint: fingerprint, in: location.directory) where (try? FileManager.default.removeItem(at: url)) != nil {
			removed = removed ?? url
		}

		return removed
	}

	/// Whether a bundle for the certificate `name` is waiting in the default location.
	public static func hasBundle(name: String, fingerprint: String? = nil, override: String? = nil) -> Bool {
		guard ClientCertificateStore.isValid(name: name), let location = try? resolve(override: override, create: false) else {
			return false
		}

		return bundles(name: name, fingerprint: fingerprint, in: location.directory).isEmpty == false
	}
}

/// The options `auth create` takes to deliver the certificate through iCloud.
public struct ClientAuthDeliveryOptions: ParsableArguments {
	public static let minimumPassphraseLength = 8

	@Flag(name: .customLong("no-icloud"), help: ArgumentHelp(String(localized: "Do not put the certificate in iCloud: write the PEM files only. By default it goes to iCloud, as a bundle the Caker iOS app can import protected by a pairing code, when iCloud is available")))
	public var noICloud: Bool = false

	@Option(name: .customLong("icloud-dir"), help: ArgumentHelp(String(localized: "Directory for the iCloud bundle instead of the iCloud container or iCloud Drive/Caker"), valueName: "directory"))
	public var icloudDirectory: String?

	@Option(name: .customLong("passphrase"), help: ArgumentHelp(String(localized: "Encrypt the iCloud bundle with this pass phrase instead of a generated pairing code"), valueName: "pass phrase"))
	public var passphrase: String?

	@Flag(name: .customLong("no-encryption"), help: ArgumentHelp(String(localized: "Do not encrypt the iCloud bundle: anyone who can read your iCloud files gets the private key")))
	public var noEncryption: Bool = false

	public init() {}

	/// `--icloud-dir`, `--passphrase` and `--no-encryption` only make sense for an iCloud bundle: asking for one means iCloud is wanted,
	/// so it is never silently replaced by PEM files.
	public var asksForICloud: Bool {
		self.icloudDirectory != nil || self.passphrase != nil || self.noEncryption
	}

	/// iCloud is the default delivery: used unless `--no-icloud`, when it is asked for explicitly or when it is available.
	public func delivers(iCloudAvailable: Bool) -> Bool {
		self.noICloud == false && (self.asksForICloud || iCloudAvailable)
	}

	/// Whether the certificate goes to iCloud on this Mac.
	public var deliversToICloud: Bool {
		self.noICloud == false && (self.asksForICloud || ICloudAuthLocation.isAvailable())
	}

	public mutating func validate() throws {
		if self.noICloud, self.asksForICloud {
			throw ValidationError(String(localized: "--icloud-dir, --passphrase and --no-encryption can't be used with --no-icloud"))
		}

		if self.noEncryption && self.passphrase != nil {
			throw ValidationError(String(localized: "--passphrase and --no-encryption can't be used together"))
		}

		if let passphrase = self.passphrase, passphrase.trimmingCharacters(in: .whitespacesAndNewlines).count < Self.minimumPassphraseLength {
			throw ValidationError(String(format: String(localized: "The pass phrase needs at least %lld characters"), Self.minimumPassphraseLength))
		}
	}
}

/// What `auth create` produced: the PEM files, the iCloud bundle, or both.
public struct ClientAuthCreated: Codable, Sendable {
	public struct ICloud: Codable, Sendable {
		public let bundle: String
		public let location: ICloudAuthLocation.Kind
		public let encrypted: Bool
		/// Shown once. Absent when the bundle isn't encrypted or when you chose the pass phrase yourself.
		public let pairingCode: String?
	}

	public let name: String
	public let fingerprint: String
	public let expires: String
	public let files: IssuedClientCertificate.Files?
	public let icloud: ICloud?
}

public enum ClientAuthDelivery {
	/// The directory for the PEM files: the one given, else the current directory unless the certificate goes to iCloud.
	public static func outputDirectory(_ output: String?, options: ClientAuthDeliveryOptions) -> URL? {
		guard let output = output ?? (options.deliversToICloud ? nil : ".") else {
			return nil
		}

		return URL(fileURLWithPath: NSString(string: output).expandingTildeInPath).standardizedFileURL
	}

	/// Refuses, before a certificate is issued, what could not be saved afterwards.
	///
	/// `caCertificatePEM`, when the caller already knows it (`caked`), lets this tell a bundle of another service's from one of this
	/// service's; without it, a bundle that names its CA is left for `deliver` to judge.
	public static func checkCanDeliver(name: String, output: URL?, options: ClientAuthDeliveryOptions, force: Bool, caCertificatePEM: String? = nil) throws {
		try ClientCertificateStore.validate(name: name)

		if let output {
			try IssuedClientCertificate.checkCanWrite(name: name, to: output, force: force)
		}

		if options.deliversToICloud, force == false {
			let location = try ICloudAuthLocation.resolve(override: options.icloudDirectory)
			let plain = location.bundleURL(name: name)
			let existing = (try? Data(contentsOf: plain)).flatMap { try? ClientAuthBundle.decode($0) }
			let ca = caCertificatePEM.flatMap { ClientAuthBundle.fingerprint(ofCertificatePEM: $0) }
			let url = ca == nil && existing?.service?.caFingerprint != nil ? nil : location.deliveryURL(name: name, caFingerprint: ca)

			if let url, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
				throw ServiceError(String(format: String(localized: "%@ already exists, use --force to replace it"), url.path(percentEncoded: false)))
			}
		}
	}

	/// Where a client reaches the service, for the bundle's hint: the host and port of the address `cakectl` used, or this Mac's
	/// name and the default port for a local `caked` (or a unix socket).
	public static func serviceHint(address: String?, caCertificatePEM: String) -> ClientAuthBundle.ServiceHint {
		var host = ProcessInfo.processInfo.hostName
		var port = Caked.defaultServicePort

		if let address, let components = URLComponents(string: address), let remote = components.host, remote.isEmpty == false, ["localhost", "127.0.0.1", "::1"].contains(remote) == false {
			host = remote
			port = components.port ?? port
		} else if let address, let components = URLComponents(string: address), let local = components.port {
			port = local
		}

		return ClientAuthBundle.ServiceHint(host: host, port: port, caFingerprint: ClientAuthBundle.fingerprint(ofCertificatePEM: caCertificatePEM))
	}

	/// Writes what was asked for. The caller deletes the certificate if this throws (its private key would be lost).
	public static func deliver(_ issued: IssuedClientCertificate, output: URL?, options: ClientAuthDeliveryOptions, force: Bool, address: String? = nil) throws -> ClientAuthCreated {
		var icloud: ClientAuthCreated.ICloud?
		var bundleURL: URL?

		if options.deliversToICloud {
			let location = try ICloudAuthLocation.resolve(override: options.icloudDirectory)
			let service = Self.serviceHint(address: address, caCertificatePEM: issued.caCertificatePEM)
			let url = location.deliveryURL(name: issued.record.name, caFingerprint: service.caFingerprint)
			let code = options.noEncryption ? nil : (options.passphrase ?? ClientAuthBundle.generatePairingCode())

			let bundle = try ClientAuthBundle.seal(
				.init(caCertificatePEM: issued.caCertificatePEM, clientCertificatePEM: issued.certificatePEM, clientKeyPEM: issued.privateKeyPEM),
				name: issued.record.name,
				createdAt: issued.record.createdAt,
				expiresAt: issued.record.expiresAt,
				service: service,
				certificateFingerprint: issued.record.fingerprint,
				code: code)

			if force == false, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
				throw ServiceError(String(format: String(localized: "%@ already exists, use --force to replace it"), url.path(percentEncoded: false)))
			}

			try ICloudAuthLocation.writeCoordinated(bundle.encoded(), to: url)

			bundleURL = url
			icloud = .init(bundle: url.path(percentEncoded: false), location: location.kind, encrypted: code != nil, pairingCode: options.passphrase == nil ? code : nil)
		}

		var files: IssuedClientCertificate.Files?

		if let output {
			do {
				files = try issued.write(to: output, force: force)
			} catch {
				// Only the bundle was written and the certificate is about to be deleted: don't leave it in iCloud.
				if let bundleURL {
					try? FileManager.default.removeItem(at: bundleURL)
				}

				throw error
			}
		}

		return ClientAuthCreated(
			name: issued.record.name,
			fingerprint: issued.record.fingerprint,
			expires: issued.record.expiresAt.formatted(date: .numeric, time: .shortened),
			files: files,
			icloud: icloud)
	}
}

extension CakeAgentLib.Format {
	/// `auth create` output when the certificate may have gone to iCloud.
	public func render(_ created: ClientAuthCreated) -> String {
		switch self {
		case .json:
			return self.renderSingle(created)
		case .text:
			var lines: [String] = []

			if let files = created.files {
				lines.append(self.render(files))
			} else {
				lines.append(String(format: String(localized: "Client certificate '%@' created, expires %@"), created.name, created.expires))
				lines.append(String(format: String(localized: "Fingerprint: %@"), created.fingerprint))
			}

			if let icloud = created.icloud {
				let place: String

				switch icloud.location {
				case .container:
					place = String(localized: "iCloud container")
				case .drive:
					place = String(localized: "iCloud Drive")
				case .custom:
					place = String(localized: "folder")
				}

				lines.append("")
				lines.append(String(format: String(localized: "iCloud bundle (%@): %@"), place, icloud.bundle))

				if let code = icloud.pairingCode {
					lines.append(String(format: String(localized: "Pairing code: %@"), code))
					lines.append(String(localized: "Type it in the Caker app when you import the certificate. It is not stored anywhere and can't be shown again."))
				} else if icloud.encrypted {
					lines.append(String(localized: "Encrypted with the pass phrase you gave."))
				} else {
					lines.append(String(localized: "Warning: the bundle is not encrypted, anyone who can read your iCloud files has the private key."))
				}

				lines.append(String(localized: "In the Caker app, edit the server, choose TLS + client certificate and import it from iCloud."))
			}

			return lines.joined(separator: "\n")
		}
	}
}
