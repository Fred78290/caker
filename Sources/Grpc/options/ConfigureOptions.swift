import ArgumentParser
import Foundation
import NIOPortForwarding
import Virtualization
import CakeAgentLib

public struct ConfigureOptions: ParsableArguments, Sendable {
	public static let configuration = CommandConfiguration(abstract: String(localized: "Reconfigure VM"))

	@Option(name: [.long, .customShort("u")], help: ArgumentHelp(String(localized: "Reconfigure the login user")))
	public var user: String? = nil

	@Option(name: [.long, .customShort("w")], help: ArgumentHelp(String(localized: "Reconfigure the login password")))
	public var password: String? = nil

	@Option(name: [.customLong("cpus"), .customShort("c")], help: ArgumentHelp(String(localized: "Number of VM CPUs"), valueName: "num"))
	public var cpu: UInt16? = nil

	@Option(name: [.long, .customShort("m")], help: ArgumentHelp(String(localized: "VM memory size in megabytes"), valueName: "MB"))
	public var memory: UInt64? = nil

	@Option(name: [.customLong("disk-size"), .customShort("d")], help: ArgumentHelp(String(localized: "Disk size in GiB"), valueName: "GiB"))
	public var diskSize: UInt64? = nil

	@Option(name: [.customLong("disk")], help: ArgumentHelp(String(localized: "Other attached disk"), valueName: "path"))
	public var disks: [String] = ["unset"]

	@Option(name: [.long, .customShort("a")], help: ArgumentHelp("Tell if the VM must be start at boot"))
	public var autostart: Bool? = nil

	@Option(name: [.long, .customShort("t")], help: ArgumentHelp("Enable nested virtualization if possible"))
	public var nested: Bool?

	@Option(help: ArgumentHelp(String(localized: "Disables audio and entropy devices and switches to only Mac-specific input devices."), discussion: String(localized: "Useful for running a VM that can be suspended via suspend command.")))
	public var suspendable: Bool?

	@Option(help: ArgumentHelp("Whether to automatically reconfigure the VM's display to fit the window"))
	public var displayRefit: Bool? = nil

	@Option(help: ArgumentHelp(String(localized: "Show the guest's windows on the host, like WSLg (Linux guests)"), discussion: String(localized: "Needs the cakeagent with seamless windows support in the guest, installed with --seamless. Takes effect when the VM starts.")))
	public var seamless: Bool? = nil

	@Option(help: ArgumentHelp(String(localized: "Allow to use dynamic port forwarding, default is false"), discussion: String(localized: "This option is supported on linux platforms only")))
	public var dynamicPortForwarding: Bool? = nil

	@Option(name: [.customLong("publish"), .customShort("p")], help: ArgumentHelp(String(localized: "Optional forwarded port for VM, syntax like docker"), discussion: String(localized: "value is like host:guest/(tcp|udp|both)"), valueName: "value"))
	internal var published: [String] = ["unset"]

	@Option(name: [.customLong("mount"), .customShort("v")], help: ArgumentHelp(String(localized: "Additional directory shares"), discussion: String(localized: "mount_help"), valueName: "[name:]path[:options]"))
	internal var mount: [String] = ["unset"]

	@Option(name: [.customLong("network"), .customShort("n")], help: ArgumentHelp(String(localized: "Add a network interface to the instance"), discussion: String(localized: "network_help"), valueName: "<spec>"))
	internal var network: [String] = ["unset"]

	@Flag(help: ArgumentHelp("Generate a new random MAC address for the VM."))
	public var randomMAC: Bool = false

	@Option(name: [.customLong("mac-address")], help: ArgumentHelp(String(localized: "Set the MAC address of the VM's default network interface"), valueName: "mac"))
	public var macAddress: String? = nil

	@Option(name: [.customLong("display")], help: ArgumentHelp(String(localized: "Set the VM screen size.")))
	public var screenSize: ViewSize? = nil

	@Option(
		name: [.customLong("socket")],
		help: ArgumentHelp(String(localized: "Allow to create virtio socket between guest and host, format like url: <bind|connect|tcp|udp>://<address>:<port number>/<file for unix socket>, eg. bind://dummy:1234/tmp/vsock.sock"), discussion: String(localized: "socket_help")))
	internal var socket: [String] = ["unset"]

	@Option(name: [.customLong("console")], help: ArgumentHelp(String(localized: "URL to the serial console (e.g. --console=unix, --console=file, or --console=\"fd://0,1\" or --console=\"unix:/tmp/serial.sock\")"), discussion: String(localized: "console_help"), valueName: "url"))
	public var console: String?

	@Argument(help: ArgumentHelp(String(localized: "VM name")))
	public var name: String

	public init(
		name: String,
		user: String? = nil,
		password: String? = nil,
		cpu: UInt16? = nil,
		memory: UInt64? = nil,
		diskSize: UInt64? = nil,
		screenSize: ViewSize? = nil,
		attachedDisks: [DiskAttachement]? = nil,
		autostart: Bool? = nil,
		nested: Bool? = nil,
		suspendable: Bool? = nil,
		displayRefit: Bool? = nil,
		seamless: Bool? = nil,
		forwardedPorts: [TunnelAttachement]? = nil,
		dynamicPortForwarding: Bool? = nil,
		mounts: DirectorySharingAttachments? = nil,
		networks: [BridgeAttachement]? = nil,
		sockets: [SocketDevice]? = nil,
		consoleURL: ConsoleAttachment? = nil,
		macAddress: String? = nil,
	) {
		self.name = name
		self.user = user
		self.password = password
		self.cpu = cpu
		self.memory = memory
		self.diskSize = diskSize
		self.disks = attachedDisks?.map(\.description) ?? ["unset"]
		self.autostart = autostart
		self.nested = nested
		self.suspendable = suspendable
		self.displayRefit = displayRefit
		self.seamless = seamless
		self.dynamicPortForwarding = dynamicPortForwarding
		self.published = forwardedPorts?.map(\.description) ?? ["unset"]
		self.mount = mounts?.map(\.description) ?? ["unset"]
		self.network = networks?.map(\.description) ?? ["unset"]
		self.socket = sockets?.map(\.description) ?? ["unset"]
		self.console = consoleURL?.description
		self.screenSize = screenSize
		self.randomMAC = false
		self.macAddress = macAddress
	}

	public init(request: Caked_ConfigureRequest) {
		self.name = request.name

		if request.hasUser {
			self.user = request.user
		} else {
			self.user = nil
		}

		if request.hasPassword {
			self.password = request.password
		} else {
			self.password = nil
		}

		if request.hasCpu {
			self.cpu = UInt16(request.cpu)
		} else {
			self.cpu = nil
		}

		if request.hasMemory {
			self.memory = request.memory
		} else {
			self.memory = nil
		}

		if request.hasDiskSize {
			self.diskSize = request.diskSize
		} else {
			self.diskSize = nil
		}

		if request.hasAttachedDisks {
			self.disks = request.attachedDisks.components(separatedBy: String.grpcSeparator)
		} else {
			self.disks = ["unset"]
		}

		if request.hasAutostart {
			self.autostart = request.autostart
		} else {
			self.autostart = nil
		}

		if request.hasNested {
			self.nested = request.nested
		} else {
			self.nested = nil
		}

		if request.hasSuspendable {
			self.suspendable = request.suspendable
		} else {
			self.suspendable = nil
		}

		if request.hasDisplayRefit {
			self.displayRefit = request.displayRefit
		} else {
			self.displayRefit = nil
		}

		if request.hasSeamless {
			self.seamless = request.seamless
		} else {
			self.seamless = nil
		}

		if request.hasDynamicPortForwarding {
			self.dynamicPortForwarding = request.dynamicPortForwarding
		} else {
			self.dynamicPortForwarding = nil
		}

		if request.hasForwardedPort {
			self.published = request.forwardedPort.components(separatedBy: String.grpcSeparator)
		} else {
			self.published = ["unset"]
		}

		if request.hasMounts {
			self.mount = request.mounts.components(separatedBy: String.grpcSeparator)
		} else {
			self.mount = ["unset"]
		}

		if request.hasNetworks {
			self.network = request.networks.components(separatedBy: String.grpcSeparator)
		} else {
			self.network = ["unset"]
		}

		if request.hasSockets {
			self.socket = request.sockets.components(separatedBy: String.grpcSeparator)
		} else {
			self.socket = []
		}

		if request.hasConsole {
			self.console = request.console
		} else {
			self.console = nil
		}

		if request.hasScreenSize {
			self.screenSize = ViewSize(width: Int(request.screenSize.width), height: Int(request.screenSize.height))
		} else {
			self.screenSize = nil
		}

		if request.hasRandomMac {
			self.randomMAC = request.randomMac
		} else {
			self.randomMAC = false
		}

		if request.hasMacAddress {
			self.macAddress = request.macAddress
		} else {
			self.macAddress = nil
		}
	}

	public var consoleURL: ConsoleAttachment? {
		if let console = self.console {
			return ConsoleAttachment(argument: console)
		}

		return nil
	}

	public var attachedDisks: [DiskAttachement]? {
		if disks.contains("unset") {
			return nil
		}

		return disks.compactMap {
			DiskAttachement(argument: $0)
		}
	}

	public var forwardedPort: [TunnelAttachement]? {
		if published.contains("unset") {
			return nil
		}

		return published.compactMap {
			TunnelAttachement(argument: $0)
		}
	}

	public var sockets: [SocketDevice]? {
		if socket.contains("unset") {
			return nil
		}

		return socket.compactMap { SocketDevice(argument: $0) }
	}

	public var mounts: DirectorySharingAttachments? {
		if mount.contains("unset") {
			return nil
		}

		return mount.compactMap {
			DirectorySharingAttachment(argument: $0)
		}
	}

	public var networks: [BridgeAttachement]? {
		if network.contains("unset") {
			return nil
		}

		return network.compactMap { BridgeAttachement(argument: $0) }
	}

	mutating public func setMount(value: [String] = []) {
		mount = value
	}

	mutating public func setNetwork(value: [String] = []) {
		network = value
	}

	mutating public func setPublished(value: [String] = []) {
		published = value
	}

	mutating public func setSocket(value: [String] = []) {
		socket = value
	}

	public init() {
	}

	public func validate() throws {
		if let macAddress = self.macAddress {
			if self.randomMAC {
				throw ValidationError(String(localized: "--mac-address and --random-mac can't be used together"))
			}

			guard VZMACAddress(string: macAddress) != nil else {
				throw ValidationError(String(format: String(localized: "Invalid MAC address: %@"), macAddress))
			}
		}

		if let forwardedPorts = self.forwardedPort {
			try forwardedPorts.forEach { port in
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
		}
	}
}
