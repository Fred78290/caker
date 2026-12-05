//
//  LXDNetworksController.swift
//  Caker
//
//  Created by Frederic BOLTZ on 05/05/2026.
//

import CakedLib
import Foundation
import GRPCLib
import Vapor

/// Handles /1.0/networks routes
struct LXDNetworksController: RouteCollection {
	let group: EventLoopGroup
	let runMode: Utils.RunMode

	func boot(routes: any RoutesBuilder) throws {
		let networks = routes.grouped("1.0", "networks")
		networks.get(use: listNetworks)
		networks.post(use: createNetwork)

		let named = networks.grouped(":name")
		named.get(use: getNetwork)
		named.delete(use: deleteNetwork)
		named.grouped("state").put(use: setNetworkState)
	}

	// GET /1.0/networks[?recursion=1]
	@Sendable
	func listNetworks(req: Request) async throws -> Response {
		let recursion = (req.query[Int.self, at: "recursion"] ?? 0) != 0
		let reply = CakedLib.NetworksHandler.networks(all: true, runMode: runMode)

		guard reply.success else {
			return try await LXDResponse<LXDEmptyMetadata>.error(message: reply.reason)
				.encodeResponse(status: .badRequest, for: req)
		}

		if recursion {
			return try await LXDResponse<[LXDNetwork]>.syncList(reply.networks).encodeResponse(for: req)
		}

		let urls = reply.networks.map { "/1.0/networks/\($0.name)" }

		return try await LXDResponse<LXDStringListMetadata>.syncList(urls).encodeResponse(for: req)
	}

	// GET /1.0/networks/:name
	@Sendable
	func getNetwork(req: Request) async throws -> Response {
		guard let name = req.parameters.get("name") else {
			return try await LXDResponse<LXDEmptyMetadata>.error(message: "Missing network name", code: 400)
				.encodeResponse(status: .badRequest, for: req)
		}

		let reply = CakedLib.NetworksHandler.networks(all: true, runMode: runMode)

		guard let network = reply.networks.first(where: { $0.name == name }) else {
			return try await LXDResponse<LXDEmptyMetadata>.error(message: "Network '\(name)' not found", code: 404)
				.encodeResponse(status: .notFound, for: req)
		}

		let lxdNetwork = LXDNetwork.from(name: name, network: network, referencedNetworks: LXDNetwork.referencedNetworks)
		return try await LXDResponse<LXDNetwork>.sync(lxdNetwork).encodeResponse(for: req)
	}

	// DELETE /1.0/networks/:name
	//
	// Same rules as `caked networks delete`: a managed network that isn't running, never `default`/`imds` or a physical interface.
	@Sendable
	func deleteNetwork(req: Request) async throws -> Response {
		func fail(_ message: String, status: HTTPResponseStatus = .badRequest) async throws -> Response {
			try await LXDResponse<LXDEmptyMetadata>.error(message: message, code: Int(status.code)).encodeResponse(status: status, for: req)
		}

		guard let name = req.parameters.get("name") else {
			return try await fail("Missing network name")
		}

		if name == BridgeAttachement.defaultNetworkName || name == CakedLib.IMDSNetworkInterface.imdsNetworkName {
			return try await fail("Network '\(name)' is a reserved default network and cannot be deleted")
		}

		if CakedLib.NetworksHandler.isPhysicalInterface(name: name) {
			return try await fail("Unable to delete physical network '\(name)'")
		}

		guard let network = CakedLib.NetworksHandler.networks(all: true, runMode: runMode).networks.first(where: { $0.name == name }) else {
			return try await fail("Network '\(name)' not found", status: .notFound)
		}

		guard network.managed else {
			return try await fail("Network '\(name)' is not managed by caked")
		}

		let runMode = self.runMode
		let reply = await Task.detached { CakedLib.NetworksHandler.delete(networkName: name, runMode: runMode) }.value

		guard reply.deleted else {
			return try await fail(reply.reason, status: .conflict)
		}

		return try await LXDResponse<LXDEmptyMetadata>.sync(LXDEmptyMetadata()).encodeResponse(for: req)
	}

	// PUT /1.0/networks/:name/state  {"action": "start" | "stop"}
	//
	// A Caker extension (LXD networks have no state): starts or stops the vmnet service of a managed network. A network that
	// a running VM uses is refused by `stop`, like `caked networks stop`.
	@Sendable
	func setNetworkState(req: Request) async throws -> Response {
		func fail(_ message: String, status: HTTPResponseStatus = .badRequest) async throws -> Response {
			try await LXDResponse<LXDEmptyMetadata>.error(message: message, code: Int(status.code)).encodeResponse(status: status, for: req)
		}

		guard let name = req.parameters.get("name") else {
			return try await fail("Missing network name")
		}

		let body: LXDNetworkStatePut

		do {
			body = try req.content.decode(LXDNetworkStatePut.self)
		} catch {
			return try await fail("Invalid request body: \(error)")
		}

		guard let network = CakedLib.NetworksHandler.networks(all: true, runMode: runMode).networks.first(where: { $0.name == name }) else {
			return try await fail("Network '\(name)' not found", status: .notFound)
		}

		guard network.managed else {
			return try await fail("Network '\(name)' is not managed by caked")
		}

		let runMode = self.runMode
		let succeeded: Bool
		let reason: String

		switch body.action.lowercased() {
		case "start":
			let reply = await Task.detached { CakedLib.NetworksHandler.start(networkName: name, runMode: runMode) }.value
			succeeded = reply.started
			reason = reply.reason
		case "stop":
			let reply = await Task.detached { CakedLib.NetworksHandler.stop(networkName: name, checkIfUsed: true, runMode: runMode) }.value
			succeeded = reply.stopped
			reason = reply.reason
		default:
			return try await fail("Unsupported action '\(body.action)': use 'start' or 'stop'")
		}

		guard succeeded else {
			return try await fail(reason, status: .conflict)
		}

		return try await LXDResponse<LXDEmptyMetadata>.sync(LXDEmptyMetadata()).encodeResponse(for: req)
	}

	// POST /1.0/networks
	//
	// LXD's body (`name`, `description`, `type`, `config`) with caked's own meaning for it: `type` is `shared` (default) or
	// `host`, and the `config` keys are `ipv4.address` (gateway, with an optional `/prefix`, default `/24`),
	// `ipv4.dhcp.ranges` (`start-end`, only the end is used: the range starts after the gateway), `ipv4.dhcp.expiry`
	// (seconds), `ipv6.nat66.prefix`, `caker.interface_id` and `caker.dns` (`true`/`false`).
	@Sendable
	func createNetwork(req: Request) async throws -> Response {
		func fail(_ message: String, status: HTTPResponseStatus = .badRequest) async throws -> Response {
			try await LXDResponse<LXDEmptyMetadata>.error(message: message, code: Int(status.code)).encodeResponse(status: status, for: req)
		}

		let body: LXDNetworkPost

		do {
			body = try req.content.decode(LXDNetworkPost.self)
		} catch {
			return try await fail("Invalid request body: \(error)")
		}

		let name = body.name

		guard name.isEmpty == false else {
			return try await fail("Missing network name")
		}

		guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }), name.first != ".", name.first != "-" else {
			return try await fail("Network name '\(name)' may only contain letters, digits, '-', '_' and '.'")
		}

		guard name.count <= CapabilitiesHandler.maxNetworkNameLength() else {
			return try await fail("Network name '\(name)' is limited to \(CapabilitiesHandler.maxNetworkNameLength()) characters")
		}

		if name == BridgeAttachement.defaultNetworkName || name == CakedLib.IMDSNetworkInterface.imdsNetworkName {
			return try await fail("Network '\(name)' is a reserved default network and cannot be used")
		}

		if CakedLib.NetworksHandler.isPhysicalInterface(name: name) {
			return try await fail("Network '\(name)' is a physical interface")
		}

		let mode: VMNetMode

		switch (body.type ?? "shared").lowercased() {
		case "shared", "":
			mode = .shared
		case "host":
			mode = .host
		default:
			return try await fail("Unsupported network type '\(body.type ?? "")': use 'shared' or 'host'")
		}

		let config = body.config ?? [:]
		let address = (config["ipv4.address"] ?? "192.168.105.1").trimmingCharacters(in: .whitespaces)
		let parts = address.split(separator: "/", omittingEmptySubsequences: false).map(String.init)

		guard parts.count <= 2, parts[0].isValidIP() else {
			return try await fail("Invalid ipv4.address '\(address)'")
		}

		var netmask = "255.255.255.0"

		if parts.count == 2 {
			guard let prefix = Int(parts[1]), (1...30).contains(prefix) else {
				return try await fail("Invalid prefix in ipv4.address '\(address)'")
			}

			netmask = String(prefix).cidrToNetmask()
		}

		let gateway = parts[0]
		var dhcpEnd = VZSharedNetwork.defaultDhcpEnd(dhcpStart: gateway, netmask: netmask) ?? ""

		if let ranges = config["ipv4.dhcp.ranges"]?.trimmingCharacters(in: .whitespaces), ranges.isEmpty == false {
			dhcpEnd = ranges.split(separator: "-").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
		}

		var lease: Int32? = nil

		if let expiry = config["ipv4.dhcp.expiry"], expiry.isEmpty == false {
			guard let value = Int32(expiry) else {
				return try await fail("Invalid ipv4.dhcp.expiry '\(expiry)'")
			}

			lease = value
		}

		var interfaceID = UUID().uuidString

		if let value = config["caker.interface_id"], value.isEmpty == false {
			guard let uuid = UUID(uuidString: value) else {
				return try await fail("Invalid caker.interface_id '\(value)': a UUID is expected")
			}

			interfaceID = uuid.uuidString
		}

		var dns = false

		if let value = config["caker.dns"]?.lowercased(), value.isEmpty == false {
			switch value {
			case "true", "yes", "on", "1":
				dns = true
			case "false", "no", "off", "0":
				dns = false
			default:
				return try await fail("Invalid caker.dns '\(value)': true or false is expected")
			}
		}

		let nat66 = config["ipv6.nat66.prefix"].flatMap { $0.isEmpty ? nil : $0 }

		let network = VZSharedNetwork(
			mode: mode,
			netmask: netmask,
			dhcpStart: gateway,
			dhcpEnd: dhcpEnd,
			dhcpLease: lease,
			interfaceID: interfaceID,
			nat66Prefix: nat66,
			dns: dns
		)

		do {
			try network.validate(runMode: runMode)
		} catch {
			return try await fail(error.reason)
		}

		let reply = CakedLib.NetworksHandler.create(networkName: name, network: network, runMode: runMode)

		guard reply.created else {
			return try await fail(reply.reason, status: .conflict)
		}

		return try await LXDResponse<LXDEmptyMetadata>.sync(LXDEmptyMetadata(), status: "Created", statusCode: 201).encodeResponse(status: .created, for: req)
	}
}

/// Body of `POST /1.0/networks`.
struct LXDNetworkPost: Content {
	var name: String
	var description: String?
	var type: String?
	var config: [String: String]?
}

/// Body of `PUT /1.0/networks/:name/state`.
struct LXDNetworkStatePut: Content {
	var action: String
}
