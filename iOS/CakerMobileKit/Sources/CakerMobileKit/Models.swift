//
//  Models.swift
//  CakerMobileKit
//
//  Plain values built from caked's replies, so the views don't depend on the protobuf types.
//
import CakedProtocol
import Foundation

public enum VirtualMachineState: String, Sendable, Hashable, CaseIterable {
	case stopped
	case running
	case paused
	case provisioning
	case restarting
	case error
	case unknown

	/// The `state` string of a list entry ("running", "stopped", ...).
	public init(listState: String) {
		self = VirtualMachineState(rawValue: listState.lowercased()) ?? .unknown
	}

	/// A status pushed by the GrandCentralDispatcher stream. `nil` for the ones that are not a state (deleted, new).
	public init?(_ status: Caked_Caked.VirtualMachineStatus) {
		switch status {
		case .stopped:
			self = .stopped
		case .running, .agentReady:
			self = .running
		case .paused:
			self = .paused
		case .provisioning:
			self = .provisioning
		case .restarting:
			self = .restarting
		case .error:
			self = .error
		case .deleted, .new, .UNRECOGNIZED:
			return nil
		}
	}

	public var isRunning: Bool {
		self == .running || self == .provisioning || self == .restarting
	}

	public var canStart: Bool {
		self == .stopped || self == .paused || self == .error || self == .unknown
	}

	public var canStop: Bool {
		self == .running || self == .paused || self == .provisioning || self == .restarting
	}

	public var canSuspend: Bool {
		self == .running
	}
}

public struct VirtualMachineSummary: Identifiable, Hashable, Sendable {
	public var id: String { name }

	public var name: String
	public var state: VirtualMachineState
	public var source: String
	public var ipAddress: String?
	public var diskSize: UInt64
	public var sizeOnDisk: UInt64
	public var cpuCount: UInt32?
	/// In bytes.
	public var memorySize: UInt64?
	public var osName: String?
	public var osRelease: String?
	public var isMacOS: Bool
	/// Built from a container image: it has no screen, so no console, only the shell.
	public var isContainer: Bool
	public var created: Date?
	public var lastUsed: Date?

	public init(
		name: String, state: VirtualMachineState, source: String = "", ipAddress: String? = nil, diskSize: UInt64 = 0, sizeOnDisk: UInt64 = 0,
		cpuCount: UInt32? = nil, memorySize: UInt64? = nil, osName: String? = nil, osRelease: String? = nil, isMacOS: Bool = false,
		isContainer: Bool = false, created: Date? = nil, lastUsed: Date? = nil
	) {
		self.name = name
		self.state = state
		self.source = source
		self.ipAddress = ipAddress
		self.diskSize = diskSize
		self.sizeOnDisk = sizeOnDisk
		self.cpuCount = cpuCount
		self.memorySize = memorySize
		self.osName = osName
		self.osRelease = osRelease
		self.isMacOS = isMacOS
		self.isContainer = isContainer
		self.created = created
		self.lastUsed = lastUsed
	}

	public init(_ info: Caked_Caked.Reply.VirtualMachineReply.VirtualMachineInfoReply.VirtualMachineInfo) {
		let config = info.hasConfiguration ? info.configuration : nil

		self.init(
			name: info.name,
			state: VirtualMachineState(listState: info.state),
			source: info.source,
			ipAddress: info.hasIp && info.ip.isEmpty == false ? info.ip : nil,
			diskSize: info.diskSize,
			sizeOnDisk: info.sizeOnDisk,
			cpuCount: config?.cpuCount,
			memorySize: config?.memorySize,
			osName: config.flatMap { $0.osName.isEmpty ? nil : $0.osName },
			osRelease: config.flatMap { $0.osRelease.isEmpty ? nil : $0.osRelease },
			isMacOS: config?.os == .darwin,
			isContainer: info.type == "container",
			created: info.hasCreated ? Date(timeIntervalSince1970: info.created) : nil,
			lastUsed: info.hasLastUsed ? Date(timeIntervalSince1970: info.lastUsed) : nil
		)
	}
}

/// What the agent in a running VM reports (`Info` call).
public struct VirtualMachineDetails: Hashable, Sendable {
	public struct Disk: Hashable, Sendable {
		public var device: String
		public var mount: String
		public var size: UInt64
		public var used: UInt64
	}

	public struct Network: Hashable, Sendable {
		public var network: String
		public var mode: String?
		public var macAddress: String?
		public var addresses: [String]
	}

	public var name: String
	public var state: VirtualMachineState?
	public var osName: String
	public var release: String?
	public var hostname: String?
	public var agentVersion: String
	/// The agent the service would install; empty from a caked that doesn't say.
	public var installerAgentVersion: String
	/// How long the guest has been up, in seconds.
	public var uptime: TimeInterval?
	public var cpuCount: Int32
	public var cpuUsage: Double?
	public var memoryTotal: UInt64
	public var memoryUsed: UInt64
	public var ipAddresses: [String]
	public var disks: [Disk]
	public var networks: [Network]
	public var mounts: [String]
	public var processes: Int32?

	/// The agent reports nanoseconds. Its Linux and macOS builds take them from the sub-second parts of two dates only,
	/// which gives less than a second, or a negative number wrapped around to centuries: neither is an uptime.
	static func uptime(nanoseconds: UInt64) -> TimeInterval? {
		let seconds = TimeInterval(nanoseconds) / 1_000_000_000

		return seconds >= 1 && seconds < 100 * 365 * 86400 ? seconds : nil
	}

	public init(_ infos: Caked_Caked.Reply.VirtualMachineReply.StatusReply.InfoReply) {
		self.name = infos.name
		self.state = VirtualMachineState(infos.status)
		self.osName = infos.osname
		self.release = infos.hasRelease ? infos.release : nil
		self.hostname = infos.hasHostname ? infos.hostname : nil
		self.agentVersion = infos.agentVersion
		self.installerAgentVersion = infos.installerAgentVersion
		self.uptime = infos.hasUptime ? Self.uptime(nanoseconds: infos.uptime) : nil
		self.cpuCount = infos.cpuCount
		self.cpuUsage = infos.hasCpu ? infos.cpu.totalUsagePercent : nil
		self.memoryTotal = infos.memory.total
		self.memoryUsed = infos.memory.used
		self.ipAddresses = infos.ipaddresses
		self.disks = infos.diskInfos.map { Disk(device: $0.device, mount: $0.mount, size: $0.size, used: $0.used) }
		self.networks = infos.networks.map {
			Network(network: $0.network, mode: $0.hasMode ? $0.mode : nil, macAddress: $0.hasMacAddress ? $0.macAddress : nil, addresses: $0.ipAddresses)
		}
		self.mounts = infos.mounts
		self.processes = infos.hasNumOfProcesses ? infos.numOfProcesses : nil
	}

	/// The version an update would bring, nil when the guest already runs it (or newer) or either version is unknown.
	public var availableAgentVersion: String? {
		agentVersion.isEmpty || installerAgentVersion.isEmpty || agentIsCurrent ? nil : installerAgentVersion
	}

	/// True when the guest already runs the version the service installs, or a newer one (a service whose knowledge of the
	/// latest release lags behind must not offer a downgrade): running the install again is a reinstall.
	public var agentIsCurrent: Bool {
		guard !agentVersion.isEmpty, !installerAgentVersion.isEmpty else {
			return false
		}

		if agentVersion == installerAgentVersion {
			return true
		}

		guard let agent = Self.releaseNumbers(agentVersion), let installer = Self.releaseNumbers(installerAgentVersion) else {
			return false
		}

		return !agent.lexicographicallyPrecedes(installer)
	}

	/// True when the guest runs a newer release than the service installs: running the install would downgrade it.
	public var agentIsNewer: Bool {
		agentIsCurrent && agentVersion != installerAgentVersion
	}

	/// The numbers of a `v1.2.3` cakeagent tag, nil for anything else (a development build).
	private static func releaseNumbers(_ version: String) -> [Int]? {
		guard version.hasPrefix("v") else {
			return nil
		}

		let parts = version.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
		let numbers = parts.compactMap { Int($0) }

		return parts.count == 3 && numbers.count == 3 ? numbers : nil
	}
}

/// CPU and memory of a running VM, pushed by the GrandCentralDispatcher stream.
public struct VirtualMachineUsage: Hashable, Sendable {
	public var cpuCount: Int32
	public var cpuPercent: Double
	public var memoryTotal: UInt64
	public var memoryUsed: UInt64

	public init(cpuCount: Int32, cpuPercent: Double, memoryTotal: UInt64, memoryUsed: UInt64) {
		self.cpuCount = cpuCount
		self.cpuPercent = cpuPercent
		self.memoryTotal = memoryTotal
		self.memoryUsed = memoryUsed
	}

	public init(_ usage: Caked_Caked.Reply.CurrentUsageReply) {
		self.init(cpuCount: usage.cpuCount, cpuPercent: usage.cpuInfos.totalUsagePercent, memoryTotal: usage.memory.total, memoryUsed: usage.memory.used)
	}

	public var memoryFraction: Double {
		memoryTotal == 0 ? 0 : Double(memoryUsed) / Double(memoryTotal)
	}
}

public struct NetworkSummary: Identifiable, Hashable, Sendable {
	public var id: String { name }

	public var name: String
	public var mode: String
	public var description: String
	/// The host's address with its prefix (`192.168.105.1/24`), sometimes without it.
	public var gateway: String
	/// The end of the DHCP range, sometimes with the prefix too.
	public var dhcpEnd: String
	public var netmask: String
	public var running: Bool
	public var managed: Bool
	public var dns: Bool
	/// VMs whose configuration names the network.
	public var usedBy: Int32
	/// Running VMs attached to it.
	public var activeUsers: Int32

	public init(
		name: String, mode: String = "shared", description: String = "", gateway: String = "", dhcpEnd: String = "", netmask: String = "", running: Bool = false,
		managed: Bool = true, dns: Bool = false, usedBy: Int32 = 0, activeUsers: Int32 = 0
	) {
		self.name = name
		self.mode = mode
		self.description = description
		self.gateway = gateway
		self.dhcpEnd = dhcpEnd
		self.netmask = netmask
		self.running = running
		self.managed = managed
		self.dns = dns
		self.usedBy = usedBy
		self.activeUsers = activeUsers
	}

	public init(_ info: Caked_Caked.Reply.NetworksReply.NetworkInfo) {
		self.init(
			name: info.name, mode: info.mode, description: info.description_p, gateway: info.gateway, dhcpEnd: info.dhcpEnd, netmask: info.netmask, running: info.running,
			managed: info.managed, dns: info.dns, usedBy: info.used, activeUsers: info.active)
	}

	/// The gateway without its prefix: the start of the DHCP range.
	public var dhcpStart: String {
		String(gateway.split(separator: "/").first ?? "")
	}

	/// The end of the DHCP range without the prefix caked may add (`192.168.105.254/24`).
	public var dhcpEndAddress: String {
		String(dhcpEnd.split(separator: "/").first ?? "")
	}

	/// The netmask caked sent, else the one of the gateway's prefix.
	public var effectiveNetmask: String {
		if netmask.isEmpty == false {
			return netmask
		}

		let parts = gateway.split(separator: "/")

		guard parts.count == 2, let prefix = Int(parts[1]), (0...32).contains(prefix) else {
			return ""
		}

		let mask: UInt32 = prefix == 0 ? 0 : UInt32.max << (32 - prefix)

		return NetworkSettings.ipv4String(mask)
	}

	/// What Caker.app lets you edit: a caked-managed shared or host network, not the default one, that no running VM uses.
	public var canBeEdited: Bool {
		managed && ["shared", "host"].contains(mode) && name != "default" && activeUsers == 0
	}

	/// Why the network can't be edited, nil when it can.
	public var editBlocker: String? {
		if name == "default" {
			return String(localized: "The default network is set in Caker's settings on the Mac.")
		}

		if managed == false || ["shared", "host"].contains(mode) == false {
			return String(localized: "Only networks created by caked can be changed.")
		}

		if activeUsers > 0 {
			return String(localized: "Stop the VMs using this network to change it.")
		}

		return nil
	}
}

public struct TaskSummary: Identifiable, Hashable, Sendable {
	public var id: String
	public var title: String

	public init(id: String, title: String) {
		self.id = id
		self.title = title
	}
}

/// One event of the GrandCentralDispatcher stream that concerns a VM.
public enum VirtualMachineEvent: Sendable, Equatable {
	case state(name: String, VirtualMachineState)
	case deleted(name: String)
	case created(name: String)
	case screenshot(name: String, Data)
	case usage(name: String, VirtualMachineUsage)
	case failure(name: String, String)
	/// Something else changed (networks, templates, remotes): the caller may reload.
	case other

	/// Turns one status of the stream into an event.
	public init(_ status: Caked_Caked.Reply.CurrentStatusReply.CurrentStatus) {
		switch status.message {
		case .status(let value):
			switch value {
			case .deleted:
				self = .deleted(name: status.name)
			case .new:
				self = .created(name: status.name)
			default:
				if let state = VirtualMachineState(value) {
					self = .state(name: status.name, state)
				} else {
					self = .other
				}
			}
		case .screenshot(let data):
			self = .screenshot(name: status.name, data)
		case .usage(let usage):
			self = .usage(name: status.name, VirtualMachineUsage(usage))
		case .failure(let reason):
			self = .failure(name: status.name, reason)
		default:
			self = .other
		}
	}
}
