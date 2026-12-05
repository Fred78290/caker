//
//  LXDClientCertificatesController.swift
//  Caker
//

import CakedLib
import Foundation
import GRPCLib
import Vapor

private struct LXDIssuedCertificate: Content {
	let name: String
	let fingerprint: String
	let created: Date
	let expires: Date
	let expired: Bool

	init(_ record: ClientCertificateRecord) {
		self.name = record.name
		self.fingerprint = record.fingerprint
		self.created = record.createdAt
		self.expires = record.expiresAt
		self.expired = record.isExpired()
	}
}

private struct LXDClientCertificatePost: Content {
	let name: String
	let days: Int?
}

/// What creating a certificate returns: shown once, the private key is not kept.
private struct LXDCreatedClientCertificate: Content {
	let name: String
	let fingerprint: String
	let created: Date
	let expires: Date
	/// `<name>.cakercert`: the certificate, its private key and the CA in one PEM text.
	let cakercert: String

	init(_ issued: IssuedClientCertificate) {
		self.name = issued.record.name
		self.fingerprint = issued.record.fingerprint
		self.created = issued.record.createdAt
		self.expires = issued.record.expiresAt
		self.cakercert = issued.combinedPEM
	}
}

/// Handles /1.0/client-certificates, a Caker extension (not part of the LXD API): the client certificates `caked auth create`
/// issues with caked's own CA, which the gRPC service and this REST API (with that CA) both accept until they are deleted or
/// expire. Same registry and rules as `caked auth` / `cakectl auth`, so the web UI can create, list and delete them.
struct LXDClientCertificatesController: RouteCollection {
	let runMode: Utils.RunMode

	func boot(routes: any RoutesBuilder) throws {
		let certificates = routes.grouped("1.0", "client-certificates")

		certificates.get(use: list)
		certificates.post(use: create)
		certificates.grouped(":fingerprint").delete(use: delete)
	}

	private func failure(_ error: Error, for req: Request) async throws -> Response {
		try await LXDResponse<LXDEmptyMetadata>.error(message: "\(error)", code: 400).encodeResponse(status: .badRequest, for: req)
	}

	// GET /1.0/client-certificates
	@Sendable
	func list(req: Request) async throws -> Response {
		do {
			let records = try ClientCertificateStore(runMode: self.runMode).list()

			return try await LXDResponse<[LXDIssuedCertificate]>.sync(records.map(LXDIssuedCertificate.init)).encodeResponse(for: req)
		} catch {
			return try await self.failure(error, for: req)
		}
	}

	// POST /1.0/client-certificates {"name": "...", "days": 365}
	@Sendable
	func create(req: Request) async throws -> Response {
		let body = try req.content.decode(LXDClientCertificatePost.self)

		do {
			let issued = try ClientCertificateStore(runMode: self.runMode).create(name: body.name, days: body.days ?? ClientCertificateStore.defaultValidityDays)

			return try await LXDResponse<LXDCreatedClientCertificate>.sync(LXDCreatedClientCertificate(issued), status: "Created", statusCode: 201).encodeResponse(status: .created, for: req)
		} catch {
			return try await self.failure(error, for: req)
		}
	}

	// DELETE /1.0/client-certificates/:fingerprint (a name works too)
	@Sendable
	func delete(req: Request) async throws -> Response {
		guard let fingerprint = req.parameters.get("fingerprint") else {
			return try await LXDResponse<LXDEmptyMetadata>.error(message: "Missing fingerprint", code: 400).encodeResponse(status: .badRequest, for: req)
		}

		do {
			_ = try ClientCertificateStore(runMode: self.runMode).delete(fingerprint)

			return try await LXDResponse<LXDEmptyMetadata>.sync(LXDEmptyMetadata()).encodeResponse(for: req)
		} catch {
			return try await LXDResponse<LXDEmptyMetadata>.error(message: "\(error)", code: 404).encodeResponse(status: .notFound, for: req)
		}
	}
}
