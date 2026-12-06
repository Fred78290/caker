//
//  LXDCapabilitiesController.swift
//  Caker
//

import CakedLib
import Foundation
import GRPCLib
import Vapor

private struct LXDSocketPathCheck: Content {
	let path: String
	let resolved: String
	let valid: Bool
	let reason: String
}

/// Same data as the gRPC `Capabilities` reply (snake_case, like the rest of the REST API).
private struct LXDCapabilities: Content {
	let version: String
	let architecture: String
	let sandboxed: Bool
	let cakeHome: String
	let userHome: String
	let maxVirtualMachineNameLength: Int
	let maxNetworkNameLength: Int
	let maxSocketPathLength: Int
	let socketDirectories: [String]
	let supportsMacosGuests: Bool
	let supportsWindowsGuests: Bool
	let diskFormats: [String]
	let socketPaths: [LXDSocketPathCheck]

	enum CodingKeys: String, CodingKey {
		case version, architecture, sandboxed
		case cakeHome = "cake_home"
		case userHome = "user_home"
		case maxVirtualMachineNameLength = "max_virtual_machine_name_length"
		case maxNetworkNameLength = "max_network_name_length"
		case maxSocketPathLength = "max_socket_path_length"
		case socketDirectories = "socket_directories"
		case supportsMacosGuests = "supports_macos_guests"
		case supportsWindowsGuests = "supports_windows_guests"
		case diskFormats = "disk_formats"
		case socketPaths = "socket_paths"
	}

	init(_ reply: Caked_Reply.CapabilitiesReply) {
		self.version = reply.version
		self.architecture = reply.architecture
		self.sandboxed = reply.sandboxed
		self.cakeHome = reply.cakeHome
		self.userHome = reply.userHome
		self.maxVirtualMachineNameLength = Int(reply.maxVirtualMachineNameLength)
		self.maxNetworkNameLength = Int(reply.maxNetworkNameLength)
		self.maxSocketPathLength = Int(reply.maxSocketPathLength)
		self.socketDirectories = reply.socketDirectories
		self.supportsMacosGuests = reply.supportsMacOsguests
		self.supportsWindowsGuests = reply.supportsWindowsGuests
		self.diskFormats = reply.diskFormats
		self.socketPaths = reply.socketPaths.map { LXDSocketPathCheck(path: $0.path, resolved: $0.resolved, valid: $0.valid, reason: $0.reason) }
	}
}

/// Handles GET /1.0/capabilities[?socket_path=...], a Caker extension (like /1.0/vm-images): what this caked can do and where its
/// limits are (name lengths, sandbox, guest support, disk formats), plus a verdict on each `socket_path` given, the same data as the
/// gRPC `Capabilities` RPC, so the web UI can tell the user before a build fails.
struct LXDCapabilitiesController: RouteCollection {
	let runMode: Utils.RunMode

	func boot(routes: any RoutesBuilder) throws {
		routes.get("1.0", "capabilities", use: capabilities)
	}

	@Sendable
	func capabilities(req: Request) async throws -> Response {
		let socketPaths = (try? req.query.get([String].self, at: "socket_path")) ?? []
		let reply = CapabilitiesHandler.capabilities(socketPaths: socketPaths, runMode: self.runMode)

		return try await LXDResponse<LXDCapabilities>.sync(LXDCapabilities(reply)).encodeResponse(for: req)
	}
}
