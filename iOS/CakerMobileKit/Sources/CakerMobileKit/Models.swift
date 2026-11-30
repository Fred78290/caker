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
	public var created: Date?
	public var lastUsed: Date?

	public init(
		name: String, state: VirtualMachineState, source: String = "", ipAddress: String? = nil, diskSize: UInt64 = 0, sizeOnDisk: UInt64 = 0,
		cpuCount: UInt32? = nil, memorySize: UInt64? = nil, osName: String? = nil, osRelease: String? = nil, isMacOS: Bool = false,
		created: Date? = nil, lastUsed: Date? = nil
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
	public var uptime: UInt64?
	public var cpuCount: Int32
	public var cpuUsage: Double?
	public var memoryTotal: UInt64
	public var memoryUsed: UInt64
	public var ipAddresses: [String]
	public var disks: [Disk]
	public var networks: [Network]
	public var mounts: [String]
	public var processes: Int32?

	public init(_ infos: Caked_Caked.Reply.VirtualMachineReply.StatusReply.InfoReply) {
		self.name = infos.name
		self.state = VirtualMachineState(infos.status)
		self.osName = infos.osname
		self.release = infos.hasRelease ? infos.release : nil
		self.hostname = infos.hasHostname ? infos.hostname : nil
		self.agentVersion = infos.agentVersion
		self.uptime = infos.hasUptime ? infos.uptime : nil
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
	public var gateway: String
	public var netmask: String
	public var running: Bool
	public var managed: Bool
	public var usedBy: Int32

	public init(_ info: Caked_Caked.Reply.NetworksReply.NetworkInfo) {
		self.name = info.name
		self.mode = info.mode
		self.description = info.description_p
		self.gateway = info.gateway
		self.netmask = info.netmask
		self.running = info.running
		self.managed = info.managed
		self.usedBy = info.used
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
