//
//  Capabilities.swift
//  CakerMobileKit
//
//  What the connected caked can do and where its limits are (`Capabilities` RPC): the longest VM and network names, which depend on
//  the length of the service's cake home, and where a host unix socket may be created, since the sandboxed App Store caked only
//  creates them inside its own container. Checking a name or a path here shows the problem before a build or a configuration fails.
//
import CakedProtocol
import Foundation
import GRPC

/// The verdict of caked on one host unix socket path.
public struct SocketPathVerdict: Sendable, Equatable {
	public let path: String
	/// The path after `~` expansion, the one caked would really use.
	public let resolved: String
	public let isValid: Bool
	/// Why the path is refused, empty when valid.
	public let reason: String

	public init(path: String, resolved: String, isValid: Bool, reason: String) {
		self.path = path
		self.resolved = resolved
		self.isValid = isValid
		self.reason = reason
	}

	init(_ from: Caked_Caked.Reply.CapabilitiesReply.SocketPathCheck) {
		self.init(path: from.path, resolved: from.resolved, isValid: from.valid, reason: from.reason)
	}
}

public struct ServerCapabilities: Sendable, Equatable {
	public var version: String
	public var architecture: String
	/// The App Store caked: host unix sockets must be inside `socketDirectories`.
	public var sandboxed: Bool
	public var cakeHome: String
	/// What `~` expands to for the service.
	public var userHome: String
	public var maxVirtualMachineNameLength: Int
	public var maxNetworkNameLength: Int
	/// In bytes, on the Mac and in the guest.
	public var maxSocketPathLength: Int
	/// Where a host unix socket may be created; empty means anywhere.
	public var socketDirectories: [String]
	public var supportsMacOSGuests: Bool
	public var supportsWindowsGuests: Bool
	public var diskFormats: [String]

	public init(
		version: String = "", architecture: String = "", sandboxed: Bool = false, cakeHome: String = "", userHome: String = "",
		maxVirtualMachineNameLength: Int = 63, maxNetworkNameLength: Int = 31, maxSocketPathLength: Int = 103, socketDirectories: [String] = [],
		supportsMacOSGuests: Bool = true, supportsWindowsGuests: Bool = true, diskFormats: [String] = []
	) {
		self.version = version
		self.architecture = architecture
		self.sandboxed = sandboxed
		self.cakeHome = cakeHome
		self.userHome = userHome
		self.maxVirtualMachineNameLength = maxVirtualMachineNameLength
		self.maxNetworkNameLength = maxNetworkNameLength
		self.maxSocketPathLength = maxSocketPathLength
		self.socketDirectories = socketDirectories
		self.supportsMacOSGuests = supportsMacOSGuests
		self.supportsWindowsGuests = supportsWindowsGuests
		self.diskFormats = diskFormats
	}

	init(_ from: Caked_Caked.Reply.CapabilitiesReply) {
		self.init(
			version: from.version, architecture: from.architecture, sandboxed: from.sandboxed, cakeHome: from.cakeHome, userHome: from.userHome,
			maxVirtualMachineNameLength: Int(from.maxVirtualMachineNameLength), maxNetworkNameLength: Int(from.maxNetworkNameLength),
			maxSocketPathLength: Int(from.maxSocketPathLength), socketDirectories: from.socketDirectories,
			supportsMacOSGuests: from.supportsMacOsguests, supportsWindowsGuests: from.supportsWindowsGuests, diskFormats: from.diskFormats)
	}

	/// Why a VM name is too long for the service, nil when it fits.
	public func problem(virtualMachineName name: String) -> String? {
		name.count > maxVirtualMachineNameLength ? String(localized: "The name is limited to \(maxVirtualMachineNameLength) characters on this service") : nil
	}

	/// Why a network name is too long for the service, nil when it fits.
	public func problem(networkName name: String) -> String? {
		name.count > maxNetworkNameLength ? String(localized: "The name is limited to \(maxNetworkNameLength) characters on this service") : nil
	}

	/// The path with a leading `~` replaced by the service's home, as caked does before using it.
	public func resolve(hostPath path: String) -> String {
		guard userHome.isEmpty == false, path == "~" || path.hasPrefix("~/") else {
			return path
		}

		return userHome + path.dropFirst()
	}

	/// Why caked would refuse `path` as the Mac side of a unix socket, nil when it can use it. The same checks as the service's own
	/// (`Capabilities` with `socketPaths`), run here so the form can say it while typing.
	public func problem(hostSocketPath path: String) -> String? {
		let resolved = resolve(hostPath: path)

		if path.isEmpty {
			return String(localized: "The socket path must be defined")
		}

		if resolved.hasPrefix("/") == false {
			return String(localized: "The socket path must be absolute")
		}

		let length = resolved.utf8.count

		if length > maxSocketPathLength {
			return String(localized: "The socket path is \(length) bytes long, the limit is \(maxSocketPathLength)")
		}

		if socketDirectories.isEmpty == false, socketDirectories.contains(where: { resolved.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) == false {
			return String(localized: "This service only creates sockets inside \(socketDirectories.joined(separator: ", "))")
		}

		return nil
	}
}

extension CakedConnection {
	/// The service's limits, and the verdict on each of `socketPaths`. nil from a caked that predates the `Capabilities` call.
	public func capabilities(checking socketPaths: [String] = []) async throws -> (capabilities: ServerCapabilities, sockets: [SocketPathVerdict])? {
		do {
			let reply = try await client.capabilities(.with { $0.socketPaths = socketPaths }, callOptions: callOptions()).capabilities

			return (ServerCapabilities(reply), reply.socketPaths.map(SocketPathVerdict.init))
		} catch let status as GRPCStatus where status.code == .unimplemented {
			return nil
		}
	}
}
