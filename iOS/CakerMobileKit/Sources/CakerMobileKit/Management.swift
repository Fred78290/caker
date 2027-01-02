//
//  Management.swift
//  CakerMobileKit
//
//  Creating VMs, compose projects, networks and the image cache: what Caker.app's home window does, over caked's gRPC API.
//
import CakedProtocol
import Foundation
import Synchronization
import GRPC

public typealias ProtoImageSource = Caked_Caked.Configuration.ImageSource
public typealias ProtoDiskFormat = Caked_Caked.Configuration.DiskFormat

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
	/// Forward the guest's listening ports to the host as they open (`--dynamic-port-forwarding`).
	public var dynamicPortForwarding: Bool
	/// Predictable network interface names in the guest (`--net-ifnames`); caked turns it off when a request doesn't say.
	public var ifnames: Bool
	/// macOS guests: allow suspending the VM.
	public var suspendable: Bool
	/// Linux guests: show the guest's windows on the Mac.
	public var seamless: Bool
	/// A PackerLite template (YAML) for the unattended installation of an ISO, replacing the built-in one of the distribution.
	public var provisionTemplate: String
	/// `${var.<key>}` values for the template of an unattended installation.
	public var provisionVariables: [ProvisionVariable]
	/// The root disk's format of an installer build; `nil` is caked's own default (ASIF on macOS 26, else raw). Cloud images are always raw.
	public var diskFormat: ProtoDiskFormat?
	/// The VM's display size; `nil` is caked's default (1024x768).
	public var displaySize: DisplaySize?
	/// Guest ports forwarded to the Mac.
	public var portForwards: [PortForward]
	/// Folders of the Mac shared with the guest.
	public var directoryShares: [DirectoryShare]

	public init(
		name: String = "", image: String = "", catalogID: String? = nil, imageSource: ProtoImageSource = .cloud, cpuCount: UInt32 = 2, memoryMiB: UInt64 = 2048,
		diskGiB: UInt64 = 20, user: String = "admin", password: String = "", sshPasswordAuthentication: Bool = false, sshAuthorizedKey: String = "",
		autostart: Bool = false, nested: Bool = true, autoinstall: Bool = true, start: Bool = true, dynamicPortForwarding: Bool = false, ifnames: Bool = true,
		suspendable: Bool = false, seamless: Bool = false, provisionTemplate: String = "", provisionVariables: [ProvisionVariable] = [],
		diskFormat: ProtoDiskFormat? = nil, displaySize: DisplaySize? = nil, portForwards: [PortForward] = [], directoryShares: [DirectoryShare] = []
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
		self.dynamicPortForwarding = dynamicPortForwarding
		self.ifnames = ifnames
		self.suspendable = suspendable
		self.seamless = seamless
		self.provisionTemplate = provisionTemplate
		self.provisionVariables = provisionVariables
		self.diskFormat = diskFormat
		self.displaySize = displaySize
		self.portForwards = portForwards
		self.directoryShares = directoryShares
	}

	/// Whether the image is a Windows installer (caked installs those itself, and they have no seamless windows).
	public var isWindows: Bool {
		[image, catalogID ?? ""].contains { text in
			let lowered = text.lowercased()

			return lowered.contains("windows") || lowered.contains("win11") || lowered.contains("win10")
		}
	}

	/// Seamless windows exist for Linux guests only (not macOS, not Windows, not a template).
	public var supportsSeamless: Bool {
		imageSource != .ipsw && imageSource != .template && isWindows == false
	}

	/// Whether the unattended installation reads a PackerLite template and variables (ISO and IPSW installers, not Windows).
	public var usesProvisioning: Bool {
		ImageReference.isInstaller(imageSource) && autoinstall && isWindows == false
	}

	/// VM names caked accepts (`[A-Za-z0-9._-]`, no slash).
	public static func isValidName(_ name: String) -> Bool {
		name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$"#, options: .regularExpression) != nil
	}

	/// What's wrong with the draft, checked like `cakectl build` does, nil when it can be sent.
	public var problem: String? {
		problem(existingNames: [])
	}

	/// User names caked accepts for the VM's account.
	public static func isValidUser(_ user: String) -> Bool {
		user.range(of: #"^[A-Za-z_][A-Za-z0-9._-]{0,31}$"#, options: .regularExpression) != nil
	}

	/// Whether every line of the field looks like a public key (`ssh-ed25519 AAAA… comment`); an empty field is fine.
	public static func isValidPublicKey(_ text: String) -> Bool {
		let prefixes = ["ssh-", "ecdsa-sha2-", "sk-ssh-", "sk-ecdsa-"]

		return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.isEmpty == false }.allSatisfy { line in
			prefixes.contains(where: { line.hasPrefix($0) }) && line.split(separator: " ").count >= 2
		}
	}

	/// The same, also refusing a name the service already has.
	///
	/// With the service's `capabilities`, also checks what depends on it: the longest VM name, the Mac side of a socket forward
	/// (the App Store caked only creates sockets in its own container) and the guest types it can install.
	public func problem(existingNames: Set<String>, capabilities: ServerCapabilities? = nil) -> String? {
		if Self.isValidName(name) == false {
			return String(localized: "Give the VM a name: letters, digits, '.', '_' and '-'")
		}

		if let problem = capabilities?.problem(virtualMachineName: name) {
			return problem
		}

		if let capabilities {
			if isWindows && capabilities.supportsWindowsGuests == false {
				return String(localized: "This service can't install Windows")
			}

			if imageSource == .ipsw && capabilities.supportsMacOSGuests == false {
				return String(localized: "This service can't install macOS")
			}
		}

		if existingNames.contains(name) {
			return String(localized: "A virtual machine named \(name) already exists")
		}

		if Self.isValidUser(user) == false {
			return String(localized: "Give the user a name: letters, digits, '.', '_' and '-', starting with a letter")
		}

		if Self.isValidPublicKey(sshAuthorizedKey) == false {
			return String(localized: "The SSH public key must look like 'ssh-ed25519 AAAA… name'")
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

		if usesProvisioning {
			if provisionTemplate.utf8.count > Self.maximumTemplateBytes {
				return String(localized: "The provisioning template is too large")
			}

			if let variable = provisionVariables.first(where: { $0.problem != nil }), let problem = variable.problem {
				return problem
			}

			let keys = usedProvisionVariables.map(\.key)

			if Set(keys).count != keys.count {
				return String(localized: "A provisioning variable is defined twice")
			}
		}

		if let problem = displaySize?.problem ?? usedPortForwards.compactMap({ $0.problem(capabilities: capabilities) }).first ?? usedDirectoryShares.compactMap(\.problem).first {
			return problem
		}

		let hostPorts = usedPortForwards.filter { $0.kind == .port }.compactMap { Int($0.host) }

		if Set(hostPorts).count != hostPorts.count {
			return String(localized: "A host port is forwarded twice")
		}

		let hostSockets = usedPortForwards.filter { $0.kind == .socket }.map(\.hostPath)

		if Set(hostSockets).count != hostSockets.count {
			return String(localized: "A socket of the Mac is forwarded twice")
		}

		return nil
	}

	/// The forwards and shares that are sent: the rows nothing was typed in are left out.
	public var usedPortForwards: [PortForward] {
		portForwards.filter { $0.isBlank == false }
	}

	public var usedDirectoryShares: [DirectoryShare] {
		directoryShares.filter { $0.isBlank == false }
	}

	/// The variables that are sent: the rows nothing was typed in are left out.
	public var usedProvisionVariables: [ProvisionVariable] {
		provisionVariables.filter { $0.isBlank == false }
	}

	/// A YAML template is a few kilobytes; this only keeps a wrong file (a disk image) from being sent.
	public static let maximumTemplateBytes = 512 * 1024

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
			$0.dynamicPortForwarding = dynamicPortForwarding
			$0.ifnames = ifnames

			if imageSource == .ipsw {
				$0.suspendable = suspendable
			} else if supportsSeamless {
				$0.seamless = seamless
			}

			if ImageReference.isInstaller(imageSource), let diskFormat {
				$0.diskFormat = diskFormat
			}

			if let displaySize {
				$0.screenSize = .with {
					$0.width = Int32(displaySize.width)
					$0.height = Int32(displaySize.height)
				}
			}

			if usedPortForwards.isEmpty == false {
				$0.forwardedPort = usedPortForwards.map(\.wireValue).joined(separator: "|")
			}

			if usedDirectoryShares.isEmpty == false {
				$0.mounts = usedDirectoryShares.map(\.wireValue).joined(separator: "|")
			}

			if usesProvisioning {
				let template = provisionTemplate.trimmingCharacters(in: .whitespacesAndNewlines)

				if imageSource == .iso && template.isEmpty == false {
					$0.provisionTemplate = Data(provisionTemplate.utf8)
				}

				if usedProvisionVariables.isEmpty == false {
					$0.provisionVars = usedProvisionVariables.map(\.wireValue).joined(separator: "|")
				}
			}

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

/// The VM's display size in pixels.
public struct DisplaySize: Hashable, Sendable {
	public static let standard = DisplaySize(width: 1024, height: 768)
	public static let range = 320...7680

	public var width: Int
	public var height: Int

	public init(width: Int, height: Int) {
		self.width = width
		self.height = height
	}

	public var problem: String? {
		Self.range.contains(width) && Self.range.contains(height) ? nil : String(localized: "The display size must be between \(Self.range.lowerBound) and \(Self.range.upperBound) pixels")
	}
}

/// A guest port or Unix socket forwarded to the Mac (`--forward-port host:guest/proto`, or `proto:/mac/socket:/guest/socket`).
public struct PortForward: Identifiable, Hashable, Sendable {
	public enum Proto: String, CaseIterable, Sendable {
		case tcp
		case udp
		case both
	}

	public enum Kind: Sendable {
		case port
		case socket
	}

	public var id = UUID()
	public var kind: Kind
	/// The port on the Mac.
	public var host: String
	/// The port in the guest; the Mac's own number when empty.
	public var guest: String
	/// For a socket, the path on the Mac (`~` for its home) and in the guest.
	public var hostPath: String
	public var guestPath: String
	public var proto: Proto

	/// The longest socket path macOS accepts.
	public static let maximumPathBytes = 103

	public init(host: String = "", guest: String = "", proto: Proto = .tcp) {
		self.kind = .port
		self.host = host
		self.guest = guest
		self.hostPath = ""
		self.guestPath = ""
		self.proto = proto
	}

	public init(hostPath: String, guestPath: String, proto: Proto = .tcp) {
		self.kind = .socket
		self.host = ""
		self.guest = ""
		self.hostPath = hostPath
		self.guestPath = guestPath
		self.proto = proto
	}

	public var isBlank: Bool {
		kind == .port ? host.isEmpty && guest.isEmpty : hostPath.isEmpty && guestPath.isEmpty
	}

	/// `<host>:<guest>/<proto>`, or `<proto>:<host path>:<guest path>` for a socket: what `TunnelAttachement(argument:)` reads.
	public var wireValue: String {
		switch kind {
		case .port:
			"\(host):\(guest.isEmpty ? host : guest)/\(proto.rawValue)"
		case .socket:
			"\(proto.rawValue):\(hostPath):\(guestPath)"
		}
	}

	public var problem: String? {
		problem(capabilities: nil)
	}

	/// With the service's `capabilities`, a socket's path on the Mac is also checked against where that service can create one.
	public func problem(capabilities: ServerCapabilities?) -> String? {
		if isBlank {
			return nil
		}

		switch kind {
		case .port:
			func valid(_ text: String) -> Bool {
				text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber) && (UInt16(text).map { $0 > 0 } ?? false)
			}

			if valid(host) == false || (guest.isEmpty == false && valid(guest) == false) {
				return String(localized: "Ports are numbers from 1 to 65535")
			}
		case .socket:
			if hostPath.isEmpty || guestPath.isEmpty {
				return String(localized: "Give the socket on the Mac and the one in the VM")
			}

			if [hostPath, guestPath].contains(where: { $0.contains(":") || $0.contains(",") || $0.contains("|") }) {
				return String(localized: "Paths can't contain ':', ',' or '|'")
			}

			if hostPath.hasPrefix("/") == false && hostPath.hasPrefix("~") == false || guestPath.hasPrefix("/") == false {
				return String(localized: "The socket on the Mac starts with / or ~, the one in the VM with /")
			}

			if proto == .both {
				return String(localized: "A socket is tcp or udp")
			}

			let limit = capabilities?.maxSocketPathLength ?? Self.maximumPathBytes

			if guestPath.utf8.count > limit || (capabilities == nil && hostPath.utf8.count > limit) {
				return String(localized: "A socket path is too long")
			}

			if let problem = capabilities?.problem(hostSocketPath: hostPath) {
				return problem
			}
		}

		return nil
	}
}

/// A well-known service, to forward its port without knowing the number.
public struct KnownService: Identifiable, Hashable, Sendable {
	public enum Category: String, CaseIterable, Sendable {
		case remoteAccess
		case web
		case database
		case messaging
		case files
		case infrastructure
	}

	public var id: String { "\(name)-\(guestPort)-\(proto.rawValue)" }
	public let name: String
	public let category: Category
	public let guestPort: Int
	public let proto: PortForward.Proto
	/// The port to use on the Mac: the same number, except below 1024 (reserved, and often taken by the Mac itself).
	public let suggestedHostPort: Int
	/// A Unix socket service: its path on the Mac and in the guest (the ports are then 0).
	public let hostSocket: String?
	public let guestSocket: String?

	public var isSocket: Bool { hostSocket != nil }

	public init(_ name: String, _ category: Category, _ guestPort: Int, _ proto: PortForward.Proto = .tcp, host: Int? = nil) {
		self.name = name
		self.category = category
		self.guestPort = guestPort
		self.proto = proto
		self.suggestedHostPort = host ?? (guestPort < 1024 ? guestPort + (guestPort < 100 ? 2200 : 8000) : guestPort)
		self.hostSocket = nil
		self.guestSocket = nil
	}

	public init(_ name: String, _ category: Category, hostSocket: String, guestSocket: String) {
		self.name = name
		self.category = category
		self.guestPort = 0
		self.proto = .tcp
		self.suggestedHostPort = 0
		self.hostSocket = hostSocket
		self.guestSocket = guestSocket
	}

	public static let all: [KnownService] = [
		KnownService("SSH", .remoteAccess, 22, host: 2222),
		KnownService("RDP", .remoteAccess, 3389),
		KnownService("VNC", .remoteAccess, 5900),
		KnownService("Cockpit", .remoteAccess, 9090),

		KnownService("HTTP", .web, 80, host: 8080),
		KnownService("HTTPS", .web, 443, host: 8443),
		KnownService("HTTP (alternate)", .web, 8080, host: 18080),
		KnownService("Node.js / Grafana", .web, 3000),

		KnownService("MySQL / MariaDB", .database, 3306),
		KnownService("PostgreSQL", .database, 5432),
		KnownService("Redis", .database, 6379),
		KnownService("MongoDB", .database, 27017),
		KnownService("Elasticsearch", .database, 9200),

		KnownService("RabbitMQ", .messaging, 5672),
		KnownService("RabbitMQ management", .messaging, 15672),
		KnownService("MQTT", .messaging, 1883),
		KnownService("Kafka", .messaging, 9092),
		KnownService("SMTP", .messaging, 25, host: 2525),

		KnownService("FTP", .files, 21, host: 2121),
		KnownService("SMB", .files, 445, host: 4445),
		KnownService("NFS", .files, 2049),

		KnownService("DNS", .infrastructure, 53, .udp, host: 5353),
		KnownService("Kubernetes API", .infrastructure, 6443),
		KnownService("Docker", .infrastructure, 2375),
		KnownService("Docker socket", .infrastructure, hostSocket: "~/.docker/run/docker.sock", guestSocket: "/var/run/docker.sock"),
		KnownService("containerd socket", .infrastructure, hostSocket: "~/.containerd/containerd.sock", guestSocket: "/run/containerd/containerd.sock"),
		KnownService("Prometheus", .infrastructure, 9090),
	]

	public static func services(in category: Category) -> [KnownService] {
		all.filter { $0.category == category }
	}
}

extension PortForward {
	/// The forward of a known service, on its suggested port of the Mac or the next free one (not in `used`).
	public init(service: KnownService, avoiding used: Set<Int>) {
		if let hostSocket = service.hostSocket, let guestSocket = service.guestSocket {
			self.init(hostPath: hostSocket, guestPath: guestSocket)
			return
		}

		var host = service.suggestedHostPort

		while used.contains(host) && host < 65535 {
			host += 1
		}

		self.init(host: String(host), guest: String(service.guestPort), proto: service.proto)
	}
}

/// A folder of the Mac shared with the guest (`--mount source[:destination][,ro]`).
public struct DirectoryShare: Identifiable, Hashable, Sendable {
	public var id = UUID()
	/// A path on the Mac, `~` for its home.
	public var source: String
	/// Where it appears in the guest; caked chooses when empty.
	public var destination: String
	public var readOnly: Bool

	public init(source: String = "", destination: String = "", readOnly: Bool = false) {
		self.source = source
		self.destination = destination
		self.readOnly = readOnly
	}

	public var isBlank: Bool { source.isEmpty && destination.isEmpty }

	/// `<source>[:<destination>][,ro]`; `:`, `,` and `|` are separators there, so they can't be part of a path.
	public var wireValue: String {
		var value = source

		if destination.isEmpty == false {
			value += ":\(destination)"
		}

		return readOnly ? value + ",ro" : value
	}

	public var problem: String? {
		if isBlank {
			return nil
		}

		if source.isEmpty {
			return String(localized: "Give the folder to share")
		}

		if [source, destination].contains(where: { $0.contains(":") || $0.contains(",") || $0.contains("|") }) {
			return String(localized: "Paths can't contain ':', ',' or '|'")
		}

		if source.hasPrefix("/") == false && source.hasPrefix("~") == false {
			return String(localized: "The folder is a path on the Mac, starting with / or ~")
		}

		return nil
	}
}

/// A `${var.<key>}` value of an unattended installation's template (`--var key=value`).
public struct ProvisionVariable: Identifiable, Hashable, Sendable, Codable {
	public var id = UUID()
	public var key: String
	public var value: String

	public init(key: String = "", value: String = "") {
		self.key = key
		self.value = value
	}

	/// What goes on the wire; `=` and `|` are the separators there, so they can't be part of a key or a value.
	public var wireValue: String { "\(key)=\(value)" }

	/// A row nothing was typed in (just added): it is ignored, not an error.
	public var isBlank: Bool { key.isEmpty && value.isEmpty }

	public var problem: String? {
		if isBlank {
			return nil
		}

		if key.isEmpty {
			return String(localized: "A provisioning variable needs a name")
		}

		if [key, value].contains(where: { $0.contains("=") || $0.contains("|") }) {
			return String(localized: "Provisioning variables can't contain '=' or '|'")
		}

		if key.contains(where: \.isWhitespace) {
			return String(localized: "A provisioning variable name can't contain spaces")
		}

		return nil
	}

	/// Values that must not be shown as typed (`password`, `redhat_password`…).
	public var isSecret: Bool { key.lowercased().contains("password") }
}

/// The provisioning variables last used, kept on the device so the next VM starts with them (like the Mac's `ProvisionVariables.json`).
public struct ProvisionVariableStore {
	private let defaults: UserDefaults
	private static let key = "ProvisionVariables"

	public init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
	}

	public func load() -> [ProvisionVariable] {
		guard let data = defaults.data(forKey: Self.key), let list = try? JSONDecoder().decode([ProvisionVariable].self, from: data) else {
			return []
		}

		return list
	}

	public func save(_ variables: [ProvisionVariable]) {
		defaults.set(try? JSONEncoder().encode(variables), forKey: Self.key)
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
		problem(capabilities: nil)
	}

	/// With the service's `capabilities`, also checks the longest network name it accepts.
	public func problem(capabilities: ServerCapabilities?) -> String? {
		if name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$"#, options: .regularExpression) == nil {
			return String(localized: "Give the network a name: letters, digits, '_' and '-'")
		}

		if let problem = capabilities?.problem(networkName: name) {
			return problem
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

/// What a `compose up` is doing.
public enum ComposeUpEvent: Sendable, Equatable {
	case step(String)
	case substep(String)
	/// Fraction completed of the current step, 0...1.
	case progress(Double)
}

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
		// The service has the last word: its name limits and, for the App Store caked, where it can create the sockets.
		let sockets = draft.usedPortForwards.filter { $0.kind == .socket }.map(\.hostPath)
		let service = try? await capabilities(checking: sockets)

		if let problem = draft.problem(existingNames: [], capabilities: service?.capabilities) ?? service?.sockets.first(where: { $0.isValid == false })?.reason {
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
			.filter { $0.type != "vm" && $0.type != "container" && $0.type != "templates" }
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
		let service = try? await capabilities()

		if let problem = draft.problem(capabilities: service?.capabilities) {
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
	///
	/// Cancelling the calling task cancels it in the service, which deletes the VMs it created and stops the ones it
	/// started; the call then fails with what was undone.
	public func composeUp(definition: String, progress: @escaping @Sendable (ComposeUpEvent) -> Void = { _ in }) async throws {
		try await composeUp(.with {
			$0.datas = Data(definition.utf8)
			$0.replaceDefinition = true
			$0.waitIptimeout = 180
		}, name: String(localized: "the project"), progress: progress)
	}

	/// Starts a registered project with its registered definition (`compose up -n`). Cancelled like the other one.
	public func composeUp(name: String, progress: @escaping @Sendable (ComposeUpEvent) -> Void = { _ in }) async throws {
		try await composeUp(.with {
			$0.appName = name
			$0.waitIptimeout = 180
		}, name: name, progress: progress)
	}

	private func composeUp(_ up: Caked_Caked.ComposeRequest.ComposeRequestUp, name: String, progress: @escaping @Sendable (ComposeUpEvent) -> Void) async throws {
		var request = up
		let taskID = UUID().uuidString
		let finished = Mutex(false)
		// Tells whether the service took the cancel
		let canceller = Mutex<Task<Bool, Never>?>(nil)

		request.taskID = taskID

		// In a task of its own: cancelling the one that reads an RPC ends the call, and loses the reply that says
		// what the cancel undid.
		let call = Task { [request] in
			try await self.sendComposeUp(request, progress: progress)
		}

		let reply = try await withTaskCancellationHandler {
			defer {
				finished.withLock { $0 = true }
			}

			return try await call.value
		} onCancel: {
			// Stored as it starts: the reply to the cancelled call looks for it
			canceller.withLock { task in
				task = Task {
					// Retried: the cancel can arrive before caked has registered the task
					for _ in 0..<20 where finished.withLock({ $0 }) == false {
						if (try? await self.cancelTask(id: taskID)) != nil {
							return true
						}

						try? await Task.sleep(for: .milliseconds(500))
					}

					return false
				}
			}
		}

		guard reply.success else {
			// Waited for: a quick undo can reply before the cancel call has
			if let cancel = canceller.withLock({ $0 }), await cancel.value {
				throw CakedClientError.cancelled(reply.reason)
			}

			throw Self.failure(reply.reason, fallback: String(localized: "Unable to start \(name)"))
		}
	}

	/// With its progress, or silently from a caked that predates `ComposeUp`.
	private func sendComposeUp(_ request: Caked_Caked.ComposeRequest.ComposeRequestUp, progress: @Sendable (ComposeUpEvent) -> Void) async throws -> Caked_Caked.ComposeReply.ComposeReplyUp {
		var reply: Caked_Caked.ComposeReply.ComposeReplyUp?

		do {
			for try await message in client.composeUp(request, callOptions: longCall) {
				switch message.current {
				case .step(let step):
					progress(.step(step))
				case .substep(let step):
					progress(.substep(step))
				case .progress(let fraction):
					progress(.progress(fraction))
				case .up(let up):
					reply = up
				case .none:
					break
				}
			}
		} catch let status as GRPCStatus where status.code == .unimplemented {
			return try await client.compose(.with { $0.up = request }, callOptions: longCall).compose.up
		}

		guard let reply else {
			throw CakedClientError.failed(String(localized: "The service gave no reply"))
		}

		return reply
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
