import CakeAgentLib
//
//  VMInfos.swift
//  Caker
//
//  Created by Frederic BOLTZ on 12/04/2025.
//
import Foundation
import TextTable

public typealias VirtualMachineInfos = [VirtualMachineInfo]

extension VirtualMachineInfos {
	public init(_ from: [Caked_VirtualMachineInfo]) {
		self = from.compactMap {
			VirtualMachineInfo($0)
		}
	}
}

extension Caked_InfoReplyCpuCoreInfo {
	var asCakeAgentLib: CpuInformations.CpuCoreInfo {
		CpuInformations.CpuCoreInfo(
			coreID: self.coreID,
			usagePercent: self.usagePercent,
			user: self.user,
			system: self.system,
			idle: self.idle,
			iowait: self.iowait,
			irq: self.irq,
			softirq: self.softirq,
			steal: self.steal,
			guest: self.guest,
			guestNice: self.guestNice)
	}
}

extension Caked_InfoReplyCpuInfo {
	var asCakeAgentLib: CpuInformations {
		CpuInformations(
			totalUsagePercent: self.totalUsagePercent,
			user: self.user,
			system: self.system,
			idle: self.idle,
			iowait: self.iowait,
			irq: self.irq,
			softirq: self.softirq,
			steal: self.steal,
			guest: self.guest,
			guestNice: self.guestNice,
			cores: self.cores.map(\.asCakeAgentLib))
	}
}

public struct VMInformations: Sendable, Codable {
	public enum Status: String, Sendable, Codable {
		case running
		case stopped
		case provisioning
		case restarting
		case unknown

		public init(_ from: Caked_VirtualMachineStatus) {
			switch from {
			case .stopped:
				self = .stopped
			case .running:
				self = .running
			case .provisioning:
				self = .provisioning
			case .restarting:
				self = .restarting
			default:
				self = .unknown
			}
		}

		public init(_ from: CakeAgentLib.Status) {
			switch from {
			case .running: self = .running
			case .stopped: self = .stopped
			default: self = .unknown
			}
		}
	}

	public var name: String
	public var version: String?
	public var uptime: UInt64?
	public var memory: InfoReply.MemoryInfo?
	public var numOfProcesses: Int32
	public var cpuCount: Int32
	public var diskInfos: [DiskInfo]
	public var ipaddresses: [String]
	public var osname: String
	public var hostname: String?
	public var release: String?
	public var mounts: [String]?
	public var status: Status
	public var attachedNetworks: [AttachedNetwork]?
	public var tunnelInfos: [TunnelInfo]?
	public var socketInfos: [SocketInfo]?
	public var vncURL: [String]?
	public var screenSize: ViewSize?
	public var cpuInfos: CpuInformations?
	public var agentVersion: String?

	public static func with(
		_ populator: (inout Self) throws -> Void
	) rethrows -> Self {
		var message = Self()
		try populator(&message)
		return message
	}

	public init() {
		self.name = String.empty
		self.version = nil
		self.uptime = 0
		self.memory = nil
		self.cpuCount = 0
		self.diskInfos = []
		self.ipaddresses = []
		self.osname = String.empty
		self.hostname = nil
		self.release = nil
		self.status = .stopped
		self.mounts = nil
		self.attachedNetworks = nil
		self.tunnelInfos = nil
		self.socketInfos = nil
		self.cpuInfos = nil
		self.agentVersion = nil
		self.numOfProcesses = 0
	}

	public init(_ from: InfoReply, networks: [BridgeAttachement], vncURL: [String]? = nil, screenSize: ViewSize? = nil) {
		let networksByName: [String: BridgeAttachement] = networks.reduce(into: [:]) { result, network in
			result[network.network] = network
		}

		self.name = from.name
		self.version = from.version
		self.uptime = from.uptime
		self.memory = from.memory
		self.cpuCount = from.cpuCount
		self.diskInfos = from.diskInfos
		self.ipaddresses = from.ipaddresses
		self.osname = from.osname
		self.hostname = from.hostname
		self.release = from.release
		self.mounts = from.mounts
		self.status = Status(from.status)
		self.attachedNetworks = nil
		self.tunnelInfos = nil
		self.socketInfos = nil
		self.cpuInfos = from.cpuInfo
		self.agentVersion = from.agentVersion
		self.numOfProcesses = from.numOfProcesses
		self.vncURL = vncURL
		self.screenSize = screenSize
		self.attachedNetworks = from.attachedNetworks?.map { inf in
			if let network = networksByName[inf.network] {
				return AttachedNetwork(network: inf.network, mode: network.mode?.description ?? nil, macAddress: inf.macAddress, ipAddresses: inf.ipAddresses)
			}
				
			return inf
		}
	}

	public init(_ from: Caked_InfoReply) {
		self.name = from.name
		self.version = from.version
		self.uptime = from.uptime
		self.cpuCount = from.cpuCount
		self.ipaddresses = from.ipaddresses
		self.osname = from.osname
		self.hostname = from.hostname
		self.release = from.release
		self.mounts = from.mounts
		self.status = Status(from.status)
		self.agentVersion = from.agentVersion
		self.numOfProcesses = from.numOfProcesses

		self.attachedNetworks = from.networks.map {
			AttachedNetwork($0)
		}

		self.tunnelInfos = from.tunnels.compactMap {
			switch $0.tunnel {
			case .forward(let v):
				TunnelInfo(forward: .init(proto: v.protocol.mappedPort, host: Int(v.host), guest: Int(v.guest)))
			case .unixDomain(let v):
				TunnelInfo(unixDomain: .init(proto: v.protocol.mappedPort, host: v.host, guest: v.guest))
			case .none:
				nil
			}
		}

		self.socketInfos = from.sockets.map {
			SocketInfo(mode: .init(rawValue: $0.mode.rawValue)!, host: $0.host, port: $0.port)
		}

		self.diskInfos = from.diskInfos.map {
			DiskInfo(device: $0.device, mount: $0.mount, fsType: $0.fsType, total: $0.size, free: $0.free, used: $0.used)
		}

		self.memory = .with {
			$0.total = from.memory.total
			$0.free = from.memory.free
			$0.used = from.memory.used
			$0.swapTotal = from.memory.swapTotal
			$0.swapFree = from.memory.swapFree
			$0.swapUsed = from.memory.swapUsed
		}

		if from.hasCpu {
			self.cpuInfos = from.cpu.asCakeAgentLib
		}
		
		self.vncURL	= from.vncURL
		
		if from.hasScreenSize {
			let screenSize = from.screenSize
			self.screenSize = .init(width: Int(screenSize.width), height: Int(screenSize.height))
		}
	}

	public var caked: Caked_InfoReply {
		Caked_InfoReply.with { reply in
			reply.name = self.name
			reply.diskInfos = self.diskInfos.map { diskInfos in
				Caked_InfoReply.DiskInfo.with {
					$0.device = diskInfos.device
					$0.mount = diskInfos.mount
					$0.fsType = diskInfos.fsType
					$0.size = diskInfos.total
					$0.free = diskInfos.free
					$0.used = diskInfos.used
				}
			}

			if let version = self.version {
				reply.version = version
			}

			if let uptime = self.uptime {
				reply.uptime = uptime
			}

			if let agentVersion = self.agentVersion {
				reply.agentVersion = agentVersion
			}

			if let memory = self.memory {
				reply.memory = Caked.MemoryInfo.with {
					if let total = memory.total {
						$0.total = total
					}
					
					if let free = memory.free {
						$0.free = free
					}
					
					if let used = memory.used {
						$0.used = used
					}

					if let swapTotal = memory.swapTotal {
						$0.swapTotal = swapTotal
					}
					
					if let swapFree = memory.swapFree {
						$0.swapFree = swapFree
					}
					
					if let swapUsed = memory.swapUsed {
						$0.swapUsed = swapUsed
					}
				}
			}

			reply.cpuCount = self.cpuCount
			reply.ipaddresses = self.ipaddresses
			reply.osname = self.osname

			if let release = self.release {
				reply.release = release
			}

			if let hostname = self.hostname {
				reply.hostname = hostname
			}

			if let mounts = self.mounts {
				reply.mounts = mounts
			}

			reply.status = .init(self.status)

			if let attachedNetworks = self.attachedNetworks {
				reply.networks = attachedNetworks.map { Caked_InfoReply.AttachedNetwork($0) }
			}

			if let tunnelInfos = self.tunnelInfos {
				reply.tunnels = tunnelInfos.compactMap { Caked_InfoReply.TunnelInfo($0) }
			}

			if let sockets = self.socketInfos {
				reply.sockets = sockets.map { Caked_InfoReply.SocketInfo($0) }
			}

			reply.vncURL = self.vncURL ?? []
			if let screenSize = self.screenSize {
				reply.screenSize = .with {
					$0.width = Int32(screenSize.width)
					$0.height = Int32(screenSize.height)
				}
			}

			if let cpuInfos = self.cpuInfos {
				reply.cpu = .with {
					$0.totalUsagePercent = cpuInfos.totalUsagePercent
					$0.user = cpuInfos.user
					$0.system = cpuInfos.system
					$0.idle = cpuInfos.idle
					$0.iowait = cpuInfos.iowait
					$0.irq = cpuInfos.irq
					$0.softirq = cpuInfos.softirq
					$0.steal = cpuInfos.steal
					$0.guest = cpuInfos.guest
					$0.guestNice = cpuInfos.guestNice
					$0.cores = cpuInfos.cores.map { core in
						.with {
							$0.coreID = core.coreID
							$0.usagePercent = core.usagePercent
							$0.user = core.user
							$0.system = core.system
							$0.idle = core.idle
							$0.iowait = core.iowait
							$0.irq = core.irq
							$0.softirq = core.softirq
							$0.steal = core.steal
							$0.guest = core.guest
							$0.guestNice = core.guestNice
						}
					}
				}
			}
		}
	}
}

public struct SuspendedObject: Codable {
	public let name: String
	public let suspended: Bool
	public let reason: String

	public init(_ from: Caked_SuspendedObject) {
		self.name = from.name
		self.suspended = from.suspended
		self.reason = from.reason
	}

	public init(name: String, suspended: Bool, reason: String) {
		self.name = name
		self.suspended = suspended
		self.reason = reason
	}

	public var caked: Caked_SuspendedObject {
		Caked_SuspendedObject.with { object in
			object.name = name
			object.suspended = suspended
			object.reason = reason
		}
	}
}

public struct SuspendReply: Codable {
	public let objects: [SuspendedObject]
	public let success: Bool
	public let reason: String

	public init(objects: [SuspendedObject], success: Bool, reason: String) {
		self.objects = objects
		self.reason = reason
		self.success = success
	}

	public init(_ from: Caked_SuspendReply) {
		self.objects = from.objects.map{ SuspendedObject($0) }
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_SuspendReply {
		Caked_SuspendReply.with { object in
			object.objects = self.objects.map(\.caked)
			object.success = self.success
			object.reason = self.reason
		}
	}
}

public struct StoppedObject: Codable {
	public let name: String
	public let stopped: Bool
	public let reason: String

	public init(_ from: Caked_StoppedObject) {
		self.name = from.name
		self.stopped = from.stopped
		self.reason = from.reason
	}

	public init(name: String, stopped: Bool, reason: String) {
		self.name = name
		self.stopped = stopped
		self.reason = reason
	}

	public var caked: Caked_StoppedObject {
		Caked_StoppedObject.with { object in
			object.name = name
			object.stopped = stopped
			object.reason = reason
		}
	}
}

public struct StopReply: Codable {
	public let objects: [StoppedObject]
	public let success: Bool
	public let reason: String

	public init(objects: [StoppedObject], success: Bool, reason: String) {
		self.objects = objects
		self.reason = reason
		self.success = success
	}

	public init(_ from: Caked_StopReply) {
		self.objects = from.objects.map { StoppedObject($0) }
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_StopReply {
		Caked_StopReply.with { object in
			object.objects = self.objects.map(\.caked)
			object.success = self.success
			object.reason = self.reason
		}
	}
}

public struct RestartedObject: Codable {
	public var name: String
	public var restarted: Bool
	public var reason: String
	
	public init(_ from: Caked_RestartObject) {
		self.name = from.name
		self.restarted = from.restarted
		self.reason = from.reason
	}

	public init(name: String, restarted: Bool, reason: String) {
		self.name = name
		self.restarted = restarted
		self.reason = reason
	}

	public var caked: Caked_RestartObject {
		Caked_RestartObject.with { object in
			object.name = name
			object.restarted = restarted
			object.reason = reason
		}
	}
}

public struct RestartReply: Codable {
	public let objects: [RestartedObject]
	public let success: Bool
	public let reason: String

	public init(objects: [RestartedObject], success: Bool, reason: String) {
		self.objects = objects
		self.reason = reason
		self.success = success
	}

	public init(_ from: Caked_RestartReply) {
		self.objects = from.objects.map { RestartedObject($0) }
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_RestartReply {
		Caked_RestartReply.with { object in
			object.objects = self.objects.map(\.caked)
			object.success = self.success
			object.reason = self.reason
		}
	}
}

public struct DeletedObject: Codable {
	public let source: String
	public let name: String
	public let deleted: Bool
	public let reason: String

	public init(_ from: Caked_DeletedObject) {
		self.source = from.source
		self.name = from.name
		self.deleted = from.deleted
		self.reason = from.reason
	}

	public init(source: String, name: String, deleted: Bool, reason: String) {
		self.name = name
		self.source = source
		self.deleted = deleted
		self.reason = reason
	}

	public var caked: Caked_DeletedObject {
		Caked_DeletedObject.with { object in
			object.source = source
			object.name = name
			object.deleted = deleted
			object.reason = reason
		}
	}
}

public struct DeleteReply: Codable {
	public let objects: [DeletedObject]
	public let success: Bool
	public let reason: String

	public init(objects: [DeletedObject], success: Bool, reason: String) {
		self.objects = objects
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_DeleteReply) {
		self.success = from.success
		self.reason = from.reason
		self.objects = from.objects.map { DeletedObject($0) }
	}

	public var caked: Caked_DeleteReply {
		Caked_DeleteReply.with { object in
			object.success = success
			object.reason = reason
			object.objects = objects.map(\.caked)
		}
	}
}

public struct LaunchReply: Codable {
	public let name: String
	public let ip: String
	public let launched: Bool
	public let reason: String

	public init(_ from: Caked_LaunchReply) {
		self.name = from.name
		self.ip = from.address
		self.launched = from.launched
		self.reason = from.reason
	}

	public init(name: String, ip: String, launched: Bool, reason: String) {
		self.name = name
		self.ip = ip
		self.launched = launched
		self.reason = reason
	}

	public var caked: Caked_LaunchReply {
		Caked_LaunchReply.with { object in
			object.name = name
			object.launched = launched
			object.address = ip
			object.reason = reason
		}
	}
}

public struct StartedReply: Codable {
	public let name: String
	public let ip: String
	public let started: Bool
	public let reason: String

	public init(_ from: Caked_StartedReply) {
		self.name = from.name
		self.ip = from.address
		self.started = from.started
		self.reason = from.reason
	}

	public init(name: String, ip: String, started: Bool, reason: String) {
		self.name = name
		self.ip = ip
		self.started = started
		self.reason = reason
	}

	public var caked: Caked_StartedReply {
		Caked_StartedReply.with { object in
			object.name = name
			object.address = ip
			object.started = started
			object.reason = reason
		}
	}
}

public struct BuildedReply: Codable {
	public let name: String
	public let builded: Bool
	public let reason: String

	public init(_ from: Caked_BuildedReply) {
		self.name = from.name
		self.builded = from.builded
		self.reason = from.reason
	}

	public init(name: String, builded: Bool, reason: String) {
		self.name = name
		self.builded = builded
		self.reason = reason
	}

	public var caked: Caked_BuildedReply {
		Caked_BuildedReply.with { object in
			object.name = name
			object.builded = builded
			object.reason = reason
		}
	}
}

public struct ProvisionedReply: Sendable, Codable {
	public let name: String
	public let provisioned: Bool
	public let reason: String

	public init(_ from: Caked_ProvisionedReply) {
		self.name = from.name
		self.provisioned = from.provisioned
		self.reason = from.reason
	}

	public init(name: String, provisioned: Bool, reason: String) {
		self.name = name
		self.provisioned = provisioned
		self.reason = reason
	}

	public var caked: Caked_ProvisionedReply {
		Caked_ProvisionedReply.with { object in
			object.name = name
			object.provisioned = provisioned
			object.reason = reason
		}
	}
}

public struct ClonedReply: Codable {
	public let sourceName: String
	public let targetName: String
	public let cloned: Bool
	public let reason: String

	public init(_ from: Caked_ClonedReply) {
		self.sourceName = from.sourceName
		self.targetName = from.targetName
		self.cloned = from.cloned
		self.reason = from.reason
	}

	public init(sourceName: String, targetName: String, cloned: Bool, reason: String) {
		self.sourceName = sourceName
		self.targetName = targetName
		self.cloned = cloned
		self.reason = reason
	}

	public var caked: Caked_ClonedReply {
		Caked_ClonedReply.with { object in
			object.sourceName = sourceName
			object.targetName = targetName
			object.cloned = cloned
			object.reason = reason
		}
	}
}

public struct ConfiguredReply: Codable {
	public let name: String
	public let configured: Bool
	public let reason: String

	public init(_ from: Caked_ConfiguredReply) {
		self.name = from.name
		self.configured = from.configured
		self.reason = from.reason
	}

	public init(name: String, configured: Bool, reason: String) {
		self.name = name
		self.configured = configured
		self.reason = reason
	}

	public var caked: Caked_ConfiguredReply {
		Caked_ConfiguredReply.with { object in
			object.name = name
			object.configured = configured
			object.reason = reason
		}
	}
}

public struct DuplicatedReply: Codable, Sendable {
	public let from: String
	public let to: String
	public let duplicated: Bool
	public let reason: String

	public init(_ from: Caked_DuplicatedReply) {
		self.from = from.from
		self.to = from.to
		self.duplicated = from.duplicated
		self.reason = from.reason
	}

	public init(from: String, to: String, duplicated: Bool, reason: String) {
		self.from = from
		self.to = to
		self.duplicated = duplicated
		self.reason = reason
	}

	public var caked: Caked_DuplicatedReply {
		Caked_DuplicatedReply.with { object in
			object.from = from
			object.to = to
			object.duplicated = duplicated
			object.reason = reason
		}
	}
}

public struct ImportedReply: Codable {
	public let source: String
	public let name: String
	public let imported: Bool
	public let reason: String

	public init(_ from: Caked_ImportedReply) {
		self.source = from.source
		self.name = from.name
		self.imported = from.imported
		self.reason = from.reason
	}

	public init(source: String, name: String, imported: Bool, reason: String) {
		self.source = source
		self.name = name
		self.imported = imported
		self.reason = reason
	}

	public var caked: Caked_ImportedReply {
		Caked_ImportedReply.with { object in
			object.name = name
			object.source = source
			object.imported = imported
			object.reason = reason
		}
	}
}

public struct WaitIPReply: Codable {
	public let name: String
	public let ip: String
	public let success: Bool
	public let reason: String

	public init(_ from: Caked_WaitIPReply) {
		self.name = from.name
		self.ip = from.ip
		self.success = from.success
		self.reason = from.reason
	}

	public init(name: String, ip: String, success: Bool, reason: String) {
		self.name = name
		self.ip = ip
		self.success = success
		self.reason = reason
	}

	public var caked: Caked_WaitIPReply {
		Caked_WaitIPReply.with { object in
			object.name = name
			object.ip = ip
			object.success = success
			object.reason = reason
		}
	}
}

public struct PurgeReply: Codable {
	public let purged: Bool
	public let reason: String

	public init(_ from: Caked_PurgeReply) {
		self.purged = from.purged
		self.reason = from.reason
	}

	public init(purged: Bool, reason: String) {
		self.purged = purged
		self.reason = reason
	}

	public var caked: Caked_PurgeReply {
		Caked_PurgeReply.with { object in
			object.purged = purged
			object.reason = reason
		}
	}
}

public struct RenameReply: Codable {
	public let newName: String
	public let oldName: String
	public let renamed: Bool
	public let reason: String

	public init(_ from: Caked_RenameReply) {
		self.oldName = from.oldName
		self.newName = from.newName
		self.renamed = from.renamed
		self.reason = from.reason
	}

	public init(oldName: String, newName: String, renamed: Bool, reason: String) {
		self.oldName = oldName
		self.newName = newName
		self.renamed = renamed
		self.reason = reason
	}

	public var caked: Caked_RenameReply {
		Caked_RenameReply.with { object in
			object.oldName = oldName
			object.newName = newName
			object.renamed = renamed
			object.reason = reason
		}
	}
}

public struct VirtualMachineInfo: Codable, Identifiable, Hashable {
	public typealias ID = String

	public let type: String
	public let source: String
	public let name: String
	public let fqn: [String]
	public let instanceID: String?
	public let diskSize: UInt64
	public let sizeOnDisk: UInt64
	public let state: String
	public let mode: String
	public let ip: String?
	public let fingerprint: String?
	public let config: CakedConfiguration?
	public let vncURL: [String]?
	public let screenSize: ViewSize?
	public let created: Date?
	public let updated: Date?
	public let lastUsed: Date?

	public var id: String {
		self.instanceID ?? self.name
	}

	/// The `type` of a VM in a listing, as opposed to an entry of a cache, whose type names the cache
	public static let virtualMachineType = "vm"
	/// The `type` of a VM built from a container image: it has no screen
	public static let containerType = "container"

	/// A VM, whether it is a virtual machine in the usual sense or a container
	public var isVirtualMachine: Bool {
		self.type == Self.virtualMachineType || self.type == Self.containerType
	}

	public init(_ from: Caked_VirtualMachineInfo) {
		self.type = from.type
		self.source = from.source
		self.name = from.name
		self.fqn = from.fqn
		self.instanceID = from.instanceID
		self.diskSize = from.diskSize
		self.sizeOnDisk = from.sizeOnDisk
		self.state = from.state
		self.mode = "caked"
		self.ip = from.ip
		self.fingerprint = from.fingerprint

		if from.hasCreated {
			self.created = Date(timeIntervalSince1970: from.created)
		} else {
			self.created = nil
		}
		
		if from.hasUpdated {
			self.updated = Date(timeIntervalSince1970: from.updated)
		} else {
			self.updated = nil
		}

		if from.hasLastUsed {
			self.lastUsed = Date(timeIntervalSince1970: from.lastUsed)
		} else {
			self.lastUsed = nil
		}

		if from.vncURL.isEmpty == false {
			self.vncURL = from.vncURL
		} else {
			self.vncURL = nil
		}

		if from.hasScreenSize {
			let screenSize = from.screenSize

			self.screenSize = .init(width: Int(screenSize.width), height: Int(screenSize.height))
		} else {
			self.screenSize = nil
		}

		if from.hasConfiguration {
			self.config = CakedConfiguration(from.configuration)
		} else {
			self.config = nil
		}
	}

	public init(
		type: String = String.empty,
		source: String = String.empty,
		name: String = String.empty,
		fqn: [String] = [],
		vncURL: [String]? = nil,
		screenSize: ViewSize?,
		instanceID: String? = nil,
		diskSize: UInt64 = 0,
		sizeOnDisk: UInt64 = 0,
		state: String = "unknown",
		mode: String = "",
		ip: String? = nil,
		fingerprint: String? = nil,
		config: CakedConfiguration? = nil,
		created: Date?,
		updated: Date?,
		lastUsed: Date?
	) {
		self.type = type
		self.source = source
		self.name = name
		self.fqn = fqn
		self.vncURL = vncURL
		self.instanceID = instanceID
		self.diskSize = diskSize
		self.sizeOnDisk = sizeOnDisk
		self.state = state
		self.mode = mode
		self.ip = ip
		self.fingerprint = fingerprint
		self.config = config
		self.screenSize = screenSize
		self.created = created
		self.updated = updated
		self.lastUsed = lastUsed
	}

	public var caked: Caked_VirtualMachineInfo {
		Caked_VirtualMachineInfo.with { info in
			info.type = self.type
			info.source = self.source
			info.name = self.name
			info.fqn = self.fqn
			info.diskSize = self.diskSize
			info.sizeOnDisk = self.sizeOnDisk
			info.state = self.state
			
			if let vncURL {
				info.vncURL = vncURL
			}
			
			if let screenSize {
				info.screenSize = .with {
					$0.width = Int32(screenSize.width)
					$0.height = Int32(screenSize.height)
				}
			}
			
			if let instanceID: String = self.instanceID {
				info.instanceID = instanceID
			}
			
			if let ip = self.ip {
				info.ip = ip
			}
			
			if let fingerprint = self.fingerprint {
				info.fingerprint = fingerprint
			}
			
			if let config {
				info.configuration = config.caked
			}
			
			if let created {
				info.created = created.timeIntervalSince1970
			}
			
			if let updated {
				info.updated = updated.timeIntervalSince1970
			}
			
			if let lastUsed {
				info.lastUsed = lastUsed.timeIntervalSince1970
			}
		}
	}
}

public struct ShortVirtualMachineInfo: Codable {
	public let type: String
	public let name: String
	public let fqn: String
	public let vncURL: String
	public let instanceID: String
	public let ip: String
	public let diskSize: String
	public let sizeOnDisk: String
	public let state: String
	public let mode: String
	public let fingerprint: String

	public init(_ from: VirtualMachineInfo) {
		self.type = from.type
		self.name = from.name
		self.fqn = from.fqn.joined(separator: " ")
		self.ip = from.ip ?? String.empty
		self.instanceID = from.instanceID ?? String.empty
		self.diskSize = ByteCountFormatter.string(fromByteCount: Int64(from.diskSize), countStyle: .file)
		self.sizeOnDisk = ByteCountFormatter.string(fromByteCount: Int64(from.sizeOnDisk), countStyle: .file)
		self.state = from.state
		self.mode = from.mode
		self.fingerprint = from.fingerprint != nil ? from.fingerprint!.substring(..<12) : String.empty
		if let vncURL = from.vncURL {
			self.vncURL = vncURL.first ?? String.empty
		} else {
			self.vncURL = String.empty
		}
	}
}

public struct VirtualMachineStatusReply: Codable {
	public let infos: VMInformations
	public let success: Bool
	public let reason: String
	
	public init(infos: VMInformations, success: Bool, reason: String) {
		self.infos = infos
		self.success = success
		self.reason = reason
	}
	
	public init(_ from: Caked_VirtualMachineStatusReply) throws {
		self.success = from.success
		self.reason = from.reason
		self.infos = VMInformations(from.infos)
	}
	
	public var caked: Caked_VirtualMachineStatusReply {
		Caked_VirtualMachineStatusReply.with {
			$0.infos = self.infos.caked
			$0.success = self.success
			$0.reason = self.reason
		}
	}
	
	public func caked(config: VirtualMachineConfiguration) -> Caked_VirtualMachineStatusReply {
		Caked_VirtualMachineStatusReply.with {
			$0.infos = self.infos.caked
			$0.config = config.caked
			$0.success = self.success
			$0.reason = self.reason
		}
	}
}

public struct VirtualMachineInfoReply: Codable {
	public let infos: [VirtualMachineInfo]
	public let success: Bool
	public let reason: String

	public init(infos: [VirtualMachineInfo], success: Bool, reason: String) {
		self.infos = infos
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_VirtualMachineInfoReply) throws {
		self.success = from.success
		self.reason = from.reason
		self.infos = from.infos.map { VirtualMachineInfo($0) }
	}

	public var caked: Caked_VirtualMachineInfoReply {
		Caked_VirtualMachineInfoReply.with {
			$0.infos = self.infos.map(\.caked)
			$0.success = self.success
			$0.reason = self.reason
		}
	}
}

public struct ScreenSizeReply: Codable {
	public let width: Int
	public let height: Int
	public let success: Bool
	public let reason: String
	
	public init(width: Int, height: Int, success: Bool, reason: String) {
		self.width = width
		self.height = height
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_ScreenSizeReply) {
		self.width = Int(from.screenSize.width)
		self.height = Int(from.screenSize.height)
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_ScreenSizeReply {
		Caked_ScreenSizeReply.with {
			$0.screenSize = .with {
				$0.width = Int32(self.width)
				$0.height = Int32(self.height)
			}
			$0.success = self.success
			$0.reason = self.reason
		}
	}
}

public struct InstalledAgentReply {
	public let name: String
	public let installed: Bool
	public let reason: String
	
	public init(name: String, installed: Bool, reason: String) {
		self.name = name
		self.installed = installed
		self.reason = reason
	}

	public init(_ from: Caked_InstalledAgentReply) {
		self.name = from.name
		self.installed = from.installed
		self.reason = from.reason
	}

	public var caked: Caked_InstalledAgentReply {
		Caked_InstalledAgentReply.with {
			$0.name = self.name
			$0.installed = self.installed
			$0.reason = self.reason
		}
	}
}

