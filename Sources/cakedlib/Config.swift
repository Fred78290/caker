import AppKit
import ArgumentParser
import CakeAgentLib
import CryptoKit
import Foundation
import GRPCLib
import NIOPortForwarding
import System
import Virtualization

enum ConfigFileName: String {
	case config = "config.json"
	case cake = "cake.json"
}

public typealias DisplaySize = [String: Int]

extension BridgeAttachement {
	public var isIMDSNetwork: Bool {
		self.network == IMDSNetworkInterface.imdsNetworkName
	}
}

extension DisplaySize {
	public var cgSize: CGSize {
		CGSize(width: CGFloat(width), height: CGFloat(height))
	}

	public var screenSize: ViewSize {
		ViewSize(width: width, height: height)
	}

	public var width: Int {
		set { self["width"] = newValue }
		get { self["width"]! }
	}

	public var height: Int {
		set { self["height"] = newValue }
		get { self["height"]! }
	}

	public init(width: Int, height: Int) {
		self.init()

		self.width = width
		self.height = height
	}

	public init(viewSize: ViewSize) {
		self.init()

		self.width = viewSize.width
		self.height = viewSize.height
	}
}

public final class CakeConfig: VirtualMachineConfiguration, @unchecked Sendable {
	private var config: Config
	private var cake: Config

	public var diskSize: UInt64 = 0
	public var locationURL: URL

	internal final class Config: @unchecked Sendable {
		var data: LazyDictionary
		var dirty: Bool
		/// Read from a file or written to one, not only built in memory.
		var loaded: Bool = false
		/// This copy set the agent's credentials itself and has not saved them yet.
		var agentCredentialsChanged: Bool = false
		/// Same, for the VM's short name.
		var shortNameChanged: Bool = false

		var serializedRepresentation: Data? {
			self.data.jsonData
		}

		init() {
			self.dirty = false
			self.data = [String: Any]()
		}

		init(contentsOf: URL) throws {
			self.dirty = false
			self.data = try Dictionary(contentsOf: contentsOf)
			self.loaded = true
		}

		func save(to: URL) throws {
			if self.dirty {
				try self.data.write(to: to)
				self.dirty = false
				self.loaded = true
			}
		}

		@inlinable public subscript(key: String) -> Any? {
			get {
				return self.data[key]
			}
			set {
				self.data[key] = newValue
				self.dirty = true
			}
		}
	}

	public var version: Int {
		set { self.config["version"] = newValue }
		get { self.config["version"] as! Int }
	}

	public var os: VirtualizedOS {
		set { self.config["os"] = newValue.rawValue }
		get {
			let os: String? = self.config["os"] as? String

			if let os = os {
				return VirtualizedOS(rawValue: os)!
			}

			return .linux
		}
	}

	public var diskFormat: SupportedDiskFormat {
		set {
			self.cake["diskFormat"] = newValue.rawValue
		}
		get {
			guard let diskFormat = self.cake["diskFormat"] as? String else {
				return .raw
			}

			return SupportedDiskFormat(rawValue: diskFormat) ?? .raw
		}
	}

	public var arch: Architecture {
		set { self.config["arch"] = newValue.rawValue }
		get {
			let arch: String? = self.config["arch"] as? String

			if let arch = arch {
				return Architecture(rawValue: arch)
			}

			return Architecture.current()
		}
	}

	public var cpuCountMin: UInt16 {
		set { self.config["cpuCountMin"] = newValue }
		get { self.config["cpuCountMin"] as! UInt16 }
	}

	public var ecid: Data? {
		set {
			self.config["ecid"] = newValue?.base64EncodedString()
		}
		get {
			if let ecid = self.config["ecid"] as? String {
				return Data(base64Encoded: ecid)!
			}

			return nil
		}
	}

	public var hardwareModel: Data? {
		set {
			self.config["hardwareModel"] = newValue?.base64EncodedString()
		}
		get {
			if let hardwareModel = self.config["hardwareModel"] as? String {
				return Data(base64Encoded: hardwareModel)!
			}

			return nil
		}
	}

	public var suspendable: Bool {
		set { self.cake["suspendable"] = newValue }
		get {
			if #available(macOS 14, *) {
				self.cake["suspendable"] as? Bool ?? false
			} else {
				false
			}
		}
	}

	public var cpuCount: UInt16 {
		set { self.config["cpuCount"] = newValue }
		get { self.config["cpuCount"] as! UInt16 }
	}

	public var memorySizeMin: UInt64 {
		set { self.config["memorySizeMin"] = newValue }
		get { self.config["memorySizeMin"] as! UInt64 }
	}

	public var memorySize: UInt64 {
		set { self.config["memorySize"] = newValue }
		get { self.config["memorySize"] as! UInt64 }
	}

	public var macAddress: String? {
		set {
			self.config["macAddress"] = newValue
		}
		get {
			self.config["macAddress"] as? String
		}
	}

	public var source: ImageSource {
		set { self.cake["source"] = newValue.description }
		get {
			if let source = self.cake["source"] as? String {
				return .init(stringValue: source)
			}

			return .qcow2
		}
	}

	public var rootDisk: String? {
		set { self.cake["rootDisk"] = newValue }
		get { self.cake["rootDisk"] as? String }
	}

	public var osName: String? {
		set { self.cake["osName"] = newValue }
		get { self.cake["osName"] as? String }
	}

	public var osRelease: String? {
		set { self.cake["osRelease"] = newValue }
		get { self.cake["osRelease"] as? String }
	}

	public var osDesktop: Bool {
		set { self.cake["osDesktop"] = newValue }
		get { self.cake["osDesktop"] as? Bool ?? false }
	}

	/// Whether PackerLite has already driven this VM's unattended provisioning to completion —
	/// either automatically during `build --autoinstall` (IPSW macOS installs, or ISO Linux
	/// installs given an explicit `--template`) or via a standalone `caked provision` run.
	/// Setup Assistant/first-boot installers only run once, so provisioning a second time has
	/// nothing left to do and would just hang waiting for screens that no longer appear —
	/// callers should refuse to re-provision when this is already true.
	public var provisioned: Bool {
		set { self.cake["provisioned"] = newValue }
		get { self.cake["provisioned"] as? Bool ?? false }
	}

	public var dynamicPortForwarding: Bool {
		set { self.cake["dynamicPortForwarding"] = newValue }
		get { self.cake["dynamicPortForwarding"] as? Bool ?? false }
	}

	/// The frame segment (MiB) of the Windows guest's display driver, which bounds the display size (see
	/// `WindowsDisplayLimit`). Recorded at install from the driver the media carried; nil for a guest installed before
	/// that, which has the original driver's 16.
	public var windowsFrameSegmentMiB: Int? {
		set { self.config["windowsFrameSegmentMiB"] = newValue }
		get { self.config["windowsFrameSegmentMiB"] as? Int }
	}

	/// Linux guests: show the guest's windows on the host (SeamlessWindowManager), through a vsock channel the guest
	/// compositor (caker-seamlessd, run by the cakeagent) connects to.
	public var seamless: Bool {
		set { self.config["seamless"] = newValue }
		get { self.config["seamless"] as? Bool ?? false }
	}

	/// The kernel a container VM boots directly, a file of its folder: its disk holds no boot loader.
	public var kernel: String? {
		set { self.cake["kernel"] = newValue }
		get { self.cake["kernel"] as? String }
	}

	public var initrd: String? {
		set { self.cake["initrd"] = newValue }
		get { self.cake["initrd"] as? String }
	}

	/// Added to the command line of a directly booted kernel
	public var kernelCommandLine: String? {
		set { self.cake["kernelCommandLine"] = newValue }
		get { self.cake["kernelCommandLine"] as? String }
	}

	/// The `agentServiceFlags` the guest's agent service was last registered with: by the cloud-init seed written at
	/// build time, or by the last agent install over SSH. nil for a VM created before this was recorded.
	public var agentInstalledFlags: String? {
		set { self.cake["agentInstalledFlags"] = newValue }
		get { self.cake["agentInstalledFlags"] as? String }
	}

	/// The password of this VM's agent. Set once the guest has its hash (agent install, cloud-init seed); without one,
	/// host and agent only know each other by their certificates (mutual TLS).
	public var magicKey: String? {
		set {
			self.cake["magicKey"] = newValue
			self.cake.agentCredentialsChanged = true
		}
		get { self.cake["magicKey"] as? String }
	}

	/// The authority (PEM) of the certificate the guest's agent was installed with, recorded with `magicKey`: the VM stays
	/// reachable when the host's certificates change.
	public var agentCA: String? {
		set {
			self.cake["agentCA"] = newValue
			self.cake.agentCredentialsChanged = true
		}
		get { self.cake["agentCA"] as? String }
	}

	/// An installed agent whose service flags (mounts, seamless windows) no longer match what the config asks for, e.g.
	/// after `caked configure --seamless true`: the flags live in the guest's service unit, so it has to be re-registered.
	/// A VM with no record counts as registered without flags. A Windows guest has no such flags.
	public var agentServiceNeedsUpdate: Bool {
		guard self.agent, self.isWindowsGuest == false, self.isDirectBoot == false else {
			return false
		}

		return (self.agentInstalledFlags ?? String.empty) != self.agentServiceFlags
	}

	public var displayRefit: Bool {
		set { self.config["displayRefit"] = newValue }
		get {
			if self.hasFixedWindowsDisplay {
				return false
			}

			return self.config["displayRefit"] as? Bool ?? false
		}
	}

	public var instanceID: String {
		set { self.cake["instance-id"] = newValue }
		get { self.cake["instance-id"] as? String ?? UUID().uuidString }
	}

	public var dhcpClientID: String? {
		set { self.cake["dhcpClientID"] = newValue }
		get { self.cake["dhcpClientID"] as? String }
	}

	public var sshAuthorizedKey: String? {
		set { self.cake["sshAuthorizedKey"] = newValue }
		get { self.cake["sshAuthorizedKey"] as? String }
	}

	public var sshPrivateKeyPath: String? {
		set { self.cake["sshPrivateKey"] = newValue }
		get { self.cake["sshPrivateKey"] as? String }
	}

	public var sshPrivateKeyPassphrase: String? {
		set { self.cake["sshPrivateKeyPassphrase"] = newValue }
		get { self.cake["sshPrivateKeyPassphrase"] as? String }
	}

	public var configuredUser: String {
		set { self.cake["configuredUser"] = newValue }
		get { self.cake["configuredUser"] as? String ?? "admin" }
	}

	public var configuredPassword: String? {
		set { self.cake["configuredPassword"] = try? newValue?.encrypt(key: "com.aldunelabs.com.caked") }
		get { try? (self.cake["configuredPassword"] as? String)?.decrypt(key: "com.aldunelabs.com.caked") }
	}

	public var configuredGroup: String {
		set { self.cake["configuredGroup"] = newValue }
		get { self.cake["configuredGroup"] as? String ?? "adm" }
	}

	public var configuredGroups: [String]? {
		set { self.cake["configuredGroups"] = newValue }
		get { self.cake["configuredGroups"] as? [String] }
	}

	public var configuredPlatform: SupportedPlatform {
		set { self.cake["configuredPlatform"] = newValue.rawValue }
		get { SupportedPlatform(stringValue: self.cake["configuredPlatform"] as? String) }
	}

	public var clearPassword: Bool {
		set { self.cake["clearPassword"] = newValue }
		get { self.cake["clearPassword"] as? Bool ?? false }
	}

	public var ifname: Bool {
		set { self.cake["ifname"] = newValue }
		get { self.cake["ifname"] as? Bool ?? false }
	}

	public var autostart: Bool {
		set { self.cake["autostart"] = newValue }
		get { self.cake["autostart"] as? Bool ?? false }
	}

	public var agent: Bool {
		set { self.cake["agent"] = newValue }
		get { self.cake["agent"] as? Bool ?? false }
	}

	public var firstLaunch: Bool {
		set { self.cake["firstLaunch"] = newValue }
		get { self.cake["firstLaunch"] as? Bool ?? true }
	}

	public var nested: Bool {
		set { self.cake["nested"] = newValue }
		get { self.cake["nested"] as? Bool ?? false }
	}

	public var attachedDisks: [DiskAttachement] {
		set { self.cake["disks"] = newValue.map { $0.description } }
		get {
			guard let mounts: [String] = self.cake["disks"] as? [String] else {
				return []
			}

			return mounts.compactMap { DiskAttachement(argument: $0) }
		}
	}

	public var mounts: DirectorySharingAttachments {
		set { self.cake["mounts"] = newValue.map { $0.description } }
		get {
			guard let mounts: [String] = self.cake["mounts"] as? [String] else {
				return []
			}

			return mounts.compactMap { DirectorySharingAttachment(argument: $0) }
		}
	}

	public var networks: [BridgeAttachement] {
		set {
			self.cake["networks"] = newValue.map(\.description)
		}
		get {
			guard let networks: [String] = self.cake["networks"] as? [String] else {
				return []
			}

			return networks.compactMap {
				if var network = BridgeAttachement(argument: $0) {
					if network.isNAT() {
						network.macAddress = self.macAddress
					}

					return network
				}

				return nil
			}
		}
	}

	public var useCloudInit: Bool {
		set { self.cake["cloud-init"] = newValue }
		get { self.cake["cloud-init"] as? Bool ?? false }
	}

	public var imdsMacAddress: String? {
		set { self.cake["imdsMacAddress"] = newValue }
		get { self.cake["imdsMacAddress"] as? String }
	}

	/// Stands for the VM in the paths of its sockets when those in its folder are too long (see `URL.socketPath`).
	public var shortName: String? {
		set {
			self.cake["shortName"] = newValue
			self.cake.shortNameChanged = true
		}
		get { self.cake["shortName"] as? String }
	}

	public static func newShortName() -> String {
		String(UUID().uuidString.prefix(8)).lowercased()
	}

	/// Read from disk, as another process may just have set it. Only a name `newShortName` can make: it goes into the path of
	/// a socket, and the `cake.json` of a pulled image is someone else's.
	public static func storedShortName(directory: URL) -> String? {
		guard let data = try? Data(contentsOf: directory.appendingPathComponent(ConfigFileName.cake.rawValue)),
			let cake = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let shortName = cake["shortName"] as? String, shortName.utf8.count == 8, shortName.allSatisfy({ "0123456789abcdef".contains($0) })
		else {
			return nil
		}

		return shortName
	}

	/// Writes the short name alone in the folder's `cake.json`, the rest staying as it is there. Under `withCakeLock`.
	static func storeShortName(_ shortName: String, directory: URL) throws {
		let url = directory.appendingPathComponent(ConfigFileName.cake.rawValue)
		let cake = try Config(contentsOf: url)

		cake["shortName"] = shortName
		try cake.save(to: url)
	}

	/// Runs `body` while no save and no short name is being written to the folder's `cake.json`. Without the file, or where it
	/// can't be locked, `body` runs unlocked. `body` must not come here again for the same folder.
	static func withCakeLock<T>(directory: URL, _ body: () throws -> T) rethrows -> T {
		let lock = try? FileLock(lockURL: directory.appendingPathComponent(ConfigFileName.cake.rawValue))

		try? lock?.lock()

		defer {
			try? lock?.unlock()
		}

		return try body()
	}

	/// The compose project/service this VM belongs to, set by `CakedLib.ComposeHandler.up(...)` right
	/// after (re)starting it. Lets the compose DNS resolver (`Sources/caked/ComposeDNS/`) identify a
	/// service unambiguously — reading these back is more reliable than re-splitting the VM's own
	/// `compose-<project>-<service>` name, which is ambiguous whenever a project or service name itself
	/// contains a hyphen (a known, pre-existing limitation of that naming convention — see CLAUDE.md).
	public var composeProject: String? {
		set { self.cake["composeProject"] = newValue }
		get { self.cake["composeProject"] as? String }
	}

	public var composeService: String? {
		set { self.cake["composeService"] = newValue }
		get { self.cake["composeService"] as? String }
	}

	public var sockets: [SocketDevice] {
		set { self.cake["sockets"] = newValue.map { $0.description } }
		get {
			guard let mounts: [String] = self.cake["sockets"] as? [String] else {
				return []
			}

			return mounts.compactMap { SocketDevice(argument: $0) }
		}
	}

	public var console: String? {
		set { self.cake["console"] = newValue }
		get { self.cake["console"] as? String ?? nil }
	}

	public var forwardedPorts: [TunnelAttachement] {
		set { self.cake["forwardedPorts"] = newValue.map { $0.description } }
		get {
			guard let mounts: [String] = self.cake["forwardedPorts"] as? [String] else {
				return []
			}

			return mounts.compactMap { TunnelAttachement(argument: $0) }
		}
	}

	public var runningIP: String? {
		set { self.cake["runningIP"] = newValue }
		get { self.cake["runningIP"] as? String ?? nil }
	}

	public var display: ViewSize {
		set {
			if self.hasFixedWindowsDisplay {
				self.config["display"] = DisplaySize(width: 1024, height: 768)
			} else {
				self.config["display"] = DisplaySize(viewSize: newValue)
			}
		}
		get {
			if self.hasFixedWindowsDisplay {
				return ViewSize.standard
			}

			if let display = self.config["display"] as? DisplaySize {
				return ViewSize(width: display.width, height: display.height)
			}

			return ViewSize.standard
		}
	}

	public var vncPassword: String? {
		set { self.cake["vncPassword"] = newValue }
		get {
			guard let vncPassword = self.cake["vncPassword"] as? String else {
				let vncPassword = UUID().uuidString
				self.cake["vncPassword"] = vncPassword
				return vncPassword
			}

			return vncPassword
		}
	}

	public init(
		location: URL,
		rootDisk: String?,
		diskFormat: SupportedDiskFormat,
		os: VirtualizedOS,
		autostart: Bool,
		configuredUser: String,
		configuredPassword: String?,
		configuredGroup: String,
		configuredGroups: [String]?,
		configuredPlatform: SupportedPlatform,
		clearPassword: Bool,
		displayRefit: Bool,
		ifname: Bool,
		cpuCountMin: UInt16,
		memorySize: UInt64,
		memorySizeMin: UInt64,
		macAddress: VZMACAddress = VZMACAddress.randomLocallyAdministered(),
		imdsMacAddress: VZMACAddress = VZMACAddress.randomLocallyAdministered(),
		screenSize: ViewSize
	) {
		self.locationURL = location
		self.config = Config()
		self.cake = Config()

		self.shortName = Self.newShortName()
		self.version = 1
		self.os = os
		self.diskFormat = diskFormat
		self.cpuCountMin = cpuCountMin
		self.memorySizeMin = memorySizeMin
		self.macAddress = macAddress.string
		self.imdsMacAddress = imdsMacAddress.string
		self.cpuCount = cpuCountMin
		self.memorySize = memorySize
		self.memorySizeMin = memorySizeMin
		self.displayRefit = displayRefit
		self.configuredUser = configuredUser
		self.configuredPassword = configuredPassword
		self.configuredGroup = configuredGroup
		self.configuredGroups = configuredGroups
		self.configuredPlatform = configuredPlatform
		self.clearPassword = clearPassword
		self.ifname = ifname
		self.autostart = autostart
		self.display = screenSize
		self.vncPassword = UUID().uuidString
		self.instanceID = "i-\(String(format: "%x", Int(Date().timeIntervalSince1970)))"
		self.rootDisk = rootDisk
	}

	public init(location: URL) throws {
		var needSave = false

		self.locationURL = location
		self.config = try Config(contentsOf: self.locationURL.appendingPathComponent(ConfigFileName.config.rawValue))
		self.cake = try Config(contentsOf: self.locationURL.appendingPathComponent(ConfigFileName.cake.rawValue))

		if self.imdsMacAddress == nil {
			self.imdsMacAddress = VZMACAddress.randomLocallyAdministered().string
			needSave = true
		}

		if self.cake["vncPassword"] == nil {
			self.cake["vncPassword"] = UUID().uuidString
			needSave = true
		}

		if needSave {
			try? self.save()
		}
	}

	public init(location: URL, options: BuildOptions) throws {
		self.locationURL = location
		self.config = try Config(contentsOf: self.locationURL.appendingPathComponent(ConfigFileName.config.rawValue))
		self.cake = Config()

		self.shortName = Self.newShortName()
		self.rootDisk = options.root
		self.diskFormat = options.diskFormat
		self.configuredUser = options.user
		self.configuredPassword = options.password
		self.configuredGroup = options.mainGroup
		self.configuredGroups = options.otherGroup
		self.configuredPlatform = SupportedPlatform(rawValue: options.image)
		self.ifname = options.netIfnames
		self.autostart = options.autostart
		self.displayRefit = options.displayRefit
		self.autostart = autostart
		self.useCloudInit = false
		self.agent = false
		self.attachedDisks = options.attachedDisks
		self.vncPassword = UUID().uuidString
		self.display = ViewSize(width: options.screenSize.width, height: options.screenSize.height)
		self.instanceID = "i-\(String(format: "%x", Int(Date().timeIntervalSince1970)))"
		self.rootDisk = options.root
		self.imdsMacAddress = VZMACAddress.randomLocallyAdministered().string

		if self.os == .darwin {
			self.cpuCount = max(options.cpu, self.cpuCountMin)
			self.memorySize = max(options.memory * MoB, self.memorySizeMin)
		} else {
			self.cpuCount = options.cpu
			self.memorySize = options.memory * MoB
			self.nested = options.nested
		}
	}

	public init(config: VirtualMachineConfiguration) {
		self.locationURL = config.locationURL
		self.config = Config()
		self.cake = Config()

		self.rootDisk = config.rootDisk
		self.diskFormat = config.diskFormat
		self.locationURL = config.locationURL
		self.version = config.version
		self.os = config.os
		self.arch = config.arch
		self.cpuCountMin = config.cpuCountMin
		self.suspendable = config.suspendable
		self.diskSize = config.diskSize
		self.cpuCount = config.cpuCount
		self.memorySizeMin = config.memorySizeMin
		self.memorySize = config.memorySize
		self.macAddress = config.macAddress
		self.source = config.source
		self.osName = config.osName
		self.osRelease = config.osRelease
		self.dynamicPortForwarding = config.dynamicPortForwarding
		self.displayRefit = config.displayRefit
		self.instanceID = config.instanceID
		self.dhcpClientID = config.dhcpClientID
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
		// A source without one (a config from an older caked/caker, or never loaded from disk) gets one here, so that the
		self.imdsMacAddress = config.imdsMacAddress ?? VZMACAddress.randomLocallyAdministered().string
		self.seamless = config.seamless
	}

	public func update(_ from: CakeConfig) {
		self.cake = from.cake
		self.config = from.config
		self.diskSize = from.diskSize
	}

	/// Takes the credentials of the folder's `cake.json`, unless this copy set its own: another process may have installed
	/// the agent since this one was read.
	public func refreshAgentCredentials(directory: URL) {
		guard self.cake.agentCredentialsChanged == false, let stored = Self.agentCredentials(directory: directory) else {
			return
		}

		self.cake["magicKey"] = stored.magicKey
		self.cake["agentCA"] = stored.ca
	}

	/// Takes the short name of the folder's `cake.json`, unless this copy set its own: this copy may be older than the name
	/// the VM has now, or have been made from settings that don't carry it.
	public func refreshShortName(directory: URL) {
		guard self.cake.shortNameChanged == false, let stored = Self.storedShortName(directory: directory) else {
			return
		}

		self.cake["shortName"] = stored
	}

	public func save() throws {
		// Locked from the reading of the folder's values to the writing: a name given in between must not be written over
		try Self.withCakeLock(directory: self.locationURL) {
			// Each process saves its own copy as a whole: an older one must neither erase nor restore the agent's credentials
			// or the short name
			if self.cake.dirty, self.cake.loaded {
				self.refreshAgentCredentials(directory: self.locationURL)
				self.refreshShortName(directory: self.locationURL)
			}

			try self.config.save(to: self.locationURL.appendingPathComponent(ConfigFileName.config.rawValue))
			try self.cake.save(to: self.locationURL.appendingPathComponent(ConfigFileName.cake.rawValue))
			self.cake.agentCredentialsChanged = false
			self.cake.shortNameChanged = false
		}
	}

	public func fileWrapper() throws -> FileWrapper {
		guard let dataConfig = config.serializedRepresentation, let cakeData = cake.serializedRepresentation else {
			throw ServiceError(String(localized: "Failed to serialize config"))
		}

		let config = FileWrapper(regularFileWithContents: dataConfig)
		let cake = FileWrapper(regularFileWithContents: cakeData)

		config.preferredFilename = ConfigFileName.config.rawValue
		cake.preferredFilename = ConfigFileName.cake.rawValue
		config.filename = ConfigFileName.config.rawValue
		cake.filename = ConfigFileName.cake.rawValue

		return FileWrapper(directoryWithFileWrappers: [
			ConfigFileName.config.rawValue: config,
			ConfigFileName.cake.rawValue: cake,
		])
	}
}

/// What the host knows about one VM's agent besides its own certificates.
public struct AgentCredentials: Equatable, Sendable {
	public let magicKey: String
	public let ca: String?
}

extension CakeConfig {
	public static func generateMagicKey() -> String {
		var generator = SystemRandomNumberGenerator()

		return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
	}

	/// What the guest stores for its password.
	public static func magicKeyHash(_ magicKey: String) -> String {
		SHA256.hash(data: Data(magicKey.utf8)).map { String(format: "%02x", $0) }.joined()
	}

	/// The credentials of the VM in this folder, read from the file every time: another process may have just installed the
	/// agent. Callers give the folder of the VM they connect to, never one guessed from a socket path: two VMs of the same
	/// name share that path when their own are too long for a socket.
	public static func agentCredentials(directory: URL) -> AgentCredentials? {
		guard let data = try? Data(contentsOf: directory.appendingPathComponent(ConfigFileName.cake.rawValue)),
			let cake = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let magicKey = cake["magicKey"] as? String, magicKey.isEmpty == false
		else {
			return nil
		}

		return AgentCredentials(magicKey: magicKey, ca: cake["agentCA"] as? String)
	}

	public func resetMacAddress() {
		self.macAddress = VZMACAddress.randomLocallyAdministered().string
		self.networks = self.networks.map {
			$0.clone()
		}

		// Deliberately does NOT touch imdsMacAddress: the guest's cloud-init netplan
		// matches on that MAC, so it can only be safely changed by a caller that also
		// rebuilds cloud-init afterward (see DuplicateHandler, which assigns a new
		// imdsMacAddress right before doing so).
		// Callers that just need to resolve a live primary-MAC collision (VMRunHandler)
		// must not silently desync the already-baked guest network config.
	}

	public func platform(nvramURL: URL, needsNestedVirtualization: Bool) throws -> GuestPlateForm {
		switch self.os {
		case .linux:
			return LinuxPlateform(nvramURL: nvramURL, needsNestedVirtualization: needsNestedVirtualization, machineIdentifier: self.getMachineIdentitier())
		case .windows:
			#if APPSTORE
				throw ServiceError(String(localized: "Windows 11 ISO installation is not supported in the App Store version of Caked. Please use the direct download version from https://caker.aldunelabs.com/download"))
			#else
				return WindowsPlatform(nvramURL: nvramURL, needsNestedVirtualization: needsNestedVirtualization, machineIdentifier: self.getMachineIdentitier())
			#endif

		#if arch(arm64)
			case .darwin:
				return DarwinPlateform(nvramURL: nvramURL, ecid: self.getECID(), hardwareModel: self.getHardwareModel()!)
		#else
			default:
				throw ServiceError(String(localized: "Unsupported plateform"))
		#endif
		}
	}

	public func setMachineIdentitier(_ machineIdentifier: VZGenericMachineIdentifier) {
		self.ecid = machineIdentifier.dataRepresentation
	}

	public func getMachineIdentitier() -> VZGenericMachineIdentifier {
		if let ecid = self.ecid {
			if let ecid = VZGenericMachineIdentifier(dataRepresentation: ecid) {
				return ecid
			}
		}

		return VZGenericMachineIdentifier()
	}

	#if arch(arm64)
		public func setECID(_ ecid: VZMacMachineIdentifier) {
			self.ecid = ecid.dataRepresentation
		}

		public func getECID() -> VZMacMachineIdentifier {
			if let ecid = self.ecid {
				if let ecid = VZMacMachineIdentifier(dataRepresentation: ecid) {
					return ecid
				}
			}

			return VZMacMachineIdentifier()
		}

		public func setHardwareModel(_ model: VZMacHardwareModel) {
			self.hardwareModel = model.dataRepresentation
		}

		public func getHardwareModel() -> VZMacHardwareModel? {
			if let hardwareModel = self.hardwareModel {
				return VZMacHardwareModel(dataRepresentation: hardwareModel)
			}

			return nil
		}
	#endif

}

extension VirtualMachineConfiguration {
	/// A VM that boots its own kernel instead of an EFI boot loader (built from a container image). Its agent comes with
	/// its disk: nothing is installed or updated from the host.
	public var isDirectBoot: Bool {
		self.os == .linux && (self as? CakeConfig)?.kernel?.isEmpty == false
	}

	/// A Windows guest: EFI/generic-platform like a Linux VM (`os == .linux`), but with the device set a
	/// stock Windows installer can drive and without the Linux-only cloud-init/agent/IMDS plumbing.
	/// `os` stays `.linux` rather than gaining a case, since that value is also a wire/proto enum.
	public var isWindowsGuest: Bool {
		self.os == .windows || (self.os == .linux && self.configuredPlatform == .windows)
	}

	/// A Windows guest that has the stock display driver (no `windowsFrameSegmentMiB` recorded: it was installed with only
	/// WHQL-signed drivers, `WINDOWS_WHQL_ONLY`, or before caker's driver existed). That driver shows a corrupted picture when
	/// the display size changes, so the guest keeps the size it booted with and its window must not be resizable.
	public var hasFixedWindowsDisplay: Bool {
		self.isWindowsGuest && self.windowsFrameSegmentMiB == nil
	}

	public func getMacAddress() -> VZMACAddress? {
		if let addr = self.macAddress {
			return VZMACAddress(string: addr)
		}

		return nil
	}

	public var nestedVirtualization: Bool {
		if self.os == .linux && Utils.isNestedVirtualizationSupported() {
			return self.nested
		}

		return false
	}

	public var installAgent: Bool {
		let source = self.source

		if self.agent || self.isDirectBoot {
			return false
		}

		if source.supportProvisionning {
			return self.provisioned || self.firstLaunch == false
		}

		return self.firstLaunch
	}

	/// The guest account the seamless windows belong to (the VM's user), nil when seamless windows are off. It is what
	/// the agent's compositor runs for, and what shells and commands are run as (`ExecuteRequest`'s `user`), so that
	/// the applications they start find the compositor. Only a plain user name is accepted: the service flags land
	/// unquoted in a shell script.
	public var seamlessUser: String? {
		guard self.supportsSeamlessWindows, self.configuredUser.isEmpty == false, self.configuredUser.range(of: "^[a-z_][a-z0-9_.-]*$", options: .regularExpression) != nil else {
			return nil
		}

		return self.configuredUser
	}

	/// Extra flags of `cakeagent service install`: the mounts, and the seamless windows compositor when the guest
	/// shows its windows on the host (it runs as the VM's user, with the host's keyboard layout).
	public var agentServiceFlags: String {
		var flags = [self.linuxMounts].filter { $0.isEmpty == false }

		if self.supportsSeamlessWindows {
			flags.append("--seamless")

			if let user = self.seamlessUser {
				flags.append("--seamless-user=\(user)")
			}

			if let layout = SeamlessKeyboardLayout.hostXkbLayout() {
				flags.append("--seamless-layout=\(layout)")
			}
		}

		return flags.joined(separator: " ")
	}

	public var linuxMounts: String {
		guard self.os == .linux else {
			return String.empty
		}

		return self.mounts.compactMap { mount in
			let target: String

			if let destination = mount.destination {
				target = "\(mount.name):\(destination)"
			} else {
				target = "\(mount.name):/mnt/shared/\(mount.human)"
			}

			let options = mount.options.joined(separator: ",")

			if options.isEmpty {
				return "--mount=\(target)"
			}

			return "--mount=\(target),\(options)"
		}.joined(separator: " ")
	}

	public var qualifiedNetworks: [BridgeAttachement] {
		let networks = self.networks
		var attachedNetworks: [BridgeAttachement] = []

		// Ensure that nat is always the first network interface, so that the VM can reach the internet and download packages during provisioning.
		if let nat = networks.first(where: { $0.isNAT() }) {
			attachedNetworks.append(nat)
		} else {
			attachedNetworks.append(BridgeAttachement(network: BridgeAttachement.defaultNetworkName, mode: .auto, macAddress: self.macAddress))
		}

		attachedNetworks.append(contentsOf: networks.filter({ $0.isNAT() == false }))

		// Add IMDS network interface for Linux VMs. Available in sandboxed builds too —
		// IMDS binds an unprivileged port on this network's gateway either way, reachable
		// from the guest with no root/sudo required (see IMDSServer). Only reaching it at
		// the AWS-style 169.254.169.254 address needs a pf redirect via sudo and is
		// unavailable there.
		if networks.first(where: { $0.isIMDSNetwork }) == nil, IMDSNetworkInterface.imdsEnabled, self.os == .linux {
			attachedNetworks.append(BridgeAttachement(network: IMDSNetworkInterface.imdsNetworkName, mode: .auto, macAddress: self.imdsMacAddress))
		}

		return attachedNetworks
	}

	public func startNetworkServices(runMode: Utils.RunMode) throws {
		try NetworksHandler.startNetworkServices(networks: self.qualifiedNetworks, runMode: runMode)
	}

	public func collectNetworks(runMode: Utils.RunMode) throws -> [NetworkAttachement] {
		let networks = self.qualifiedNetworks
		let home: Home = try Home(runMode: runMode)
		let networkConfig = try home.sharedNetworks()
		let sharedNetworks = networkConfig.sharedNetworks

		return try networks.compactMap { inf in
			let macAddress: VZMACAddress

			if let strMacAddress = inf.macAddress, let mac = VZMACAddress(string: strMacAddress) {
				macAddress = mac
			} else if inf.isNAT(), let mac = self.getMacAddress() {
				// The default network's address must stay the VM's own: the DHCP lease (and so
				// the DNS name) is looked up by `config.macAddress`; a random one changes every start.
				macAddress = mac
			} else {
				macAddress = VZMACAddress.randomLocallyAdministered()
			}

			if let networkConfig = sharedNetworks[inf.network] {
				if inf.isIMDSNetwork {
					return IMDSNetworkInterface(macAddress: macAddress)
				} else {
					return SharedNetworkInterface(macAddress: macAddress, networkName: inf.network, networkConfig: networkConfig)
				}
			} else {
				func foundInterface() throws -> VZBridgedNetworkInterface? {
					let network: String

					if inf.isBridged() {
						guard let name = CakedKeyConfig.bridgedNetwork.string() else {
							throw ServiceError(String(localized: "Any bridged network is not configured"))
						}
						network = name
					} else {
						network = inf.network
					}

					return VZBridgedNetworkInterface.networkInterfaces.first {
						$0.identifier == network || $0.localizedDisplayName == network
					}
				}

				if let interface = try foundInterface() {
					if NetworksHandler.hasVMNetEntitlement {
						return BridgedNetworkInterface(interface: interface, macAddress: macAddress)
					} else {
						return VMNetworkInterface(interface: interface, macAddress: macAddress)
					}
				}
			}

			// If we reach this point, the network interface was not found
			Logger(self).warn("Network interface \(inf.network) not found")

			return nil
		}
	}

	@MainActor
	public func rootDiskAttachment(rootDiskURL: URL) throws -> VZStorageDeviceConfiguration {
		let diskPath = rootDiskURL.path(percentEncoded: false)

		if DiskAttachement.isBlockingDevice(diskPath) {
			guard #available(macOS 14, *) else {
				throw ValidationError(String(localized: "Attaching block devices requires macOS 14 or later"))
			}

			let mounted = Utilities.mountedVolumes(forDisk: diskPath)
			if mounted.isEmpty == false {
				guard try Utilities.confirmUnmount(diskPath: diskPath, volumes: mounted) else {
					throw ValidationError(String(localized: "\(diskPath) has mounted volumes. Please unmount them before use."))
				}

				try Utilities.unmountDisk(diskPath)
			}

			var fd = open(diskPath, O_RDWR | O_EXLOCK | O_NONBLOCK)

			if fd == -1 {
				let details = Errno(rawValue: CInt(errno))

				switch details.rawValue {
				case EBUSY, EWOULDBLOCK:
					guard Utilities.isRunningWithGUI else {
						throw ValidationError(String(localized: "\(diskPath) already in use, try unmounting it"))
					}

					guard try Utilities.confirmUnmount(diskPath: diskPath, volumes: mounted) else {
						throw ValidationError(String(localized: "\(diskPath) already in use, try unmounting it"))
					}

					try Utilities.unmountDisk(diskPath)

					fd = open(diskPath, O_RDWR | O_EXLOCK | O_NONBLOCK)

					guard fd != -1 else {
						throw ValidationError(String(localized: "\(diskPath) already in use, try unmounting it"))
					}
				case EACCES:
					throw ValidationError(String(localized: "\(diskPath) permission denied, consider changing the disk's owner using \"sudo chown $USER \(diskPath)\" and \"sudo dseditgroup -o edit -a $USER -t user operator\" or run as a superuser"))
				default:
					throw ValidationError(String(localized: "Unexpected error: \(details.description), \(diskPath)"))
				}
			}

			let blockAttachment = try VZDiskBlockDeviceStorageDeviceAttachment(
				fileHandle: FileHandle(fileDescriptor: fd, closeOnDealloc: true),
				readOnly: false,
				synchronizationMode: .full)

			return self.rootStorageDevice(attachment: blockAttachment)
		} else {
			if FileManager.default.fileExists(atPath: diskPath) == false {
				throw ValidationError(String(localized: "disk \(diskPath) does not exist"))
			}

			let asif = rootDiskURL.asifDisk

			return self.rootStorageDevice(
				attachment: try VZDiskImageStorageDeviceAttachment(
					url: rootDiskURL,
					readOnly: false,
					cachingMode: asif ? .uncached : self.os == .linux ? .cached : .automatic,
					synchronizationMode: .full
				))
		}
	}

	/// A Windows guest has no inbox virtio-blk driver, so its system disk is exposed as an NVMe
	/// namespace (Windows Setup and PE both ship `stornvme`); every other guest keeps virtio-blk.
	private func rootStorageDevice(attachment: VZStorageDeviceAttachment) -> VZStorageDeviceConfiguration {
		if self.os == .windows {
			return VZNVMExpressControllerDeviceConfiguration(attachment: attachment)
		}

		return VZVirtioBlockDeviceConfiguration(attachment: attachment)
	}

	public func additionalDiskAttachments() throws -> [VZStorageDeviceConfiguration] {
		let cloudInit = URL(fileURLWithPath: cloudInitIso, relativeTo: self.locationURL).absoluteURL
		var attachedDisks: [VZStorageDeviceConfiguration] = []

		attachedDisks.append(
			contentsOf: self.attachedDisks.compactMap {
				if Bundle.fileAccessRestricted {
					let diskURL = URL(fileURLWithPath: $0.diskPath.expandingTildeInPath, relativeTo: self.locationURL).path(percentEncoded: false)

					if Utilities.isValidSharePoint(diskURL, runMode: .current) == false {
						Logger(self).warn(".fileAccessRestricted is enabled, skipping additional disk attachment: \($0.description)")

						return nil
					}
				}

				do {
					return try $0.configuration(relativeTo: self.locationURL, windowsGuest: self.os == .windows)
				} catch {
					Logger(self).error("Failed to create disk attachment for \($0.description): \(error)")
					return nil
				}
			})

		if try cloudInit.exists() {
			let attachment = try VZDiskImageStorageDeviceAttachment(url: cloudInit, readOnly: true, cachingMode: .cached, synchronizationMode: VZDiskImageSynchronizationMode.none)

			let cdrom = VZVirtioBlockDeviceConfiguration(attachment: attachment)

			cdrom.blockDeviceIdentifier = "CIDATA"

			attachedDisks.append(cdrom)
		}

		return attachedDisks
	}

	public func directorySharingAttachments() throws -> [VZDirectorySharingDeviceConfiguration] {
		return self.mounts.filter {
			let source = $0.source.expandingTildeInPath
			let validSharePoint = Utilities.isValidSharePoint(source, runMode: .current)

			if Bundle.fileAccessRestricted == false || validSharePoint {
				return true
			}

			Logger(self).warn(".fileAccessRestricted is enabled, skipping share point: \(source)")

			return false
		}.directorySharingAttachments(os: self.os)
	}

	/// Whether this guest can show its windows on the host: a Linux guest that asked for it.
	public var supportsSeamlessWindows: Bool {
		self.seamless && self.os == .linux && self.isWindowsGuest == false && self.isDirectBoot == false
	}

	public func socketDeviceAttachments(agentURL: URL, seamlessSocketURL: URL) throws -> [SocketDevice] {
		let vsock = agentURL.absoluteURL.path(percentEncoded: false)
		var sockets: [SocketDevice] = [SocketDevice(mode: SocketMode.bind, port: VMLocation.defaultAgentListenPort, bind: vsock)]

		if FileManager.default.fileExists(atPath: vsock) {
			try FileManager.default.removeItem(atPath: vsock)
		}

		sockets.append(
			contentsOf: self.sockets.compactMap { socket in
				let socketURL = URL(fileURLWithPath: socket.bind.expandingTildeInPath, relativeTo: self.locationURL)
				let socket = SocketDevice(mode: socket.mode, port: socket.port, bind: socketURL.path(percentEncoded: false))

				if Bundle.fileAccessRestricted {
					if Utilities.isSandboxedPath(socket.bind, runMode: .current) == false {
						Logger(self).warn(".fileAccessRestricted is enabled, skipping socket: \(socket.description)")

						return nil
					}
				}

				return socket
			})

		// The guest compositor connects to the host's seamless windows server through this socket device.
		if self.supportsSeamlessWindows {
			let path = seamlessSocketURL.path(percentEncoded: false)
			let seamless = SocketDevice(mode: .connect, port: SeamlessProtocol.defaultVsockPort, bind: path)

			if Bundle.fileAccessRestricted && Utilities.isSandboxedPath(path, runMode: .current) == false {
				Logger(self).warn(".fileAccessRestricted is enabled, skipping seamless windows socket: \(seamless.description)")
			} else {
				// A vsock port carries a single mapping: `VirtioSocketDevices` keys its sockets (and registers the guest
				// listener) by port, so a custom socket on the same port would be silently replaced by this one, and its
				// host-initiated (bind/tcp/udp) mode can't share a port with the guest-initiated seamless channel anyway.
				if sockets.contains(where: { $0.port == seamless.port }) {
					throw ServiceError(String(format: String(localized: "Socket port %d is reserved for seamless windows and is already used by another socket mapping. Remove that socket or turn off seamless windows."), seamless.port))
				}

				sockets.append(seamless)
			}
		}

		return sockets
	}

	public func consoleAttachment() throws -> URL? {
		if let console = self.console {
			return try console.consoleURL(vmDir: self.locationURL, shortenedName: CakeConfig.storedShortName(directory: self.locationURL))
		}

		return nil
	}

	public func validAttachements(_ values: DirectorySharingAttachments) -> DirectorySharingAttachments {
		return self.mounts.compactMap { attachemnt in
			let description = attachemnt.description

			return values.first { $0.description == description }
		}
	}

	public func newAttachements(_ values: DirectorySharingAttachments) -> DirectorySharingAttachments {
		let mounts = self.mounts

		return values.compactMap { attachemnt in
			let description = attachemnt.description

			if mounts.contains(where: { $0.description == description }) {
				return nil
			}

			return attachemnt
		}
	}
}
