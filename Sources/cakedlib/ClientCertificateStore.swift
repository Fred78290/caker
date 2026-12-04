//
//  ClientCertificateStore.swift
//  Caker
//
//  gRPC client certificates issued by `caked auth create` / `cakectl auth create`.
//
import CakeAgentLib
import Crypto
import Foundation
import GRPCLib
import NIOSSL
import Security
import SwiftASN1
import X509
import _CryptoExtras

/// A client certificate caked issued, as recorded in `certs/clients.json`.
/// The private key is never stored: it is only handed out once, when the certificate is created.
public struct ClientCertificateRecord: Codable, Equatable, Hashable, Identifiable, Sendable {
	public var id: String { self.fingerprint }

	public let name: String
	public let fingerprint: String
	public let serial: String
	public let createdAt: Date
	public let expiresAt: Date

	public init(name: String, fingerprint: String, serial: String, createdAt: Date, expiresAt: Date) {
		self.name = name
		self.fingerprint = fingerprint
		self.serial = serial
		self.createdAt = createdAt
		self.expiresAt = expiresAt
	}

	public func isExpired(at date: Date = Date()) -> Bool {
		self.expiresAt <= date
	}
}

/// A freshly issued client certificate, its private key and the CA that signed it (which is also
/// the CA of caked's server certificate, so the client can verify the server with it).
public struct IssuedClientCertificate: Sendable {
	public let record: ClientCertificateRecord
	public let certificatePEM: String
	public let privateKeyPEM: String
	public let caCertificatePEM: String
}

/// Registry of the gRPC client certificates caked issued with its own CA.
///
/// The registry is a JSON file next to the certificates (`<CAKE_HOME>/certs/clients.json`), written
/// under a file lock because `caked auth` (a local process) and the service (`cakectl auth`) both
/// change it. Readers re-read it when its modification date changes, so a certificate deleted by
/// `caked auth delete` is refused by a running service at the next TLS handshake.
public final class ClientCertificateStore: @unchecked Sendable {
	public static let defaultValidityDays = 365
	public static let maximumValidityDays = 3650
	public static let maximumNameLength = 64

	private struct Registry: Codable {
		var version: Int = 1
		var certificates: [ClientCertificateRecord] = []
	}

	/// What identifies a version of a file for the caches below. The modification date alone isn't
	/// enough: a coarse file system clock (or two writes in the same tick) can give a replaced file the
	/// date the cache already saw. An atomic replacement also changes the file number, and a delete
	/// changes the size.
	private struct FileSignature: Equatable {
		let modified: Date
		let fileNumber: UInt64
		let size: UInt64

		init?(_ url: URL) {
			guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)) else {
				return nil
			}

			self.modified = attributes[.modificationDate] as? Date ?? .distantPast
			self.fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
			self.size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
		}
	}

	public let certificates: CertificatesLocation
	private let lock = NSLock()
	private var cachedSignature: FileSignature? = nil
	private var cachedRecords: [String: ClientCertificateRecord] = [:]
	private var cachedClientSignature: FileSignature? = nil
	private var cachedClientFingerprint: String? = nil

	public var registryURL: URL {
		self.certificates.clientsRegistryURL
	}

	public init(certificates: CertificatesLocation) {
		self.certificates = certificates
	}

	public convenience init(runMode: Utils.RunMode) throws {
		self.init(certificates: try CertificatesLocation.getCertificats(runMode: runMode))
	}

	// MARK: - Queries

	/// Every issued certificate, sorted by name.
	public func list() throws -> [ClientCertificateRecord] {
		try self.withLock {
			try self.readRegistry().certificates.sorted { $0.name < $1.name }
		}
	}

	/// True when `fingerprint` is caked's own client certificate (`certs/client.pem`, used by the local
	/// tools) or an issued certificate that is still registered and not expired.
	public func isAuthorized(fingerprint: String, at date: Date = Date()) -> Bool {
		self.lock.lock()
		defer { self.lock.unlock() }

		if fingerprint == self.defaultClientFingerprint() {
			return true
		}

		guard let record = self.cachedRegistry()[fingerprint] else {
			return false
		}

		return record.isExpired(at: date) == false
	}

	// MARK: - Changes

	/// Issues a new client certificate named `name`, valid `days` days, signed by caked's CA.
	public func create(name: String, days: Int = ClientCertificateStore.defaultValidityDays, now: Date = Date()) throws -> IssuedClientCertificate {
		try Self.validate(name: name)
		try Self.validate(days: days)

		return try self.withLock {
			// Read the CA under the lock `createCertificats` replaces it with: what is signed here is
			// registered against the CA that is still the current one.
			guard FileManager.default.fileExists(atPath: self.certificates.caCertURL.path(percentEncoded: false)),
				FileManager.default.fileExists(atPath: self.certificates.caKeyURL.path(percentEncoded: false))
			else {
				throw ServiceError(String(localized: "caked has no CA certificate yet, run `caked certificates generate` first"))
			}

			let caCertPEM = try String(contentsOf: self.certificates.caCertURL, encoding: .utf8)
			let caKeyPEM = try String(contentsOf: self.certificates.caKeyURL, encoding: .utf8)
			var registry = try self.readRegistry()

			// Case-insensitive: the files are named after the certificate, and a volume may be too.
			if registry.certificates.contains(where: { $0.name.lowercased() == name.lowercased() }) {
				throw ServiceError(String(format: String(localized: "A client certificate named '%@' already exists"), name))
			}

			let issued = try Self.issue(name: name, days: days, now: now, caKeyPEM: caKeyPEM, caCertPEM: caCertPEM)

			registry.certificates.append(issued.record)
			try self.writeRegistry(registry)

			return issued
		}
	}

	/// Deletes the issued certificate whose name or fingerprint is `nameOrFingerprint`.
	/// Connections opened with it are refused from then on (open ones are not closed).
	@discardableResult
	public func delete(_ nameOrFingerprint: String) throws -> ClientCertificateRecord {
		try self.withLock {
			var registry = try self.readRegistry()
			let key = nameOrFingerprint.lowercased()

			guard let index = registry.certificates.firstIndex(where: { $0.name == nameOrFingerprint })
				?? registry.certificates.firstIndex(where: { $0.fingerprint == key })
			else {
				throw ServiceError(String(format: String(localized: "No client certificate named '%@'"), nameOrFingerprint))
			}

			let record = registry.certificates.remove(at: index)

			try self.writeRegistry(registry)

			return record
		}
	}

	// MARK: - Validation

	public static func validate(name: String) throws {
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

		guard name.isEmpty == false, name.count <= Self.maximumNameLength, name.unicodeScalars.allSatisfy({ allowed.contains($0) }),
			name.hasPrefix(".") == false, name.hasPrefix("-") == false
		else {
			throw ServiceError(String(format: String(localized: "Invalid certificate name '%@': use 1 to %ld letters, digits, '.', '_' or '-', not starting with '.' or '-'"), name, Self.maximumNameLength))
		}

		// `<name>.pem` would be `ca.pem`, the CA certificate written next to it (also as `CA.pem` on a
		// case-insensitive volume).
		guard Self.reservedNames.contains(name.lowercased()) == false else {
			throw ServiceError(String(format: String(localized: "Invalid certificate name '%@': it is reserved, ca.pem is the CA certificate"), name))
		}
	}

	/// Names whose files would collide with the ones written beside a certificate.
	public static let reservedNames: Set<String> = ["ca"]

	/// Whether `validate(name:)` accepts the name: used where a bad one means "nothing to do" rather than an error.
	public static func isValid(name: String) -> Bool {
		(try? self.validate(name: name)) != nil
	}

	public static func validate(days: Int) throws {
		guard days >= 1, days <= Self.maximumValidityDays else {
			throw ServiceError(String(format: String(localized: "Invalid validity: %ld days, it must be between 1 and %ld"), days, Self.maximumValidityDays))
		}
	}

	/// Lowercase hex SHA-256 of a certificate's DER bytes (same form as the REST certificate store).
	public static func fingerprint<Bytes: Sequence>(der: Bytes) -> String where Bytes.Element == UInt8 {
		SHA256.hash(data: Data(der)).map { String(format: "%02x", $0) }.joined()
	}

	public static func fingerprint(pem: String) throws -> String {
		Self.fingerprint(der: try PEMDocument(pemString: pem).derBytes)
	}

	// MARK: - Issuing

	static func issue(name: String, days: Int, now: Date, caKeyPEM: String, caCertPEM: String) throws -> IssuedClientCertificate {
		let caKey = try Certificate.PrivateKey(pemEncoded: caKeyPEM)
		let caCert = try Certificate(pemEncoded: caCertPEM)
		// Whole seconds: what the certificate and the registry (ISO 8601) can hold.
		let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
		let notValidBefore = now.addingTimeInterval(-300)  // tolerate a little clock skew
		let notValidAfter = now.addingTimeInterval(TimeInterval(days) * 86400)

		guard notValidAfter <= caCert.notValidAfter else {
			let maxDays = Int(caCert.notValidAfter.timeIntervalSince(now) / 86400)

			throw ServiceError(String(format: String(localized: "The certificate would outlive caked's CA (it expires on %@): use at most %ld days"), caCert.notValidAfter.formatted(date: .abbreviated, time: .omitted), max(0, maxDays)))
		}

		let signatureAlgorithm: Certificate.SignatureAlgorithm

		if _RSA.Signing.PublicKey(caCert.publicKey) != nil {
			signatureAlgorithm = .sha256WithRSAEncryption
		} else if P384.Signing.PublicKey(caCert.publicKey) != nil {
			signatureAlgorithm = .ecdsaWithSHA384
		} else if P521.Signing.PublicKey(caCert.publicKey) != nil {
			signatureAlgorithm = .ecdsaWithSHA512
		} else {
			signatureAlgorithm = .ecdsaWithSHA256
		}

		let privateKey = Certificate.PrivateKey(P256.Signing.PrivateKey())
		let certificate = try Certificate(
			version: .v3,
			serialNumber: Certificate.SerialNumber(),
			publicKey: privateKey.publicKey,
			notValidBefore: notValidBefore,
			notValidAfter: notValidAfter,
			issuer: caCert.subject,
			subject: try DistinguishedName {
				CommonName(name)
				OrganizationName("AlduneLabs")
			},
			signatureAlgorithm: signatureAlgorithm,
			extensions: try Certificate.Extensions {
				Critical(BasicConstraints.notCertificateAuthority)
				Critical(KeyUsage(digitalSignature: true))
				Critical(try ExtendedKeyUsage([.clientAuth]))
			},
			issuerPrivateKey: caKey)

		let certificatePEM = try certificate.serializeAsPEM().pemString
		let record = ClientCertificateRecord(
			name: name,
			fingerprint: try Self.fingerprint(pem: certificatePEM),
			serial: certificate.serialNumber.bytes.map { String(format: "%02x", $0) }.joined(),
			createdAt: now,
			expiresAt: notValidAfter)

		return IssuedClientCertificate(
			record: record,
			certificatePEM: certificatePEM,
			privateKeyPEM: try privateKey.serializeAsPEM().pemString,
			caCertificatePEM: caCertPEM)
	}

	// MARK: - Storage

	private func withLock<T>(_ body: () throws -> T) throws -> T {
		try self.certificates.withClientsLock {
			self.lock.lock()
			defer { self.lock.unlock() }

			return try body()
		}
	}

	private func readRegistry() throws -> Registry {
		let path = self.registryURL.path(percentEncoded: false)

		guard FileManager.default.fileExists(atPath: path) else {
			return Registry()
		}

		let decoder = JSONDecoder()

		decoder.dateDecodingStrategy = .iso8601

		return try decoder.decode(Registry.self, from: try Data(contentsOf: self.registryURL))
	}

	private func writeRegistry(_ registry: Registry) throws {
		let encoder = JSONEncoder()

		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

		try encoder.encode(registry).write(to: self.registryURL, options: .atomic)
		try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.registryURL.path(percentEncoded: false))

		self.cachedSignature = nil
	}

	/// Must be called with `lock` held.
	private func cachedRegistry() -> [String: ClientCertificateRecord] {
		let signature = FileSignature(self.registryURL)

		if signature != self.cachedSignature || signature == nil {
			let records = (try? self.readRegistry().certificates) ?? []

			self.cachedRecords = Dictionary(records.map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
			self.cachedSignature = signature
		}

		return self.cachedRecords
	}

	/// Must be called with `lock` held.
	private func defaultClientFingerprint() -> String? {
		let signature = FileSignature(self.certificates.clientCertURL)

		if signature != self.cachedClientSignature || signature == nil {
			self.cachedClientFingerprint = (try? String(contentsOf: self.certificates.clientCertURL, encoding: .utf8)).flatMap { try? Self.fingerprint(pem: $0) }
			self.cachedClientSignature = signature
		}

		return self.cachedClientFingerprint
	}
}

/// TLS client verification for caked's gRPC service when it uses its own CA: the peer's certificate
/// must chain to that CA, be within its validity period, and be either caked's own client certificate
/// or one issued by `auth create` that is still registered. This replaces BoringSSL's verification
/// (a custom callback overrides all of it), so the chain is checked here with Security.framework.
public struct ClientCertificateVerifier: Sendable {
	public let store: ClientCertificateStore
	private let anchors: [Data]

	public init(store: ClientCertificateStore) throws {
		let pem = try String(contentsOf: store.certificates.caCertURL, encoding: .utf8)

		self.store = store
		self.anchors = try NIOSSLCertificate.fromPEMBytes(Array(pem.utf8)).map { Data(try $0.toDERBytes()) }
	}

	/// `chain` is the peer's chain as DER, leaf first.
	public func verify(chain: [[UInt8]], at date: Date = Date()) -> Bool {
		guard let leaf = chain.first else {
			return false
		}

		let secChain = chain.compactMap { SecCertificateCreateWithData(nil, Data($0) as CFData) }
		let secAnchors = self.anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }

		guard secChain.count == chain.count, secAnchors.isEmpty == false else {
			return false
		}

		var trust: SecTrust?

		guard SecTrustCreateWithCertificates(secChain as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust else {
			return false
		}

		SecTrustSetAnchorCertificates(trust, secAnchors as CFArray)
		SecTrustSetAnchorCertificatesOnly(trust, true)
		SecTrustSetNetworkFetchAllowed(trust, false)
		SecTrustSetVerifyDate(trust, date as CFDate)

		guard SecTrustEvaluateWithError(trust, nil) else {
			return false
		}

		return self.store.isAuthorized(fingerprint: ClientCertificateStore.fingerprint(der: leaf), at: date)
	}

	/// The NIOSSL callback. The check reads files and evaluates a trust, so it runs off the event loop.
	public var callback: NIOSSLCustomVerificationCallback {
		let verifier = self

		return { certificates, promise in
			let chain = certificates.compactMap { try? $0.toDERBytes() }

			DispatchQueue.global(qos: .userInitiated).async {
				if chain.count == certificates.count, verifier.verify(chain: chain) {
					promise.succeed(.certificateVerified)
				} else {
					Logger("ClientCertificateVerifier").warn("Refused a gRPC client certificate that caked did not issue, was deleted or has expired")
					promise.succeed(.failed)
				}
			}
		}
	}
}

// MARK: - gRPC and command output

extension ClientCertificateRecord {
	public init(_ from: Caked_ClientCertificate) {
		self.init(
			name: from.name,
			fingerprint: from.fingerprint,
			serial: from.serial,
			createdAt: Date(timeIntervalSince1970: TimeInterval(from.createdAt)),
			expiresAt: Date(timeIntervalSince1970: TimeInterval(from.expiresAt)))
	}

	public var caked: Caked_ClientCertificate {
		.with {
			$0.name = self.name
			$0.fingerprint = self.fingerprint
			$0.serial = self.serial
			$0.createdAt = Int64(self.createdAt.timeIntervalSince1970)
			$0.expiresAt = Int64(self.expiresAt.timeIntervalSince1970)
		}
	}

	/// One line of `auth list`.
	public struct Row: Codable, Sendable {
		public let name: String
		public let fingerprint: String
		public let created: String
		public let expires: String
		public let status: String
	}

	public func row(at date: Date = Date(), iCloudBundle: Bool = false) -> Row {
		Row(
			name: self.name,
			fingerprint: self.fingerprint,
			created: self.createdAt.formatted(date: .numeric, time: .shortened),
			expires: self.expiresAt.formatted(date: .numeric, time: .shortened),
			status: (self.isExpired(at: date) ? String(localized: "expired") : String(localized: "valid")) + (iCloudBundle ? String(localized: ", iCloud bundle waiting") : ""))
	}
}

extension IssuedClientCertificate {
	public init(_ from: Caked_ClientCertificateCreated) {
		self.init(
			record: ClientCertificateRecord(from.certificate),
			certificatePEM: from.clientCert,
			privateKeyPEM: from.clientKey,
			caCertificatePEM: from.caCert)
	}

	public var caked: Caked_ClientCertificateCreated {
		.with {
			$0.certificate = self.record.caked
			$0.clientCert = self.certificatePEM
			$0.clientKey = self.privateKeyPEM
			$0.caCert = self.caCertificatePEM
		}
	}

	/// Where `write(to:force:)` put the files.
	public struct Files: Codable, Sendable {
		public let name: String
		public let fingerprint: String
		public let expires: String
		public let caCert: String
		public let tlsCert: String
		public let tlsKey: String
	}

	/// Writes `<name>.pem`, `<name>.key` (mode 0600) and `ca.pem` into `directory`. An existing file is
	/// only replaced with `force`, except a `ca.pem` that already holds the same CA.
	/// The files `write(to:force:)` creates for a certificate named `name`.
	public static func outputURLs(name: String, directory: URL) -> (cert: URL, key: URL, ca: URL) {
		(
			directory.appending(path: "\(name).pem", directoryHint: .notDirectory),
			directory.appending(path: "\(name).key", directoryHint: .notDirectory),
			directory.appending(path: "ca.pem", directoryHint: .notDirectory)
		)
	}

	/// Fails when the certificate or key file of `name` already exists and `force` is false, so a
	/// command can refuse before asking for a certificate it could not save.
	public static func checkCanWrite(name: String, to directory: URL, force: Bool) throws {
		try ClientCertificateStore.validate(name: name)

		guard force == false else {
			return
		}

		let urls = Self.outputURLs(name: name, directory: directory)

		for url in [urls.cert, urls.key] where FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
			throw ServiceError(String(format: String(localized: "%@ already exists, use --force to replace it"), url.path(percentEncoded: false)))
		}
	}

	public func write(to directory: URL, force: Bool) throws -> Files {
		// The name comes from the service when `cakectl` writes it: it must not name another path.
		try ClientCertificateStore.validate(name: self.record.name)

		let (certURL, keyURL, caURL) = Self.outputURLs(name: self.record.name, directory: directory)
		let fileManager = FileManager.default

		try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

		var writes: [(URL, String, Int)] = [(certURL, self.certificatePEM, 0o644), (keyURL, self.privateKeyPEM, 0o600)]

		if let existing = try? String(contentsOf: caURL, encoding: .utf8), existing.trimmingCharacters(in: .whitespacesAndNewlines) == self.caCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines) {
			// Same CA, nothing to write.
		} else {
			writes.append((caURL, self.caCertificatePEM, 0o644))
		}

		if force == false {
			for (url, _, _) in writes where fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
				throw ServiceError(String(format: String(localized: "%@ already exists, use --force to replace it"), url.path(percentEncoded: false)))
			}
		}

		for (url, content, mode) in writes {
			let path = url.path(percentEncoded: false)

			try? fileManager.removeItem(at: url)

			guard fileManager.createFile(atPath: path, contents: Data(content.utf8), attributes: [.posixPermissions: mode]) else {
				throw ServiceError(String(format: String(localized: "Unable to write %@"), path))
			}
		}

		return Files(
			name: self.record.name,
			fingerprint: self.record.fingerprint,
			expires: self.record.expiresAt.formatted(date: .numeric, time: .shortened),
			caCert: caURL.path(percentEncoded: false),
			tlsCert: certURL.path(percentEncoded: false),
			tlsKey: keyURL.path(percentEncoded: false))
	}
}

extension CakeAgentLib.Format {
	/// `value` as one shell word: unchanged when it only holds safe characters, else single-quoted.
	static func shellQuoted(_ value: String) -> String {
		let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")

		if value.isEmpty == false, value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
			return value
		}

		return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
	}

	/// `auth list` output. A certificate with a `.cakerauth` bundle still in iCloud is marked, the bundle being deleted by the
	/// iOS app once imported (or by `auth delete`).
	public func render(_ data: [ClientCertificateRecord]) -> String {
		let now = Date()

		return self.renderList(data.map { $0.row(at: now, iCloudBundle: ICloudAuthLocation.hasBundle(name: $0.name, fingerprint: $0.fingerprint)) })
	}

	/// `auth delete` output; `removedBundle` is the iCloud bundle that was deleted with the certificate, if there was one.
	public func render(deleted data: ClientCertificateRecord, removedBundle: URL? = nil) -> String {
		switch self {
		case .json:
			return self.renderSingle(data.row())
		case .text:
			let line = String(format: String(localized: "Client certificate '%@' deleted (%@)"), data.name, data.fingerprint)

			guard let removedBundle else {
				return line
			}

			return line + "\n" + String(format: String(localized: "iCloud bundle removed: %@"), removedBundle.path(percentEncoded: false))
		}
	}

	/// `auth create` output; in text mode, also how to connect with the new certificate.
	public func render(_ data: IssuedClientCertificate.Files) -> String {
		switch self {
		case .json:
			return self.renderSingle(data)
		case .text:
			let usage = String(
				format: String(localized: "Connect with: cakectl --connect <address> --ca-cert %@ --tls-cert %@ --tls-key %@ <command>"),
				Self.shellQuoted(data.caCert), Self.shellQuoted(data.tlsCert), Self.shellQuoted(data.tlsKey))

			let lines = [
				String(format: String(localized: "Client certificate '%@' created, expires %@"), data.name, data.expires),
				String(format: String(localized: "Fingerprint: %@"), data.fingerprint),
				String(format: String(localized: "CA certificate: %@"), data.caCert),
				String(format: String(localized: "Client certificate: %@"), data.tlsCert),
				String(format: String(localized: "Client private key: %@"), data.tlsKey),
				"",
				usage,
			]

			return lines.joined(separator: "\n")
		}
	}
}
