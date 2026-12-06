import CakeAgentLib
import Cocoa
//
//  ServiceHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 20/11/2025.
//
import Foundation
import GRPC
import GRPCLib
import NIO
import NIOSSL
import NIOTLS
import ServiceManagement

public struct ServiceHandler {
	// Keep a strong reference to the Bonjour service so it remains published
	private static var bonjourService: Set<NetService> = []
	private static var bonjourDeletegate: ServiceHandlerBonjourDelegate?

	public static var launchdAgentName: String {
		#if USE_SMAPPSERVICE
			return "com.aldunelabs.caker.caked"
		#else
			return Utils.cakerSignature
		#endif
	}

	class ServiceHandlerBonjourDelegate: NSObject, NetServiceDelegate {
		func netServiceWillPublish(_ sender: NetService) {
			Logger("ServiceHandler").debug("Attempting to publish Bonjour service '\(sender.name)' on port \(sender.port) with type '\(sender.type)'")
		}

		func netServiceDidPublish(_ sender: NetService) {
			Logger("ServiceHandler").debug("Successfully published Bonjour service '\(sender.name)' on port \(sender.port) with type '\(sender.type)'")
		}

		func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
			Logger("ServiceHandler").error("Failed to publish Bonjour service '\(sender.name)' with type '\(sender.type)'. Error: \(errorDict)")
		}

		func netServiceDidStop(_ sender: NetService) {
			Logger("ServiceHandler").info("Stopped Bonjour service '\(sender.name)' with type '\(sender.type)'")
		}

	}

	private static func publishBonjourService(name: String, type: String, domain: String = "local.", port: Int32, txt: [String: String] = [:]) {
		let service = NetService(domain: domain, type: type, name: name, port: port)

		if txt.isEmpty == false {
			let dict = txt.reduce(into: [String: Data]()) { acc, pair in
				acc[pair.key] = pair.value.data(using: .utf8)
			}
			service.setTXTRecord(NetService.data(fromTXTRecord: dict))
		}

		if bonjourDeletegate == nil {
			bonjourDeletegate = ServiceHandlerBonjourDelegate()
		}

		service.delegate = bonjourDeletegate!
		service.publish()

		self.bonjourService.insert(service)
	}

	struct LaunchAgent: Codable {
		let label: String
		let associatedBundleIdentifiers: String
		let programArguments: [String]
		let keepAlive: [String: Bool]
		let runAtLoad: Bool
		let abandonProcessGroup: Bool
		let softResourceLimits: [String: Int]
		let environmentVariables: [String: String]
		let standardErrorPath: String
		let standardOutPath: String
		let processType: String

		enum CodingKeys: String, CodingKey {
			case label = "Label"
			case associatedBundleIdentifiers = "AssociatedBundleIdentifiers"
			case programArguments = "ProgramArguments"
			case keepAlive = "KeepAlive"
			case runAtLoad = "RunAtLoad"
			case abandonProcessGroup = "AbandonProcessGroup"
			case softResourceLimits = "SoftResourceLimits"
			case environmentVariables = "EnvironmentVariables"
			case standardErrorPath = "StandardErrorPath"
			case standardOutPath = "StandardOutPath"
			case processType = "ProcessType"
		}

		func write(to: URL) throws {
			let encoder = PropertyListEncoder()
			encoder.outputFormat = .xml

			let data = try encoder.encode(self)
			try data.write(to: to)
		}
	}

	public static func findMe() throws -> String {
		if let caked = Bundle.main.executablePath, caked.hasSuffix(Home.cakedCommandName) {
			return caked
		}

		guard let url = URL.binary(Home.cakedCommandName) else {
			return try Shell.execute(to: "command", arguments: ["-v", Home.cakedCommandName])
		}

		return url.path(percentEncoded: false)
	}

	/// True when `caCert` holds exactly caked's own CA certificate(s): the file itself or a byte-identical
	/// copy elsewhere. The CA is identified by what it is, not by where the file is, so a copy can't
	/// silently turn registry-based revocation off.
	static func isOwnCA(caCert: String, certificates: CertificatesLocation) -> Bool {
		func derBytes(_ path: String) -> Set<[UInt8]>? {
			guard let parsed = try? NIOSSLCertificate.fromPEMFile(path) else {
				return nil
			}

			let der = parsed.compactMap { try? $0.toDERBytes() }

			return der.isEmpty || der.count != parsed.count ? nil : Set(der)
		}

		guard let own = derBytes(certificates.caCertURL.path(percentEncoded: false)), let given = derBytes(caCert) else {
			return false
		}

		return own == given
	}

	/// With caked's own CA, only its own client certificate and the ones issued by `auth create` (and
	/// not deleted or expired) are accepted. With another CA, any certificate it signed is accepted, as before.
	static func clientCertificateVerification(caCert: String, runMode: Utils.RunMode) throws -> NIOSSLCustomVerificationCallback? {
		try Self.clientCertificateVerifier(caCert: caCert, runMode: runMode)?.callback
	}

	/// The verifier behind `clientCertificateVerification`, `nil` when `caCert` is not caked's own CA.
	public static func clientCertificateVerifier(caCert: String, runMode: Utils.RunMode) throws -> ClientCertificateVerifier? {
		let certificates = try CertificatesLocation.getCertificats(runMode: runMode)

		// The CA comparison and the verifier's anchors are read under the lock regeneration takes, so a
		// regenerated CA can't land between them (the verifier would trust a CA that was just replaced).
		return try certificates.withClientsLock {
			guard Self.isOwnCA(caCert: caCert, certificates: certificates) else {
				return nil
			}

			return try ClientCertificateVerifier(store: ClientCertificateStore(certificates: certificates))
		}
	}

	/// Adds a `ClientCertificateTracker` after the TLS handler of every accepted connection. With caked's own CA (`verifier`) it
	/// also closes a connection whose certificate is deleted or expires while it is open.
	static func trackClientCertificates(_ verifier: ClientCertificateVerifier?) -> (Channel) -> EventLoopFuture<Void> {
		let store = verifier?.store

		return { channel in
			channel.eventLoop.makeCompletedFuture {
				let sync = channel.pipeline.syncOperations
				let ssl = try sync.handler(type: NIOSSLServerHandler.self)

				try sync.addHandler(ClientCertificateTracker(store: store), position: .after(ssl))
			}
		}
	}

	public static func createServer(
		eventLoopGroup: EventLoopGroup,
		runMode: Utils.RunMode,
		listeningAddress: URL?,
		serviceProviders: [CallHandlerProvider],
		password: String?,
		caCert: String?,
		tlsCert: String?,
		tlsKey: String?
	) throws -> EventLoopFuture<Server> {
		if let listeningAddress = listeningAddress {
			let target: ConnectionTarget
			var listeningPort = 0

			if listeningAddress.isFileURL || listeningAddress.scheme == "unix" {
				try listeningAddress.deleteIfFileExists()
				target = ConnectionTarget.unixDomainSocket(listeningAddress.path(percentEncoded: false))
			} else if listeningAddress.scheme == "tcp" {
				let listeningHost = listeningAddress.host ?? "127.0.0.1"

				listeningPort = listeningAddress.port ?? Caked.defaultServicePort

				if listeningPort == 0 {
					listeningPort = try Utilities.findFreePort(listeningHost)
				}

				target = ConnectionTarget.hostAndPort(listeningHost, listeningPort)
				// TCP target selected; we'll publish via Bonjour after server starts.
			} else {
				throw ServiceError(String(localized: "unsupported listening address scheme: \(String(describing: listeningAddress.scheme))"))
			}

			var serverConfiguration = Server.Configuration.default(
				target: target,
				eventLoopGroup: eventLoopGroup,
				serviceProviders: serviceProviders)

			if let tlsCert = tlsCert, let tlsKey = tlsKey {
				if password == nil {
					guard let caCert = caCert else {
						throw ServiceError(String(localized: "a CA certificate is required when TLS is enabled without a password"))
					}
					let verifier = try Self.clientCertificateVerifier(caCert: caCert, runMode: runMode)

					serverConfiguration.tlsConfiguration = try GRPCTLSConfiguration.makeServerConfiguration(
						caCert: caCert, tlsKey: tlsKey, tlsCert: tlsCert, certificateVerification: .noHostnameVerification,
						customVerificationCallback: verifier?.callback)

					if let verifier {
						serverConfiguration.debugChannelInitializer = Self.trackClientCertificates(verifier)
					}
				} else if let caCert = caCert {
					// A password and a CA: both ways in. A client certificate is asked for but not required, and if one is
					// presented it must be valid (the handshake fails otherwise, so a deleted certificate gets a clear
					// refusal rather than a password prompt). A connection that presented one is remembered so that its calls
					// skip the password check; every other connection must send the password.
					let verifier = try Self.clientCertificateVerifier(caCert: caCert, runMode: runMode)

					serverConfiguration.tlsConfiguration = try GRPCTLSConfiguration.makeServerConfiguration(
						caCert: caCert, tlsKey: tlsKey, tlsCert: tlsCert, certificateVerification: .optionalVerification,
						customVerificationCallback: verifier?.callback)
					serverConfiguration.debugChannelInitializer = Self.trackClientCertificates(verifier)
				} else {
					serverConfiguration.tlsConfiguration = try GRPCTLSConfiguration.makeServerConfiguration(caCert: nil, tlsKey: tlsKey, tlsCert: tlsCert, certificateVerification: .none)
				}
			}

			let serverFuture = Server.start(configuration: serverConfiguration)

			// If using TCP, publish a Bonjour service once the server has started and bound to a port
			if listeningAddress.scheme == "tcp" {
				return serverFuture.flatMap { server in
					// Try to read the bound port from the server's channel
					let boundPort: Int32 = Int32(listeningPort)

					// Service type must be of the form _name._tcp.
					let serviceType = "_caked._tcp."

					let txt: [String: String] = [
						"host": listeningAddress.host ?? "localhost",
						"tls": serverConfiguration.tlsConfiguration != nil ? "true" : "false",
						"secure": (password ?? "").isEmpty ? "false" : "true",
						// Whether a client certificate can be used: TLS with a CA (certificate required without a password, optional with one).
						"clientcert": serverConfiguration.tlsConfiguration != nil && caCert != nil ? "true" : "false",
					]

					Logger("ServiceHandler").info("Publishing Bonjour service on port \(boundPort) with type '\(serviceType)'")

					Self.publishBonjourService(name: "", type: serviceType, port: boundPort, txt: txt)

					return serverFuture
				}
			}

			return serverFuture
		}

		throw ServiceError(String(localized: "connection address must be specified"))
	}

	#if !USE_SMAPPSERVICE
		private static func installAgent(arguments: [String], runMode: Utils.RunMode) throws {
			let home = try Home(runMode: runMode)
			let outputLog: String = Utils.getOutputLog(runMode: runMode)
			var caked = [try Self.findMe()]

			caked.append(contentsOf: arguments)

			let agent = LaunchAgent(
				label: ServiceHandler.launchdAgentName,
				associatedBundleIdentifiers: ServiceHandler.launchdAgentName,
				programArguments: caked,
				keepAlive: [
					"SuccessfulExit": false
				],
				runAtLoad: true,
				abandonProcessGroup: true,
				softResourceLimits: [
					"NumberOfFiles": 4096
				],
				environmentVariables: [
					"PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin/:/sbin",
					"CAKE_HOME": home.cakeHomeDirectory.path(percentEncoded: false),
				],
				standardErrorPath: outputLog,
				standardOutPath: outputLog,
				processType: "Background")

			let agentURL = self.agentLaunchURL(runMode: runMode)

			Logger("ServiceHandler").info("Install agent to: \(agentURL.hiddenPasswordURL.absoluteString)")

			try agent.write(to: agentURL)

			LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
		}

		public static func installAgent(insecure: Bool = false, tcp: Bool = true, rest: Bool = true, password: String?, mode: VMRunServiceMode = VMRunServiceMode.default, runMode: Utils.RunMode) throws {
			var arguments: [String] = [
				"service",
				"listen",
				"--log-level=\(Logger.Level().description)",
			]

			if tcp {
				arguments.append("--tcp")
			}

			if rest {
				arguments.append("--rest")
			}

			arguments.append("--\(mode.rawValue)")

			if runMode == .system {
				arguments.append("--system")
			}

			if insecure {
				arguments.append("--disable-tls")
			}

			CakedKeyConfig.passphrase.set(password)

			try Self.installAgent(arguments: arguments, runMode: runMode)
		}

		public static func installAgent(listenAddress: [String], insecure: Bool, rest: Bool, password: String?, caCert: String?, tlsCert: String?, tlsKey: String?, mode: VMRunServiceMode = VMRunServiceMode.default, runMode: Utils.RunMode) throws {
			var arguments: [String] = [
				"service",
				"listen",
				"--log-level=\(Logger.Level().description)",
			]

			listenAddress.forEach {
				arguments.append("--address=\($0)")
			}

			arguments.append("--\(mode.rawValue)")

			if rest {
				arguments.append("--rest")
			}

			if runMode == .system {
				arguments.append("--system")
			}

			if insecure {
				arguments.append("--disable-tls")
			} else if let caCert, let tlsKey, let tlsCert  {
				arguments.append("--ca-cert=\(caCert)")
				arguments.append("--tls-key=\(tlsKey)")
				arguments.append("--tls-cert=\(tlsCert)")
			}

			CakedKeyConfig.passphrase.set(password)

			try Self.installAgent(arguments: arguments, runMode: runMode)
		}

		public static func agentLaunchURL(runMode: Utils.RunMode) -> URL {
			let url: URL

			if runMode == .system {
				url = URL(fileURLWithPath: "/Library/LaunchDaemons/\(ServiceHandler.launchdAgentName).plist")
			} else {
				url = URL(fileURLWithPath: "\(NSHomeDirectory())/Library/LaunchAgents/\(ServiceHandler.launchdAgentName).plist")
			}

			let parentDirectory = url.deletingLastPathComponent()
			let fm = FileManager.default

			if !fm.fileExists(atPath: parentDirectory.path(percentEncoded: false)) {
				try? fm.createDirectory(at: parentDirectory, withIntermediateDirectories: true, attributes: nil)
			}

			return url
		}

		public static func uninstallAgent(runMode: Utils.RunMode) throws {
			if self.isAgentRunning(runMode: runMode).running {
				try self.stopAgent(runMode: runMode)
			}

			try self.agentLaunchURL(runMode: runMode).delete()
		}
	#endif

	public static func launchAgent(runMode: Utils.RunMode) throws {
		// Determine launchctl domain and commands
		let domain: String
		switch runMode {
		case .system:
			domain = "system"
		default:
			domain = "gui/\(getuid())"
		}

		#if USE_SMAPPSERVICE
			// 2) enable the service
			_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["enable", "\(domain)/\(ServiceHandler.launchdAgentName)"])

			// 3) kickstart (start immediately)
			_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["kickstart", "-k", "\(domain)/\(ServiceHandler.launchdAgentName)"])
		#else
			let plistURL = self.agentLaunchURL(runMode: runMode)

			guard (try? plistURL.exists()) == true else {
				throw ServiceError(String(localized: "agent not installed: missing plist at \(plistURL.path(percentEncoded: false))"))
			}

			// Use modern launchctl where possible
			// 1) bootstrap the plist
			do {
				_ = try Shell.execute(to: "/bin/launchctl", arguments: ["bootstrap", domain, plistURL.path(percentEncoded: false)])
			} catch {
				// If already bootstrapped or on older systems, try load as a fallback
				_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["load", plistURL.path(percentEncoded: false)])
			}

			// 2) enable the service
			_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["enable", "\(domain)/\(ServiceHandler.launchdAgentName)"])

			// 3) kickstart (start immediately)
			_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["kickstart", "-k", "\(domain)/\(ServiceHandler.launchdAgentName)"])
		#endif
	}

	public static func stopAgent(runMode: Utils.RunMode) throws {
		// Determine launchctl domain and service label
		let domain: String
		switch runMode {
		case .system:
			domain = "system"
		default:
			domain = "gui/\(getuid())"
		}

		let service = "\(domain)/\(ServiceHandler.launchdAgentName)"

		// Try to stop and remove the service from the bootstrap namespace
		do {
			_ = try Shell.execute(to: "/bin/launchctl", arguments: ["bootout", service])
		} catch {
			#if !USE_SMAPPSERVICE
				// Fallback for older systems: unload the plist if present
				let plistURL = self.agentLaunchURL(runMode: runMode)
				_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["unload", plistURL.path(percentEncoded: false)])
			#endif
		}

		// Best-effort disable so it doesn't auto-restart until explicitly launched again
		_ = try? Shell.execute(to: "/bin/launchctl", arguments: ["disable", service])
	}

	// In USE_SMAPPSERVICE builds the runMode parameter is unused; SMAppService status
	// covers all registration states including .requiresApproval.
	public static func isAgentInstalled(runMode: Utils.RunMode) -> Bool {
		let domain: String
		switch runMode {
		case .system:
			domain = "system"
		default:
			domain = "gui/\(getuid())"
		}

		return (try? Shell.execute(to: "/bin/launchctl", arguments: ["print", "\(domain)/\(launchdAgentName)"])) != nil
	}

	public static var isAgentInstalled: Bool {
		#if USE_SMAPPSERVICE
			return isAgentInstalled(runMode: .user)
		#else
			for runMode in [Utils.RunMode.system, .user] {
				if isAgentInstalled(runMode: runMode) {
					return true
				}
			}

			return false
		#endif
	}

	public static func stopAgentRunning(runMode: Utils.RunMode) throws {
		let home = try Home(runMode: runMode, createItIfNotExists: false)

		guard home.agentPID.isPIDRunning().running else {
			throw ServiceError(String(localized: "Caked service is not running"))
		}

		if Bundle.isApplicationSandboxed {
			try ServiceHandler.createCakedServiceClient(runMode: runMode).stopService()
		} else if home.agentPID.killPID(SIGINT) != 0 {
			throw ServiceError(String(localized: "Failed to stop caked service \(errno)"))
		}
	}

	private static var cachedAgentPID: [Utils.RunMode: Int32] = [:]

	public static func isAgentRunning(runMode: Utils.RunMode) -> (running: Bool, agentURL: URL?, pid: Int32?) {
		if let home = try? Home(runMode: runMode, createItIfNotExists: false) {
			let run = home.agentPID.isPIDRunning([Home.cakedCommandName])

			if run.running {
				if cachedAgentPID[runMode] == nil || cachedAgentPID[runMode] == -1 {
					cachedAgentPID[runMode] = run.pid
				}

				return (true, home.agentPID, run.pid)
			}

			if let cached = cachedAgentPID[runMode] {
				if cached != -1 {
					if let running = try? processExist(pid_t(cached)), running.running {
						return (true, home.agentPID, cached)
					}

					cachedAgentPID.removeValue(forKey: runMode)
				}

				return (false, nil, nil)
			}

			let domain: String

			switch runMode {
			case .system:
				domain = "system"
			default:
				domain = "gui/\(getuid())"
			}

			guard let output = try? Shell.execute(to: "/bin/launchctl", arguments: ["print", "\(domain)/\(launchdAgentName)"]) else {
				cachedAgentPID[runMode] = -1

				return (false, nil, nil)
			}

			for line in output.components(separatedBy: "\n") {
				let parts = line.components(separatedBy: "=")
				if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces) == "pid" {
					if let pid = Int32(parts[1].trimmingCharacters(in: .whitespaces)) {
						cachedAgentPID[runMode] = pid
						return (true, home.agentPID, pid)
					}
				}
			}
		}

		return (false, nil, nil)
	}

	public static var isAgentRunning: (running: Bool, agentURL: URL?, pid: Int32?) {
		for runMode in [Utils.RunMode.system, .user] {
			let run = self.isAgentRunning(runMode: runMode)

			if run.running {
				return run
			}
		}

		return (false, nil, nil)
	}

	public static var runningMode: Utils.RunMode {
		for runMode in [Utils.RunMode.system, .user] {
			if self.isAgentRunning(runMode: runMode).running {
				return runMode
			}
		}

		return .app
	}

	public static var serviceClient: CakedServiceClient? {
		for runMode in [Utils.RunMode.system, .user] {
			if let client = try? self.createCakedServiceClient(tls: true, runMode: runMode) {
				return client
			}
		}

		return nil
	}

	public static func createCakedServiceClient(vmURL: URL, connectionTimeout: Int64 = 5, retries: ConnectionBackoff.Retries = .upTo(1), runMode: Utils.RunMode) throws -> CakedServiceClient {
		guard var components = URLComponents(url: vmURL, resolvingAgainstBaseURL: false) else {
			throw ServiceError(String(localized: "Wrong listen address"))
		}

		if components.path.isEmpty {
			return try self.createCakedServiceClient(listenAddress: nil, password: nil, tls: true, runMode: runMode)
		} else {
			components.path = ""
			components.scheme = components.scheme == VMLocation.scheme ? "http" : "https"

			return try self.createCakedServiceClient(serviceURL: components.url!, runMode: runMode)
		}
	}

	public static func createCakedServiceClient(listenAddress: String? = nil, password: String? = nil, tls: Bool = true, connectionTimeout: Int64 = 5, retries: ConnectionBackoff.Retries = .upTo(1), runMode: Utils.RunMode) throws -> CakedServiceClient
	{
		let serviceURL: URL

		if let listenAddress {
			guard let u = URL(string: listenAddress) else {
				throw ServiceError(String(localized: "Wrong listen address"))
			}

			guard Caked.supportedSchemes.contains(u.scheme) || u.isFileURL else {
				throw ServiceError(String(localized: "unsupported listening address scheme: \(listenAddress)"))
			}

			serviceURL = u
		} else {
			guard isAgentRunning(runMode: runMode).running else {
				throw ServiceError(String(localized: "Caked service is not running"))
			}

			serviceURL = try URL(string: Utils.getDefaultServerAddress(runMode: runMode))!
		}

		return try Self.createCakedServiceClient(serviceURL: serviceURL, runMode: runMode)
	}

	public static func createCakedServiceClient(serviceURL: URL, connectionTimeout: Int64 = 5, retries: ConnectionBackoff.Retries = .upTo(1), runMode: Utils.RunMode) throws -> CakedServiceClient {
		var caCert: String? = nil
		var tlsCert: String? = nil
		var tlsKey: String? = nil

		if serviceURL.scheme == "unix" || serviceURL.scheme == "https" || serviceURL.scheme == "tcps" {
			// The certificate saved for this very service wins over the one of this Mac's own certs folder.
			let certs = try RemoteServerCredentials.location(for: serviceURL, runMode: runMode) ?? ClientCertificatesLocation.getCertificats(runMode: runMode)

			if certs.exists() {
				caCert = certs.caCertURL.path(percentEncoded: false)
				tlsCert = certs.clientCertURL.path(percentEncoded: false)
				tlsKey = certs.clientKeyURL.path(percentEncoded: false)
			}
		}

		return try Caked.createClient(
			on: Utilities.group.next(),
			listeningAddress: serviceURL,
			connectionTimeout: connectionTimeout,
			retries: retries,
			caCert: caCert,
			tlsCert: tlsCert,
			tlsKey: tlsKey)
	}
}

/// The connections that presented a valid client certificate when the service also accepts a password. A call on one of them
/// is authenticated by the TLS handshake, so the password check is skipped for it.
public final class ClientCertificateConnections: @unchecked Sendable {
	public static let shared = ClientCertificateConnections()

	private let lock = NSLock()
	private var peers = Set<String>()

	/// Whether the call comes from a connection that authenticated with a client certificate. The peer address (address and
	/// port) identifies the connection for as long as it is open, and the tracker forgets it when it closes.
	public func contains(_ address: SocketAddress?) -> Bool {
		guard let address else {
			return false
		}

		return self.lock.withLock { self.peers.contains(address.description) }
	}

	func insert(_ address: SocketAddress) {
		_ = self.lock.withLock { self.peers.insert(address.description) }
	}

	func remove(_ address: SocketAddress) {
		_ = self.lock.withLock { self.peers.remove(address.description) }
	}
}

/// Added after the TLS handler of each accepted connection: once the handshake is done it records the connection when the peer
/// presented a certificate. Only a validated one can get that far (a certificate that fails verification fails the handshake).
final class ClientCertificateTracker: ChannelInboundHandler, RemovableChannelHandler {
	typealias InboundIn = NIOAny

	/// How often a connection's certificate is checked against the registry. A deleted certificate stops working within this delay.
	static let revocationCheckInterval = TimeAmount.seconds(2)

	private let store: ClientCertificateStore?
	private var peer: SocketAddress?
	private var watch: RepeatedTask?

	init(store: ClientCertificateStore?) {
		self.store = store
	}

	func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
		if case .handshakeCompleted = event as? TLSUserEvent, let remote = context.channel.remoteAddress {
			if let ssl = try? context.pipeline.syncOperations.handler(type: NIOSSLServerHandler.self), let certificate = ssl.peerCertificate {
				self.peer = remote
				ClientCertificateConnections.shared.insert(remote)

				if let store = self.store, let der = try? certificate.toDERBytes() {
					self.watchRevocation(context: context, store: store, fingerprint: ClientCertificateStore.fingerprint(der: der))
				}
			}
		}

		context.fireUserInboundEventTriggered(event)
	}

	/// The certificate was checked once, during the handshake. A connection can outlive it (`caked auth delete`, expiry), so look
	/// again from time to time and close the connection the moment the registry no longer accepts the certificate.
	private func watchRevocation(context: ChannelHandlerContext, store: ClientCertificateStore, fingerprint: String) {
		let channel = context.channel

		self.watch = context.eventLoop.scheduleRepeatedTask(initialDelay: Self.revocationCheckInterval, delay: Self.revocationCheckInterval) { task in
			// Reading the registry is file I/O: keep it off the event loop.
			DispatchQueue.global(qos: .utility).async {
				guard store.isAuthorized(fingerprint: fingerprint) == false else {
					return
				}

				Logger("ClientCertificateTracker").warn("Closing a gRPC connection whose client certificate was deleted or has expired")
				task.cancel()
				channel.close(promise: nil)
			}
		}
	}

	func channelInactive(context: ChannelHandlerContext) {
		self.forget()
		context.fireChannelInactive()
	}

	func handlerRemoved(context: ChannelHandlerContext) {
		self.forget()
	}

	private func forget() {
		self.watch?.cancel()
		self.watch = nil

		if let peer = self.peer {
			ClientCertificateConnections.shared.remove(peer)
			self.peer = nil
		}
	}
}
