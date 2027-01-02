import Containerization
import ContainerizationArchive
import ContainerizationEXT4
import ContainerizationOCI
import Crypto
import Foundation
import GRPCLib
import SystemPackage

/// Builds the root disk of a container VM: the image's layers in an ext4 file system, plus what the VM needs to
/// run them without a kernel or an init system of their own.
enum ContainerRootfs {
	/// `busybox:1.37.0-musl`, pinned: the static binary the guest's init runs on.
	static let busyboxRepository = "library/busybox"
	static let busyboxDigest = "sha256:ab3c17bffe320906cb217e1ef8d840a2c188a4a133b53216f6f10acb6360981d"

	struct Layer {
		let url: URL
		let compression: ContainerizationArchive.Filter
	}

	/// What the guest's Caker agent is installed with.
	struct Agent {
		let binary: URL
		let caCert: String
		let serverCert: String
		let serverKey: String
		let magicKey: String
	}

	static func compression(of mediaType: String) throws -> ContainerizationArchive.Filter {
		switch mediaType {
		case ContainerizationOCI.MediaTypes.imageLayer, ContainerizationOCI.MediaTypes.dockerImageLayer:
			return .none
		case ContainerizationOCI.MediaTypes.imageLayerGzip, ContainerizationOCI.MediaTypes.dockerImageLayerGzip:
			return .gzip
		default:
			// Leaving a layer out would give an image with files missing
			throw ServiceError(String(format: String(localized: "Unsupported layer format: %@"), mediaType))
		}
	}

	static func layers(of image: Containerization.Image, platform: Platform) async throws -> [Layer] {
		let manifest = try await image.manifest(for: platform)
		var layers: [Layer] = []

		for layer in manifest.layers {
			let compression = try compression(of: layer.mediaType)
			let content = try await image.getContent(digest: layer.digest)

			layers.append(Layer(url: content.path, compression: compression))
		}

		return layers
	}

	/// The agent of a new container VM, with its own password.
	static func agent(runMode: Utils.RunMode) async throws -> Agent {
		let certificates = try CertificatesLocation.createAgentCertificats(runMode: runMode)

		return Agent(
			binary: try await Utilities.cakeagentBinary(os: .linux, runMode: runMode),
			caCert: try String(contentsOf: certificates.caCertURL, encoding: .ascii),
			serverCert: try String(contentsOf: certificates.serverCertURL, encoding: .ascii),
			serverKey: try String(contentsOf: certificates.serverKeyURL, encoding: .ascii),
			magicKey: CakeConfig.generateMagicKey())
	}

	/// The pinned static busybox for this architecture, downloaded once.
	static func busybox(runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> URL {
		let directory = try Home(runMode: runMode).cacheDirectory.appendingPathComponent("container", isDirectory: true)
		let architecture = Architecture.current().rawValue
		let cached = directory.appendingPathComponent("busybox-\(architecture)-\(busyboxDigest.suffix(12))", isDirectory: false)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		let lock = try FileLock(lockURL: directory)

		while try lock.trylock() == false {
			try await Task.sleep(for: .seconds(1))
		}

		defer { try? lock.unlock() }

		if FileManager.default.fileExists(atPath: cached.path(percentEncoded: false)) {
			return cached
		}

		progressHandler(.step(String(format: String(localized: "Downloading %@"), "busybox")))

		let client = try RegistryClient(reference: "docker.io/\(busyboxRepository)")
		let root = try await client.resolve(name: busyboxRepository, tag: busyboxDigest)
		let index: ContainerizationOCI.Index = try await client.fetch(name: busyboxRepository, descriptor: root)

		guard let descriptor = index.manifests.first(where: { $0.platform == .current }) else {
			throw ServiceError(String(format: String(localized: "No busybox is available for %@"), architecture))
		}

		let manifest: ContainerizationOCI.Manifest = try await client.fetch(name: busyboxRepository, descriptor: descriptor)

		guard let layer = manifest.layers.first else {
			throw ServiceError(String(format: String(localized: "No busybox is available for %@"), architecture))
		}

		let archive = directory.appendingPathComponent(".busybox-\(UUID().uuidString)", isDirectory: false)

		defer { try? FileManager.default.removeItem(at: archive) }

		let (_, digest) = try await client.fetchBlob(name: busyboxRepository, descriptor: layer, into: archive, progress: nil)

		guard digest.digestString == layer.digest else {
			throw ServiceError(String(format: String(localized: "The checksum of %@ doesn't match"), "busybox"))
		}

		try ContainerKernel.extractFile(named: "busybox", in: "bin/", prefix: "", from: archive, to: cached)

		return cached
	}

	/// Writes `disk`, a sparse ext4 image of `diskSize` bytes: the layers, then Caker's init and agent.
	static func build(
		layers: [Layer], disk: URL, diskSize: UInt64, metadata: ContainerImageMetadata, busybox: URL, agent: Agent?,
		progressHandler: @escaping ProgressObserver.BuildProgressHandler
	) throws {
		let formatter = try EXT4.Formatter(FilePath(disk.path(percentEncoded: false)), minDiskSize: diskSize)
		var closed = false

		defer {
			if closed == false {
				try? formatter.close()
			}
		}

		let context = ProgressObserver.ProgressHandlerContext()

		for (index, layer) in layers.enumerated() {
			try Task.checkCancellation()
			try formatter.unpack(source: layer.url, format: .paxRestricted, compression: layer.compression, progress: nil)

			progressHandler(.progress(context, Double(index + 1) / Double(layers.count)))
		}

		try addGuestFiles(formatter, metadata: metadata, busybox: busybox, agent: agent)

		closed = true
		try formatter.close()
	}

	private static func addGuestFiles(_ formatter: EXT4.Formatter, metadata: ContainerImageMetadata, busybox: URL, agent: Agent?) throws {
		// `recursion` leaves a directory the image already has as it is
		func directory(_ path: String, _ permissions: UInt16 = 0o755) throws {
			try formatter.create(path: FilePath(path), mode: EXT4.Inode.Mode(.S_IFDIR, permissions), uid: 0, gid: 0, recursion: true)
		}

		func file(_ path: String, _ stream: InputStream, _ permissions: UInt16) throws {
			stream.open()
			defer { stream.close() }

			try formatter.create(path: FilePath(path), mode: EXT4.Inode.Mode(.S_IFREG, permissions), buf: stream, uid: 0, gid: 0)
		}

		func text(_ path: String, _ contents: String, _ permissions: UInt16) throws {
			try file(path, InputStream(data: Data(contents.utf8)), permissions)
		}

		func copy(_ path: String, _ source: URL, _ permissions: UInt16) throws {
			guard let stream = InputStream(url: source), FileManager.default.isReadableFile(atPath: source.path(percentEncoded: false)) else {
				throw ServiceError(String(format: String(localized: "Unable to read %@"), source.lastPathComponent))
			}

			try file(path, stream, permissions)
		}

		// The mount points, which a minimal image may lack
		for mountPoint in ["/dev", "/proc", "/sys", "/run", "/etc", "/var/log"] {
			try directory(mountPoint)
		}

		try directory("/tmp", 0o1777)
		try directory("/root", 0o700)
		try directory(ContainerInit.directory)

		try copy(ContainerInit.busyboxPath, busybox, 0o755)
		try text(ContainerInit.initPath, ContainerInit.initScript, 0o755)
		try text(ContainerInit.udhcpcPath, ContainerInit.udhcpcScript, 0o755)
		try text(ContainerInit.stopSignalPath, metadata.stopSignal + "\n", 0o644)
		// Both may hold passwords given with `--env`
		try text(ContainerInit.environmentPath, ContainerInit.environmentScript(metadata: metadata), 0o600)

		if let script = ContainerInit.entrypointScript(metadata: metadata) {
			try text(ContainerInit.entrypointPath, script, 0o700)
		}

		if let agent {
			try directory("/etc/cakeagent/ssl", 0o700)
			try copy(ContainerInit.agentPath, agent.binary, 0o755)
			try text("/etc/cakeagent/ssl/ca.pem", agent.caCert, 0o600)
			try text("/etc/cakeagent/ssl/server.pem", agent.serverCert, 0o600)
			try text("/etc/cakeagent/ssl/server.key", agent.serverKey, 0o600)
			try text("/etc/cakeagent/ssl/magic.sha256", CakeConfig.magicKeyHash(agent.magicKey), 0o600)
		}
	}
}
