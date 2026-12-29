//
//  ClientAuthBundle.swift
//  GRPCLib
//
//  The `<name>.cakerauth` file `caked auth create` puts in iCloud and the iOS app reads: a client certificate, its
//  key and the CA, in one JSON document, encrypted with a pairing code. An Apple TV, which has no iCloud Drive, reads
//  the same bytes from iCloud key-value storage (`ClientAuthKeyValue`, at the end of the file).
//
//  This file depends on Foundation, CryptoKit and CommonCrypto only. It is compiled into `GRPCLib` and, through a symbolic link,
//  into the iOS app's `CakerMobileKit`, so both sides use the very same codec. Keep it that way: no other import.
//
import CommonCrypto
import CryptoKit
import Foundation

public struct ClientAuthBundle: Codable, Equatable, Sendable {
	public static let fileExtension = "cakerauth"
	public static let formatVersion = 1
	/// PBKDF2 rounds: about a third of a second on a recent Mac, which is what a guess against a stolen file costs.
	public static let defaultIterations = 600_000
	/// What `open` accepts, so a file can't make the app compute for minutes.
	public static let iterationLimits = 1_000...10_000_000

	/// The certificate, its key and the CA, as PEM texts.
	public struct Contents: Codable, Equatable, Sendable {
		public var caCertificatePEM: String
		public var clientCertificatePEM: String
		public var clientKeyPEM: String

		public init(caCertificatePEM: String, clientCertificatePEM: String, clientKeyPEM: String) {
			self.caCertificatePEM = caCertificatePEM
			self.clientCertificatePEM = clientCertificatePEM
			self.clientKeyPEM = clientKeyPEM
		}

		private enum CodingKeys: String, CodingKey {
			case caCertificatePEM = "ca"
			case clientCertificatePEM = "certificate"
			case clientKeyPEM = "key"
		}
	}

	/// Where the certificate is meant to be used. A hint only, to pick the server in the app: nothing relies on it.
	public struct ServiceHint: Codable, Equatable, Sendable {
		public var host: String?
		public var port: Int?
		/// `sha256:<hex>` of the CA certificate, to tell servers apart when several share a host name.
		public var caFingerprint: String?

		public init(host: String? = nil, port: Int? = nil, caFingerprint: String? = nil) {
			self.host = host
			self.port = port
			self.caFingerprint = caFingerprint
		}
	}

	/// How the contents were encrypted. Absent for a bundle written with `--no-encryption`.
	public struct Encryption: Codable, Equatable, Sendable {
		public static let pbkdf2 = "pbkdf2-sha256"

		public var kdf: String
		public var iterations: Int
		public var salt: Data
		public var nonce: Data
	}

	public enum BundleError: Error, Equatable, LocalizedError, Sendable {
		case malformed
		case unsupportedVersion(Int)
		case unsupportedEncryption
		case codeRequired
		/// AES-GCM can't tell a wrong code from a modified file.
		case wrongCodeOrModified

		public var errorDescription: String? {
			switch self {
			case .malformed:
				String(localized: "The file is not a Caker client certificate bundle")
			case .unsupportedVersion(let version):
				String(format: String(localized: "This bundle was made by a newer version (format %lld). Update the app"), version)
			case .unsupportedEncryption:
				String(localized: "This bundle uses an encryption this version doesn't know")
			case .codeRequired:
				String(localized: "This bundle is encrypted: a pairing code is needed")
			case .wrongCodeOrModified:
				String(localized: "Wrong pairing code, or the file was modified")
			}
		}
	}

	public var version: Int
	/// The certificate's name (`caked auth create <name>`), also the file name.
	public var name: String
	public var createdAt: Date
	/// When the certificate ends, to list the bundle without opening it.
	public var expiresAt: Date?
	public var service: ServiceHint?
	/// The SHA-256 fingerprint (lowercase hex) of the client certificate, as `auth list` shows it: tells two certificates of the same
	/// name, issued by different services, apart. Absent from bundles written before it existed.
	public var certificateFingerprint: String?
	public var encryption: Encryption?
	/// The `Contents` as JSON, encrypted (ciphertext then the 16-byte GCM tag) or not.
	public var payload: Data

	// MARK: Pairing code

	/// Letters and digits without the ones that look alike (Crockford's base32): a code is typed from a terminal.
	private static let pairingAlphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
	public static let pairingCodeLength = 12

	/// A new pairing code, `XXXX-XXXX-XXXX`: 60 bits from the system's random generator.
	public static func generatePairingCode() -> String {
		var generator = SystemRandomNumberGenerator()
		let characters = (0..<pairingCodeLength).map { _ in pairingAlphabet.randomElement(using: &generator)! }

		return stride(from: 0, to: characters.count, by: 4).map { String(characters[$0..<$0 + 4]) }.joined(separator: "-")
	}

	/// The form a typed code is compared in: upper case, without spaces or dashes, `O` read as `0` and `I`/`L` as `1`.
	public static func normalizedPairingCode(_ code: String) -> String {
		String(
			code.uppercased().compactMap { character -> Character? in
				switch character {
				case " ", "-", "\t", "\n":
					return nil
				case "O":
					return "0"
				case "I", "L":
					return "1"
				default:
					return character
				}
			})
	}

	/// Whether a text has the shape of a generated pairing code (and so is worth normalizing before use).
	public static func looksLikePairingCode(_ code: String) -> Bool {
		let normalized = normalizedPairingCode(code)

		return normalized.count == pairingCodeLength && normalized.allSatisfy { pairingAlphabet.contains($0) }
	}

	// MARK: Seal and open

	/// Builds a bundle. With a `code` the contents are encrypted with AES-256-GCM under a key derived from it (PBKDF2-SHA256);
	/// with `nil` they are only encoded, and anyone who can read the file has the private key.
	public static func seal(_ contents: Contents, name: String, createdAt: Date = Date(), expiresAt: Date? = nil, service: ServiceHint? = nil, certificateFingerprint: String? = nil, code: String?, iterations: Int = defaultIterations) throws -> ClientAuthBundle {
		let json = try JSONEncoder().encode(contents)
		let created = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
		let expires = expiresAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }

		var bundle = ClientAuthBundle(version: formatVersion, name: name, createdAt: created, expiresAt: expires, service: service, certificateFingerprint: certificateFingerprint, encryption: nil, payload: json)

		guard let code else {
			return bundle
		}

		guard iterationLimits.contains(iterations) else {
			throw BundleError.unsupportedEncryption
		}

		var generator = SystemRandomNumberGenerator()
		let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
		let encryption = Encryption(kdf: Encryption.pbkdf2, iterations: iterations, salt: salt, nonce: Data((0..<12).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))

		bundle.encryption = encryption

		let key = try deriveKey(code: pairingInput(code, generated: looksLikePairingCode(code)), salt: salt, iterations: iterations)
		let sealed = try AES.GCM.seal(json, using: key, nonce: AES.GCM.Nonce(data: encryption.nonce), authenticating: bundle.authenticatedData)

		bundle.payload = sealed.ciphertext + sealed.tag

		return bundle
	}

	/// The contents, decrypted with `code` when the bundle is encrypted. A typed pairing code is accepted in any case and with or
	/// without dashes; a pass phrase of your own is used as typed.
	public func open(code: String?) throws -> Contents {
		guard version == Self.formatVersion else {
			throw BundleError.unsupportedVersion(version)
		}

		guard let encryption else {
			return try decodeContents(payload)
		}

		guard encryption.kdf == Encryption.pbkdf2, Self.iterationLimits.contains(encryption.iterations), encryption.salt.count >= 8, encryption.nonce.count == 12, payload.count > 16 else {
			throw BundleError.unsupportedEncryption
		}

		guard let code, code.isEmpty == false else {
			throw BundleError.codeRequired
		}

		let nonce = try AES.GCM.Nonce(data: encryption.nonce)
		let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: payload.dropLast(16), tag: payload.suffix(16))

		// A generated code was normalized before it was used as a key; try that form first when the text looks like one.
		let typed = code.trimmingCharacters(in: .whitespacesAndNewlines)
		var candidates = [typed]

		if Self.looksLikePairingCode(typed) {
			candidates.insert(Self.normalizedPairingCode(typed), at: 0)
		}

		for candidate in candidates {
			let key = try Self.deriveKey(code: candidate, salt: encryption.salt, iterations: encryption.iterations)

			if let json = try? AES.GCM.open(box, using: key, authenticating: authenticatedData) {
				return try decodeContents(json)
			}
		}

		throw BundleError.wrongCodeOrModified
	}

	/// What the encryption authenticates besides the contents, so the readable header can't be changed (say, to hide an expiry).
	private var authenticatedData: Data {
		let iterations = encryption?.iterations ?? 0

		return Data("caker-auth|\(version)|\(name)|\(Int(createdAt.timeIntervalSince1970))|\(Int(expiresAt?.timeIntervalSince1970 ?? 0))|\(iterations)".utf8)
	}

	private func decodeContents(_ data: Data) throws -> Contents {
		do {
			return try JSONDecoder().decode(Contents.self, from: data)
		} catch {
			throw BundleError.malformed
		}
	}

	private static func pairingInput(_ code: String, generated: Bool) -> String {
		generated ? normalizedPairingCode(code) : code.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private static func deriveKey(code: String, salt: Data, iterations: Int) throws -> SymmetricKey {
		var key = [UInt8](repeating: 0, count: 32)
		let password = Array(code.utf8)

		let status = password.withUnsafeBufferPointer { passwordBytes in
			salt.withUnsafeBytes { saltBytes in
				CCKeyDerivationPBKDF(
					CCPBKDFAlgorithm(kCCPBKDF2),
					UnsafeRawPointer(passwordBytes.baseAddress).map { $0.assumingMemoryBound(to: Int8.self) },
					passwordBytes.count,
					saltBytes.bindMemory(to: UInt8.self).baseAddress,
					salt.count,
					CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
					UInt32(iterations),
					&key,
					key.count)
			}
		}

		guard status == kCCSuccess else {
			throw BundleError.unsupportedEncryption
		}

		return SymmetricKey(data: key)
	}

	// MARK: File

	private static var encoder: JSONEncoder {
		let encoder = JSONEncoder()

		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		encoder.dateEncodingStrategy = .secondsSince1970

		return encoder
	}

	private static var decoder: JSONDecoder {
		let decoder = JSONDecoder()

		decoder.dateDecodingStrategy = .secondsSince1970

		return decoder
	}

	/// The bytes of the `.cakerauth` file.
	public func encoded() throws -> Data {
		try Self.encoder.encode(self)
	}

	/// Reads a `.cakerauth` file. Throws `malformed` for anything else and `unsupportedVersion` for a newer format.
	public static func decode(_ data: Data) throws -> ClientAuthBundle {
		let bundle: ClientAuthBundle

		do {
			bundle = try decoder.decode(ClientAuthBundle.self, from: data)
		} catch {
			// A newer format may change fields: report its version rather than a decoding failure when it can be read.
			if let version = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? Int, version != formatVersion {
				throw BundleError.unsupportedVersion(version)
			}

			throw BundleError.malformed
		}

		guard bundle.version == formatVersion else {
			throw BundleError.unsupportedVersion(bundle.version)
		}

		return bundle
	}

	/// `<name>.cakerauth`, the name being safe to use as a file name.
	public var fileName: String {
		let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
		let safe = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })

		return (safe.isEmpty ? "client" : safe) + "." + Self.fileExtension
	}

	/// `sha256:<hex>` of a PEM certificate's DER bytes, or nil when the text holds no certificate.
	public static func fingerprint(ofCertificatePEM pem: String) -> String? {
		guard let begin = pem.range(of: "-----BEGIN CERTIFICATE-----"), let end = pem.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<pem.endIndex) else {
			return nil
		}

		let body = pem[begin.upperBound..<end.lowerBound].filter { $0.isWhitespace == false }

		guard let der = Data(base64Encoded: String(body)), der.isEmpty == false else {
			return nil
		}

		return "sha256:" + SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
	}
}

// MARK: - iCloud key-value storage

/// What is used of `NSUbiquitousKeyValueStore`, so that tests can use a dictionary.
public protocol ClientAuthKeyValueStorage: AnyObject {
	var dictionaryRepresentation: [String: Any] { get }

	func set(_ data: Data?, forKey key: String)
	func removeObject(forKey key: String)
	@discardableResult
	func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: ClientAuthKeyValueStorage {}

/// The bundles `auth create` also puts in iCloud key-value storage: an Apple TV has no iCloud Drive and finds them there.
/// Every bundle goes in it, one written with `--no-encryption` too: its private key is then readable there, as in the file.
/// Removing a copy leaves a mark beside it, which every device honors: one that hadn't heard of the removal can't put it back.
public enum ClientAuthKeyValue {
	public static let keyPrefix = "cakerauth."
	public static let removedPrefix = "cakerauth-removed."

	/// How long a mark stays when the certificate's expiry isn't known: the longest `auth create` allows.
	private static let longestValidity: TimeInterval = 3650 * 86400

	/// Keys are limited to 64 bytes: the prefix and 32 hex digits of the certificate's fingerprint.
	public static func key(certificateFingerprint: String) -> String? {
		let digits = certificateFingerprint.lowercased().filter(\.isHexDigit).prefix(32)

		return digits.isEmpty ? nil : keyPrefix + digits
	}

	private static func removedKey(_ key: String) -> String {
		removedPrefix + key.dropFirst(keyPrefix.count)
	}

	/// The bundles in the storage, each with its key. What can't be read, or was removed, is skipped.
	public static func entries(in storage: ClientAuthKeyValueStorage) -> [(key: String, bundle: ClientAuthBundle)] {
		let values = storage.dictionaryRepresentation

		return values.compactMap { key, value in
			guard key.hasPrefix(keyPrefix), values[removedKey(key)] == nil, let data = value as? Data, let bundle = try? ClientAuthBundle.decode(data) else {
				return nil
			}

			return (key, bundle)
		}
	}

	/// Drops what has no reason to stay: expired bundles, removed ones that a device put back before it heard of the removal,
	/// and the marks of removals whose certificate has expired since.
	public static func prune(_ storage: ClientAuthKeyValueStorage, now: Date = Date()) {
		let values = storage.dictionaryRepresentation

		for (key, value) in values {
			guard let data = value as? Data else {
				continue
			}

			if key.hasPrefix(removedPrefix) {
				if let expiry = TimeInterval(String(decoding: data, as: UTF8.self)), expiry <= now.timeIntervalSince1970 {
					storage.removeObject(forKey: key)
				}
			} else if key.hasPrefix(keyPrefix) {
				if values[removedKey(key)] != nil || ((try? ClientAuthBundle.decode(data))?.expiresAt ?? .distantFuture) <= now {
					storage.removeObject(forKey: key)
				}
			}
		}
	}

	/// Puts a bundle in the storage, once `prune` has made room (the storage holds 1 MB in all).
	/// False when the bundle has no fingerprint or its copy was removed, or when the storage refuses.
	@discardableResult
	public static func save(_ bundle: ClientAuthBundle, to storage: ClientAuthKeyValueStorage, now: Date = Date()) -> Bool {
		guard let fingerprint = bundle.certificateFingerprint, let key = key(certificateFingerprint: fingerprint), let data = try? bundle.encoded() else {
			return false
		}

		prune(storage, now: now)

		guard storage.dictionaryRepresentation[removedKey(key)] == nil else {
			return false
		}

		storage.set(data, forKey: key)

		guard storage.synchronize() else {
			// `set` has stored it already: a later synchronization would send what the caller was told isn't there.
			storage.removeObject(forKey: key)

			return false
		}

		return true
	}

	/// Removes the bundle of the certificate with this fingerprint, and marks it removed, even when there is none yet: a
	/// device that still sees the file must not copy it.
	public static func remove(certificateFingerprint: String, from storage: ClientAuthKeyValueStorage, now: Date = Date()) {
		if let key = key(certificateFingerprint: certificateFingerprint) {
			remove(key: key, from: storage, now: now)
		}
	}

	public static func remove(key: String, from storage: ClientAuthKeyValueStorage, now: Date = Date()) {
		let stored = (storage.dictionaryRepresentation[key] as? Data).flatMap { try? ClientAuthBundle.decode($0) }
		let expiry = stored?.expiresAt ?? now.addingTimeInterval(longestValidity)

		storage.set(Data(String(Int(expiry.timeIntervalSince1970.rounded(.up))).utf8), forKey: removedKey(key))
		storage.removeObject(forKey: key)
		storage.synchronize()
	}
}
