//
//  ClientCredentials.swift
//  CakerMobileKit
//
//  Reads, sorts and checks the files `caked auth create <name>` writes (`<name>.pem`, `<name>.key`, `ca.pem`), so the
//  app can fill the CA, the client certificate and its key from whatever the user imports, and say what is wrong
//  (key of another certificate, certificate of another CA, expired) before a connection fails with a generic TLS error.
//
import Foundation
import NIOSSL
import Security

/// One `-----BEGIN X-----` ... `-----END X-----` block of a PEM text.
public struct PEMBlock: Hashable, Sendable {
	/// The text between `BEGIN` and the dashes, e.g. `CERTIFICATE` or `PRIVATE KEY`.
	public let label: String
	/// The whole block, armor included, normalized to `\n` line endings and ending with one.
	public let text: String

	public var isCertificate: Bool {
		label == "CERTIFICATE"
	}

	/// An encrypted key can't be used: NIOSSL would need its pass phrase and the app has no place to ask for one.
	public var isEncryptedKey: Bool {
		label == "ENCRYPTED PRIVATE KEY" || (label.hasSuffix("PRIVATE KEY") && text.contains("ENCRYPTED"))
	}

	public var isPrivateKey: Bool {
		label.hasSuffix("PRIVATE KEY") && self.isEncryptedKey == false
	}

	/// Cuts a text into its PEM blocks, in order. What is outside the blocks (comments, `openssl x509 -text` output) is ignored.
	///
	/// A block is found by its armor, not by lines: `caked auth create` writes files without a final newline, so
	/// `cat ca.pem client.pem client.key` puts `-----END ...-----` and `-----BEGIN ...-----` on the same line.
	public static func blocks(in text: String) -> [PEMBlock] {
		guard let expression = try? NSRegularExpression(pattern: "-----BEGIN ([A-Z0-9 ]+)-----(.*?)-----END \\1-----", options: [.dotMatchesLineSeparators]) else {
			return []
		}

		let source = text as NSString

		return expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
			let label = source.substring(with: match.range(at: 1))
			var lines = source.substring(with: match.range(at: 2)).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.isEmpty == false }

			// Base64 pasted on one line: cut it the way PEM does.
			if lines.count == 1, let line = lines.first, line.contains(":") == false, line.contains(" ") == false, line.count > 64 {
				lines = stride(from: 0, to: line.count, by: 64).map { String(line.dropFirst($0).prefix(64)) }
			}

			return PEMBlock(label: label, text: (["-----BEGIN \(label)-----"] + lines + ["-----END \(label)-----"]).joined(separator: "\n") + "\n")
		}
	}
}

/// Why a set of files can't be sorted into CA, certificate and key.
public enum ClientCredentialsError: Error, Equatable, LocalizedError, Sendable {
	case nothingFound
	case encryptedKey
	case unreadableCertificate
	case severalKeys
	case severalCertificates

	public var errorDescription: String? {
		switch self {
		case .nothingFound:
			String(localized: "No PEM certificate or private key found in the selected files")
		case .encryptedKey:
			String(localized: "The private key is encrypted with a pass phrase, which the app can't use. Export it without one")
		case .unreadableCertificate:
			String(localized: "A certificate in the selected files can't be read")
		case .severalKeys:
			String(localized: "The selected files hold several private keys: import the one of the certificate alone")
		case .severalCertificates:
			String(localized: "The selected files hold several client certificates: import one at a time")
		}
	}
}

/// How much longer a certificate is valid.
public enum CertificateState: Equatable, Sendable {
	case valid
	/// Still valid, but for less than `CertificateInfo.soonDays` days.
	case expiresSoon(days: Int)
	case expired
	case notYetValid
}

/// What the app shows about the client certificate.
public struct CertificateInfo: Equatable, Sendable {
	/// A certificate that ends in less than this many days is flagged.
	public static let soonDays = 14

	/// The common name: `caked auth create <name>` puts `<name>` there.
	public var name: String?
	public var notBefore: Date
	public var notAfter: Date
	public var state: CertificateState

	public init(name: String?, notBefore: Date, notAfter: Date, now: Date = Date()) {
		self.name = name
		self.notBefore = notBefore
		self.notAfter = notAfter

		if now < notBefore {
			self.state = .notYetValid
		} else if now >= notAfter {
			self.state = .expired
		} else {
			let days = Int((notAfter.timeIntervalSince(now) / 86400).rounded(.up))

			self.state = days < Self.soonDays ? .expiresSoon(days: days) : .valid
		}
	}

	/// Reads the dates and the name of the first certificate of a PEM text. Nil when it isn't a certificate.
	public init?(pem: String, now: Date = Date()) {
		guard let certificate = try? NIOSSLCertificate.fromPEMBytes(Array(pem.utf8)).first, let secure = SecurityCertificate(certificate) else {
			return nil
		}

		self.init(name: secure.commonName, notBefore: Date(timeIntervalSince1970: TimeInterval(certificate.notValidBefore)), notAfter: Date(timeIntervalSince1970: TimeInterval(certificate.notValidAfter)), now: now)
	}
}

/// What is wrong with a set of credentials.
public enum CredentialProblem: Equatable, Sendable {
	case missingCertificate
	case missingKey
	case unreadableCertificate
	case unreadableKey
	/// The private key is not the one of the certificate.
	case keyDoesNotMatchCertificate
	/// The certificate was not issued by the CA given.
	case notSignedByCA
	case unreadableCA
}

/// The CA, the client certificate and its key, as PEM texts, sorted out of whatever the user imported.
public struct ClientCredentials: Equatable, Sendable {
	public var caCertificatePEM: String?
	/// The client certificate first, then the intermediate certificates if the files had any.
	public var clientCertificatePEM: String?
	public var clientKeyPEM: String?

	public init(caCertificatePEM: String? = nil, clientCertificatePEM: String? = nil, clientKeyPEM: String? = nil) {
		self.caCertificatePEM = caCertificatePEM
		self.clientCertificatePEM = clientCertificatePEM
		self.clientKeyPEM = clientKeyPEM
	}

	public init(_ secrets: ServerSecrets) {
		self.init(caCertificatePEM: secrets.caCertificatePEM, clientCertificatePEM: secrets.clientCertificatePEM, clientKeyPEM: secrets.clientKeyPEM)
	}

	/// What was found: the files of one `auth create` give all three, a single file gives one.
	public var isEmpty: Bool {
		caCertificatePEM == nil && clientCertificatePEM == nil && clientKeyPEM == nil
	}

	/// Sorts the PEM blocks of one or several texts (the contents of the files the user picked, or the clipboard).
	///
	/// A private key is the key. Among the certificates, the CA is the self-signed one (its subject is its issuer), the client
	/// certificate is the one no other certificate was issued by. File names play no part: `ca.pem` is only a convention.
	/// Anything ambiguous throws instead of guessing.
	public static func classify(_ texts: [String]) throws -> ClientCredentials {
		let blocks = texts.flatMap { PEMBlock.blocks(in: $0) }

		guard blocks.isEmpty == false else {
			throw ClientCredentialsError.nothingFound
		}

		if blocks.contains(where: \.isEncryptedKey) {
			throw ClientCredentialsError.encryptedKey
		}

		let keys = Array(Set(blocks.filter(\.isPrivateKey)))

		guard keys.count <= 1 else {
			throw ClientCredentialsError.severalKeys
		}

		var certificates: [SortedCertificate] = []

		for block in blocks where block.isCertificate {
			guard let certificate = SortedCertificate(block) else {
				throw ClientCredentialsError.unreadableCertificate
			}

			if certificates.contains(where: { $0.der == certificate.der }) == false {
				certificates.append(certificate)
			}
		}

		let roots = certificates.filter(\.isSelfSigned)
		let others = certificates.filter { $0.isSelfSigned == false }

		guard roots.count <= 1 else {
			throw ClientCredentialsError.severalCertificates
		}

		// The client certificate is the one that is not the issuer of another: the others are intermediates.
		let leaves = others.filter { candidate in
			others.contains { $0 !== candidate && $0.issuer == candidate.subject } == false
		}

		guard leaves.count <= 1 else {
			throw ClientCredentialsError.severalCertificates
		}

		var chain: [SortedCertificate] = []

		if let leaf = leaves.first {
			chain.append(leaf)
			chain.append(contentsOf: others.filter { $0 !== leaf })
		}

		return ClientCredentials(
			caCertificatePEM: roots.first?.block.text,
			clientCertificatePEM: chain.isEmpty ? nil : chain.map(\.block.text).joined(),
			clientKeyPEM: keys.first?.text)
	}

	/// What the stored credentials look like: the client certificate's name and dates (`nil` when there is none to read).
	public func certificateInfo(now: Date = Date()) -> CertificateInfo? {
		self.clientCertificatePEM.flatMap { CertificateInfo(pem: $0, now: now) }
	}

	/// Checks that the three parts fit together, offline. An empty list means they do.
	///
	/// A client certificate and its key are needed; the CA is optional (without it the server isn't verified, as
	/// `cakectl` does), but when there is one the client certificate must have been issued by it.
	/// An expired certificate is not a problem here, see `certificateInfo(now:)`.
	public func problems() -> [CredentialProblem] {
		var problems: [CredentialProblem] = []

		var chain: [NIOSSLCertificate] = []
		var key: NIOSSLPrivateKey?

		if let pem = clientCertificatePEM, pem.isEmpty == false {
			if let parsed = try? NIOSSLCertificate.fromPEMBytes(Array(pem.utf8)), parsed.isEmpty == false {
				chain = parsed
			} else {
				problems.append(.unreadableCertificate)
			}
		} else {
			problems.append(.missingCertificate)
		}

		if let pem = clientKeyPEM, pem.isEmpty == false {
			if let parsed = try? NIOSSLPrivateKey(bytes: Array(pem.utf8), format: .pem) {
				key = parsed
			} else {
				problems.append(.unreadableKey)
			}
		} else {
			problems.append(.missingKey)
		}

		if chain.isEmpty == false, let key {
			if Self.keyMatches(key, chain: chain) == false {
				problems.append(.keyDoesNotMatchCertificate)
			}
		}

		if let ca = caCertificatePEM, ca.isEmpty == false {
			if let authority = try? NIOSSLCertificate.fromPEMBytes(Array(ca.utf8)).first.flatMap(SecurityCertificate.init) {
				if let leaf = chain.first.flatMap(SecurityCertificate.init) {
					if leaf.isIssued(by: authority, chain: Array(chain.dropFirst()).compactMap(SecurityCertificate.init)) == false {
						problems.append(.notSignedByCA)
					}
				}
			} else {
				problems.append(.unreadableCA)
			}
		}

		return problems
	}

	/// A TLS context only accepts a private key that is the one of its leaf certificate, which is the check wanted here.
	private static func keyMatches(_ key: NIOSSLPrivateKey, chain: [NIOSSLCertificate]) -> Bool {
		var configuration = TLSConfiguration.makeClientConfiguration()

		configuration.certificateChain = chain.map { .certificate($0) }
		configuration.privateKey = .privateKey(key)

		return (try? NIOSSLContext(configuration: configuration)) != nil
	}
}

extension ServerSecrets {
	/// The client certificate's name, dates and state, when there is a certificate to read.
	public func clientCertificateInfo(now: Date = Date()) -> CertificateInfo? {
		ClientCredentials(self).certificateInfo(now: now)
	}
}

/// A certificate seen by Security.framework, which gives the names and the chain check NIOSSL doesn't expose.
struct SecurityCertificate {
	let certificate: SecCertificate
	let notBefore: Date

	init?(_ nio: NIOSSLCertificate) {
		guard let der = try? nio.toDERBytes(), let certificate = SecCertificateCreateWithData(nil, Data(der) as CFData) else {
			return nil
		}

		self.certificate = certificate
		self.notBefore = Date(timeIntervalSince1970: TimeInterval(nio.notValidBefore))
	}

	var commonName: String? {
		var name: CFString?

		guard SecCertificateCopyCommonName(self.certificate, &name) == errSecSuccess else {
			return nil
		}

		return name as String?
	}

	var subject: Data? {
		SecCertificateCopyNormalizedSubjectSequence(self.certificate) as Data?
	}

	var issuer: Data? {
		SecCertificateCopyNormalizedIssuerSequence(self.certificate) as Data?
	}

	/// Whether `authority` is the only trust anchor and the certificate verifies against it, signature and chain, at a date
	/// the certificate was valid at (so an expired certificate still tells whether it came from this CA).
	func isIssued(by authority: SecurityCertificate, chain: [SecurityCertificate]) -> Bool {
		var trust: SecTrust?
		let certificates = ([self] + chain).map(\.certificate)

		guard SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust else {
			return false
		}

		SecTrustSetAnchorCertificates(trust, [authority.certificate] as CFArray)
		SecTrustSetAnchorCertificatesOnly(trust, true)

		// Evaluate just after both the certificate and the CA became valid, so an expired certificate still tells whether
		// this CA issued it. The certificate can start before its CA does: caked dates a certificate five minutes back, and
		// creates its CA the first time one is issued.
		SecTrustSetVerifyDate(trust, max(self.notBefore, authority.notBefore).addingTimeInterval(1) as CFDate)

		return SecTrustEvaluateWithError(trust, nil)
	}
}

/// A certificate block with what `classify` compares.
private final class SortedCertificate {
	let block: PEMBlock
	let der: Data
	let subject: Data
	let issuer: Data

	var isSelfSigned: Bool {
		subject == issuer
	}

	init?(_ block: PEMBlock) {
		guard
			let nio = try? NIOSSLCertificate.fromPEMBytes(Array(block.text.utf8)).first,
			let der = try? nio.toDERBytes(),
			let secure = SecurityCertificate(nio),
			let subject = secure.subject,
			let issuer = secure.issuer
		else {
			return nil
		}

		self.block = block
		self.der = Data(der)
		self.subject = subject
		self.issuer = issuer
	}
}
