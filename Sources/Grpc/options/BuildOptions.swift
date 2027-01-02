import ArgumentParser
import Foundation
import NIOPortForwarding
import CakeAgentLib

/// macOS version accepted by `--macos-version`, used to pick a built-in PackerLite provisioning
/// template when it can't be inferred from the IPSW filename. GRPCLib can't depend on CakedLib
/// (CakedLib depends on GRPCLib), so this mirrors — by raw value — the `MacOSVersion` enum that
/// actually owns the provisioning logic in `Sources/cakedlib/PackerLite/MacOSVersion.swift`. Keep
/// the raw values in sync between the two.
public enum MacOSVersion: String, CaseIterable, ExpressibleByArgument, Sendable {
	case macos12
	case macos13
	case macos14
	case macos15
	case macos26
	case macos27

	private static let formerNames: [String: MacOSVersion] = [
		"monterey": .macos12,
		"ventura": .macos13,
		"sonoma": .macos14,
		"sequoia": .macos15,
		"tahoe": .macos26,
		"goldengate": .macos27
	]

	public init?(argument: String) {
		if let value = Self.formerNames[argument] {
			self = value
		} else {
			self.init(rawValue: argument.lowercased())
		}
	}
	
	public init?(osRelease: String) {
		let value = osRelease.split(separator: ".").first.flatMap {
			if var version = Int($0) {
				version -= 12
				if version >= 0 && version < MacOSVersion.allCases.count {
					return MacOSVersion.allCases[version]
				}
			}
			return nil
		}
		
		if let value {
			self = value
		} else {
			return nil
		}
	}

	public init?(_ from: Caked_MacOSVersion) throws {
		switch from {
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
		default:
			return nil
		}
	}
}

public struct BuildOptions: ParsableArguments {
	public static let build = CommandConfiguration(commandName: "build", abstract: String(localized: "Create a linux VM and initialize it with cloud-init"), aliases: ["create"])

	public static let launch = CommandConfiguration(commandName: "launch", abstract: String(localized: "Create a linux VM and initialize it with cloud-init then start it"))

	/// The bare `@Option` defaults below — named so a caller can tell "still at the default" apart
	/// from "explicitly set to the same value," e.g. `VMBuilder.buildVM`'s ISO/default-resources
	/// warning (see `Sources/cakedlib/VMBuilder.swift`).
	public static let defaultCPU: UInt16 = 1
	public static let defaultMemory: UInt64 = 512
	public static let defaultUser = "admin"

	@Option(name: [.customLong("cpus"), .customShort("c")], help: ArgumentHelp(String(localized: "Number of VM CPUs"), valueName: "num"))
	public var cpu: UInt16 = BuildOptions.defaultCPU

	@Option(name: [.long, .customShort("m")], help: ArgumentHelp(String(localized: "VM memory size in megabytes"), valueName: "MB"))
	public var memory: UInt64 = BuildOptions.defaultMemory

	@Option(name: [.customLong("disk-size"), .customShort("d")], help: ArgumentHelp(String(localized: "Disk size in GiB"), valueName: "GiB"))
	public var diskSize: UInt64 = 10

	@Option(name: [.customLong("disk-format"), .customShort("f")], help: ArgumentHelp(String(localized: "Root disk format, ignored if the image disk is already bootable"), valueName: "format"))
	public var diskFormat: SupportedDiskFormat = SupportedDiskFormat.defaultSupportedFormat

	@Option(name: [.customLong("disk")], help: ArgumentHelp(String(localized: "Other attached disk"), valueName: "path"))
	public var attachedDisks: [DiskAttachement] = []

	@Option(name: [.long, .customShort("u")], help: ArgumentHelp(String(localized: "The user to use for the VM")))
	public var user: String = BuildOptions.defaultUser

	@Option(name: [.long, .customShort("w")], help: ArgumentHelp(String(localized: "The user password for login, none by default")))
	public var password: String?

	@Option(name: [.long, .customShort("g")], help: ArgumentHelp(String(localized: "The main existing group for the user")))
	public var mainGroup: String = "adm"

	@Option(name: [.customLong("other-group"), .customShort("o")], help: ArgumentHelp(String(localized: "The other existing group for the user")))
	public var otherGroup: [String] = ["sudo"]

	@Flag(name: [.long, .customShort("k")], help: ArgumentHelp(String(localized: "Tell if the user admin allow password for ssh")))
	public var clearPassword: Bool = false

	@Flag(name: [.long, .customShort("a")], help: ArgumentHelp(String(localized: "Tell if the VM must be start at boot")))
	public var autostart: Bool = false

	@Flag(name: [.long, .customShort("t")], help: ArgumentHelp(String(localized: "Enable nested virtualization if possible")))
	public var nested: Bool = false

	@Flag(help: ArgumentHelp(String(localized: "Show the windows of a Linux guest on the host (seamless windows)")))
	public var seamless: Bool = false

	@Flag(help: ArgumentHelp(String(localized: "Support autoinstall mecanism from iso image or IPSW installation")))
	public var autoinstall: Bool = false

	@Flag(help: ArgumentHelp(String(localized: "Disables audio and entropy devices and switches to only Mac-specific input devices."), discussion: String(localized: "Useful for running a VM that can be suspended via suspend command.")))
	public var suspendable: Bool = false

	@Option(help: ArgumentHelp(String(localized: "Image source"), discussion: String(localized: "This option specify image source when image url is http but not raw"), visibility: .hidden))
	public var imageSource: ImageSource? = nil

	@Option(name: [.long, .customShort("i")], help: ArgumentHelp(String(localized: "Optional ssh-authorized-key file path for linux VM"), valueName: "path"))
	public var sshAuthorizedKey: String?

	@Option(help: .private)
	public var vendorData: String?

	@Option(name: [.customLong("cloud-init")], help: ArgumentHelp(String(localized: "Optional cloud-init user-data file path for linux VM"), discussion: String(localized: "Path or URL to a user-data cloud-init configuration, or '-' for stdin"), valueName: "path"))
	public var userData: String?

	@Option(help: ArgumentHelp(String(localized: "Optional cloud-init network-config file path for linux VM"), valueName: "path"))
	public var networkConfig: String?

	@Flag(help: ArgumentHelp(String(localized: "Whether to automatically reconfigure the VM's display to fit the window")))
	public var displayRefit: Bool = false

	@Flag(help: ArgumentHelp(String(localized: "Allow to use dynamic port forwarding, default is false"), discussion: String(localized: "This option is supported on linux platforms only")))
	public var dynamicPortForwarding: Bool = false

	@Option(name: [.customLong("publish"), .customShort("p")], help: ArgumentHelp(String(localized: "Optional forwarded port for VM, syntax like docker"), discussion: String(localized: "value is like host:guest/(tcp|udp|both)"), valueName: "value"))
	public var forwardedPorts: [TunnelAttachement] = []

	@Option(name: [.customLong("mount"), .customShort("v")], help: ArgumentHelp(String(localized: "Additional directory shares"), discussion: String(localized: "mount_help")))
	public var mounts: DirectorySharingAttachments = []

	@Option(name: [.customLong("network"), .customShort("n")], help: ArgumentHelp(String(localized: "Add a network interface to the instance"), discussion: String(localized: "network_help"), valueName: "spec"))
	public var networks: [BridgeAttachement] = []

	@Flag(name: [.customLong("bridged")], help: ArgumentHelp(String(localized: "Adds one `--network bridged` network.")))
	public var bridgedNetwork: Bool = false

	@Option(name: [.customLong("net.ifnames")], help: ArgumentHelp(String(localized: "Use ifnames for network interfaces instead of eth0, eth1, etc. This is the default on most modern Linux distributions.")))
	public var netIfnames: Bool = true

	@Option(name: [.customLong("display")], help: ArgumentHelp(String(localized: "Set the VM screen size.")))
	public var screenSize: ViewSize = ViewSize.standard

	@Option(
		name: [.customLong("socket")],
		help: ArgumentHelp(String(localized: "Allow to create virtio socket between guest and host, format like url: <bind|connect|tcp|udp>://<address>:<port number>/<file for unix socket>, eg. bind://dummy:1234/tmp/vsock.sock"), discussion: String(localized: "socket_help")))
	public var sockets: [SocketDevice] = []

	@Option(name: [.customLong("console")], help: ArgumentHelp(String(localized: "URL to the serial console (e.g. --console=unix, --console=file, or --console=\"fd://0,1\" or --console=\"unix:/tmp/serial.sock\")"), discussion: String(localized: "console_help"), valueName: "url"))
	public var consoleURL: ConsoleAttachment?

	@Argument(help: ArgumentHelp(String(localized: "VM name")))
	public var name: String

	@Argument(help: ArgumentHelp(String(localized: "create a linux VM using a cloud image"), discussion: String(localized: "cloudimage_help"), valueName: "url"))
	public var image: String = defaultUbuntuImage

	@Option(help: ArgumentHelp(String(localized: "Root disk"), discussion: String(localized: "This option allows specifying an external root disk path for the VM."), visibility: .hidden))
	public var root: String? = nil

	@Option(name: [.customLong("template")], help: ArgumentHelp(String(localized: "Provisioning template (YAML) to auto-configure a VM after installing from IPSW or ISO"), discussion: String(localized: "Overrides the built-in template auto-selected by macOS version (IPSW) or distro (ISO: fedora/centos/redhat/openSUSE/debian) — required only for a platform with no built-in template, e.g. any other Linux distro."), valueName: "path"))
	public var provisionTemplate: String? = nil

	@Option(name: [.customLong("var")], help: ArgumentHelp(String(localized: "Set a provisioning template variable (key=value), may be repeated"), valueName: "key=value"))
	public var provisionVars: [String] = []

	@Option(name: [.customLong("macos-version")], help: ArgumentHelp(String(localized: "macOS version of the IPSW, used to select the built-in provisioning template when it can't be determined from the IPSW filename"), discussion: String(localized: "One of: \(MacOSVersion.allCases.map(\.rawValue).joined(separator: ", "))"), valueName: "version"))
	public var macosVersion: MacOSVersion? = nil

	@Option(name: [.customLong("kernel")], help: ArgumentHelp(String(localized: "Linux kernel to boot a container image with (file or URL)"), discussion: String(localized: "kernel_help"), valueName: "path"))
	public var kernel: String? = nil

	@Option(name: [.customLong("initrd")], help: ArgumentHelp(String(localized: "Initial ramdisk for the kernel of a container image (file or URL)"), valueName: "path"))
	public var initrd: String? = nil

	@Option(name: [.customLong("kernel-cmdline")], help: ArgumentHelp(String(localized: "Parameters added to the kernel command line of a container image"), valueName: "parameters"))
	public var kernelCommandLine: String? = nil

	@Option(name: [.customLong("env"), .customShort("e")], help: ArgumentHelp(String(localized: "Set an environment variable of a container image (NAME=value), may be repeated"), valueName: "NAME=value"))
	public var env: [String] = []

	/// Set by a caller that asks for a container: an OCI image holding a virtual machine (Tart, Caker) is refused.
	public var containerOnly = false

	/// A catalog id (e.g. "macos12", "ubuntu2604" — see `caked aliases`/`cakectl aliases`, or
	/// `Sources/cakedlib/Resources/VMImages.json` directly) to build from instead of an explicit
	/// `--image` URL. Just captures the raw id string here — `GRPCLib` can't depend on `CakedLib`
	/// (which owns `VMImageCatalog`), so resolving it into an actual image URL/source happens in
	/// `VMBuilder.buildVM` on the `CakedLib` side. Copied into `imageId` by `validate()` below.
	@Option(name: [.customLong("alias")], help: ArgumentHelp(String(localized: "Catalog image alias/id to build from, in place of --image"), discussion: String(localized: "See 'caked aliases' or 'cakectl aliases' for the list of known ids."), valueName: "id"))
	public var alias: String? = nil

	/// The catalog id this build should resolve its image from, if any — a plain `String?` with no
	/// ArgumentParser storage behind it, so unlike `alias` it's always safe to read/write from
	/// anywhere. Populated either from `alias` (by `validate()` below, ArgumentParser's own
	/// post-parse hook, for a local `caked build --alias macos12`) or decoded directly off the wire
	/// (`Caked_CommonBuildRequest.imageId`, for `cakectl build --alias macos12`, which sends just
	/// the id — see `CakedAliases.swift`).
	public var imageId: String? = nil

	public var identifier = UUID()

	// IMPORTANT: this designated no-arg initializer must stay empty. ArgumentParser reflects over
	// exactly this initializer, via `Type.init()`, for its own `--help`/parsing introspection —
	// assigning to any `@Option`/`@Flag`/`@Argument`/`@OptionGroup` property here resolves it
	// early and crashes that walk with "Trying to get the argument set from a resolved/parsed
	// property."
	public init() {
	}

	public init(
		_ identifier: UUID = UUID(),
		name: String,
		rootDisk: String? = nil,
		cpu: UInt16 = 2,
		memory: UInt64 = 2048,
		diskSize: UInt64 = 10,
		diskFormat: SupportedDiskFormat, // = SupportedDiskFormat.raw,
		screenSize: ViewSize = .standard,
		attachedDisks: [DiskAttachement] = [],
		user: String = "admin",
		password: String? = "admin",
		mainGroup: String = "admin",
		otherGroups: [String] = ["sudo"],
		clearPassword: Bool = false,
		autostart: Bool = true,
		nested: Bool = true,
		suspendable: Bool = false,
		netIfnames: Bool = true,
		image: String = defaultUbuntuImage,
		imageSource: ImageSource? = nil,
		sshAuthorizedKey: String? = nil,
		vendorData: String? = nil,
		userData: String? = nil,
		networkConfig: String? = nil,
		displayRefit: Bool = true,
		forwardedPorts: [TunnelAttachement] = [],
		mounts: DirectorySharingAttachments = ["~"].compactMap { DirectorySharingAttachment(argument: $0) },
		networks: [BridgeAttachement] = [],
		sockets: [SocketDevice] = [],
		consoleURL: ConsoleAttachment? = nil,
		autoinstall: Bool = false,
		bridgedNetwork: Bool = false,
		dynamicPortForwarding: Bool = false,
		seamless: Bool = false,
		env: [String] = []
	) {
		self.identifier = identifier
		self.name = name
		self.root = rootDisk
		self.cpu = cpu
		self.memory = memory
		self.diskSize = diskSize
		self.diskFormat = diskFormat
		self.attachedDisks = attachedDisks
		self.user = user
		self.password = password
		self.mainGroup = mainGroup
		self.otherGroup = otherGroups
		self.clearPassword = clearPassword
		self.autostart = autostart
		self.nested = nested
		self.suspendable = suspendable
		self.seamless = seamless
		self.netIfnames = netIfnames
		self.image = image
		self.imageSource = imageSource
		self.sshAuthorizedKey = sshAuthorizedKey
		self.vendorData = vendorData
		self.userData = userData
		self.networkConfig = networkConfig
		self.displayRefit = displayRefit
		self.forwardedPorts = forwardedPorts
		self.mounts = mounts
		self.networks = networks
		self.sockets = sockets
		self.consoleURL = consoleURL
		self.dynamicPortForwarding = dynamicPortForwarding
		self.autoinstall = autoinstall
		self.screenSize = screenSize
		self.bridgedNetwork = bridgedNetwork
		self.provisionTemplate = nil
		self.provisionVars = []
		self.macosVersion = nil
		self.alias = nil
		self.imageId = nil
		self.kernel = nil
		self.initrd = nil
		self.kernelCommandLine = nil
		self.env = env
	}

	public init(request: Caked_CommonBuildRequest, identifier: UUID) throws {
		self.identifier = identifier
		self.name = request.name
		self.displayRefit = false
		self.autoinstall = request.autoinstall

		if request.hasCpu {
			self.cpu = UInt16(request.cpu)
		} else {
			self.cpu = 1
		}

		if request.hasMemory {
			self.memory = request.memory
		} else {
			self.memory = 512
		}

		if request.hasDiskSize {
			self.diskSize = request.diskSize
		} else {
			self.diskSize = 20
		}

		if request.hasDiskFormat {
			self.diskFormat = .init(request.diskFormat)
		} else {
			self.diskFormat = SupportedDiskFormat.defaultSupportedFormat
		}

		if request.hasAttachedDisks {
			self.attachedDisks = try request.attachedDisks.components(separatedBy: String.grpcSeparator).compactMap {
				try DiskAttachement(parseFrom: $0)
			}
		} else {
			self.attachedDisks = []
		}

		if request.hasUser {
			self.user = request.user
		} else {
			self.user = "admin"
		}

		if request.hasPassword {
			self.password = request.password
		} else {
			self.password = nil
		}

		if request.hasMainGroup {
			self.mainGroup = request.mainGroup
		} else {
			self.mainGroup = "adm"
		}

		if request.hasOtherGroups {
			self.otherGroup = request.otherGroups.split(separator: ",", omittingEmptySubsequences: true).map { String($0) }
		} else {
			self.otherGroup = ["sudo"]
		}

		if request.hasSshPwAuth {
			self.clearPassword = request.sshPwAuth
		} else {
			self.clearPassword = false
		}

		if request.hasNested {
			self.nested = request.nested
		} else {
			self.nested = true
		}

		if request.hasAutostart {
			self.autostart = request.autostart
		} else {
			self.autostart = false
		}

		if request.hasImage && request.image.isEmpty == false {
			self.image = request.image
		} else {
			self.image = defaultUbuntuImage
		}

		if request.hasSshAuthorizedKey && request.sshAuthorizedKey.isEmpty == false {
			self.sshAuthorizedKey = request.sshAuthorizedKey
		} else {
			self.sshAuthorizedKey = nil
		}

		if request.hasUserData && request.userData.isEmpty == false {
			self.userData = try Utils.saveToTempFile(request.userData)
		} else {
			self.userData = nil
		}

		if request.hasVendorData && request.vendorData.isEmpty == false {
			self.vendorData = try Utils.saveToTempFile(request.vendorData)
		} else {
			self.vendorData = nil
		}

		if request.hasNetworkConfig && request.networkConfig.isEmpty == false {
			self.networkConfig = try Utils.saveToTempFile(request.networkConfig)
		} else {
			self.networkConfig = nil
		}

		if request.hasForwardedPort && request.forwardedPort.isEmpty == false {
			self.forwardedPorts = request.forwardedPort.components(separatedBy: String.grpcSeparator).compactMap { argument in
				return TunnelAttachement(argument: argument)
			}
		} else {
			self.forwardedPorts = []
		}

		if request.hasMounts && request.mounts.isEmpty == false {
			self.mounts = try request.mounts.components(separatedBy: String.grpcSeparator).compactMap {
				try DirectorySharingAttachment(parseFrom: $0)
			}
		} else {
			self.mounts = []
		}

		if request.hasNetworks && request.networks.isEmpty == false {
			self.networks = try request.networks.components(separatedBy: String.grpcSeparator).compactMap {
				try BridgeAttachement(parseFrom: $0)
			}
		} else {
			self.networks = []
		}

		self.bridgedNetwork = request.bridgedNetwork

		if request.hasIfnames {
			self.netIfnames = request.ifnames
		} else {
			self.netIfnames = false
		}

		if request.hasSockets && request.sockets.isEmpty == false {
			self.sockets = try request.sockets.components(separatedBy: String.grpcSeparator).compactMap {
				try SocketDevice(parseFrom: $0)
			}
		} else {
			self.sockets = []
		}

		if request.hasConsole && request.console.isEmpty == false {
			self.consoleURL = ConsoleAttachment(argument: request.console)
		} else {
			self.consoleURL = nil
		}

		if request.hasDynamicPortForwarding {
			self.dynamicPortForwarding = request.dynamicPortForwarding
		} else {
			self.dynamicPortForwarding = false
		}

		self.seamless = request.hasSeamless ? request.seamless : false

		if request.hasSuspendable {
			self.suspendable = request.suspendable
		} else {
			self.suspendable = false
		}

		if request.hasScreenSize {
			self.screenSize = ViewSize(width: Int(request.screenSize.width), height: Int(request.screenSize.height))
		} else {
			self.screenSize = .standard
		}

		self.imageSource = ImageSource(request.imageSource)
		
		let requestedFormat: SupportedDiskFormat = request.hasDiskFormat
			? SupportedDiskFormat(request.diskFormat)
			: SupportedDiskFormat.defaultSupportedFormat
		
		if let imageSource = self.imageSource {
			self.diskFormat = imageSource.supportedDiskFormat(for: requestedFormat)
		} else {
			self.diskFormat = .raw
		}

		if request.hasRootDisk, request.rootDisk.isEmpty == false {
			self.root = request.rootDisk
		} else {
			self.root = nil
		}

		if request.hasProvisionTemplate, request.provisionTemplate.isEmpty == false {
			self.provisionTemplate = try Utils.saveToTempFile(request.provisionTemplate)
		} else {
			self.provisionTemplate = nil
		}

		if request.hasProvisionVars, request.provisionVars.isEmpty == false {
			self.provisionVars = request.provisionVars.components(separatedBy: String.grpcSeparator)
		} else {
			self.provisionVars = []
		}

		if request.hasMacosVersion, request.macosVersion.isEmpty == false {
			self.macosVersion = MacOSVersion(rawValue: request.macosVersion)
		} else {
			self.macosVersion = nil
		}

		// A decoded request never carries `--alias` itself — `cakectl` already resolved it into
		// `imageId` client-side during its own parse (see `validate()` below) and sent just that
		// id, so `imageId` is populated directly off the wire instead. `alias` is left at its
		// `nil` default.
		if request.hasImageID, request.imageID.isEmpty == false {
			self.imageId = request.imageID
		} else {
			self.imageId = nil
		}

		self.kernel = request.hasKernel && request.kernel.isEmpty == false ? request.kernel : nil
		self.initrd = request.hasInitrd && request.initrd.isEmpty == false ? request.initrd : nil
		self.kernelCommandLine = request.hasKernelCommandLine && request.kernelCommandLine.isEmpty == false ? request.kernelCommandLine : nil
		self.env = request.env
		self.containerOnly = request.containerOnly
	}

	mutating public func validate(remote: Bool) throws {
		if let sshAuthorizedKey = self.sshAuthorizedKey, sshAuthorizedKey.starts(with: "ssh-") == false {
			self.sshAuthorizedKey = try String(contentsOfFile: sshAuthorizedKey.expandingTildeInPath, encoding: .utf8)
		}

		let name = self.name

		if name.contains("/") {
			throw ValidationError(String(localized: "\(name) should be a local name"))
		}

		if remote == false && name.count > URL.maxVirtualMachineNameLength {
			throw ValidationError(String(localized: "Virtual machine name \(name) is limited to \(URL.maxVirtualMachineNameLength) characters"))
		}

		if nested && Utils.isNestedVirtualizationSupported() == false {
			self.nested = false
		}

		try self.forwardedPorts.forEach { port in
			if case .none = port.oneOf {
				throw ValidationError(String(localized: "Port is not set"))
			}
			
			if case .unixDomain(let value) = port.oneOf {
				if value.host.utf8.count > URL.maxSocketPathLength {
					throw ValidationError(String(localized: "Unix domain socket name is too long"))
				}
				if value.guest.utf8.count > URL.maxSocketPathLength {
					throw ValidationError(String(localized: "Unix domain socket name is too long"))
				}
			}
		}

		try self.env.forEach { variable in
			guard let separator = variable.firstIndex(of: "="), separator != variable.startIndex else {
				throw ValidationError(String(format: String(localized: "Environment variables are given as NAME=value: %@"), variable))
			}
		}

		try self.validateImageSource(remote: remote)
	}

	/// `ParsableArguments`'s real, zero-argument validation hook (distinct from the `validate(remote:)`
	/// above, which is this codebase's own convention and is *also* called manually by `Build`/
	/// `Launch`/`Up` commands — see their `validate()` in `caked`/`cakectl`). ArgumentParser invokes
	/// *this* one automatically, exactly once, as part of decoding any real `@OptionGroup var
	/// options: BuildOptions` (i.e. every actual `caked build`/`cakectl build`/`launch` CLI
	/// invocation, and `BuildOptions.parse([...])` in tests) — never on a `BuildOptions` built
	/// programmatically via `BuildOptions()`/`init(request:)`/the `name:diskFormat:...` convenience
	/// initializer (e.g. `CakerEnvVM.toBuildOptions(name:)`, used by `caked`/`cakectl up`, which
	/// never goes through ArgumentParser's decode machinery at all). `alias` -> `imageId` copying
	/// lives here rather than in `validate(remote:)` so it only ever runs on a genuinely-parsed
	/// instance, matching what `CakerEnvVM.toBuildOptions(name:)` expects (it never sets `alias`).
	public mutating func validate() throws {
		// `--alias <id>` resolves into `imageId`, which is what actually crosses the
		// GRPCLib/CakedLib boundary (see `imageId`'s doc comment above).
		if let alias = self.alias {
			self.imageId = alias
		}
	}

	public mutating func validateImageSource(remote: Bool) throws {
		var scheme: String

		// `docker://ubuntu:24.04` is no URL: "24.04" would be a port
		if let reference = ImageSource.dockerReference(self.image) {
			self.image = "ocis://\(reference)"
		}

		guard let imageURL = URL(spaced: image) else {
			throw ValidationError(String(localized: "Malformed URL"))
		}

		if let s = imageURL.scheme, (s == "http" || s == "https"),
		   let host = imageURL.host, host.contains(" ") {
			throw ValidationError(String(localized: "Malformed URL"))
		}

		if let s = imageURL.scheme {
			let pathExtension = imageURL.pathExtension.lowercased()

			scheme = s

			if pathExtension == "iso" {
				// Only https keeps https: an http mirror stays http, a file:// URL stays a local path
				scheme = s == "https" ? "isos" : "iso"
			} else if pathExtension == "ipsw" {
				scheme = "ipsw"
			}
		} else {
			scheme = imageURL.pathExtension
		}

		guard scheme.isEmpty == false else {
			throw ValidationError(String(localized: "Undefined image source"))
		}

		if remote == false {
			if imageURL.scheme != nil {
				if let imageSource = ImageSource.schemes[scheme] {
					self.imageSource = imageSource
					self.diskFormat = imageSource.supportedDiskFormat(for: self.diskFormat)

					if imageURL.host == nil {
						switch imageSource {
						case .oci, .stream, .template:
							break
						default:
							self.image = URL(fileURLWithPath: imageURL.path(percentEncoded: false).expandingTildeInPath).absoluteString
						}
					} else if var components = URLComponents(url: imageURL, resolvingAgainstBaseURL: false) {
						switch scheme {
						case "qcow2", "imgs", "isos", "ipsw", "ocis", "https":
							components.scheme = "https"
						default:
							components.scheme = "http"
						}

						self.image = components.url!.absoluteString
					}
				} else {
					self.imageSource = .stream
					self.diskFormat = .raw
				}
			} else {
				self.image = URL(fileURLWithPath: imageURL.path(percentEncoded: false).expandingTildeInPath).absoluteString

				// A bare local installer path (`~/Downloads/debian.iso`) is the same source as
				// `iso:///…`/`ipsw:///…`: resolve it from the extension, so it gets the password and
				// Debian `admin` checks below like an installer given by URL.
				if let imageSource = ImageSource.schemes[scheme.lowercased()], imageSource.supportProvisionning {
					self.imageSource = imageSource
					self.diskFormat = imageSource.supportedDiskFormat(for: self.diskFormat)
				} else {
					self.diskFormat = .raw
				}
			}
		} else {
			guard imageURL.scheme != nil && imageURL.isFileURL == false && imageURL.scheme != "qcow2" else {
				throw ValidationError(String(localized: "Local url is not supported"))
			}

			if let imageSource = ImageSource.schemes[scheme] {
				self.diskFormat = imageSource.supportedDiskFormat(for: self.diskFormat)

				if imageURL.host == nil {
					throw ValidationError(String(localized: "Local file is not supported"))
				}

				self.imageSource = imageSource
			} else {
				self.imageSource = .stream
				self.diskFormat = .raw
			}
		}

		if let imageSource = self.imageSource {
			if imageSource.supportProvisionning && ((self.password ?? String.empty).isEmpty || self.clearPassword == false) {
				throw ValidationError(String(localized: "Automatic installation logs in over SSH with this password: set a password and turn on SSH with password."))
			}

			if imageSource.isMacOS {
				self.diskSize = max(self.diskSize, 40)
			} else if imageSource != .oci && (imageURL.absoluteString.contains("debian") || (self.imageId?.contains("debian") ?? false)) && self.user == "admin" {
				// Not for an OCI image: it is a container or a ready-made disk, no installer creates the user
				throw ValidationError(String(localized: "Debian 12+ ISO images no longer allow the default user 'admin'. Please use '--user <username>' to specify a different username."))
			}
		}
	}
}

extension BuildOptions {
	/// Parses `--var key=value` entries into a dictionary for `PackerLiteTemplate` variable overrides.
	public var provisionVarsDict: [String: String] {
		provisionVars.reduce(into: [String: String]()) { result, entry in
			guard let separatorIndex = entry.firstIndex(of: "=") else { return }

			let key = String(entry[..<separatorIndex])
			let value = String(entry[entry.index(after: separatorIndex)...])

			result[key] = value
		}
	}

	public var allNetworks: [BridgeAttachement] {
		guard self.bridgedNetwork else { return self.networks }
		
		return self.networks.filter {
			$0.network != "bridged"
		} + [BridgeAttachement.bridgedNetwork()]
	}
}
