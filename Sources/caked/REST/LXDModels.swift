//
//  LXDModels.swift
//  Caker
//
//  Created by Frederic BOLTZ on 05/05/2026.
//

import CakedLib
import CakeAgentLib
import Foundation
import GRPCLib
import NIOPortForwarding
import Vapor

protocol LXDRunnable {
	func run() async
}

protocol LXDCancellable {
	func cancel() async
}

// MARK: - LXD API Response Envelope
struct LXDResponse<T: Content>: Content {
	var type: String
	var status: String
	var statusCode: Int
	var operation: String
	var errorCode: Int
	var error: String
	var metadata: T?

	enum CodingKeys: String, CodingKey {
		case type
		case status
		case statusCode = "status_code"
		case operation
		case errorCode = "error_code"
		case error
		case metadata
	}

	static func sync(_ metadata: T, status: String = "Success", statusCode: Int = 200) -> LXDResponse<T> {
		LXDResponse(type: "sync", status: status, statusCode: statusCode, operation: "", errorCode: 0, error: "", metadata: metadata)
	}
}

struct LXDEmptyMetadata: Content {}

struct LXDStringListMetadata: Content {
	var value: [String]

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(value)
	}

	init(from decoder: Decoder) throws {
		value = try decoder.singleValueContainer().decode([String].self)
	}

	init(_ value: [String]) {
		self.value = value
	}
}

struct LXDErrorMetadata: Content {
	var value: String

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(value)
	}

	init(from decoder: Decoder) throws {
		value = try decoder.singleValueContainer().decode(String.self)
	}

	init(_ value: String) {
		self.value = value
	}
}

extension LXDResponse where T == LXDEmptyMetadata {
	static func error(message: String, code: Int = 500) -> LXDResponse<LXDEmptyMetadata> {
		LXDResponse(type: "error", status: "Failure", statusCode: code, operation: "", errorCode: code, error: message, metadata: nil)
	}
}

extension LXDResponse where T == LXDStringListMetadata {
	static func syncList(_ items: [String]) -> LXDResponse<LXDStringListMetadata> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: LXDStringListMetadata(items))
	}
}

extension LXDResponse where T == [LXDNetwork] {
	static func syncList(_ items: [BridgedNetwork]) -> LXDResponse<[LXDNetwork]> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: items.map {LXDNetwork.from(name: $0.name, network: $0, referencedNetworks: LXDNetwork.referencedNetworks) })
	}
}

extension LXDResponse where T == [LXDInstance] {
	static func syncList(_ items: [VirtualMachineInfo]) -> LXDResponse<[LXDInstance]> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: items.map {LXDInstance.from($0) })
	}
}

extension LXDResponse where T == [LXDOperationMetadata] {
	static func syncList(_ items: [LXDOperationMetadata]) -> LXDResponse<[LXDOperationMetadata]> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: items)
	}
}

// MARK: - Async Operation
typealias CancellableCallback = @Sendable () -> Void

struct LXDOperationMetadata: Content, LXDCancellable {
	var id: String
	var type: String
	var description: String
	var createdAt: String
	var updatedAt: String
	var status: String
	var statusCode: Int
	var resources: [String: [String]]
	var metadata: [String: String]?
	var mayCancel: Bool
	var error: String
	var cancellable: CancellableCallback? {
		didSet {
			self.mayCancel = cancellable != nil
		}
	}
	
	enum CodingKeys: String, CodingKey {
		case id
		case type
		case description
		case createdAt = "created_at"
		case updatedAt = "updated_at"
		case status
		case statusCode = "status_code"
		case resources
		case metadata
		case mayCancel = "may_cancel"
		case error
	}
	
	func cancel() async {
		if let cancellable, self.mayCancel {
			cancellable()
		}
	}
}

struct LXDAsyncResponse: Content {
	var type: String
	var status: String
	var statusCode: Int
	var operation: String
	var errorCode: Int
	var error: String
	var metadata: LXDOperationMetadata

	enum CodingKeys: String, CodingKey {
		case type
		case status
		case statusCode = "status_code"
		case operation
		case errorCode = "error_code"
		case error
		case metadata
	}

	static func make(operation: LXDOperationMetadata) -> LXDAsyncResponse {
		LXDAsyncResponse(
			type: "async",
			status: "Operation created",
			statusCode: 100,
			operation: "/1.0/operations/\(operation.id)",
			errorCode: 0,
			error: "",
			metadata: operation
		)
	}
}

// MARK: - Server Info

struct LXDServerInfo: Content {
	var apiExtensions: [String]
	var apiStatus: String
	var apiVersion: String
	var auth: String
	var config: [String: String]
	var environment: LXDEnvironment
	var `public`: Bool

	enum CodingKeys: String, CodingKey {
		case apiExtensions = "api_extensions"
		case apiStatus = "api_status"
		case apiVersion = "api_version"
		case auth
		case config
		case environment
		case `public` = "public"
	}
}

struct LXDEnvironment: Content {
	var architectures: [String]
	var certificate: String
	var certificateFingerprint: String
	var driver: String
	var driverVersion: String
	var firewall: String
	var kernel: String
	var kernelArchitecture: String
	var kernelVersion: String
	var ovmfPath: String
	var server: String
	var serverName: String
	var serverVersion: String
	var storage: String
	var storageVersion: String

	enum CodingKeys: String, CodingKey {
		case architectures
		case certificate
		case certificateFingerprint = "certificate_fingerprint"
		case driver
		case driverVersion = "driver_version"
		case firewall
		case kernel
		case kernelArchitecture = "kernel_architecture"
		case kernelVersion = "kernel_version"
		case ovmfPath = "ovmf_path"
		case server
		case serverName = "server_name"
		case serverVersion = "server_version"
		case storage
		case storageVersion = "storage_version"
	}
}

// MARK: - Instance Models

struct LXDInstance: Content {
	var architecture: String
	var config: [String: String]
	var createdAt: String
	var description: String
	var ephemeral: Bool
	var expandedConfig: [String: String]
	var expandedDevices: [String: [String: String]]
	var lastUsedAt: String
	var location: String
	var name: String
	var profiles: [String]
	var project: String
	var restore: String?
	var stateful: Bool
	var status: String
	var statusCode: Int
	var type: String

	enum CodingKeys: String, CodingKey {
		case architecture
		case config
		case createdAt = "created_at"
		case description
		case ephemeral
		case expandedConfig = "expanded_config"
		case expandedDevices = "expanded_devices"
		case lastUsedAt = "last_used_at"
		case location
		case name
		case profiles
		case project
		case restore
		case stateful
		case status
		case statusCode = "status_code"
		case type
	}
}

extension LXDInstance {
	static func from(_ info: VirtualMachineInfo) -> LXDInstance {
		let lxdStatus: String
		let lxdStatusCode: Int

		switch info.state.lowercased() {
		case "running":
			lxdStatus = "Running"
			lxdStatusCode = 103
		case "provisioning":
			lxdStatus = "Provisioning"
			lxdStatusCode = 103
		case "paused":
			lxdStatus = "Frozen"
			lxdStatusCode = 110
		default:
			lxdStatus = "Stopped"
			lxdStatusCode = 102
		}

		var config: [String: String] = [:]
		if let macAddress = info.config?.macAddress {
			config["volatile.eth0.hwaddr"] = macAddress
		}

		return LXDInstance(
			architecture: info.config?.arch.description ?? Architecture.current().description,
			config: config,
			createdAt: ISO8601DateFormatter().string(from: info.created ?? Date()),
			description: "",
			ephemeral: false,
			expandedConfig: config,
			expandedDevices: [:],
			lastUsedAt: ISO8601DateFormatter().string(from: (info.lastUsed ?? Date())),
			location: "none",
			name: info.name,
			profiles: ["default"],
			project: "default",
			restore: nil,
			stateful: false,
			status: lxdStatus,
			statusCode: lxdStatusCode,
			type: info.type == VirtualMachineInfo.containerType ? "container" : "virtual-machine"
		)
	}
}

// MARK: - Instance State

struct LXDInstanceState: Content {
	var cpu: LXDCPUState
	var disk: [String: LXDDiskState]
	var memory: LXDMemoryState
	var network: [String: LXDNetworkState]?
	var pid: Int
	var processes: Int
	var status: String
	var statusCode: Int

	enum CodingKeys: String, CodingKey {
		case cpu, disk, memory, network, pid, processes, status
		case statusCode = "status_code"
	}
}

struct LXDCPUState: Content {
	var usage: Int
}

struct LXDDiskState: Content {
	var usage: Int
	var total: Int
}

struct LXDMemoryState: Content {
	var swapUsage: Int
	var swapUsagePeak: Int
	var total: Int
	var usage: Int
	var usagePeak: Int

	enum CodingKeys: String, CodingKey {
		case swapUsage = "swap_usage"
		case swapUsagePeak = "swap_usage_peak"
		case total
		case usage
		case usagePeak = "usage_peak"
	}
}

struct LXDNetworkState: Content {
	var addresses: [LXDNetworkAddress]
	var counters: LXDNetworkCounters
	var hwaddr: String
	var mtu: Int
	var state: String
	var type: String
}

struct LXDNetworkAddress: Content {
	var address: String
	var family: String
	var netmask: String
	var scope: String
}

struct LXDNetworkCounters: Content {
	var bytesReceived: Int
	var bytesSent: Int
	var packetsReceived: Int
	var packetsSent: Int

	enum CodingKeys: String, CodingKey {
		case bytesReceived = "bytes_received"
		case bytesSent = "bytes_sent"
		case packetsReceived = "packets_received"
		case packetsSent = "packets_sent"
	}
}

// MARK: - Create Instance Request

/// Source descriptor for a new LXD instance.
struct LXDInstanceSource: Content {
	/// "image" (LXD alias / fingerprint), "url" (direct cloud-image URL), or "none".
	var type: String
	/// LXD image alias, e.g. "ubuntu:noble" (used when type == "image").
	var alias: String?
	/// Direct cloud-image download URL (used when type == "url").
	var url: String?
	/// Image fingerprint (used when type == "image").
	var fingerprint: String?
}

/// Body for POST /1.0/instances (subset of the LXD API).
struct LXDCreateInstanceRequest: Content {
	var name: String
	var source: LXDInstanceSource
	/// Supported keys: limits.cpu, limits.memory (e.g. "2048MB"), limits.disk (e.g. "20GB").
	/// Also supports LXD-compatible keys: boot.autostart, cloud-init.network-config,
	/// cloud-init.user-data and cloud-init.ssh-keys.KEYNAME.
	var config: [String: String]?
	var user: String = "admin"
	var password: String = "admin"
	var clearPassword: Bool = false
	var mainGroup: String = "admin"
	var otherGroups: [String] = ["sudo"]
	var sshAuthorizedKey: String?
	var forwardedPorts: [String]?
	var netIfnames: Bool = true
	var autostart: Bool = false
	var autoinstall: Bool = false
	var bridgedNetwork: Bool = false
	var nested: Bool = false
	var dynamicPortForwarding: Bool = false
	var enableConsole: Bool = false
	/// Optional LXD-style devices map (e.g. {"eth0": {"type": "nic", "network": "br0"}}).
	var devices: [String: [String: String]]?
	var description: String?
	/// Ignored: an instance is a "container" or a "virtual-machine" according to its image.
	var type: String?
	var profiles: [String]?
	/// Inline cloud-init user-data content (passed verbatim to cloud-init).
	var userData: String?
	/// Inline cloud-init network-config content (passed verbatim to cloud-init).
	var networkConfig: String?
	/// With `autoinstall` (ISO or IPSW source): a PackerLite provisioning template (YAML text) instead of the built-in one.
	var provisionTemplate: String?
	/// With `autoinstall`: the template's `${var.*}` values, merged with the stored provisioning variables.
	var provisionVars: [String: String]?
	/// With an IPSW source: the macOS version (`macos12`...), when it can't be told from the IPSW's file name.
	var macosVersion: String?

	enum CodingKeys: String, CodingKey {
		case name, source, config, user, password, clearPassword, mainGroup, devices, description, type, profiles, autoinstall
		case userData = "user_data"
		case otherGroups = "other_groups"
		case sshAuthorizedKey = "ssh_authorized_key"
		case forwardedPorts = "forwarded_ports"
		case netIfnames = "net_ifnames"
		case bridgedNetwork = "bridged_network"
		case dynamicPortForwarding = "dynamic_port_forwarding"
		case enableConsole = "enable_console"
		case networkConfig = "network_config"
		case provisionTemplate = "provision_template"
		case provisionVars = "provision_vars"
		case macosVersion = "macos_version"
		case autostart, nested
	}

	var consoleAttachment: ConsoleAttachment? {
		enableConsole ? ConsoleAttachment(argument: "file") : nil
	}

	// MARK: Derived helpers

	/// Number of vCPUs, defaults to 1.
	var cpuCount: UInt16 {
		guard let raw = config?["limits.cpu"], let n = UInt16(raw) else { return 1 }
		return max(1, n)
	}

	/// Memory in MiB, defaults to 512. Parses "NGB", "NMB", or plain integer.
	var memoryMB: UInt64 {
		guard let raw = config?["limits.memory"] else { return 512 }
		if raw.hasSuffix("GiB") || raw.hasSuffix("GB") {
			let digits = raw.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
			return (UInt64(digits) ?? 1) * 1024
		} else if raw.hasSuffix("MiB") || raw.hasSuffix("MB") {
			let digits = raw.prefix(while: { $0.isNumber || $0 == "-" })
			return UInt64(digits) ?? 512
		}
		return UInt64(raw) ?? 512
	}

	/// Disk size in GiB, defaults to 10.
	var diskGB: UInt64 {
		guard let raw = config?["limits.disk"] else { return 10 }
		if raw.hasSuffix("GiB") || raw.hasSuffix("GB") {
			let digits = raw.prefix(while: { $0.isNumber })
			return UInt64(digits) ?? 10
		}
		return UInt64(raw) ?? 10
	}

	/// Resolves the cloud-image URL or LXD image alias to pass to BuildOptions.
	var imageURL: String {
		switch source.type {
		case "url":
			return source.url.flatMap { $0.isEmpty ? nil : $0 } ?? defaultUbuntuImage
		case "image":
			if let alias = source.alias, alias.isEmpty == false { return alias }
			if let fp = source.fingerprint, fp.isEmpty == false { return fp }
			return defaultUbuntuImage
		default:
			return defaultUbuntuImage
		}
	}

	/// Effective cloud-init network-config content.
	/// If `network_config` is provided it has priority.
	/// LXD-compatible `config["cloud-init.network-config"]` is also supported.
	/// If neither is present, returns nil and BuildHandler will handle defaults.
	var effectiveNetworkConfig: String? {
		if let networkConfig, networkConfig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
			return networkConfig
		}

		if let networkConfig = config?["cloud-init.network-config"], networkConfig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
			return networkConfig
		}

		return nil
	}

	/// Effective cloud-init user-data content.
	/// `user_data` has priority, then `config["cloud-init.user-data"]`.
	var effectiveUserData: String? {
		if let userData, userData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
			return userData
		}

		if let userData = config?["cloud-init.user-data"], userData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
			return userData
		}

		return nil
	}

	/// Effective SSH authorized key.
	/// `ssh_authorized_key` has priority, then first non-empty `cloud-init.ssh-keys.KEYNAME`.
	var effectiveSSHAuthorizedKey: String? {
		if let sshAuthorizedKey, sshAuthorizedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
			return sshAuthorizedKey
		}

		let prefix = "cloud-init.ssh-keys."
		guard let config else {
			return nil
		}

		for (key, value) in config.sorted(by: { $0.key < $1.key }) where key.hasPrefix(prefix) {
			if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
				return value
			}
		}

		return nil
	}

	/// Effective autostart flag.
	/// `autostart` has priority, then `config["boot.autostart"]`.
	var effectiveAutostart: Bool {
		if autostart {
			return true
		}

		guard let raw = config?["boot.autostart"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
			return false
		}

		return ["1", "true", "yes", "on"].contains(raw)
	}

	/// Network attachments derived from LXD `devices` entries.
	/// Only entries with `type = nic` and a non-empty `network` are mapped.
	var networkAttachments: [BridgeAttachement] {
		guard let devices else {
			return []
		}

		return devices
			.sorted(by: { $0.key < $1.key })
			.compactMap { _, values in
				let type = values["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
				guard type == "nic" else { return nil }

				let network = values["network"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
				guard network.isEmpty == false else { return nil }

				let mode = values["mode"].flatMap { NetworkMode(argument: $0) }
				let macAddress = values["mac"]?.trimmingCharacters(in: .whitespacesAndNewlines)

				return BridgeAttachement(network: network, mode: mode, macAddress: macAddress?.isEmpty == false ? macAddress : nil)
			}
	}

	/// Forwarded ports parsed from string specs (e.g. "2022:22/tcp").
	var forwardedPortAttachments: [TunnelAttachement] {
		guard let forwardedPorts else {
			return []
		}

		return forwardedPorts.compactMap { TunnelAttachement(argument: $0) }
	}
}

/// Body for PATCH /1.0/instances/{name} (subset of the LXD API).
struct LXDPatchInstanceRequest: Content {
	var architecture: String?
	var config: [String: String]?
	var devices: [String: [String: String]]?
	var description: String?
	var profiles: [String]?

	enum CodingKeys: String, CodingKey {
		case architecture, config, devices, description, profiles
	}

	private func trimmedConfigValue(_ key: String) -> String? {
		guard let raw = config?[key]?.trimmingCharacters(in: .whitespacesAndNewlines), raw.isEmpty == false else {
			return nil
		}

		return raw
	}

	private func parseBool(_ key: String) -> Bool? {
		guard let raw = trimmedConfigValue(key)?.lowercased() else {
			return nil
		}

		if ["1", "true", "yes", "on"].contains(raw) {
			return true
		}

		if ["0", "false", "no", "off"].contains(raw) {
			return false
		}

		return nil
	}

	private func parseMemoryMB(_ raw: String) -> UInt64? {
		let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
		let digits = normalized.prefix(while: { $0.isNumber })

		guard let value = UInt64(digits), value > 0 else {
			return nil
		}

		if normalized.hasSuffix("GIB") || normalized.hasSuffix("GB") {
			return value * 1024
		}

		if normalized.hasSuffix("MIB") || normalized.hasSuffix("MB") || normalized == String(digits) {
			return value
		}

		return nil
	}

	private func parseDiskGB(_ raw: String) -> UInt64? {
		let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
		let digits = normalized.prefix(while: { $0.isNumber })

		guard let value = UInt64(digits), value > 0 else {
			return nil
		}

		if normalized.hasSuffix("MIB") || normalized.hasSuffix("MB") {
			let gb = value / 1024
			return max(1, gb)
		}

		if normalized.hasSuffix("GIB") || normalized.hasSuffix("GB") || normalized == String(digits) {
			return value
		}

		return nil
	}

	var cpuCount: UInt16? {
		guard let raw = trimmedConfigValue("limits.cpu"), let value = UInt16(raw), value > 0 else {
			return nil
		}

		return value
	}

	var memoryMB: UInt64? {
		guard let raw = trimmedConfigValue("limits.memory") else {
			return nil
		}

		return parseMemoryMB(raw)
	}

	var diskGB: UInt64? {
		if let raw = trimmedConfigValue("limits.disk"), let parsed = parseDiskGB(raw) {
			return parsed
		}

		guard let devices else {
			return nil
		}

		for values in devices.values {
			let type = values["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
			let path = values["path"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			guard type == "disk", path == "/", let size = values["size"], let parsed = parseDiskGB(size) else {
				continue
			}

			return parsed
		}

		return nil
	}

	var autostart: Bool? {
		parseBool("boot.autostart")
	}

	var nested: Bool? {
		parseBool("security.nesting")
	}

	var suspendable: Bool? {
		parseBool("user.caker.suspendable")
	}

	var dynamicPortForwarding: Bool? {
		parseBool("user.caker.dynamic_port_forwarding")
	}

	var hasDevicesUpdate: Bool {
		devices != nil
	}

	/// True when the devices map contains at least one valid NIC entry (type=nic + non-empty network).
	/// Used to determine whether to apply a network-attachments update to the VM config.
	/// A devices map that contains only non-NIC entries (e.g. a root disk) must NOT clear the
	/// existing NIC list — the disk size is already parsed via `diskGB`.
	var hasNICDevicesUpdate: Bool {
		networkAttachments.isEmpty == false
	}

	/// Network attachments derived from LXD `devices` entries.
	/// Only entries with `type = nic` and a non-empty `network` are mapped.
	var networkAttachments: [BridgeAttachement] {
		guard let devices else {
			return []
		}

		return devices
			.sorted(by: { $0.key < $1.key })
			.compactMap { _, values in
				let type = values["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
				guard type == "nic" else { return nil }

				let network = values["network"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
				guard network.isEmpty == false else { return nil }

				let mode = values["mode"].flatMap { NetworkMode(argument: $0) }
				let macAddress = values["mac"]?.trimmingCharacters(in: .whitespacesAndNewlines)

				return BridgeAttachement(network: network, mode: mode, macAddress: macAddress?.isEmpty == false ? macAddress : nil)
			}
	}

	var hasSupportedUpdates: Bool {
		cpuCount != nil ||
		memoryMB != nil ||
		diskGB != nil ||
		autostart != nil ||
		nested != nil ||
		suspendable != nil ||
		dynamicPortForwarding != nil ||
		hasDevicesUpdate
	}
}

// MARK: - State Change Request

struct LXDStateChangeRequest: Content {
	var action: String
	var force: Bool?
	var stateful: Bool?
	var timeout: Int?
}

// MARK: - Network Models

struct LXDNetwork: Content {
	var config: [String: String]
	var description: String
	var locations: [String]
	var managed: Bool
	var name: String
	var status: String
	var type: String
	var usedBy: [String]

	enum CodingKeys: String, CodingKey {
		case config, description, locations, managed, name, status, type
		case usedBy = "used_by"
	}

	typealias ReferencedNetworks = [String: [String]]

	static var referencedNetworks: ReferencedNetworks {
		var usedNetworks: ReferencedNetworks = ReferencedNetworks()

		guard let list = try? StorageLocation(runMode: LXDRESTServer.runMode).list() else {
			return usedNetworks
		}

		list.values.forEach { location in
			if let config = try? location.config() {
				config.qualifiedNetworks.forEach { network in
					let name = network.network
					if var vms = usedNetworks[name] {
						vms.append(location.name)
						usedNetworks[name] = vms
					} else {
						usedNetworks[name] = [location.name]
					}
				}
			}
		}

		return usedNetworks
	}

	static func from(name: String, network: BridgedNetwork, referencedNetworks: ReferencedNetworks) -> LXDNetwork {
		var config: [String: String] = [:]
		if network.gateway.isEmpty == false {
			config["ipv4.address"] = network.gateway
			config["ipv4.dhcp"] = "true"
		}

		if network.dhcpEnd.isEmpty == false {
			// `dhcpEnd` carries the prefix like `gateway` does.
			config["ipv4.dhcp.ranges"] = "\(network.dhcpStart)-\(network.dhcpEnd.split(separator: "/").first.map(String.init) ?? network.dhcpEnd)"
		}

		if network.managed, [.shared, .host].contains(network.mode) {
			config["caker.dns"] = network.dns ? "true" : "false"
			config["caker.interface_id"] = network.interfaceID
		}

		if network.managed {
			// Running instances attached: stopping the network is refused while there are any.
			config["caker.active_instances"] = "\(network.usedBy.active)"
		}

		if network.dhcpLease.isEmpty == false {
			config["ipv4.dhcp.expiry"] = network.dhcpLease
		}

		return LXDNetwork(
			config: config,
			description: network.description,
			locations: ["none"],
			managed: network.managed,
			name: name,
			status: network.running ? "Running" : network.managed ? "Stopped" : "Unavailable",
			type: network.mode.rawValue,
			usedBy: referencedNetworks[name] ?? []
		)
	}
}

// MARK: - Identity List Metadata

/// Encodes/decodes as a plain JSON array of LXDIdentity.
struct LXDIdentityListMetadata: Content {
	var items: [LXDIdentity]

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(items)
	}

	init(from decoder: Decoder) throws {
		items = try decoder.singleValueContainer().decode([LXDIdentity].self)
	}

	init(_ items: [LXDIdentity]) {
		self.items = items
	}
}

extension LXDResponse where T == LXDIdentityListMetadata {
	static func syncIdentities(_ items: [LXDIdentity]) -> LXDResponse<LXDIdentityListMetadata> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: LXDIdentityListMetadata(items))
	}
}

// MARK: - Identity Models

struct LXDIdentity: Content {
	var authenticationMethod: String
	var type: String
	var id: String
	var name: String
	var groups: [String]
	var tlsCertificate: String

	enum CodingKeys: String, CodingKey {
		case type, id, name, groups
		case authenticationMethod = "authentication_method"
		case tlsCertificate = "tls_certificate"
	}
}

struct LXDIdentityPut: Content {
	var groups: [String]?
	var tlsCertificate: String?

	enum CodingKeys: String, CodingKey {
		case groups
		case tlsCertificate = "tls_certificate"
	}
}

/// Body for POST /1.0/auth/identities/tls
struct LXDIdentitiesTLSPost: Content {
	var name: String
	var trustToken: String?
	var token: Bool?
	var certificate: String?
	var groups: [String]?

	enum CodingKeys: String, CodingKey {
		case name, token, certificate, groups
		case trustToken = "trust_token"
	}
}

/// Body for POST /1.0/auth/identities/bearer
struct LXDIdentitiesBearerPost: Content {
	var type: String
	var name: String
	var groups: [String]?
}

struct LXDIdentityBearerToken: Content {
	var token: String
}

struct LXDIdentityBearerTokenPost: Content {
	var expiry: String?
}

/// Returned by GET /1.0/auth/identities/current
struct LXDIdentityInfo: Content {
	var authenticationMethod: String
	var type: String
	var id: String
	var name: String
	var groups: [String]
	var tlsCertificate: String
	var effectiveGroups: [String]
	var effectivePermissions: [LXDAuthGroupPermission]
	var fineGrained: Bool
	var expiresAt: String?

	enum CodingKeys: String, CodingKey {
		case type, id, name, groups
		case authenticationMethod = "authentication_method"
		case tlsCertificate = "tls_certificate"
		case effectiveGroups = "effective_groups"
		case effectivePermissions = "effective_permissions"
		case fineGrained = "fine_grained"
		case expiresAt = "expires_at"
	}
}

// MARK: - Auth Group Models

struct LXDAuthGroupPermission: Content {
	var entityType: String
	var url: String
	var entitlement: String

	enum CodingKeys: String, CodingKey {
		case entityType = "entity_type"
		case url
		case entitlement
	}
}

struct LXDAuthGroupIdentities: Content {
	var oidc: [String]
	var tls: [String]
}

struct LXDAuthGroup: Content {
	var name: String
	var description: String
	var permissions: [LXDAuthGroupPermission]
	var identities: LXDAuthGroupIdentities
	var identityProviderGroups: [String]

	enum CodingKeys: String, CodingKey {
		case name, description, permissions, identities
		case identityProviderGroups = "identity_provider_groups"
	}
}

/// Body for POST /1.0/auth/groups (create) and PUT/PATCH (update).
struct LXDAuthGroupWriteRequest: Content {
	var name: String?
	var description: String?
	var permissions: [LXDAuthGroupPermission]?
	var identities: LXDAuthGroupIdentities?
	var identityProviderGroups: [String]?

	enum CodingKeys: String, CodingKey {
		case name, description, permissions, identities
		case identityProviderGroups = "identity_provider_groups"
	}
}

// MARK: - Image List Metadata

/// Encodes/decodes as a plain JSON array of LXDImage.
struct LXDImageListMetadata: Content {
	var items: [LXDImage]

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(items)
	}

	init(from decoder: Decoder) throws {
		items = try decoder.singleValueContainer().decode([LXDImage].self)
	}

	init(_ items: [LXDImage]) {
		self.items = items
	}
}

extension LXDResponse where T == LXDImageListMetadata {
	static func syncImages(_ items: [LXDImage]) -> LXDResponse<LXDImageListMetadata> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: LXDImageListMetadata(items))
	}
}

// MARK: - Image Models

struct LXDImage: Content {
	var aliases: [LXDImageAlias]
	var architecture: String
	var autoUpdate: Bool
	var cached: Bool
	var createdAt: String
	var expiresAt: String
	var filename: String
	var fingerprint: String
	var lastUsedAt: String
	var `public`: Bool
	var size: Int
	var type: String
	var uploadedAt: String

	enum CodingKeys: String, CodingKey {
		case aliases, architecture, cached, filename, fingerprint, size, type
		case autoUpdate = "auto_update"
		case createdAt = "created_at"
		case expiresAt = "expires_at"
		case lastUsedAt = "last_used_at"
		case `public` = "public"
		case uploadedAt = "uploaded_at"
	}
}

struct LXDImageAlias: Content {
	var description: String
	var name: String
}

// MARK: - Certificate List Metadata

/// Encodes/decodes as a plain JSON array of LXDCertificate.
struct LXDCertificateListMetadata: Content {
	var items: [LXDCertificate]

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(items)
	}

	init(from decoder: Decoder) throws {
		items = try decoder.singleValueContainer().decode([LXDCertificate].self)
	}

	init(_ items: [LXDCertificate]) {
		self.items = items
	}
}

extension LXDResponse where T == LXDCertificateListMetadata {
	static func syncCertificates(_ items: [LXDCertificate]) -> LXDResponse<LXDCertificateListMetadata> {
		LXDResponse(type: "sync", status: "Success", statusCode: 200, operation: "", errorCode: 0, error: "", metadata: LXDCertificateListMetadata(items))
	}
}

// MARK: - Certificate Models

struct LXDCertificate: Content {
	var name: String
	var type: String
	var restricted: Bool
	var projects: [String]
	var certificate: String
	var fingerprint: String
}

struct LXDCertificatesPost: Content {
	var name: String
	var type: String
	var restricted: Bool
	var projects: [String]?
	var certificate: String?
	var password: String?
	var trustToken: String?
	var token: Bool?

	enum CodingKeys: String, CodingKey {
		case name, type, restricted, projects, certificate, password, token
		case trustToken = "trust_token"
	}
}

struct LXDCertificatePut: Content {
	var name: String?
	var type: String?
	var restricted: Bool?
	var projects: [String]?
	var certificate: String?
}

// MARK: - Console Request

/// Body for POST /1.0/instances/{name}/console.
struct LXDConsoleRequest: Content {
	/// Terminal rows.
	var height: Int?
	/// Terminal columns.
	var width: Int?
	/// Console type: "console" (text TTY) or "vga" (graphical).
	var type: String?
}

// MARK: - Exec Request / Response

/// Body for POST /1.0/instances/{name}/exec.
struct LXDExecRequest: Content {
	var command: [String]
	var environment: [String: String]?
	var user: Int?
	var group: Int?
	var cwd: String?
	/// Terminal rows (used when interactive = true).
	var height: Int?
	/// Terminal columns (used when interactive = true).
	var width: Int?
	/// If true a single bidirectional PTY fd is used; otherwise separate stdin/stdout/stderr fds.
	var interactive: Bool?
	/// If true the server waits for all WebSocket fds to connect before running.
	var waitForWebsocket: Bool?
	var recordOutput: Bool?
	var discard: Bool?

	enum CodingKeys: String, CodingKey {
		case command, environment, user, group, cwd, height, width, interactive, discard
		case waitForWebsocket = "wait-for-websocket"
		case recordOutput = "record-output"
	}
}

/// Inner metadata of a websocket-type exec operation — carries the per-fd WebSocket secrets.
struct LXDExecFDsMetadata: Content {
	var fds: [String: String]
}

/// Operation metadata envelope used specifically for exec (type = "websocket").
struct LXDExecOperationMeta: Content {
	var id: String
	var type: String
	var description: String
	var createdAt: String
	var updatedAt: String
	var status: String
	var statusCode: Int
	var resources: [String: [String]]
	var metadata: LXDExecFDsMetadata
	var mayCancel: Bool
	var error: String

	enum CodingKeys: String, CodingKey {
		case id, type, description, resources, metadata, error, status
		case createdAt = "created_at"
		case updatedAt = "updated_at"
		case statusCode = "status_code"
		case mayCancel = "may_cancel"
	}
}

/// Top-level async response returned by POST /1.0/instances/{name}/exec.
struct LXDExecAsyncResponse: Content {
	var type: String
	var status: String
	var statusCode: Int
	var operation: String
	var errorCode: Int
	var error: String
	var metadata: LXDExecOperationMeta

	enum CodingKeys: String, CodingKey {
		case type, status, operation, error, metadata
		case statusCode = "status_code"
		case errorCode = "error_code"
	}

	/// Creates a ready-to-return async response with freshly-generated WebSocket secrets.
	/// - Parameters:
	///   - instanceName: VM name (used in description and resource URLs).
	///   - fds: Mapping of fd name ("0", "1", "2", "control") → WebSocket secret UUID string.
	/// - Returns: An `LXDExecAsyncResponse` and the operation id that was assigned.
	static func make(instanceName: String, metadatas: [String: String]) -> (response: LXDExecAsyncResponse, operationId: String) {
		let id = UUID().uuidString.lowercased()
		let now = ISO8601DateFormatter().string(from: Date())
		let meta = LXDExecOperationMeta(
			id: id,
			type: "websocket",
			description: "Executing in instance \(instanceName)",
			createdAt: now,
			updatedAt: now,
			status: "Running",
			statusCode: 103,
			resources: ["instances": ["/1.0/instances/\(instanceName)"]],
			metadata: LXDExecFDsMetadata(fds: metadatas),
			mayCancel: false,
			error: ""
		)
		let resp = LXDExecAsyncResponse(
			type: "async",
			status: "Operation created",
			statusCode: 100,
			operation: "/1.0/operations/\(id)",
			errorCode: 0,
			error: "",
			metadata: meta
		)
		return (resp, id)
	}
}
