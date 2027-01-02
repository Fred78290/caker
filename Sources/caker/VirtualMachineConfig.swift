//
//  VirtualMachineConfig.swift
//  Caker
//
//  Created by Frederic BOLTZ on 27/06/2025.
//

import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib
import SwiftUI
import Virtualization

struct VirtualMachineConfig: VirtualMachineConfiguration, Hashable {
	private var changedFields: Set<PartialKeyPath<Self>>? = nil
	private var initialDiskSize: UInt64

	var locationURL: URL

	var version: Int = 0

	var arch: GRPCLib.Architecture = Architecture.current()

	var instanceID: String

	var rootDisk: String? = nil {
		didSet {
			changedFields?.insert(\.rootDisk)
		}
	}

	var diskFormat: SupportedDiskFormat {
		didSet {
			changedFields?.insert(\.diskFormat)
		}
	}

	var dhcpClientID: String? = nil {
		didSet {
			changedFields?.insert(\.dhcpClientID)
		}
	}

	var dhcpClientIDIfChanged: String? {
		self.changedFields?.contains(\.dhcpClientID) == true ? self.dhcpClientID : nil
	}

	var nested: Bool = true {
		didSet {
			changedFields?.insert(\.nested)
		}
	}

	var nestedIfChanged: Bool? {
		self.changedFields?.contains(\.nested) == true ? self.nested : nil
	}

	var useCloudInit: Bool = true {
		didSet {
			changedFields?.insert(\.useCloudInit)
		}
	}

	var configuredPlatform: GRPCLib.SupportedPlatform = .unknown {
		didSet {
			changedFields?.insert(\.configuredPlatform)
		}
	}

	var configuredPlatformIfChanged: GRPCLib.SupportedPlatform? {
		self.changedFields?.contains(\.configuredPlatform) == true ? self.configuredPlatform : nil
	}

	var os: VirtualizedOS = .linux {
		didSet {
			changedFields?.insert(\.os)
		}
	}

	var cpuCount: UInt16 = 1 {
		didSet {
			changedFields?.insert(\.cpuCount)
		}
	}

	var cpuCountIfChanged: UInt16? {
		self.changedFields?.contains(\.cpuCount) == true ? UInt16(self.cpuCount) : nil
	}

	var cpuCountMin: UInt16 = 1 {
		didSet {
			changedFields?.insert(\.cpuCountMin)
		}
	}

	var cpuCounMintIfChanged: UInt16? {
		self.changedFields?.contains(\.cpuCountMin) == true ? UInt16(self.cpuCountMin) : nil
	}

	var memorySizeInMoB: UInt64 {
		get {
			self.memorySize / MoB
		}
		set {
			self.memorySize = newValue * MoB
		}
	}

	var memorySize: UInt64 = 512 {
		didSet {
			changedFields?.insert(\.memorySize)
		}
	}

	var memorySizeIfChanged: UInt64? {
		self.changedFields?.contains(\.memorySize) == true ? self.memorySize : nil
	}

	var memorySizeInMoBIfChanged: UInt64? {
		self.changedFields?.contains(\.memorySize) == true ? self.memorySize / MoB : nil
	}

	var memorySizeMin: UInt64 = 512 {
		didSet {
			changedFields?.insert(\.memorySizeMin)
		}
	}

	var memorySizeMinIfChanged: UInt64? {
		self.changedFields?.contains(\.memorySizeMin) == true ? self.memorySizeMin : nil
	}

	var macAddress: String? = nil {
		didSet {
			changedFields?.insert(\.macAddress)
		}
	}

	var macAddressIfChanged: String? {
		self.changedFields?.contains(\.macAddress) == true ? self.macAddress : nil
	}

	var imdsMacAddress: String? = nil {
		didSet {
			changedFields?.insert(\.imdsMacAddress)
		}
	}

	var imdsMacAddressIfChanged: String? {
		self.changedFields?.contains(\.imdsMacAddress) == true ? self.imdsMacAddress : nil
	}

	var autostart: Bool = false {
		didSet {
			changedFields?.insert(\.autostart)
		}
	}

	var autostartIfChanged: Bool? {
		self.changedFields?.contains(\.autostart) == true ? self.autostart : nil
	}

	var suspendable: Bool = false {
		didSet {
			changedFields?.insert(\.suspendable)
		}
	}

	var suspendableIfChanged: Bool? {
		self.changedFields?.contains(\.suspendable) == true ? self.suspendable : nil
	}

	var dynamicPortForwarding: Bool = false {
		didSet {
			changedFields?.insert(\.dynamicPortForwarding)
		}
	}

	var dynamicPortForwardingIfChanged: Bool? {
		self.changedFields?.contains(\.dynamicPortForwarding) == true ? self.dynamicPortForwarding : nil
	}

	var displayRefit: Bool = true {
		didSet {
			changedFields?.insert(\.displayRefit)
		}
	}

	/// Read-only here: recorded by the Windows installer (see `CakeConfig.windowsFrameSegmentMiB`), not edited from the GUI
	var windowsFrameSegmentMiB: Int? = nil

	/// Read-only here: a VM built from a container image, which has no screen
	var isDirectBoot: Bool = false

	var seamless: Bool = false {
		didSet {
			changedFields?.insert(\.seamless)
		}
	}

	var seamlessIfChanged: Bool? {
		self.changedFields?.contains(\.seamless) == true ? self.seamless : nil
	}

	var displayRefitIfChanged: Bool? {
		self.changedFields?.contains(\.displayRefit) == true ? self.displayRefit : nil
	}

	var nestedVirtualization: Bool = true {
		didSet {
			changedFields?.insert(\.nestedVirtualization)
		}
	}

	var nestedVirtualizationIfChanged: Bool? {
		self.changedFields?.contains(\.nestedVirtualization) == true ? self.nestedVirtualization : nil
	}

	var display: GRPCLib.ViewSize = .standard {
		didSet {
			changedFields?.insert(\.display)
		}
	}

	var displayIfChanged: GRPCLib.ViewSize? {
		self.changedFields?.contains(\.display) == true ? self.display : nil
	}

	var forwardedPorts: [TunnelAttachement] = [] {
		didSet {
			changedFields?.insert(\.forwardedPorts)
		}
	}

	var forwardedPortsIfChanged: [TunnelAttachement]? {
		self.changedFields?.contains(\.forwardedPorts) == true ? self.forwardedPorts : nil
	}

	var sockets: [SocketDevice] = [] {
		didSet {
			changedFields?.insert(\.sockets)
		}
	}

	var socketsIfChanged: [SocketDevice]? {
		self.changedFields?.contains(\.sockets) == true ? self.sockets : nil
	}

	var networks: [BridgeAttachement] = [] {
		didSet {
			changedFields?.insert(\.networks)
		}
	}

	var networksIfChanged: [BridgeAttachement]? {
		self.changedFields?.contains(\.networks) == true ? self.networks : nil
	}

	var attachedDisks: [DiskAttachement] = [] {
		didSet {
			changedFields?.insert(\.attachedDisks)
		}
	}

	var attachedDisksIfChanged: [DiskAttachement]? {
		self.changedFields?.contains(\.attachedDisks) == true ? self.attachedDisks : nil
	}

	var mounts: DirectorySharingAttachments = [] {
		didSet {
			changedFields?.insert(\.mounts)
		}
	}

	var mountsIfChanged: DirectorySharingAttachments? {
		self.changedFields?.contains(\.mounts) == true ? self.mounts : nil
	}

	var vmname: String! = nil {
		didSet {
			changedFields?.insert(\.vmname)
		}
	}

	var vmnameIfChanged: String? {
		self.changedFields?.contains(\.vmname) == true ? self.vmname : nil
	}

	var agent: Bool = false {
		didSet {
			changedFields?.insert(\.agent)
		}
	}

	var agentIfChanged: Bool? {
		self.changedFields?.contains(\.agent) == true ? self.agent : nil
	}

	var source: ImageSource = .raw {
		didSet {
			changedFields?.insert(\.source)
		}
	}

	var sourceIfChanged: ImageSource? {
		self.changedFields?.contains(\.source) == true ? self.source : nil
	}

	var firstLaunch: Bool = false {
		didSet {
			changedFields?.insert(\.firstLaunch)
		}
	}

	var firstLaunchIfChanged: Bool? {
		self.changedFields?.contains(\.firstLaunch) == true ? self.firstLaunch : nil
	}

	var osName: String? = nil {
		didSet {
			changedFields?.insert(\.osName)
		}
	}

	var osNameIfChanged: String? {
		self.changedFields?.contains(\.osName) == true ? self.osName : nil
	}

	var osRelease: String? = nil {
		didSet {
			changedFields?.insert(\.osRelease)
		}
	}

	var osReleaseIfChanged: String? {
		self.changedFields?.contains(\.osRelease) == true ? self.osRelease : nil
	}

	var imageName: String {
		didSet {
			changedFields?.insert(\.imageName)
		}
	}

	var imageNameIfChanged: String? {
		self.changedFields?.contains(\.imageName) == true ? self.imageName : nil
	}

	var sshPrivateKeyPath: String?

	var sshAuthorizedKey: String? = nil {
		didSet {
			changedFields?.insert(\.sshAuthorizedKey)
		}
	}

	var sshAuthorizedKeyIfChanged: String? {
		self.changedFields?.contains(\.sshAuthorizedKey) == true ? self.sshAuthorizedKey : nil
	}

	var sshPrivateKeyPassphrase: String? = nil {
		didSet {
			changedFields?.insert(\.sshPrivateKeyPassphrase)
		}
	}

	var sshPrivateKeyPassphraseIfChanged: String? {
		self.changedFields?.contains(\.sshPrivateKeyPassphrase) == true ? self.sshPrivateKeyPassphrase : nil
	}

	var configuredUser: String {
		didSet {
			changedFields?.insert(\.configuredUser)
		}
	}

	var configuredUserIfChanged: String? {
		self.changedFields?.contains(\.configuredUser) == true ? self.configuredUser : nil
	}

	var configuredPassword: String? = nil {
		didSet {
			changedFields?.insert(\.configuredPassword)
		}
	}

	var configuredPasswordIfChanged: String? {
		self.changedFields?.contains(\.configuredPassword) == true ? self.configuredPassword : nil
	}

	var configuredGroup: String {
		didSet {
			changedFields?.insert(\.configuredGroup)
		}
	}

	var configuredGroupIfChanged: String? {
		self.changedFields?.contains(\.configuredGroup) == true ? self.configuredGroup : nil
	}

	var configuredGroups: [String]? = nil {
		didSet {
			changedFields?.insert(\.configuredGroups)
		}
	}

	var configuredGroupsIfChanged: [String]? {
		self.changedFields?.contains(\.configuredGroups) == true ? self.configuredGroups : nil
	}

	var clearPassword: Bool = true {
		didSet {
			changedFields?.insert(\.clearPassword)
		}
	}

	var clearPasswordIfChanged: Bool? {
		self.changedFields?.contains(\.clearPassword) == true ? self.clearPassword : nil
	}

	var diskSize: UInt64 {
		didSet {
			changedFields?.insert(\.diskSize)
		}
	}

	var diskSizeInGoB: UInt64 {
		get {
			self.diskSize / GoB
		}
		set {
			self.diskSize = newValue * GoB
		}
	}

	var diskSizeInGiB: UInt64 {
		get {
			self.diskSize / GiB
		}
		set {
			self.diskSize = newValue * GiB
		}
	}

	var diskSizeInGoBIfChanged: UInt64? {
		self.changedFields?.contains(\.diskSize) == true ? self.diskSize / GoB : nil
	}

	var diskSizeInGiBIfChanged: UInt64? {
		self.changedFields?.contains(\.diskSize) == true ? self.diskSize / GiB : nil
	}

	var diskSizeIfChanged: UInt64? {
		self.changedFields?.contains(\.diskSize) == true ? self.diskSize : nil
	}

	var diskSizeIsChanged: Bool {
		guard let diskSize = self.diskSizeIfChanged else { return false }
		return diskSize != self.initialDiskSize
	}
	var ifname: Bool = true {
		didSet {
			changedFields?.insert(\.ifname)
		}
	}

	var ifnameIfChanged: Bool? {
		self.changedFields?.contains(\.ifname) == true ? self.ifname : nil
	}

	var userData: String? = nil {
		didSet {
			changedFields?.insert(\.userData)
		}
	}

	var userDataIfChanged: String? {
		self.changedFields?.contains(\.userData) == true ? self.userData : nil
	}

	var console: String? = nil {
		didSet {
			changedFields?.insert(\.useCloudInit)
		}
	}

	var consoleIfChanged: String? {
		self.changedFields?.contains(\.console) == true ? self.console : nil
	}

	var networkConfig: String? = nil {
		didSet {
			changedFields?.insert(\.networkConfig)
		}
	}

	var networkConfigIfChanged: String? {
		self.changedFields?.contains(\.networkConfig) == true ? self.networkConfig : nil
	}

	var autoinstall: Bool = false {
		didSet {
			changedFields?.insert(\.autoinstall)
		}
	}

	var autoinstallIfChanged: Bool? {
		self.changedFields?.contains(\.autoinstall) == true ? self.autoinstall : nil
	}

	var vncPassword: String? = nil {
		didSet {
			changedFields?.insert(\.vncPassword)
		}
	}

	var vncPasswordIfChanged: String? {
		self.changedFields?.contains(\.vncPassword) == true ? self.vncPassword : nil
	}

	var ecid: Data? = nil
	var hardwareModel: Data? = nil
	var runningIP: String? = nil

	var humanReadableDiskSize: String {
		ByteCountFormatter.string(fromByteCount: Int64(self.diskSize), countStyle: .file)
	}

	var provisioned: Bool {
		didSet {
			changedFields?.insert(\.provisioned)
		}
	}

	var humanReadableMemorySize: String {
		ByteCountFormatter.string(fromByteCount: Int64(self.memorySize), countStyle: .memory)
	}

	init() {
		self.locationURL = URL(fileURLWithPath: "/dev/null")
		self.imageName = VMImageCatalog.shared.cloudImage("ubuntu2404").url
		self.arch = Architecture.current()
		self.os = .linux
		self.diskFormat = .raw
		self.cpuCount = 1
		self.memorySize = 512 * MoB
		self.diskSize = 20 * GiB
		self.initialDiskSize = 20 * GiB
		self.macAddress = VZMACAddress.randomLocallyAdministered().string
		self.imdsMacAddress = VZMACAddress.randomLocallyAdministered().string
		self.autostart = false
		self.suspendable = false
		self.ifname = true
		self.dynamicPortForwarding = false
		self.displayRefit = true
		self.seamless = false
		self.nestedVirtualization = true
		self.display = .standard
		self.forwardedPorts = []
		self.sockets = []
		self.networks = []
		self.attachedDisks = []
		self.mounts = []
		self.configuredUser = "admin"
		self.configuredPassword = nil
		self.configuredGroup = "adm"
		self.configuredGroups = ["sudo"]
		self.clearPassword = true
		self.diskSize = 20 * GiB
		self.autoinstall = false
		self.firstLaunch = true
		self.instanceID = "i-\(String(format: "%x", Int(Date().timeIntervalSince1970)))"
		self.provisioned = false

		let id_rsa = "~/.ssh/id_rsa.pub".expandingTildeInPath

		if FileManager.default.fileExists(atPath: id_rsa), let sshAuthorizedKey = try? String(contentsOfFile: id_rsa, encoding: .utf8) {
			self.sshAuthorizedKey = sshAuthorizedKey.trimmingCharacters(in: .whitespacesAndNewlines)
		}

		if FileManager.default.fileExists(atPath: "~/.ssh/id_rsa".expandingTildeInPath) {
			self.sshPrivateKeyPath = "~/.ssh/id_rsa"
		}

		self.changedFields = Set<PartialKeyPath<Self>>()
	}

	init(name: String, config: any VirtualMachineConfiguration) {
		self.vmname = name
		self.rootDisk = config.rootDisk
		self.diskFormat = config.diskFormat
		self.diskSize = config.diskSize
		self.initialDiskSize = config.diskSize
		self.imageName = VMImageCatalog.shared.cloudImage("ubuntu2404").url
		self.locationURL = config.locationURL
		self.version = config.version
		self.os = config.os
		self.arch = config.arch
		self.cpuCountMin = config.cpuCountMin
		self.suspendable = config.suspendable
		self.cpuCount = config.cpuCount
		self.memorySizeMin = config.memorySizeMin
		self.memorySize = config.memorySize
		self.macAddress = config.macAddress
		self.imdsMacAddress = config.imdsMacAddress
		self.source = config.source
		self.osName = config.osName
		self.osRelease = config.osRelease
		self.dynamicPortForwarding = config.dynamicPortForwarding
		self.displayRefit = config.displayRefit
		self.seamless = config.seamless
		self.windowsFrameSegmentMiB = config.windowsFrameSegmentMiB
		self.isDirectBoot = config.isDirectBoot
		self.instanceID = config.instanceID
		self.dhcpClientID = config.dhcpClientID
		self.sshAuthorizedKey = config.sshAuthorizedKey
		self.sshPrivateKeyPath = config.sshPrivateKeyPath
		self.sshPrivateKeyPassphrase = config.sshPrivateKeyPassphrase
		self.configuredUser = config.configuredUser
		self.configuredPassword = config.configuredPassword
		self.configuredGroup = config.configuredGroup
		self.configuredGroups = config.configuredGroups
		self.configuredPlatform = config.configuredPlatform
		self.clearPassword = config.clearPassword
		self.ifname = config.ifname
		self.autostart = config.autostart
		self.agent = config.agent
		self.firstLaunch = config.firstLaunch
		self.nested = config.nested
		self.attachedDisks = config.attachedDisks
		self.mounts = config.mounts
		self.networks = config.networks
		self.useCloudInit = config.useCloudInit
		self.sockets = config.sockets
		self.console = config.console
		self.forwardedPorts = config.forwardedPorts
		self.runningIP = config.runningIP
		self.display = config.display
		self.vncPassword = config.vncPassword
		self.ecid = config.ecid
		self.hardwareModel = config.hardwareModel
		self.provisioned = config.provisioned
		self.changedFields = Set<PartialKeyPath<Self>>()
	}

	mutating func clearChangedFields() {
		self.changedFields?.removeAll()
	}

	func saveLocally(_ location: VMLocation) throws {
		let config = try location.config()
		let oldDiskSize = config.diskSize

		try self.saveLocally(config)

		if self.rootDisk == nil && oldDiskSize < self.diskSize && location.status == .stopped {
			if config.os == .linux {
				try location.resizeDisk(self.diskSizeInGiB, format: self.diskFormat)
			} else {
				try location.expandDisk(self.diskSizeInGiB, format: self.diskFormat)
			}
		}
	}

	func saveLocally(_ config: CakeConfig) throws {
		config.suspendable = self.suspendable
		config.diskSize = self.diskSize
		config.diskFormat = self.diskFormat
		config.cpuCount = self.cpuCount
		config.memorySizeMin = self.memorySizeMin
		config.memorySize = self.memorySize
		config.macAddress = self.macAddress
		config.imdsMacAddress = self.imdsMacAddress
		config.dynamicPortForwarding = self.dynamicPortForwarding
		config.displayRefit = self.displayRefit
		config.seamless = self.seamless
		config.instanceID = self.instanceID
		config.dhcpClientID = self.dhcpClientID
		config.sshAuthorizedKey = self.sshAuthorizedKey
		config.sshPrivateKeyPath = self.sshPrivateKeyPath
		config.sshPrivateKeyPassphrase = self.sshPrivateKeyPassphrase
		config.configuredUser = self.configuredUser
		config.configuredPassword = self.configuredPassword
		config.configuredGroup = self.configuredGroup
		config.configuredGroups = self.configuredGroups
		config.configuredPlatform = self.configuredPlatform
		config.clearPassword = self.clearPassword
		config.ifname = self.ifname
		config.autostart = self.autostart
		config.agent = self.agent
		config.nested = self.nested
		config.attachedDisks = self.attachedDisks
		config.mounts = self.mounts
		config.networks = self.networks
		config.useCloudInit = self.useCloudInit
		config.sockets = self.sockets
		config.console = self.console
		config.forwardedPorts = self.forwardedPorts
		config.display = self.display

		try config.save()
	}

	func buildOptions(_ id: UUID, imageSource: ImageSource) -> BuildOptions {
		return self.buildOptions(id, image: self.imageName, imageSource: imageSource, sshAuthorizedKey: self.sshAuthorizedKey)
	}

	func configureOptions(allowReconfigureDisk: Bool) -> ConfigureOptions {
		.init(
			name: self.vmname!,
			user: self.configuredUserIfChanged,
			password: self.configuredPasswordIfChanged,
			cpu: self.cpuCountIfChanged,
			memory: self.memorySizeInMoBIfChanged,
			diskSize: allowReconfigureDisk ? self.diskSizeInGiBIfChanged : nil,
			screenSize: self.displayIfChanged,
			attachedDisks: self.attachedDisksIfChanged,
			autostart: self.autostartIfChanged,
			nested: self.nestedVirtualizationIfChanged,
			suspendable: self.suspendableIfChanged,
			displayRefit: self.displayRefitIfChanged,
			seamless: self.seamlessIfChanged,
			forwardedPorts: self.forwardedPortsIfChanged,
			mounts: self.mountsIfChanged,
			networks: self.networksIfChanged,
			sockets: self.socketsIfChanged,
			consoleURL: .init(self.consoleIfChanged),
			macAddress: self.macAddressIfChanged
		)
	}

	func buildOptions(_ id: UUID, image: String, imageSource: ImageSource?, sshAuthorizedKey: String?) -> BuildOptions {
		.init(
			id,
			name: self.vmname!,
			rootDisk: self.rootDisk,
			cpu: UInt16(self.cpuCount),
			memory: self.memorySizeInMoB,
			diskSize: self.diskSizeInGiB,
			diskFormat: self.diskFormat,
			screenSize: self.display,
			attachedDisks: self.attachedDisks,
			user: self.configuredUser,
			password: self.configuredPassword,
			mainGroup: self.configuredGroup,
			otherGroups: self.configuredGroups ?? ["sudo"],
			clearPassword: self.clearPassword,
			autostart: self.autostart,
			nested: self.nestedVirtualization,
			suspendable: self.suspendable,
			netIfnames: self.ifname,
			image: image,
			imageSource: imageSource,
			sshAuthorizedKey: sshAuthorizedKey,
			userData: self.userData,
			networkConfig: self.networkConfig,
			displayRefit: self.displayRefit,
			forwardedPorts: self.forwardedPorts,
			mounts: self.mounts,
			networks: self.networks,
			sockets: self.sockets,
			autoinstall: self.autoinstall,
			dynamicPortForwarding: self.dynamicPortForwarding,
			seamless: self.seamless
		)
	}

	@MainActor
	func notify(name: NSNotification.Name, object: Any?) {
		NotificationCenter.default.post(name: name, object: object)
	}
}
