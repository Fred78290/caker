//
//  Management.swift
//  CakerMobileKit
//
//  Creating VMs, compose projects, networks and the image cache: what Caker.app's home window does, over caked's gRPC API.
//
import CakedProtocol
import Foundation
import GRPC

public typealias ProtoImageSource = Caked_Caked.Configuration.ImageSource

// MARK: - Images

/// An image of caked's catalog (`Aliases`): what `cakectl build --alias <id>` accepts.
public struct CatalogImage: Identifiable, Hashable, Sendable {
	public var id: String
	/// "ipsw", "iso" or "cloud".
	public var category: String
	public var label: String
	public var url: String
	public var minCPU: UInt32
	public var minMemoryMiB: UInt64

	public init(id: String, category: String, label: String, url: String, minCPU: UInt32 = 0, minMemoryMiB: UInt64 = 0) {
		self.id = id
		self.category = category
		self.label = label
		self.url = url
		self.minCPU = minCPU
		self.minMemoryMiB = minMemoryMiB
	}

	public var imageSource: ProtoImageSource {
		switch category {
		case "ipsw":
			return .ipsw
		case "iso":
			return .iso
		default:
			return .cloud
		}
	}
}

public enum ImageReferenceError: Error, LocalizedError, Equatable {
	case empty
	case malformed
	case local

	public var errorDescription: String? {
		switch self {
		case .empty:
			return String(localized: "Choose an image")
		case .malformed:
			return String(localized: "The image is not a valid URL")
		case .local:
			return String(localized: "A local file can't be used from this device: give a URL the server can download")
		}
	}
}

/// What caked builds from an image string, as `BuildOptions.validateImageSource(remote: true)` decides it:
/// `https://…/x.img` is a cloud image, `….iso` an installer, `….ipsw` macOS, `oci://` an OCI image,
/// `template://` a template, and any other scheme (`images:alpine/3.21`) a simplestream image.
public enum ImageReference {
	public static func source(of image: String) throws -> ProtoImageSource {
		let text = image.trimmingCharacters(in: .whitespacesAndNewlines)

		guard text.isEmpty == false else {
			throw ImageReferenceError.empty
		}

		guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else {
			throw text.hasPrefix("/") || text.hasPrefix("~") ? ImageReferenceError.local : ImageReferenceError.malformed
		}

		if scheme == "file" {
			throw ImageReferenceError.local
		}

		let pathExtension = url.pathExtension.lowercased()

		if pathExtension == "iso" {
			return .iso
		}

		if pathExtension == "ipsw" || scheme == "ipsw" {
			return .ipsw
		}

		switch scheme {
		case "http", "https", "qcow2":
			return .cloud
		case "img", "imgs":
			return .raw
		case "oci", "ocis":
			return .oci
		case "template":
			return .template
		case "iso", "isos":
			return .iso
		default:
			return .stream
		}
	}

	/// Whether caked installs that source with an unattended installer (it then logs in over SSH with the password).
	public static func isInstaller(_ source: ProtoImageSource) -> Bool {
		source == .iso || source == .ipsw
	}
}

/// The parameters of a new VM (`Build`, or `Launch` when it starts right away).
public struct VirtualMachineDraft: Sendable, Equatable {
	public var name: String
	public var image: String
	/// A catalog id (`cakectl build --alias`), resolved by caked into the image URL and its minimum resources.
	public var catalogID: String?
	public var imageSource: ProtoImageSource
	public var cpuCount: UInt32
	public var memoryMiB: UInt64
	public var diskGiB: UInt64
	public var user: String
	public var password: String
	public var sshPasswordAuthentication: Bool
	public var sshAuthorizedKey: String
	public var autostart: Bool
	public var nested: Bool
	/// Unattended install of an ISO/IPSW installer.
	public var autoinstall: Bool
	/// Start the VM once built (`Launch` instead of `Build`).
	public var start: Bool

	public init(
		name: String = "", image: String = "", catalogID: String? = nil, imageSource: ProtoImageSource = .cloud, cpuCount: UInt32 = 2, memoryMiB: UInt64 = 2048,
		diskGiB: UInt64 = 20, user: String = "admin", password: String = "", sshPasswordAuthentication: Bool = false, sshAuthorizedKey: String = "",
		autostart: Bool = false, nested: Bool = true, autoinstall: Bool = true, start: Bool = true
	) {
		self.name = name
		self.image = image
		self.catalogID = catalogID
		self.imageSource = imageSource
		self.cpuCount = cpuCount
		self.memoryMiB = memoryMiB
		self.diskGiB = diskGiB
		self.user = user
		self.password = password
		self.sshPasswordAuthentication = sshPasswordAuthentication
		self.sshAuthorizedKey = sshAuthorizedKey
		self.autostart = autostart
		self.nested = nested
		self.autoinstall = autoinstall
		self.start = start
	}

	/// VM names caked accepts (`[A-Za-z0-9._-]`, no slash).
	public static func isValidName(_ name: String) -> Bool {
		name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$"#, options: .regularExpression) != nil
	}

	/// What's wrong with the draft, checked like `cakectl build` does, nil when it can be sent.
	public var problem: String? {
		if Self.isValidName(name) == false {
			return String(localized: "Give the VM a name: letters, digits, '.', '_' and '-'")
		}

		if image.trimmingCharacters(in: .whitespaces).isEmpty && catalogID == nil {
			return String(localized: "Choose an image")
		}

		if ImageReference.isInstaller(imageSource) && autoinstall {
			if password.isEmpty || sshPasswordAuthentication == false {
				return String(localized: "Automatic installation logs in over SSH with this password: set a password and turn on SSH with password.")
			}

			if (image.contains("debian") || (catalogID?.contains("debian") ?? false)) && user == "admin" {
				return String(localized: "Debian 12+ installers don't allow the user 'admin': choose another user name.")
			}
		}

		return nil
	}

	var request: Caked_Caked.VMRequest.CommonBuildRequest {
		.with {
			$0.name = name
			$0.cpu = cpuCount
			$0.memory = memoryMiB
			$0.diskSize = imageSource == .ipsw ? max(diskGiB, 40) : diskGiB
			$0.user = user
			$0.sshPwAuth = sshPasswordAuthentication
			$0.autostart = autostart
			$0.nested = nested
			$0.imageSource = imageSource
			$0.autoinstall = ImageReference.isInstaller(imageSource) && autoinstall

			let image = self.image.trimmingCharacters(in: .whitespacesAndNewlines)

			if image.isEmpty == false {
				$0.image = image
			}

			if let catalogID {
				$0.imageID = catalogID
			}

			if password.isEmpty == false {
				$0.password = password
			}

			let key = sshAuthorizedKey.trimmingCharacters(in: .whitespacesAndNewlines)

			if key.isEmpty == false {
				$0.sshAuthorizedKey = key
			}
		}
	}
}

/// Progress of a VM creation.
public enum BuildEvent: Sendable, Equatable {
	case step(String)
	case progress(Double)
	case done(String)
}

// MARK: - Image cache

public struct CachedImage: Identifiable, Hashable, Sendable {
	public var id: String { fqn.first ?? name }

	/// caked's cache type: "cloud-images", "iso", "ipsw", "oci", "OCIs", "simplestream", "raw-images".
	public var type: String
	public var name: String
	public var fqn: [String]
	public var sizeOnDisk: UInt64
	public var created: Date?
	public var lastUsed: Date?

	public init(type: String, name: String, fqn: [String], sizeOnDisk: UInt64 = 0, created: Date? = nil, lastUsed: Date? = nil) {
		self.type = type
		self.name = name
		self.fqn = fqn
		self.sizeOnDisk = sizeOnDisk
		self.created = created
		self.lastUsed = lastUsed
	}

	init(_ info: Caked_Caked.Reply.VirtualMachineReply.VirtualMachineInfoReply.VirtualMachineInfo) {
		self.init(
			type: info.type,
			name: info.name,
			fqn: info.fqn,
			sizeOnDisk: info.sizeOnDisk,
			created: info.hasCreated ? Date(timeIntervalSince1970: info.created) : nil,
			lastUsed: info.hasLastUsed ? Date(timeIntervalSince1970: info.lastUsed) : nil
		)
	}

	/// The source a VM is built with from this entry (`CachedImageKind.imageSource`), nil when it can't be one
	/// (raw disks, OCI layers, unknown types).
	public var buildSource: ProtoImageSource? {
		switch type {
		case "cloud-images":
			return .cloud
		case "iso":
			return .iso
		case "ipsw":
			return .ipsw
		case "oci":
			return .oci
		case "simplestream":
			return .stream
		default:
			return nil
		}
	}

	public var kindLabel: String {
		switch type {
		case "cloud-images":
			return String(localized: "Cloud image")
		case "iso":
			return String(localized: "Installer (ISO)")
		case "ipsw":
			return String(localized: "macOS (IPSW)")
		case "oci":
			return String(localized: "OCI image")
		case "OCIs":
			return String(localized: "OCI layers")
		case "simplestream":
			return String(localized: "Linux Containers image")
		case "raw-images":
			return String(localized: "Raw disk")
		default:
			return type
		}
	}
}

// MARK: - Networks

public enum NetworkMode: String, CaseIterable, Identifiable, Sendable {
	case shared
	case host

	public var id: String { rawValue }

	var proto: Caked_Caked.NetworkRequest.NetworkMode {
		self == .shared ? .shared : .host
	}
}

public struct NetworkDraft: Sendable, Equatable {
	public var name: String
	public var mode: NetworkMode
	/// The host's address on the network (the gateway), the start of the DHCP range.
	public var gateway: String
	public var dhcpEnd: String
	public var netmask: String
	/// Lease time in seconds, nil for caked's default.
	public var dhcpLease: Int32?
	public var dns: Bool

	public init(name: String = "", mode: NetworkMode = .shared, gateway: String = "192.168.105.1", dhcpEnd: String = "192.168.105.254", netmask: String = "255.255.255.0", dhcpLease: Int32? = nil, dns: Bool = true) {
		self.name = name
		self.mode = mode
		self.gateway = gateway
		self.dhcpEnd = dhcpEnd
		self.netmask = netmask
		self.dhcpLease = dhcpLease
		self.dns = dns
	}

	static func isIPv4(_ text: String) -> Bool {
		let parts = text.split(separator: ".", omittingEmptySubsequences: false)

		return parts.count == 4 && parts.allSatisfy { part in
			guard let value = Int(part), part.count <= 3 else {
				return false
			}

			return (0...255).contains(value)
		}
	}

	public var problem: String? {
		if name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$"#, options: .regularExpression) == nil {
			return String(localized: "Give the network a name: letters, digits, '_' and '-'")
		}

		if name == "default" || name == "nat" {
			return String(localized: "'\(name)' is reserved")
		}

		for (label, value) in [(String(localized: "Gateway"), gateway), (String(localized: "DHCP end"), dhcpEnd), (String(localized: "Netmask"), netmask)] where Self.isIPv4(value) == false {
			return String(localized: "\(label) is not an IPv4 address")
		}

		return nil
	}

	var request: Caked_Caked.NetworkRequest {
		.with {
			$0.command = .new
			$0.create = .with {
				$0.mode = mode.proto
				$0.name = name
				$0.gateway = gateway
				$0.dhcpEnd = dhcpEnd
				$0.netmask = netmask
				$0.dns = dns

				if let dhcpLease {
					$0.dhcpLease = dhcpLease
				}
			}
		}
	}
}

/// The settings of an existing network that `caked networks configure` changes. Name and mode can't change.
public struct NetworkSettings: Sendable, Equatable {
	/// The host's address on the network, the start of the DHCP range.
	public var gateway: String
	public var dhcpEnd: String
	public var netmask: String
	/// Lease time in seconds; nil keeps the network's (caked doesn't report it).
	public var dhcpLease: Int32?
	public var dns: Bool

	public init(gateway: String, dhcpEnd: String, netmask: String, dhcpLease: Int32? = nil, dns: Bool) {
		self.gateway = gateway
		self.dhcpEnd = dhcpEnd
		self.netmask = netmask
		self.dhcpLease = dhcpLease
		self.dns = dns
	}

	public init(_ network: NetworkSummary) {
		self.init(gateway: network.dhcpStart, dhcpEnd: network.dhcpEndAddress, netmask: network.effectiveNetmask, dns: network.dns)
	}

	static func ipv4Value(_ text: String) -> UInt32? {
		guard NetworkDraft.isIPv4(text) else {
			return nil
		}

		return text.split(separator: ".").reduce(UInt32(0)) { ($0 << 8) | UInt32($1)! }
	}

	static func ipv4String(_ value: UInt32) -> String {
		"\(value >> 24 & 0xFF).\(value >> 16 & 0xFF).\(value >> 8 & 0xFF).\(value & 0xFF)"
	}

	/// The last usable address of the gateway's network (broadcast - 1), what caked uses when the start moves without an end.
	public static func defaultDhcpEnd(gateway: String, netmask: String) -> String? {
		guard let address = ipv4Value(gateway), let mask = ipv4Value(netmask), mask != UInt32.max else {
			return nil
		}

		let end = ((address & mask) | ~mask) &- 1

		return end > address ? ipv4String(end) : nil
	}

	public var problem: String? {
		for (label, value) in [(String(localized: "Gateway"), gateway), (String(localized: "DHCP end"), dhcpEnd), (String(localized: "Netmask"), netmask)] where NetworkDraft.isIPv4(value) == false {
			return String(localized: "\(label) is not an IPv4 address")
		}

		guard let start = Self.ipv4Value(gateway), let end = Self.ipv4Value(dhcpEnd), let mask = Self.ipv4Value(netmask) else {
			return nil
		}

		// A netmask is ones then zeros.
		if mask != 0 && (~mask &+ 1) & ~mask != 0 {
			return String(localized: "Netmask is not a valid mask")
		}

		if end <= start {
			return String(localized: "The DHCP end must come after the gateway")
		}

		if start & mask != end & mask {
			return String(localized: "The DHCP end must be in the gateway's network")
		}

		if let dhcpLease, dhcpLease <= 0 {
			return String(localized: "The DHCP lease must be a positive number of seconds")
		}

		return nil
	}

	/// The configure request for the fields that differ from `previous`; nil when nothing changed.
	public func request(name: String, previous: NetworkSettings) -> Caked_Caked.NetworkRequest? {
		guard self != previous else {
			return nil
		}

		return .with {
			$0.command = .set
			// `name` and `configure` share a oneof: caked reads `configure.name`.
			$0.configure = .with {
				$0.name = name

				if gateway != previous.gateway {
					$0.gateway = gateway
				}

				if dhcpEnd != previous.dhcpEnd {
					$0.dhcpEnd = dhcpEnd
				}

				if netmask != previous.netmask {
					$0.netmask = netmask
				}

				if let dhcpLease, dhcpLease != previous.dhcpLease {
					$0.dhcpLease = dhcpLease
				}

				if dns != previous.dns {
					$0.dns = dns
				}
			}
		}
	}
}

// MARK: - Compose

public struct ComposeServiceSummary: Identifiable, Hashable, Sendable {
	public var id: String { name }

	public var name: String
	public var image: String
	public var status: String
	public var running: Bool

	init(_ info: Caked_Caked.ComposeReply.ComposeServiceInfo) {
		self.name = info.serviceName
		self.image = info.image
		self.status = info.status
		self.running = info.running
	}

	public init(name: String, image: String, status: String, running: Bool) {
		self.name = name
		self.image = image
		self.status = status
		self.running = running
	}
}

public struct ComposeProject: Identifiable, Hashable, Sendable {
	public var id: String { name }

	public var name: String
	public var services: [ComposeServiceSummary]
	/// The registered definition (YAML), empty from a caked that doesn't send it.
	public var definition: String

	public init(name: String, services: [ComposeServiceSummary], definition: String = "") {
		self.name = name
		self.services = services
		self.definition = definition
	}

	public var runningCount: Int {
		services.filter(\.running).count
	}
}

// MARK: - Calls

extension CakedConnection {
	/// Calls that build VMs or start compose projects can take a long time: no time limit.
	private var longCall: CallOptions {
		callOptions(timeLimit: TimeLimit.none)
	}

	static func failure(_ reason: String, fallback: @autoclosure () -> String) -> CakedClientError {
		.failed(reason.isEmpty ? fallback() : reason)
	}

	// MARK: Images

	/// caked's image catalog, in its order (macOS, installers, cloud images). Empty from a caked without `Aliases`.
	public func imageCatalog() async throws -> [CatalogImage] {
		do {
			let reply = try await client.aliases(Caked_Empty(), callOptions: callOptions())

			return reply.aliases.aliases.compactMap {
				$0.url.isEmpty ? nil : CatalogImage(id: $0.id, category: $0.category, label: $0.label, url: $0.url, minCPU: $0.minCpu, minMemoryMiB: $0.minMemoryMiB)
			}
		} catch let status as GRPCStatus where status.code == .unimplemented {
			return []
		}
	}

	/// Builds a VM, and starts it when `draft.start`, reporting progress as it goes.
	public func createVirtualMachine(_ draft: VirtualMachineDraft, progress: @escaping @Sendable (BuildEvent) -> Void) async throws {
		if let problem = draft.problem {
			throw CakedClientError.configuration(problem)
		}

		let taskID = UUID().uuidString

		if draft.start {
			let stream = client.launch(.with {
				$0.options = draft.request
				$0.taskID = taskID
				$0.waitIptimeout = 180
			}, callOptions: longCall)

			for try await reply in stream {
				switch reply.current {
				case .progress(let value):
					progress(.progress(value.fractionCompleted))
				case .step(let step):
					progress(.step(step))
				case .terminated(let terminated):
					if case .failure(let reason) = terminated.result {
						throw Self.failure(reason, fallback: String(localized: "Creating \(draft.name) failed"))
					}
				case .launched(let launched):
					guard launched.launched else {
						throw Self.failure(launched.reason, fallback: String(localized: "Creating \(draft.name) failed"))
					}

					progress(.done(launched.hasAddress ? launched.address : ""))
				case .none:
					break
				}
			}
		} else {
			let stream = client.build(.with {
				$0.options = draft.request
				$0.taskID = taskID
			}, callOptions: longCall)

			for try await reply in stream {
				switch reply.current {
				case .progress(let value):
					progress(.progress(value.fractionCompleted))
				case .step(let step), .substep(let step):
					progress(.step(step))
				case .terminated(let terminated):
					if case .failure(let reason) = terminated.result {
						throw Self.failure(reason, fallback: String(localized: "Creating \(draft.name) failed"))
					}
				case .builded(let builded):
					guard builded.builded else {
						throw Self.failure(builded.reason, fallback: String(localized: "Creating \(draft.name) failed"))
					}

					progress(.done(""))
				case .provisioned(let provisioned):
					if provisioned.provisioned == false {
						throw Self.failure(provisioned.reason, fallback: String(localized: "Installing \(draft.name) failed"))
					}
				case .provision, .none:
					break
				}
			}
		}
	}

	// MARK: Image cache

	/// The image cache (everything `List` returns that isn't a VM or a template).
	public func cachedImages() async throws -> [CachedImage] {
		let reply = try await client.list(.with { $0.vmonly = false }, callOptions: callOptions())
		let list = reply.vms.list

		guard list.success else {
			throw Self.failure(list.reason, fallback: String(localized: "Unable to list the image cache"))
		}

		return list.infos
			.filter { $0.type != "vm" && $0.type != "templates" }
			.map(CachedImage.init)
			.sorted { ($0.kindLabel, $0.name) < ($1.kindLabel, $1.name) }
	}

	public func deleteCachedImage(_ image: CachedImage) async throws {
		guard let fqn = image.fqn.first else {
			throw CakedClientError.failed(String(localized: "This entry has no reference to delete"))
		}

		let reply = try await client.delete(.with { $0.names = .with { $0.list = [fqn] } }, callOptions: callOptions())
		let delete = reply.vms.delete

		if let object = delete.objects.first, object.deleted == false {
			throw Self.failure(object.reason, fallback: String(localized: "Unable to delete \(image.name)"))
		}

		guard delete.success || delete.objects.contains(where: \.deleted) else {
			throw Self.failure(delete.reason, fallback: String(localized: "Unable to delete \(image.name)"))
		}
	}

	// MARK: Networks

	public func createNetwork(_ draft: NetworkDraft) async throws {
		if let problem = draft.problem {
			throw CakedClientError.configuration(problem)
		}

		let created = try await client.networks(draft.request, callOptions: callOptions()).networks.created

		guard created.created else {
			throw Self.failure(created.reason, fallback: String(localized: "Unable to create \(draft.name)"))
		}
	}

	public func startNetwork(_ name: String) async throws {
		let started = try await client.networks(.with {
			$0.command = .start
			$0.name = name
		}, callOptions: callOptions(timeLimit: .timeout(.seconds(120)))).networks.started

		guard started.started else {
			throw Self.failure(started.reason, fallback: String(localized: "Unable to start \(name)"))
		}
	}

	public func stopNetwork(_ name: String) async throws {
		let stopped = try await client.networks(.with {
			$0.command = .shutdown
			$0.name = name
		}, callOptions: callOptions(timeLimit: .timeout(.seconds(120)))).networks.stopped

		guard stopped.stopped else {
			throw Self.failure(stopped.reason, fallback: String(localized: "Unable to stop \(name)"))
		}
	}

	/// Changes a network's settings (`caked networks configure`); caked restarts it when it runs.
	public func configureNetwork(_ name: String, settings: NetworkSettings, previous: NetworkSettings) async throws {
		if let problem = settings.problem {
			throw CakedClientError.configuration(problem)
		}

		guard let request = settings.request(name: name, previous: previous) else {
			return
		}

		let configured = try await client.networks(request, callOptions: callOptions(timeLimit: .timeout(.seconds(120)))).networks.configured

		guard configured.configured else {
			throw Self.failure(configured.reason, fallback: String(localized: "Unable to change \(name)"))
		}
	}

	public func deleteNetwork(_ name: String) async throws {
		let deleted = try await client.networks(.with {
			$0.command = .remove
			$0.name = name
		}, callOptions: callOptions()).networks.delete

		guard deleted.deleted else {
			throw Self.failure(deleted.reason, fallback: String(localized: "Unable to delete \(name)"))
		}
	}

	// MARK: Compose

	public func composeProjects() async throws -> [ComposeProject] {
		let list = try await client.compose(.with { $0.ls = .with { $0.active = false } }, callOptions: callOptions()).compose.ls

		guard list.success else {
			throw Self.failure(list.reason, fallback: String(localized: "Unable to list the compose projects"))
		}

		return list.composeFiles.map {
			ComposeProject(name: $0.composeName, services: $0.services.map(ComposeServiceSummary.init), definition: String(decoding: $0.composeDatas, as: UTF8.self))
		}
		.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	/// Starts a project from a definition (YAML): builds the services that have no VM yet, starts the others. The
	/// definition replaces the one registered under the same name (`compose up -f`).
	public func composeUp(definition: String) async throws {
		try await composeUp(.with {
			$0.datas = Data(definition.utf8)
			$0.replaceDefinition = true
			$0.waitIptimeout = 180
		}, name: String(localized: "the project"))
	}

	/// Starts a registered project with its registered definition (`compose up -n`).
	public func composeUp(name: String) async throws {
		try await composeUp(.with {
			$0.appName = name
			$0.waitIptimeout = 180
		}, name: name)
	}

	private func composeUp(_ up: Caked_Caked.ComposeRequest.ComposeRequestUp, name: String) async throws {
		let reply = try await client.compose(.with { $0.up = up }, callOptions: longCall).compose.up

		guard reply.success else {
			throw Self.failure(reply.reason, fallback: String(localized: "Unable to start \(name)"))
		}
	}

	public func composeDown(name: String, force: Bool = false) async throws {
		let reply = try await client.compose(.with {
			$0.down = .with {
				$0.name = name
				$0.force = force
			}
		}, callOptions: callOptions(timeLimit: .timeout(.seconds(600)))).compose.down

		guard reply.success else {
			throw Self.failure(reply.reason, fallback: String(localized: "Unable to stop \(name)"))
		}
	}

	/// Deletes the project's VMs and unregisters it; `stop` stops running services first.
	public func composeDelete(name: String, stop: Bool = true) async throws {
		let reply = try await client.compose(.with {
			$0.delete = .with {
				$0.name = name
				$0.stop = stop
			}
		}, callOptions: callOptions(timeLimit: .timeout(.seconds(600)))).compose.delete

		guard reply.success else {
			throw Self.failure(reply.reason, fallback: String(localized: "Unable to delete \(name)"))
		}
	}
}
