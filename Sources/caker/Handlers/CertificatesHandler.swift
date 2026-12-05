//
//  CertificatesHandler.swift
//  Caker
//
//  The client certificates of a caked service (`caked auth` / `cakectl auth`), for the Certificates category of the home window.
//  Like `ComposeHandler`, it works in every connection mode: through the `Certificate` RPC when the app is connected to a service,
//  and on this Mac's own certificate store (`<cake home>/certs`) in `.app` mode, where no `caked` is running.
//
import CakedLib
import Foundation
import GRPC
import GRPCLib

enum CertificatesHandler {
	private static func reply(_ client: CakedServiceClient, _ request: Caked_CertificateRequest) throws -> Caked_Reply.CertificateReply {
		let reply = try client.certificate(request).response.wait().certificates

		guard reply.success else {
			throw ServiceError(reply.reason)
		}

		return reply
	}

	/// The local store. Only issuing creates the CA when there is none; listing and deleting don't touch the certificates folder.
	private static func store(runMode: Utils.RunMode, creating: Bool = false) throws -> ClientCertificateStore {
		ClientCertificateStore(certificates: creating ? try CertificatesLocation.createCertificats(runMode: runMode) : try CertificatesLocation.getCertificats(runMode: runMode))
	}

	/// The certificates the service issued, newest first. Blocks: call it off the main thread.
	static func list(client: CakedServiceClient?, runMode: Utils.RunMode) throws -> [ClientCertificateRecord] {
		let records: [ClientCertificateRecord]

		if let client {
			records = try reply(client, .with { $0.command = .authList }).authList.certificates.map { ClientCertificateRecord($0) }
		} else {
			records = try store(runMode: runMode).list()
		}

		return records.sorted { $0.createdAt > $1.createdAt }
	}

	/// Issues a certificate. The private key comes back once: the caller must deliver it. Blocks.
	static func create(client: CakedServiceClient?, runMode: Utils.RunMode, name: String, days: Int) throws -> IssuedClientCertificate {
		guard let client else {
			return try store(runMode: runMode, creating: true).create(name: name, days: days)
		}

		let reply = try reply(
			client,
			.with {
				$0.command = .authCreate
				$0.authCreateRequest = .with {
					$0.name = name
					$0.days = Int32(days)
				}
			})

		guard case .authCreated(let created) = reply.response else {
			throw ServiceError(String(localized: "caked returned no certificate, it may be too old for client certificates"))
		}

		return IssuedClientCertificate(created)
	}

	/// Deletes a certificate by fingerprint. New connections made with it are refused. Blocks.
	@discardableResult
	static func delete(client: CakedServiceClient?, runMode: Utils.RunMode, fingerprint: String) throws -> ClientCertificateRecord {
		guard let client else {
			return try store(runMode: runMode).delete(fingerprint)
		}

		let reply = try reply(
			client,
			.with {
				$0.command = .authDelete
				$0.deleteRequest = .with { $0.name = fingerprint }
			})

		return ClientCertificateRecord(reply.authDeleted)
	}

	/// A name for the certificate that replaces `name`: `<base>-yyyymmdd`, where `base` is `name` without an earlier such suffix, made
	/// unique among `existing` (`-2`, `-3`…) and kept within the length limit.
	static func renewalName(for name: String, existing: Set<String>, now: Date = Date()) -> String {
		let parts = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: now)
		let stamp = String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
		var base = name

		if let range = base.range(of: #"-\d{8}(-\d+)?$"#, options: .regularExpression) {
			base.removeSubrange(range.lowerBound...)
		}

		let trimmed = String(base.prefix(max(1, ClientCertificateStore.maximumNameLength - stamp.count - 1 - 4)))
		var candidate = "\(trimmed)-\(stamp)"
		var counter = 2

		while existing.contains(candidate) {
			candidate = "\(trimmed)-\(stamp)-\(counter)"
			counter += 1
		}

		return candidate
	}

	/// Where a client reaches the service, for the bundle's hint: the address of the connected service without its password, nil for
	/// the local one.
	static func serviceAddress(_ url: URL?) -> String? {
		guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
			return nil
		}

		components.user = nil
		components.password = nil

		return components.string
	}
}
