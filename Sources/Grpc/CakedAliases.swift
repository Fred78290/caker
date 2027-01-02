import Foundation
import GRPC
import CakeAgentLib
import NIOPortForwarding

public typealias CakedServiceClient = Caked_ServiceNIOClient

public typealias Caked = Caked_Caked

public typealias Caked_ImageRequest = Caked.ImageRequest
public typealias Caked_ImageCommand = Caked.ImageRequest.ImageCommand

public typealias Caked_LoginRequest = Caked.LoginRequest
public typealias Caked_LogoutRequest = Caked.LogoutRequest
public typealias Caked_CloneRequest = Caked.CloneRequest
public typealias Caked_PushRequest = Caked.PushRequest

public typealias Caked_MountRequest = Caked.MountRequest
public typealias Caked_MountVirtioFS = Caked.MountRequest.MountVirtioFS

public typealias Caked_NetworkRequest = Caked.NetworkRequest
public typealias Caked_ConfigureNetworkRequest = Caked.NetworkRequest.ConfigureNetworkRequest
public typealias Caked_CreateNetworkRequest = Caked.NetworkRequest.CreateNetworkRequest

public typealias Caked_PurgeRequest = Caked.PurgeRequest
public typealias Caked_RemoteRequest = Caked.RemoteRequest
public typealias Caked_RemoteCommand = Caked.RemoteRequest.RemoteCommand
public typealias Caked_Reply = Caked.Reply
public typealias Caked_DeleteRemoteReply = Caked.Reply.RemoteReply.DeleteRemoteReply
public typealias Caked_CreateRemoteReply = Caked.Reply.RemoteReply.CreateRemoteReply

public typealias Caked_ImageReply = Caked.Reply.ImageReply
public typealias Caked_ImageInfo = Caked.Reply.ImageReply.ImageInfo
public typealias Caked_ImageInfoReply = Caked.Reply.ImageReply.ImageInfoReply
public typealias Caked_ListImagesInfo = Caked.Reply.ImageReply.ImageInfo
public typealias Caked_ListImagesInfoReply = Caked.Reply.ImageReply.ListImagesInfoReply
public typealias Caked_PulledImageInfo = Caked.Reply.ImageReply.PulledImageInfoReply.PulledImageInfo
public typealias Caked_PulledImageInfoReply = Caked.Reply.ImageReply.PulledImageInfoReply

public typealias Caked_MountReply = Caked.Reply.MountReply
public typealias Caked_MountVirtioFSReply = Caked.Reply.MountReply.MountVirtioFSReply

public typealias Caked_NetworksReply = Caked.Reply.NetworksReply
public typealias Caked_ListNetworksReply = Caked.Reply.NetworksReply.ListNetworksReply
public typealias Caked_NetworkInfo = Caked.Reply.NetworksReply.NetworkInfo
public typealias Caked_DeleteNetworkReply = Caked.Reply.NetworksReply.DeleteNetworkReply
public typealias Caked_ConfiguredNetworkReply = Caked.Reply.NetworksReply.ConfiguredNetworkReply
public typealias Caked_CreatedNetworkReply = Caked.Reply.NetworksReply.CreatedNetworkReply
public typealias Caked_StartedNetworkReply = Caked.Reply.NetworksReply.StartedNetworkReply
public typealias Caked_StoppedNetworkReply = Caked.Reply.NetworksReply.StoppedNetworkReply
public typealias Caked_NetworkInfoReply = Caked.Reply.NetworksReply.NetworkInfoReply

public typealias Caked_RemoteReply = Caked.Reply.RemoteReply
public typealias Caked_ListRemoteReply = Caked.Reply.RemoteReply.ListRemoteReply
public typealias Caked_RemoteEntry = Caked.Reply.RemoteReply.ListRemoteReply.RemoteEntry

public typealias Caked_RunReply = Caked.Reply.RunReply
public typealias Caked_OCIReply = Caked.Reply.OCIReply
public typealias Caked_LoginReply = Caked.Reply.OCIReply.LoginReply
public typealias Caked_LogoutReply = Caked.Reply.OCIReply.LogoutReply
public typealias Caked_PushReply = Caked.Reply.OCIReply.PushReply
public typealias Caked_PullReply = Caked.Reply.OCIReply.PullReply

public typealias Caked_TemplateReply = Caked.Reply.TemplateReply
public typealias Caked_CreateTemplateReply = Caked.Reply.TemplateReply.CreateTemplateReply
public typealias Caked_DeleteTemplateReply = Caked.Reply.TemplateReply.DeleteTemplateReply
public typealias Caked_DuplicateTemplateReply = Caked.Reply.TemplateReply.DuplicateTemplateReply
public typealias Caked_InfoTemplateReply = Caked.Reply.TemplateReply.InfoTemplateReply
public typealias Caked_ListTemplatesReply = Caked.Reply.TemplateReply.ListTemplatesReply
public typealias Caked_TemplateEntry = Caked.Reply.TemplateReply.ListTemplatesReply.TemplateEntry

public typealias Caked_VirtualMachineReply = Caked.Reply.VirtualMachineReply
public typealias Caked_DeleteReply = Caked.Reply.VirtualMachineReply.DeleteReply
public typealias Caked_DeletedObject = Caked.Reply.VirtualMachineReply.DeleteReply.DeletedObject
public typealias Caked_InfoReply = Caked.Reply.VirtualMachineReply.StatusReply.InfoReply
public typealias Caked_InfoReplyCpuInfo = Caked.CpuInfo
public typealias Caked_InfoReplyCpuCoreInfo = Caked.CpuCoreInfo
public typealias Caked_BuildedReply = Caked.Reply.VirtualMachineReply.BuildedReply
public typealias Caked_ConfiguredReply = Caked.Reply.VirtualMachineReply.ConfiguredReply
public typealias Caked_LaunchReply = Caked.Reply.VirtualMachineReply.LaunchReply
public typealias Caked_StartedReply = Caked.Reply.VirtualMachineReply.StartedReply
public typealias Caked_StopReply = Caked.Reply.VirtualMachineReply.StopReply
public typealias Caked_RestartReply = Caked.Reply.VirtualMachineReply.RestartReply
public typealias Caked_ClonedReply = Caked.Reply.VirtualMachineReply.ClonedReply
public typealias Caked_DuplicatedReply = Caked.Reply.VirtualMachineReply.DuplicatedReply
public typealias Caked_ImportedReply = Caked.Reply.VirtualMachineReply.ImportedReply
public typealias Caked_SuspendReply = Caked.Reply.VirtualMachineReply.SuspendReply
public typealias Caked_WaitIPReply = Caked.Reply.VirtualMachineReply.WaitIPReply
public typealias Caked_PurgeReply = Caked.Reply.VirtualMachineReply.PurgeReply
public typealias Caked_RenameReply = Caked.Reply.VirtualMachineReply.RenameReply
public typealias Caked_StoppedObject = Caked.Reply.VirtualMachineReply.StopReply.StoppedObject
public typealias Caked_SuspendedObject = Caked.Reply.VirtualMachineReply.SuspendReply.SuspendedObject
public typealias Caked_RestartObject = Caked.Reply.VirtualMachineReply.RestartReply.RestartedObject
public typealias Caked_VirtualMachineInfoReply = Caked.Reply.VirtualMachineReply.VirtualMachineInfoReply
public typealias Caked_VirtualMachineInfo = Caked.Reply.VirtualMachineReply.VirtualMachineInfoReply.VirtualMachineInfo
public typealias Caked_VirtualMachineStatusReply = Caked.Reply.VirtualMachineReply.StatusReply
public typealias Caked_VirtualMachineStatus = Caked.VirtualMachineStatus
public typealias Caked_BuildStreamReply = Caked.Reply.VirtualMachineReply.BuildStreamReply
public typealias Caked_LaunchStreamReply = Caked.Reply.VirtualMachineReply.LaunchStreamReply
public typealias Caked_CurrentStatusReply = Caked.Reply.CurrentStatusReply
public typealias Caked_CurrentStatus = Caked.Reply.CurrentStatusReply.CurrentStatus
public typealias Caked_CurrentUsageReply = Caked.Reply.CurrentUsageReply
public typealias Caked_PingReply = Caked.Reply.PingReply
public typealias Caked_ScreenSizeReply = Caked.Reply.ScreenSizeReply
public typealias Caked_InstalledAgentReply = Caked.Reply.VirtualMachineReply.InstalledAgentReply

public typealias Caked_BuildRequest = Caked.VMRequest.BuildRequest
public typealias Caked_CommonBuildRequest = Caked.VMRequest.CommonBuildRequest
public typealias Caked_ScreenSize = Caked.ScreenSize
public typealias Caked_ConfigureRequest = Caked.VMRequest.ConfigureRequest
public typealias Caked_DeleteRequest = Caked.VMRequest.DeleteRequest
public typealias Caked_DuplicateRequest = Caked.VMRequest.DuplicateRequest
public typealias Caked_ExecuteRequest = Caked.VMRequest.ExecuteRequest
public typealias Caked_ExecuteCommand = Caked.VMRequest.ExecuteRequest.ExecuteCommand
public typealias Caked_Command = Caked.VMRequest.ExecuteRequest.ExecuteCommand.Command
public typealias Caked_TerminalSize = Caked.VMRequest.ExecuteRequest.TerminalSize
public typealias Caked_ExecuteResponse = Caked.VMRequest.ExecuteResponse
public typealias Caked_InfoRequest = Caked.VMRequest.InfoRequest
public typealias Caked_LaunchRequest = Caked.VMRequest.LaunchRequest
public typealias Caked_ListRequest = Caked.VMRequest.ListRequest
public typealias Caked_RenameRequest = Caked.VMRequest.RenameRequest
public typealias Caked_RunCommand = Caked.VMRequest.RunCommand
public typealias Caked_StartRequest = Caked.VMRequest.StartRequest
public typealias Caked_StopRequest = Caked.VMRequest.StopRequest
public typealias Caked_SuspendRequest = Caked.VMRequest.SuspendRequest
public typealias Caked_RestartRequest = Caked.VMRequest.RestartRequest
public typealias Caked_TemplateRequest = Caked.VMRequest.TemplateRequest
public typealias Caked_WaitIPRequest = Caked.VMRequest.WaitIPRequest
public typealias Caked_PingRequest = Caked.PingRequest
public typealias Caked_CurrentStatusRequest = Caked.CurrentStatusRequest
public typealias Caked_GetScreenSizeRequest = Caked.GetScreenSizeRequest
public typealias Caked_SetScreenSizeRequest = Caked.SetScreenSizeRequest
public typealias Caked_InstallAgentRequest = Caked.InstallAgentRequest
public typealias Caked_ImageSource = Caked.Configuration.ImageSource
public typealias Caked_VncStream = Caked.VncStream
public typealias Caked_SeamlessStream = Caked.SeamlessStream

public typealias Caked_CertificateRequest = Caked.CertificateRequest
public typealias Caked_CertificateRequestCommand = Caked_CertificateRequest.CertificateCommand
public typealias Caked_CertificateAddRequest = Caked_CertificateRequest.CertificateAddRequest
public typealias Caked_CertificateDeleteRequest = Caked_CertificateRequest.CertificateDeleteRequest

public typealias Caked_Certificate = Caked.Reply.CertificateReply.Certificate
public typealias Caked_ListCertificatesReply = Caked_Reply.CertificateReply.ListCertificatesReply

public typealias Caked_CertificateAuthCreateRequest = Caked_CertificateRequest.CertificateAuthCreateRequest
public typealias Caked_ClientCertificate = Caked.Reply.CertificateReply.ClientCertificate
public typealias Caked_ClientCertificateCreated = Caked.Reply.CertificateReply.ClientCertificateCreated
public typealias Caked_ListClientCertificatesReply = Caked.Reply.CertificateReply.ListClientCertificatesReply

public typealias Caked_NetworkRequestNetworkMode = Caked_Caked.NetworkRequest.NetworkMode

public typealias Caked_ComposeRequest = Caked_Caked.ComposeRequest
public typealias Caked_ComposeReply = Caked_Caked.ComposeReply
public typealias Caked_ComposeUpStreamReply = Caked_Caked.ComposeReply.ComposeUpStreamReply

public typealias Caked_ProvisionRequest = Caked_Caked.VMRequest.ProvisionRequest
public typealias Caked_ProvisionedReply = Caked_VirtualMachineReply.ProvisionedReply
public typealias Caked_ProvisionStreamReply = Caked_VirtualMachineReply.ProvisionStreamReply
public typealias Caked_MacOSVersion = Caked_ProvisionRequest.MacOSVersion
public typealias Caked_ProvisionVar = Caked_Caked.VMRequest.ProvisionRequest.ProvisionVars.ProvisionVar

public typealias Caked_CancelTaskRequest = Caked.CancelTaskRequest
public typealias Caked_TaskReply = Caked.Reply.TaskReply
public typealias Caked_TaskEntry = Caked_TaskReply.TaskEntry
public typealias Caked_ListTasksReply = Caked_TaskReply.ListTasksReply
public typealias Caked_CancelTaskReply = Caked_TaskReply.CancelTaskReply

public typealias Caked_AliasesReply = Caked.Reply.AliasesReply
public typealias Caked_AliasEntry = Caked_AliasesReply.AliasEntry
public typealias Caked_CapabilitiesRequest = Caked.CapabilitiesRequest
public typealias Caked_CapabilitiesReply = Caked.Reply.CapabilitiesReply
public typealias Caked_SocketPathCheck = Caked_CapabilitiesReply.SocketPathCheck

extension VirtualizedOS {
	public init?(_ from: Caked.Configuration.VirtualizedOS) {
		switch from {
		case .darwin:
			self = .darwin
		case .linux:
			self = .linux
		case .microsoft:
			self = .windows
		default:
			return nil
		}
	}
}

extension Architecture {
	public init?(_ from: Caked.Configuration.Architecture) {
		switch from {
		case .amd64:
			self = .amd64
		case .arm64:
			self = .arm64
		default:
			return nil
		}
	}
}

extension ImageSource {
	public init?(_ from: Caked_ImageSource) {
		switch from {
		case .raw:
			self = .raw
		case .cloud:
			self = .qcow2
		case .oci:
			self = .oci
		case .template:
			self = .template
		case .stream:
			self = .stream
		case .iso:
			self = .iso
		#if arch(arm64)
		case .ipsw:
			self = .ipsw
		#endif	
		default:
			return nil
		}
	}
}

extension SupportedPlatform {
	public init(_ from: Caked.Configuration.SupportedPlatform) {
		switch from {
		case .ubuntu:
			self = .ubuntu
		case .centos:
			self = .centos
		case .macos:
			self = .macos
		case .windows:
			self = .windows
		case .debian:
			self = .debian
		case .fedora:
			self = .fedora
		case .redhat:
			self = .redhat
		case .openSuse:
			self = .openSUSE
		case .alpine:
			self = .alpine
		case .undefined:
			self = .unknown
		case .almalinux:
			self = .almalinux
		case .gentoo:
			self = .gentoo
		case .archlinux:
			self = .archlinux
		case .knoppix:
			self = .knoppix
		case .mandriva:
			self = .mandriva
		case .slackware:
			self = .slackware
		case .backtrack:
			self = .backtrack
		case .elementary:
			self = .elementary_os
		case .popOs:
			self = .pop_os
		case .webos:
			self = .webos
		case .rocky:
			self = .rocky
		case .UNRECOGNIZED(_):
			self = .unknown
		}
	}
}

extension DiskAttachement {
	public init(_ from: Caked.Configuration.DiskAttachment) {
		self.init()

		self.diskPath = from.diskPath
		self.diskOptions = DiskOptions(readOnly: from.diskOptions.readOnly, syncMode: from.diskOptions.syncMode, cachingMode: from.diskOptions.cachingMode)
	}
}

extension DirectorySharingAttachment {
	public init(_ from: Caked.Configuration.DirectorySharingAttachment) {
		self.init()

		self._source = from.source

		if from.hasName {
			self._name = from.name
		}

		if from.hasDestination {
			self._destination = from.destination
		}
		
		if from.hasUid {
			self._uid = Int(from.uid)
		}

		if from.hasGid {
			self._gid = Int(from.gid)
		}
	}
}

extension BridgeAttachement {
	public init(_ from: Caked.Configuration.BridgeAttachment) {
		self.init(network: from.network, mode: .init(argument: from.mode), macAddress: from.hasMacAddress ? from.macAddress : nil)
	}
}

extension SocketDevice {
	public init(_ from: Caked.Configuration.SocketDevice) {
		self.init(mode: .init(from.mode)!, port: Int(from.port), bind: from.bind)
	}
}

extension MappedPort.Proto {
	public init(_ from: String) {
		switch from {
		case "tcp":
			self = .tcp
		case "udp":
			self = .udp
		case "both":
			self = .both
		default:
			self = .none
		}
	}
}

extension TunnelAttachement {
	public init(_ from: Caked.Configuration.TunnelAttachement) {
		self.init()
		switch from.port {
		case .forward(let value):
			self.init(host: Int(value.hostPort), guest: Int(value.guestPort), proto: .init(value.protocol))
		case .unixDomain(let value):
			self.init(host: value.hostPath, guest: value.guestPath, proto: .init(value.protocol))
		default:
			self.oneOf = .none
		}
	}
}

public struct CakedConfiguration: VirtualMachineConfiguration, Codable, Identifiable, Hashable, Sendable {
	public var id: URL {
		self.locationURL
	}

	public var locationURL: URL
	public var rootDisk: String?
	public var version: Int
	public var os: VirtualizedOS
	public var arch: Architecture
	public var diskSize: UInt64
	public var diskFormat: SupportedDiskFormat
	public var cpuCountMin: UInt16
	public var suspendable: Bool
	public var cpuCount: UInt16
	public var memorySizeMin: UInt64
	public var memorySize: UInt64
	public var macAddress: String?
	public var source: ImageSource
	public var osName: String?
	public var osRelease: String?
	public var dynamicPortForwarding: Bool
	public var displayRefit: Bool
	public var windowsFrameSegmentMiB: Int?
	public var isDirectBoot: Bool
	public var instanceID: String
	public var dhcpClientID: String?
	public var sshAuthorizedKey: String?
	public var sshPrivateKeyPath: String?
	public var sshPrivateKeyPassphrase: String?
	public var configuredUser: String
	public var configuredPassword: String?
	public var configuredGroup: String
	public var configuredGroups: [String]?
	public var configuredPlatform: SupportedPlatform
	public var clearPassword: Bool
	public var ifname: Bool
	public var autostart: Bool
	public var agent: Bool
	public var firstLaunch: Bool
	public var nested: Bool
	public var attachedDisks: [DiskAttachement]
	public var mounts: DirectorySharingAttachments
	public var networks: [BridgeAttachement]
	public var useCloudInit: Bool
	public var sockets: [SocketDevice]
	public var console: String?
	public var forwardedPorts: [TunnelAttachement]
	public var runningIP: String?
	public var display: ViewSize
	public var vncPassword: String?
	public var ecid: Data?
	public var hardwareModel: Data?
	public var provisioned: Bool
	public var imdsMacAddress: String?
	public var seamless: Bool

	public init(_ from: VirtualMachineConfiguration) {
		// Map fields directly when available on `from`. For fields not present, use safe defaults.
		self.locationURL = from.locationURL
		self.rootDisk = from.rootDisk
		self.diskFormat = from.diskFormat
		self.version = from.version
		self.os = from.os
		self.arch = from.arch
		self.diskSize = from.diskSize
		self.diskFormat = from.diskFormat
		self.cpuCountMin = from.cpuCountMin
		self.suspendable = from.suspendable
		self.cpuCount = from.cpuCount
		self.memorySizeMin = from.memorySizeMin
		self.memorySize = from.memorySize
		self.macAddress = from.macAddress
		self.source = from.source
		self.osName = from.osName
		self.osRelease = from.osRelease
		self.dynamicPortForwarding = from.dynamicPortForwarding
		self.displayRefit = from.displayRefit
		self.windowsFrameSegmentMiB = from.windowsFrameSegmentMiB
		self.isDirectBoot = from.isDirectBoot
		self.instanceID = from.instanceID
		self.dhcpClientID = from.dhcpClientID
		self.sshAuthorizedKey = from.sshAuthorizedKey
		self.sshPrivateKeyPath = from.sshPrivateKeyPath
		self.sshPrivateKeyPassphrase = from.sshPrivateKeyPassphrase
		self.configuredUser = from.configuredUser
		self.configuredPassword = from.configuredPassword
		self.configuredGroup = from.configuredGroup
		self.configuredGroups = from.configuredGroups
		self.configuredPlatform = from.configuredPlatform
		self.clearPassword = from.clearPassword
		self.ifname = from.ifname
		self.autostart = from.autostart
		self.agent = from.agent
		self.firstLaunch = from.firstLaunch
		self.nested = from.nested
		self.attachedDisks = from.attachedDisks
		self.mounts = from.mounts
		self.networks = from.networks
		self.useCloudInit = from.useCloudInit
		self.sockets = from.sockets
		self.console = from.console
		self.forwardedPorts = from.forwardedPorts
		self.runningIP = from.runningIP
		self.display = from.display
		self.vncPassword = from.vncPassword
		self.ecid = from.ecid
		self.hardwareModel = from.hardwareModel
		self.provisioned = from.provisioned
		self.imdsMacAddress = from.imdsMacAddress
		self.seamless = from.seamless
	}

	public init(_ from: Caked.Configuration) {
		// Map fields directly when available on `from`. For fields not present, use safe defaults.
		self.locationURL = URL(fileURLWithPath: "/dev/null")
		self.rootDisk = from.hasRootDisk ? from.rootDisk : nil
		self.version = Int(from.version)
		self.os = .init(from.os)!
		self.arch = .init(from.arch)!
		self.diskSize = from.diskSize
		self.diskFormat = .init(from.diskFormat)
		self.cpuCountMin = UInt16(from.cpuCountMin)
		self.suspendable = from.suspendable
		self.cpuCount = UInt16(from.cpuCount)
		self.memorySizeMin = from.memorySizeMin
		self.memorySize = from.memorySize
		self.macAddress = from.macAddress
		self.source = .init(from.source)!
		self.osName = from.osName
		self.osRelease = from.osRelease
		self.dynamicPortForwarding = from.dynamicPortForwarding
		self.displayRefit = from.displayRefit
		self.windowsFrameSegmentMiB = from.hasWindowsFrameSegmentMiB ? Int(from.windowsFrameSegmentMiB) : nil
		self.isDirectBoot = from.directBoot
		self.instanceID = from.instanceID
		self.dhcpClientID = from.dhcpClientID
		self.sshAuthorizedKey = from.sshAuthorizedKey
		self.sshPrivateKeyPath = from.sshPrivateKeyPath
		self.sshPrivateKeyPassphrase = from.sshPrivateKeyPassphrase
		self.configuredUser = from.configuredUser
		self.configuredPassword = from.configuredPassword
		self.configuredGroup = from.configuredGroup
		self.configuredGroups = from.configuredGroups
		self.configuredPlatform = SupportedPlatform(from.configuredPlatform)
		self.clearPassword = from.clearPassword_p
		self.ifname = from.ifname
		self.autostart = from.autostart
		self.agent = from.agent
		self.firstLaunch = from.firstLaunch
		self.nested = from.nested
		self.attachedDisks = from.attachedDisks.map({.init($0)})
		self.mounts = from.mounts.map({.init($0)})
		self.networks = from.networks.map({.init($0)})
		self.useCloudInit = from.useCloudInit
		self.sockets = from.sockets.map({.init($0)})
		if from.hasConsole {
			self.console = from.console
		}
		self.forwardedPorts = from.forwardedPorts.map({.init($0)})
		self.runningIP = from.runningIp
		if from.hasDisplay {
			let display = from.display
			
			self.display = .init(width: Int(display.width), height: Int(display.height))
		} else {
			self.display = .init(width: 1024, height: 768)
		}

		if from.hasVncPassword {
			self.vncPassword = from.vncPassword
		}
		
		if from.hasEcid {
			self.ecid = from.ecid
		}
		
		if from.hasHardwareModel {
			self.hardwareModel = from.hardwareModel
		}
		
		self.provisioned = from.provisioned
		
		if from.hasImdsMacAddress {
			self.imdsMacAddress = from.imdsMacAddress
		}

		self.seamless = from.seamless
	}
}

extension Caked.Configuration {
	var configuration: CakedConfiguration {
		CakedConfiguration(self)
	}
}

extension Caked_VirtualMachineStatus: CustomStringConvertible {
	public var description: String {
		switch self {
		case .stopped:
			String(localized: "stopped")
		case .running:
			String(localized: "running")
		case .paused:
			String(localized: "paused")
		case .deleted:
			String(localized: "deleted")
		case .error:
			String(localized: "error")
		case .agentReady:
			String(localized: "agentReady")
		case .new:
			String(localized: "new")
		case .provisioning:
			String(localized: "provisioning")
		case .restarting:
			String(localized: "restarting")
		case .UNRECOGNIZED(let value):
			String(localized: "unrecognized: \(value)")
		}
	}
	
	public init (_ from: VMInformations.Status) {
		switch from {
		case .running:
			self = .running
		case .stopped:
			self = .stopped
		case .provisioning:
			self = .provisioning
		case .unknown:
			self = .error
		case .restarting:
			self = .restarting
		}
	}

	public init (_ from: CakeAgentLib.Status) {
		switch from {
		case .running:
			self = .running
		case .stopped:
			self = .stopped
		default:
			self = .UNRECOGNIZED(-1)
		}
	}

	public var agentStatus: CakeAgentLib.Status {
		switch self {
			case .running:
				return .running
			case .stopped:
				return .stopped
			default:
				return .unknown
		}
	}
}

extension Caked_CommonBuildRequest {
	public init(buildOptions: BuildOptions) throws {
		let mounts = buildOptions.mounts.map { $0.description }
		let networks = buildOptions.networks.map { $0.description }
		let sockets = buildOptions.sockets.map { $0.description }

		self.init()
		self.name = buildOptions.name
		self.cpu = UInt32(buildOptions.cpu)
		self.memory = buildOptions.memory
		self.diskSize = buildOptions.diskSize
		self.diskFormat = buildOptions.diskFormat.caked
		self.user = buildOptions.user
		self.mainGroup = buildOptions.mainGroup
		self.otherGroups = buildOptions.otherGroup.joined(separator: ",")
		self.sshPwAuth = buildOptions.clearPassword
		self.autostart = buildOptions.autostart
		self.autoinstall = buildOptions.autoinstall
		self.nested = buildOptions.nested
		self.image = buildOptions.image
		self.ifnames = buildOptions.netIfnames
		self.suspendable = buildOptions.suspendable
		self.seamless = buildOptions.seamless
		self.screenSize = Caked_ScreenSize.with {
			$0.width = Int32(buildOptions.screenSize.width)
			$0.height = Int32(buildOptions.screenSize.height)
		}

		if let password = buildOptions.password {
			self.password = password
		}

		if mounts.isEmpty == false {
			self.mounts = mounts.joined(separator: String.grpcSeparator)
		}

		if networks.isEmpty == false {
			self.networks = networks.joined(separator: String.grpcSeparator)
		}

		if sockets.isEmpty == false {
			self.sockets = sockets.joined(separator: String.grpcSeparator)
		}

		if let console = buildOptions.consoleURL {
			self.console = console.description
		}

		if buildOptions.forwardedPorts.isEmpty == false {
			self.forwardedPort = buildOptions.forwardedPorts.map { forwardedPort in
				return forwardedPort.description
			}.joined(separator: String.grpcSeparator)
		}

		if let sshAuthorizedKey = buildOptions.sshAuthorizedKey {
			if sshAuthorizedKey.starts(with: "ssh-") {
				self.sshAuthorizedKey = sshAuthorizedKey
			} else {
				self.sshAuthorizedKey = try String(contentsOfFile: sshAuthorizedKey.expandingTildeInPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
			}
		}

		if let vendorData = buildOptions.vendorData {
			self.vendorData = try Data(contentsOf: URL(filePath: vendorData.expandingTildeInPath))
		}

		if let userData = buildOptions.userData {
			if userData == "-" {
				if let input = (readLine(strippingNewline: true))?.split(whereSeparator: { $0 == " " }).map(String.init) {
					self.userData = input.joined(separator: "\n").data(using: .utf8)!
				}
			} else {
				self.userData = try Data(contentsOf: URL(filePath: userData.expandingTildeInPath))
			}
		}

		if let networkConfig = buildOptions.networkConfig {
			self.networkConfig = try Data(contentsOf: URL(filePath: networkConfig.expandingTildeInPath))
		}

		self.dynamicPortForwarding = buildOptions.dynamicPortForwarding

		if let imageSource = buildOptions.imageSource {
			self.imageSource = .init(imageSource)
		}

		if let root = buildOptions.root {
			self.rootDisk = root
		}

		if let provisionTemplate = buildOptions.provisionTemplate {
			self.provisionTemplate = try Data(contentsOf: URL(filePath: provisionTemplate.expandingTildeInPath))
		}

		if buildOptions.provisionVars.isEmpty == false {
			self.provisionVars = buildOptions.provisionVars.joined(separator: String.grpcSeparator)
		}

		if let macosVersion = buildOptions.macosVersion {
			self.macosVersion = macosVersion.rawValue
		}

		if let imageId = buildOptions.imageId {
			self.imageID = imageId
		}

		// Too large to be sent: they name files of the host running caked (or URLs)
		if let kernel = buildOptions.kernel {
			self.kernel = Self.hostPath(kernel)
		}

		if let initrd = buildOptions.initrd {
			self.initrd = Self.hostPath(initrd)
		}

		if let kernelCommandLine = buildOptions.kernelCommandLine {
			self.kernelCommandLine = kernelCommandLine
		}

		self.env = buildOptions.env
		self.containerOnly = buildOptions.containerOnly
	}

	/// A relative path means relative to where the command is typed, not to where the service runs.
	static func hostPath(_ path: String) -> String {
		if path.isEmpty || path.hasPrefix("/") || path.hasPrefix("~") || path.contains("://") {
			return path
		}

		return URL(fileURLWithPath: path).path(percentEncoded: false)
	}
}

extension Caked_BuildRequest {
	public init(buildOptions: BuildOptions) throws {
		self.init()
		self.options = try Caked_CommonBuildRequest(buildOptions: buildOptions)
		self.taskID = buildOptions.identifier.uuidString
	}
}

extension Caked_ConfigureRequest {
	public init(options: ConfigureOptions) {
		self.init()
		self.name = options.name

		if let user = options.user {
			self.user = user
		}

		if let password = options.password {
			self.password = password
		}

		if let cpu = options.cpu {
			self.cpu = UInt32(cpu)
		}

		if let memory = options.memory {
			self.memory = memory
		}

		if let diskSize = options.diskSize {
			self.diskSize = diskSize
		}

		if let displayRefit = options.displayRefit {
			self.displayRefit = displayRefit
		}

		if let seamless = options.seamless {
			self.seamless = seamless
		}

		if let autostart = options.autostart {
			self.autostart = autostart
		}

		if let nested = options.nested {
			self.nested = nested
		}

		if let mounts = options.mounts {
			self.mounts = mounts.map { $0.description }.joined(separator: String.grpcSeparator)
		}

		if let networks = options.networks {
			self.networks = networks.map { $0.description }.joined(separator: String.grpcSeparator)
		}

		if let sockets = options.sockets {
			self.sockets = sockets.map { $0.description }.joined(separator: String.grpcSeparator)
		}

		if let consoleURL = options.consoleURL {
			self.console = consoleURL.description
		}

		if let forwardedPort = options.forwardedPort {
			self.forwardedPort = forwardedPort.map { $0.description }.joined(separator: String.grpcSeparator)
		}

		if let dynamicPortForwarding = options.dynamicPortForwarding {
			self.dynamicPortForwarding = dynamicPortForwarding
		}

		if let screenSize = options.screenSize {
			self.screenSize = Caked_ScreenSize.with {
				$0.width = Int32(screenSize.width)
				$0.height = Int32(screenSize.height)
			}
		}

		self.randomMac = options.randomMAC

		if let macAddress = options.macAddress {
			self.macAddress = macAddress
		}
	}
}

extension Caked_MacOSVersion {
	public init(_ version: MacOSVersion) {
		switch version {
		case .macos12:
			self = .macos12
		case .macos13:
			self = .macos13
		case .macos14:
			self = .macos14
		case .macos15:
			self = .macos15
		case .macos26:
			self = .macos26
		case .macos27:
			self = .macos27
		}
	}
}

extension CakedServiceClient {
	/// The time limit, in seconds, of one CancelTask attempt.
	public static let cancelTaskTimeLimit: Int64 = 5

	/// The time limit, in seconds, of one CancelTask attempt for a long task whose cancellation can hold caked's
	/// reply (duplicate, template create, push, build, launch, provision): caked answers once the task's cancellation
	/// handler has run, which can wait, for example for a copy already being moved into place.
	public static let longCancelTaskTimeLimit: Int64 = 30

	/// Runs `operation`, the call that starts the cancellable caked task `taskID` (duplicate, template
	/// create, push). When the calling task is cancelled, asks caked to cancel `taskID`, and keeps asking
	/// while caked answers that it doesn't know it: the request may not have registered it yet, and a
	/// single CancelTask sent then would be lost. It stops once caked accepts or `operation` returns, so a
	/// task already registered gets one request. `operation` keeps waiting for caked's own reply.
	/// `attemptTimeLimit` is the time limit, in seconds, of each CancelTask attempt.
	public func withCancellableTask<T>(
		_ taskID: UUID, callOptions: CallOptions? = nil, attemptTimeLimit: Int64 = cancelTaskTimeLimit, _ operation: () async throws -> T
	) async rethrows -> T {
		let finished = CancellableTaskCompletion()

		defer {
			finished.finish()
		}

		return try await withTaskCancellationHandler {
			try await operation()
		} onCancel: {
			Task {
				await self.cancelTaskWhenRegistered(taskID, callOptions: callOptions, attemptTimeLimit: attemptTimeLimit, until: finished)
			}
		}
	}

	/// Asks caked to cancel task `taskID`, retrying every 250 ms while caked answers that it doesn't know
	/// it (the call that starts it may not have registered it yet), until caked accepts or `finished` is
	/// set by the caller once that call has returned. Returns whether caked accepted the cancellation.
	/// `attemptTimeLimit` is the time limit, in seconds, of each attempt.
	@discardableResult
	public func cancelTaskWhenRegistered(
		_ taskID: UUID, callOptions: CallOptions? = nil, attemptTimeLimit: Int64 = cancelTaskTimeLimit, until finished: CancellableTaskCompletion
	) async -> Bool {
		// Each attempt gets its own deadline (the caller's options may have none): an attempt caked doesn't answer
		// mustn't stop the loop from seeing that the call has returned.
		var options = callOptions ?? CallOptions()

		options.timeLimit = .timeout(.seconds(attemptTimeLimit))

		while finished.isFinished == false {
			let reply = try? await self.cancelTask(.with { $0.id = taskID.uuidString }, callOptions: options).response.get()

			if reply?.tasks.cancelled.success == true {
				return true
			}

			try? await Task.sleep(for: .milliseconds(250))
		}

		return false
	}
}

/// Whether the call that started a cancellable caked task has returned (`cancelTaskWhenRegistered` stops
/// then), and whether the user asked to cancel it.
public final class CancellableTaskCompletion: @unchecked Sendable {
	private let lock = NSLock()
	private var finished = false
	private var cancelRequested = false

	public init() {}

	public var isFinished: Bool {
		self.lock.withLock { self.finished }
	}

	public var isCancelRequested: Bool {
		self.lock.withLock { self.cancelRequested }
	}

	public func finish() {
		self.lock.withLock { self.finished = true }
	}

	public func requestCancel() {
		self.lock.withLock { self.cancelRequested = true }
	}
}
