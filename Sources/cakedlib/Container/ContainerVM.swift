import Containerization
import ContainerizationOCI
import Foundation
import GRPCLib
import Virtualization

/// What a container VM is built with besides its image.
public struct ContainerBuildOptions: Sendable {
	/// GiB
	public static let defaultDiskSize: UInt64 = 10

	/// GiB
	public var diskSize: UInt64
	public var environment: [String]
	public var kernel: String?
	public var initrd: String?
	public var kernelCommandLine: String?
	/// Whether a virtual machine image (Tart, Caker) is to be refused instead of making a VM of it.
	public var containerOnly: Bool

	public init(diskSize: UInt64 = ContainerBuildOptions.defaultDiskSize, environment: [String] = [], kernel: String? = nil, initrd: String? = nil, kernelCommandLine: String? = nil, containerOnly: Bool = false) {
		self.diskSize = diskSize
		self.environment = environment
		self.kernel = kernel
		self.initrd = initrd
		self.kernelCommandLine = kernelCommandLine
		self.containerOnly = containerOnly
	}

	public init(_ options: BuildOptions) {
		self.init(diskSize: options.diskSize, environment: options.env, kernel: options.kernel, initrd: options.initrd, kernelCommandLine: options.kernelCommandLine, containerOnly: options.containerOnly)
	}
}

/// A VM built from a container image: the image's files on its disk, and a kernel next to it that is booted
/// directly.
enum ContainerVM {
	static let kernelFileName = "vmlinux"
	static let initrdFileName = "initrd"

	/// Fills the folder of a new VM: kernel, root disk and `container.json`.
	static func create(
		from image: Containerization.Image, platform: Platform, reference: String, location: VMLocation, options: ContainerBuildOptions, runMode: Utils.RunMode,
		progressHandler: @escaping ProgressObserver.BuildProgressHandler
	) async throws {
		var metadata = ContainerImageMetadata(reference: reference, config: try await image.config(for: platform).config, environment: options.environment)

		metadata.kernelCommandLine = options.kernelCommandLine

		// First what can fail for a reason the user can fix, before writing gigabytes
		let layers = try await ContainerRootfs.layers(of: image, platform: platform)

		try await ContainerKernel.install(from: options.kernel, to: location.kernelURL, runMode: runMode, progressHandler: progressHandler)

		if let initrd = options.initrd, initrd.isEmpty == false {
			try await ContainerKernel.installInitrd(from: initrd, to: location.initrdURL, runMode: runMode, progressHandler: progressHandler)
		}

		let busybox = try await ContainerRootfs.busybox(runMode: runMode, progressHandler: progressHandler)
		let agent = try await ContainerRootfs.agent(runMode: runMode)

		progressHandler(.step(String(localized: "Creating the root disk")))

		try ContainerRootfs.build(
			layers: layers, disk: location.diskURL, diskSize: max(options.diskSize, 1) * GiB, metadata: metadata, busybox: busybox, agent: agent,
			progressHandler: progressHandler)

		_ = try VZEFIVariableStore(creatingVariableStoreAt: location.nvramURL)

		metadata.magicKey = agent.magicKey
		metadata.agentCA = agent.caCert

		try metadata.save(to: location.rootURL)
	}

	static func holdsImage(_ location: VMLocation) -> Bool {
		FileManager.default.fileExists(atPath: ContainerImageMetadata.url(in: location.rootURL).path(percentEncoded: false))
	}

	/// The configuration of a new VM of a container image, before `configure`: unlike a Caker or Tart image, a
	/// container one brings no `config.json` to start from.
	static func newConfiguration(location: VMLocation, options: BuildOptions) -> CakeConfig {
		let config = CakeConfig(
			location: location.rootURL, rootDisk: nil, diskFormat: .raw, os: .linux, autostart: options.autostart, configuredUser: "root", configuredPassword: nil,
			configuredGroup: "root", configuredGroups: [], configuredPlatform: .unknown, clearPassword: false, displayRefit: options.displayRefit, ifname: false,
			cpuCountMin: options.cpu, memorySize: options.memory * MoB, memorySizeMin: VMBuilder.memoryMinSize, screenSize: options.screenSize)

		config.nested = options.nested
		config.attachedDisks = options.attachedDisks
		config.ecid = VZGenericMachineIdentifier().dataRepresentation
		config.useCloudInit = false
		config.agent = false

		return config
	}

	/// Makes `config` boot the container image of the VM's folder. False, and nothing changes, for any other VM.
	@discardableResult
	static func configure(_ config: CakeConfig, location: VMLocation) throws -> Bool {
		guard var metadata = try ContainerImageMetadata.load(from: location.rootURL) else {
			return false
		}

		let platform = SupportedPlatform(rawValue: metadata.reference)

		config.os = .linux
		config.kernel = kernelFileName
		config.initrd = FileManager.default.fileExists(atPath: location.initrdURL.path(percentEncoded: false)) ? initrdFileName : nil
		config.kernelCommandLine = metadata.kernelCommandLine
		// The agent's shells and commands run as this user, and a container image has no other we could rely on
		config.configuredUser = "root"
		config.configuredPassword = nil
		// Only says which distribution it is: a name like `win10` inside a reference must not make it a Windows guest
		config.configuredPlatform = platform == .windows ? .unknown : platform
		config.useCloudInit = false
		config.seamless = false

		if let magicKey = metadata.magicKey {
			config.magicKey = magicKey
			config.agentCA = metadata.agentCA
			config.agent = true

			// The credentials now live in cake.json
			metadata.magicKey = nil
			metadata.agentCA = nil

			try metadata.save(to: location.rootURL)
		}

		return true
	}
}
