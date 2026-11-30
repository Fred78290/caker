//
//  CakerEnv.swift
//  CakedLib
//
//  Created by Frederic BOLTZ on 22/06/2026.
//

import Foundation
import GRPCLib
import CakeAgentLib
import Yams
import NIOPortForwarding

// MARK: - Per-VM specification

/// Configuration for a single VM — used both as top-level fields (single-VM mode)
/// and as entries in the `vms:` map (multi-VM mode).
public struct CakerEnvVM: Codable {
	public var image: String?
	public var cpus: UInt16?
	public var memory: UInt64?
	public var disk: UInt64?
	public var user: String?
	public var password: String?
	/// Turns SSH password logins on (`--clear-password`). An ISO or IPSW image needs it, with `password`: provisioning
	/// logs in over SSH with that account.
	public var sshPassword: Bool?
	public var ports: [String]?
	public var sockets: [String]?
	public var mounts: [String]?
	public var networks: [String]?
	public var cloudInit: String?
	public var autostart: Bool?
	public var nested: Bool?
	/// Names of VMs (within the same `.cakerenv`) that must be started before this one.
	public var dependsOn: [String]?

	enum CodingKeys: String, CodingKey {
		case image, cpus, memory, disk, user, password, ports, sockets, mounts, networks
		case sshPassword = "ssh-password"
		case cloudInit = "cloud-init"
		case autostart, nested
		case dependsOn = "depends-on"
	}

	public init() {}

	/// Convert to `BuildOptions`. Writes any inline `cloud-init` to a temp file.
	public func toBuildOptions(name: String) throws -> BuildOptions {
		var shared: [DirectorySharingAttachment] = []
		var ethernets: [BridgeAttachement] = []
		var userData: String? = nil
		var tunnels: [TunnelAttachement] = ports?.compactMap {
			TunnelAttachement(argument: $0)
		} ?? []

		if let sockets {
			tunnels += sockets.compactMap {
				parseUnixSocketTunnel($0)
			}
		}

		if let mounts {
			shared = try mounts.compactMap { try DirectorySharingAttachment(parseFrom: $0) }
		}
		if let networks {
			ethernets = try networks.compactMap { try BridgeAttachement(parseFrom: $0) }
		}
		if let cloudInit {
			let tempFile = URL(fileURLWithPath: NSTemporaryDirectory())
				.appendingPathComponent("cakerenv-cloud-init-\(UUID().uuidString).yaml")
			try cloudInit.write(to: tempFile, atomically: true, encoding: .utf8)
			userData = tempFile.path(percentEncoded: false)
		}


		var opts = BuildOptions(
			name: name,
			cpu: cpus ?? 2,
			memory: memory ?? 2048,
			diskSize: disk ?? 10,
			diskFormat: SupportedDiskFormat.defaultSupportedFormat,
			user: user ?? "admin",
			password: password ?? "admin",
			clearPassword: sshPassword ?? false,
			autostart: autostart ?? false,
			nested: nested ?? false,
			image: image ?? defaultUbuntuImage,
			userData: userData,
			forwardedPorts: tunnels,
			mounts: shared,
			networks: ethernets
		)

		try opts.validateImageSource(remote: false)

		return opts
	}
}

// MARK: - Environment file

/// Declarative multi-VM environment read from a `.cakerenv` YAML file.
///
/// **Single-VM mode** (backwards-compatible): place all fields at the top level.
/// **Multi-VM mode**: use a `vms:` map with named entries, each a `CakerEnvVM`.
///
/// ```yaml
/// # Single-VM
/// name: myapp
/// image: ubuntu:24.04
/// cpus: 2
///
/// # Multi-VM
/// vms:
///   app:
///     image: ubuntu:24.04
///   db:
///     image: ubuntu:24.04
///     depends-on: [app]
/// ```
public struct CakerEnv: Codable {
	public static let filename = ".cakerenv"

	// Single-VM top-level fields (also used as backwards-compat path)
	public var name: String?
	public var image: String?
	public var cpus: UInt16?
	public var memory: UInt64?
	public var disk: UInt64?
	public var user: String?
	public var password: String?
	/// Turns SSH password logins on (`--clear-password`). An ISO or IPSW image needs it, with `password`: provisioning
	/// logs in over SSH with that account.
	public var sshPassword: Bool?
	public var ports: [String]?
	public var sockets: [String]?
	public var mounts: [String]?
	public var networks: [String]?
	public var cloudInit: String?
	public var autostart: Bool?
	public var nested: Bool?

	/// Multi-VM map. When present, the top-level fields above are ignored.
	public var vms: [String: CakerEnvVM]?

	enum CodingKeys: String, CodingKey {
		case name, image, cpus, memory, disk, user, password, ports, sockets, mounts, networks
		case sshPassword = "ssh-password"
		case cloudInit = "cloud-init"
		case autostart, nested, vms
	}

	public init() {}

	// MARK: Load

	public static func load(
		from directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
	) throws -> CakerEnv {
		let file = directory.appendingPathComponent(CakerEnv.filename)
		guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
			throw ServiceError(String(localized: "No \(CakerEnv.filename) found in \(directory.path(percentEncoded: false))"))
		}
		return try load(fromFile: file.path(percentEncoded: false))
	}

	public static func load(fromFile path: String) throws -> CakerEnv {
		let content = try String(contentsOfFile: path, encoding: .utf8)
		return try YAMLDecoder().decode(CakerEnv.self, from: content)
	}

	// MARK: Single-VM backwards compat

	/// Effective VM name in single-VM mode. Priority: override > `name:` field > directory name.
	public func resolvedName(override: String? = nil) -> String {
		if let override, !override.isEmpty { return override }
		if let name, !name.isEmpty { return name }
		return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
	}

	/// Backwards-compat wrapper: convert top-level fields to `BuildOptions`.
	public func toBuildOptions(name: String) throws -> BuildOptions {
		return try singleVMSpec().toBuildOptions(name: name)
	}

	// MARK: Multi-VM

	/// All VM entries, optionally filtered by name.
	/// In single-VM mode (no `vms:` key) returns one entry derived from top-level fields.
	public func resolvedVMs(nameOverride: String? = nil, filter: [String] = []) throws -> [(name: String, vm: CakerEnvVM)] {
		if let vms, !vms.isEmpty {
			if !filter.isEmpty {
				let unknown = filter.filter { vms[$0] == nil }
				if !unknown.isEmpty {
					throw ServiceError(String(localized: "Unknown VM\(unknown.count == 1 ? "" : "s"): \(unknown.joined(separator: ", "))"))
				}
			}
			let keys: [String] = filter.isEmpty ? vms.keys.sorted() : filter
			return keys.compactMap { k in vms[k].map { (k, $0) } }
		}
		let singleName = resolvedName(override: nameOverride)
		if !filter.isEmpty && !filter.contains(singleName) {
			throw ServiceError(String(localized: "Unknown VM '\(filter.joined(separator: ", "))' — this \(CakerEnv.filename) defines a single VM named '\(singleName)'"))
		}
		return [(singleName, singleVMSpec())]
	}

	/// VM entries sorted by `depends-on` declarations (topological order).
	/// Throws on cycles or references to undefined VMs.
	public func startOrder(nameOverride: String? = nil, filter: [String] = []) throws -> [(name: String, vm: CakerEnvVM)] {
		let entries = try resolvedVMs(nameOverride: nameOverride, filter: filter)
		guard !entries.isEmpty else { return [] }

		let entrySet = Set(entries.map { $0.name })
		var result: [(name: String, vm: CakerEnvVM)] = []
		var visited = Set<String>()
		var visiting = Set<String>()

		func visit(_ vmName: String, _ vmSpec: CakerEnvVM) throws {
			if visited.contains(vmName) { return }
			guard !visiting.contains(vmName) else {
				throw ServiceError(String(localized: "Circular dependency involving '\(vmName)'"))
			}
			visiting.insert(vmName)
			for dep in vmSpec.dependsOn ?? [] {
				guard let depSpec = vms?[dep] else {
					throw ServiceError(String(localized: "'\(vmName)' depends on '\(dep)' which is not defined in \(CakerEnv.filename)"))
				}
				// Only follow transitive deps that are in the requested set to avoid
				// stopping/starting VMs the caller did not ask for.
				if entrySet.contains(dep) {
					try visit(dep, depSpec)
				}
			}
			visiting.remove(vmName)
			visited.insert(vmName)
			result.append((vmName, vmSpec))
		}

		for (n, vm) in entries { try visit(n, vm) }
		return result
	}

	/// Reverse of `startOrder` — use this for graceful shutdown.
	public func downOrder(nameOverride: String? = nil, filter: [String] = []) throws -> [(name: String, vm: CakerEnvVM)] {
		return Array(try startOrder(nameOverride: nameOverride, filter: filter).reversed())
	}

	// MARK: Private

	private func singleVMSpec() -> CakerEnvVM {
		var vm = CakerEnvVM()
		vm.image = image
		vm.cpus = cpus
		vm.memory = memory
		vm.disk = disk
		vm.user = user
		vm.password = password
		vm.sshPassword = sshPassword
		vm.ports = ports
		vm.sockets = sockets
		vm.mounts = mounts
		vm.networks = networks
		vm.cloudInit = cloudInit
		vm.autostart = autostart
		vm.nested = nested
		return vm
	}

	// MARK: Template



	public static var template: String {
		"""
		# .cakerenv — Caker dev environment definition
		# Run `cakectl up` to start all VMs (or a specific one: `cakectl up app`).
		# Run `cakectl down` to stop them. `cakectl init` regenerates this file.
		#
		# ── Single-VM mode (shorthand) ──────────────────────────────────────────
		# Place all fields at the top level when you only need one VM.
		#
		# name: myapp          # defaults to the current directory name
		# image: ubuntu:24.04
		# cpus: 2
		# memory: 2048         # MB
		# disk: 20             # GiB
		# user: ubuntu
		# password: ubuntu
		# ports:
		#   - "3000:3000"
		# sockets:
		#   - "/tmp/host.sock:/tmp/guest.sock"
		#   - "/tmp/host.sock:/tmp/guest.sock/udp"
		# mounts:
		#   - ".:/workspace"
		# networks:
		#   - nat
		# cloud-init: |
		#   packages:
		#     - nodejs
		#
		# ── Multi-VM mode (docker-compose style) ─────────────────────────────────
		# Use a `vms:` map to define several VMs. Each is started in depends-on
		# order; `cakectl down` stops them in reverse order.

		vms:
		  app:
		    image: ubuntu:24.04
		    cpus: 2
		    memory: 2048   # MB
		    disk: 20       # GiB
		    user: ubuntu
		    password: ubuntu
		    ports:
		      - "3000:3000"
		    # sockets:
		    #   - "/tmp/docker.sock:/var/run/docker.sock"
		    mounts:
		      - ".:/workspace"
		    networks:
		      - nat
		    # cloud-init: |
		    #   packages:
		    #     - nodejs
		    #     - git

		  database:
		    image: ubuntu:24.04
		    cpus: 2
		    memory: 4096
		    disk: 40
		    user: ubuntu
		    password: ubuntu
		    networks:
		      - nat
		    depends-on:
		      - app
		"""
	}
}

// MARK: - Shared helpers (internal — available within cakedlib)

/// Parse a unix domain socket forwarding string into a `TunnelAttachement`.
///
/// Format: `"host_path:guest_path[/proto]"`  where proto is `tcp` (default), `udp`, or `both`.
///
/// Examples:
/// - `"/tmp/docker.sock:/var/run/docker.sock"`
/// - `"/tmp/host.sock:/tmp/guest.sock/udp"`
func parseUnixSocketTunnel(_ s: String) -> TunnelAttachement? {
	var remainder = s
	var proto = MappedPort.Proto.tcp

	// Strip optional protocol suffix (last path component if "tcp"/"udp"/"both")
	if let lastSlash = remainder.lastIndex(of: "/") {
		let suffix = String(remainder[remainder.index(after: lastSlash)...]).lowercased()
		if ["tcp", "udp", "both"].contains(suffix) {
			proto = MappedPort.Proto(suffix)
			remainder = String(remainder[..<lastSlash])
		}
	}

	// Split host:guest on the first ":"
	guard let colonIdx = remainder.firstIndex(of: ":") else { return nil }
	let hostPath = String(remainder[..<colonIdx])
	let guestPath = String(remainder[remainder.index(after: colonIdx)...])
	guard !hostPath.isEmpty, !guestPath.isEmpty else { return nil }

	return TunnelAttachement(host: hostPath, guest: guestPath, proto: proto)
}
