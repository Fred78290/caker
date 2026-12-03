//
//  ClientCertificates.swift
//  CakerMobileKit
//
//  The client certificates a caked service has issued (`caked auth list`), and the calls to create and delete them from the app,
//  over the same `Certificate` RPC `cakectl auth` uses.
//
import CakedProtocol
import Foundation
import GRPC

/// One certificate in the service's registry. The private key is never kept by caked, so a listed certificate can't be fetched again.
public struct ClientCertificateEntry: Identifiable, Hashable, Sendable {
	public let name: String
	/// Lowercase hex SHA-256 of the certificate's DER bytes, without a `sha256:` prefix (what `auth delete` also accepts).
	public let fingerprint: String
	public let serial: String
	public let createdAt: Date
	public let expiresAt: Date

	public var id: String { fingerprint }

	/// The first characters of the fingerprint, enough to tell two certificates apart in a list.
	public var shortFingerprint: String { String(fingerprint.prefix(12)) }

	public init(name: String, fingerprint: String, serial: String = "", createdAt: Date, expiresAt: Date) {
		self.name = name
		self.fingerprint = fingerprint
		self.serial = serial
		self.createdAt = createdAt
		self.expiresAt = expiresAt
	}

	init(_ from: Caked_Caked.Reply.CertificateReply.ClientCertificate) {
		self.init(
			name: from.name,
			fingerprint: from.fingerprint,
			serial: from.serial,
			createdAt: Date(timeIntervalSince1970: TimeInterval(from.createdAt)),
			expiresAt: Date(timeIntervalSince1970: TimeInterval(from.expiresAt)))
	}

	public func state(now: Date = Date()) -> CertificateState {
		CertificateInfo(name: name, notBefore: createdAt, notAfter: expiresAt, now: now).state
	}

	/// Whether this is the certificate the app itself connects with (compared by fingerprint, so a renamed copy still matches).
	public func isCertificate(pem: String?) -> Bool {
		guard let pem, let other = ClientAuthBundle.fingerprint(ofCertificatePEM: pem) else {
			return false
		}

		return other.dropFirst("sha256:".count).caseInsensitiveCompare(fingerprint) == .orderedSame
	}
}

/// A certificate that was just issued, with the private key caked sends only once.
public struct IssuedClientCertificate: Sendable, Equatable {
	public let entry: ClientCertificateEntry
	public let certificatePEM: String
	public let keyPEM: String
	public let caCertificatePEM: String

	public var contents: ClientAuthBundle.Contents {
		.init(caCertificatePEM: caCertificatePEM, clientCertificatePEM: certificatePEM, clientKeyPEM: keyPEM)
	}

	/// Writes `<name>.pem`, `<name>.key` (mode 0600) and `ca.pem` into a new private temporary directory, like `caked auth create`
	/// does, to hand them to the share sheet. The caller removes the directory when it is done (`discard(_:)`).
	public func writeFiles() throws -> [URL] {
		let directory = FileManager.default.temporaryDirectory.appending(path: "caker-cert-\(UUID().uuidString)", directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

		let files: [(String, String)] = [("\(entry.name).pem", certificatePEM), ("\(entry.name).key", keyPEM), ("ca.pem", caCertificatePEM)]

		return try files.map { name, text in
			let url = directory.appending(path: name, directoryHint: .notDirectory)

			try Data(text.utf8).write(to: url, options: .atomic)
			try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))

			return url
		}
	}

	/// Removes what `writeFiles()` made.
	public static func discard(_ files: [URL]) {
		if let directory = files.first?.deletingLastPathComponent() {
			try? FileManager.default.removeItem(at: directory)
		}
	}
}

/// What caked accepts as a certificate name and validity, so a mistake shows before the call.
public enum ClientCertificateRules {
	public static let maximumNameLength = 64
	public static let defaultDays = 365
	public static let maximumDays = 3650
	/// `ca.pem` is the CA written beside the certificate.
	static let reservedNames: Set<String> = ["ca"]

	/// Why `name` is refused, `nil` when it is fine.
	public static func problem(name: String) -> String? {
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

		if name.isEmpty {
			return String(localized: "Enter a name")
		}

		if name.count > maximumNameLength || name.unicodeScalars.allSatisfy({ allowed.contains($0) }) == false || name.hasPrefix(".") || name.hasPrefix("-") {
			return String(localized: "Use 1 to \(maximumNameLength) letters, digits, '.', '_' or '-', not starting with '.' or '-'")
		}

		if reservedNames.contains(name.lowercased()) {
			return String(localized: "This name is reserved: ca.pem is the CA certificate")
		}

		return nil
	}

	public static func problem(days: Int) -> String? {
		(1...maximumDays).contains(days) ? nil : String(localized: "The validity must be between 1 and \(maximumDays) days")
	}

	/// A name for the certificate that replaces `name`: `<base>-yyyymmdd`, where `base` is `name` without an earlier such suffix,
	/// made unique among `existing` (`-2`, `-3`…) and kept within the length limit.
	public static func renewalName(for name: String, existing: Set<String>, now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
		let parts = calendar.dateComponents(in: TimeZone.current, from: now)
		let stamp = String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
		var base = name

		if let range = base.range(of: #"-\d{8}(-\d+)?$"#, options: .regularExpression) {
			base.removeSubrange(range.lowerBound...)
		}

		let room = maximumNameLength - stamp.count - 1 - 4
		let trimmed = String(base.prefix(max(1, room)))
		var candidate = "\(trimmed)-\(stamp)"
		var counter = 2

		while existing.contains(candidate) {
			candidate = "\(trimmed)-\(stamp)-\(counter)"
			counter += 1
		}

		return candidate
	}
}

extension CakedConnection {
	private func certificateReply(_ request: Caked_Caked.CertificateRequest) async throws -> Caked_Caked.Reply.CertificateReply {
		let reply = try await client.certificate(request, callOptions: callOptions()).certificates

		guard reply.success else {
			throw Self.failure(reply.reason, fallback: String(localized: "The service refused the certificate request"))
		}

		return reply
	}

	/// The certificates of the service's registry (`caked auth list`), newest first.
	public func clientCertificates() async throws -> [ClientCertificateEntry] {
		let reply = try await certificateReply(.with { $0.command = .authList })

		return reply.authList.certificates.map(ClientCertificateEntry.init).sorted { $0.createdAt > $1.createdAt }
	}

	/// Asks the service to issue a certificate (`caked auth create`). The private key comes back once and is not stored by caked.
	public func createClientCertificate(name: String, days: Int = ClientCertificateRules.defaultDays) async throws -> IssuedClientCertificate {
		if let problem = ClientCertificateRules.problem(name: name) ?? ClientCertificateRules.problem(days: days) {
			throw CakedClientError.configuration(problem)
		}

		let reply = try await certificateReply(
			.with {
				$0.command = .authCreate
				$0.authCreateRequest = .with {
					$0.name = name
					$0.days = Int32(days)
				}
			})

		guard case .authCreated(let created) = reply.response else {
			throw CakedClientError.failed(String(localized: "The service returned no certificate, it may be too old for client certificates"))
		}

		return IssuedClientCertificate(
			entry: ClientCertificateEntry(created.certificate),
			certificatePEM: created.clientCert,
			keyPEM: created.clientKey,
			caCertificatePEM: created.caCert)
	}

	/// Deletes a certificate by fingerprint (`caked auth delete`). New connections with it are refused and the service closes the ones open.
	public func deleteClientCertificate(_ entry: ClientCertificateEntry) async throws {
		_ = try await certificateReply(
			.with {
				$0.command = .authDelete
				$0.deleteRequest = .with { $0.name = entry.fingerprint }
			})
	}
}
