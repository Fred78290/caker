//
//  CakedConnection.swift
//  CakerMobileKit
//
//  A gRPC connection to a remote caked service.
//
import CakedProtocol
import Foundation
import GRPC
import Logging
import NIOCore
import NIOPosix
import NIOSSL

public enum CakedClientError: Error, LocalizedError, Equatable {
	/// The service answered but refused the request.
	case failed(String)
	/// The profile can't be used (missing certificate, bad PEM, ...).
	case configuration(String)
	/// The service answered with something the app doesn't expect.
	case unexpectedReply
	/// The service stopped what the app asked it to cancel: the reason says what it undid.
	case cancelled(String)

	public var errorDescription: String? {
		switch self {
		case .failed(let reason), .cancelled(let reason):
			return reason
		case .configuration(let reason):
			return reason
		case .unexpectedReply:
			return String(localized: "Unexpected reply from the caked service")
		}
	}
}

/// Value of the `authorization` header caked expects when started with `--pass-phrase`
/// (see `CakedPasswordAuthServerInterceptor`): `bearer <base64 of the password>`.
public func cakedAuthorizationHeader(password: String) -> String {
	"bearer \(Data(password.utf8).base64EncodedString())"
}

/// One connection to a caked service. Every call is async; streams end when the connection is closed.
public final class CakedConnection: @unchecked Sendable {
	/// A small event loop group shared by every connection. NIOPosix (not Network.framework) because the TLS
	/// configuration, client certificates included, is NIOSSL's, like on the Mac.
	public static let eventLoopGroup: EventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 2)

	/// Metadata key naming the VM of an `Execute` or `VncTunnel` stream (`CakedServiceClient.META_CAKEAGENT_VMNAME`).
	public static let vmNameMetadataKey = "CAKEAGENT_VMNAME"
	public static let shellUserMetadataKey = "CAKEAGENT_SHELLUSER"
	/// An `Execute` stream with this key is refused when the VM is stopped, instead of starting it.
	public static let noStartMetadataKey = "CAKEAGENT_NOSTART"

	public let profile: ServerProfile
	private let connection: ClientConnection
	let transportErrors = TransportErrorRecorder()
	private let password: String?
	public let client: Caked_ServiceAsyncClient

	/// Time limit of a unary call.
	public var callTimeout: TimeAmount = .seconds(30)

	public init(profile: ServerProfile, secrets: ServerSecrets, connectionTimeout: TimeInterval = 10) throws {
		guard profile.isValid else {
			throw CakedClientError.configuration(String(localized: "The server address is not valid"))
		}

		var configuration = ClientConnection.Configuration.default(
			target: .hostAndPort(profile.host.trimmingCharacters(in: .whitespaces), profile.port),
			eventLoopGroup: Self.eventLoopGroup
		)

		configuration.tlsConfiguration = try Self.tlsConfiguration(profile.security, secrets: secrets)
		configuration.connectionBackoff = ConnectionBackoff(
			initialBackoff: 1,
			maximumBackoff: 10,
			minimumConnectionTimeout: connectionTimeout,
			retries: .upTo(2)
		)
		configuration.connectionKeepalive = ClientConnectionKeepalive(interval: .seconds(30), timeout: .seconds(10), permitWithoutCalls: true)
		configuration.connectionIdleTimeout = .minutes(30)
		configuration.errorDelegate = transportErrors

		let password = secrets.password.flatMap { $0.isEmpty ? nil : $0 }
		var callOptions = CallOptions(timeLimit: .timeout(.seconds(30)))

		if let password {
			callOptions.customMetadata.add(name: "authorization", value: cakedAuthorizationHeader(password: password))
		}

		self.profile = profile
		self.password = password
		self.connection = ClientConnection(configuration: configuration)
		self.client = Caked_ServiceAsyncClient(channel: self.connection, defaultCallOptions: callOptions)
	}

	/// How the service's certificate is checked. caked's certificates come from its own CA and name no host, so the host
	/// name is never checked. A password connection with no imported CA can't verify anything and skips the check, as
	/// cakectl does with a password; mutual TLS never does (without a CA it falls back to the system roots).
	static func serverVerification(_ security: ServerSecurity, hasCA: Bool) -> CertificateVerification {
		security == .tls && hasCA == false ? .none : .noHostnameVerification
	}

	static func tlsConfiguration(_ security: ServerSecurity, secrets: ServerSecrets, now: Date = Date()) throws -> GRPCTLSConfiguration? {
		let trustRoots: NIOSSLTrustRoots?

		if let ca = secrets.caCertificatePEM, ca.isEmpty == false {
			do {
				trustRoots = .certificates(try NIOSSLCertificate.fromPEMBytes(Array(ca.utf8)))
			} catch {
				throw CakedClientError.configuration(String(localized: "The CA certificate is not a valid PEM certificate"))
			}
		} else {
			trustRoots = nil
		}

		let verification = serverVerification(security, hasCA: trustRoots != nil)

		switch security {
		case .plain:
			return nil

		case .tls:
			return .makeClientConfigurationBackedByNIOSSL(trustRoots: trustRoots ?? .default, certificateVerification: verification)

		case .mutualTLS:
			guard let certPEM = secrets.clientCertificatePEM, let keyPEM = secrets.clientKeyPEM, certPEM.isEmpty == false, keyPEM.isEmpty == false else {
				throw CakedClientError.configuration(String(localized: "Mutual TLS needs a client certificate and its private key"))
			}

			let chain: [NIOSSLCertificate]
			let key: NIOSSLPrivateKey

			do {
				chain = try NIOSSLCertificate.fromPEMBytes(Array(certPEM.utf8))
			} catch {
				throw CakedClientError.configuration(String(localized: "The client certificate is not a valid PEM certificate"))
			}

			do {
				key = try NIOSSLPrivateKey(bytes: Array(keyPEM.utf8), format: .pem)
			} catch {
				throw CakedClientError.configuration(String(localized: "The client key is not a valid PEM private key"))
			}

			guard chain.isEmpty == false else {
				throw CakedClientError.configuration(String(localized: "The client certificate is not a valid PEM certificate"))
			}

			// The service would refuse it anyway, with an alert that says nothing about the date: say it here.
			if let info = secrets.clientCertificateInfo(now: now) {
				switch info.state {
				case .expired:
					throw CakedClientError.configuration(String(format: String(localized: "The client certificate expired on %@. Create a new one with `caked auth create`"), info.notAfter.formatted(date: .abbreviated, time: .omitted)))
				case .notYetValid:
					throw CakedClientError.configuration(String(format: String(localized: "The client certificate is not valid before %@. Check the date of this device"), info.notBefore.formatted(date: .abbreviated, time: .shortened)))
				case .valid, .expiresSoon:
					break
				}
			}

			return .makeClientConfigurationBackedByNIOSSL(
				certificateChain: chain.map { .certificate($0) },
				privateKey: .privateKey(key),
				trustRoots: trustRoots ?? .default,
				certificateVerification: verification
			)
		}
	}

	deinit {
		_ = connection.close()
	}

	/// grpc-swift gives up for good once a connection has used its retries (a link lost for a few seconds is enough):
	/// every later call fails, and the connection has to be replaced.
	public var isShutDown: Bool {
		connection.connectivity.state == .shutdown
	}

	/// A message for an error of a call on this connection. A call that failed because the TLS handshake did says so,
	/// where gRPC alone only reports a dropped connection.
	public func describe(_ error: Error) -> String {
		if let status = error as? GRPCStatusTransformable, status.makeGRPCStatus().code == .unavailable, let tls = transportErrors.lastTLSError {
			return ErrorText.describeTLS(tls)
		}

		return ErrorText.describe(error)
	}

	public func close() async {
		try? await connection.close().get()
	}

	/// Default options, with another time limit.
	func callOptions(timeLimit: TimeLimit? = nil, metadata: [(String, String)] = []) -> CallOptions {
		var options = client.defaultCallOptions

		if let timeLimit {
			options.timeLimit = timeLimit
		} else {
			options.timeLimit = .timeout(callTimeout)
		}

		for (name, value) in metadata {
			options.customMetadata.add(name: name, value: value)
		}

		return options
	}

	// MARK: - Virtual machines

	public func listVirtualMachines() async throws -> [VirtualMachineSummary] {
		let reply = try await client.list(
			.with {
				$0.vmonly = true
				$0.includeConfig = true
			}, callOptions: callOptions())

		let list = reply.vms.list

		guard list.success else {
			throw CakedClientError.failed(list.reason.isEmpty ? String(localized: "Unable to list the virtual machines") : list.reason)
		}

		return list.infos.map(VirtualMachineSummary.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	public func details(name: String) async throws -> VirtualMachineDetails {
		let reply = try await client.info(
			.with {
				$0.name = name
				$0.includeConfig = false
			}, callOptions: callOptions())

		let status = reply.vms.status

		guard status.success, status.hasInfos else {
			throw CakedClientError.failed(status.reason.isEmpty ? String(localized: "Unable to get the details of \(name)") : status.reason)
		}

		return VirtualMachineDetails(status.infos)
	}

	/// Starts the VM. caked waits for its IP up to `waitIPTimeout` seconds, so the time limit is longer than a normal call.
	@discardableResult
	public func start(name: String, waitIPTimeout: Int32 = 120) async throws -> String? {
		let reply = try await client.start(
			.with {
				$0.name = name
				$0.waitIptimeout = waitIPTimeout
			}, callOptions: callOptions(timeLimit: .timeout(.seconds(Int64(waitIPTimeout) + 60))))

		let started = reply.vms.started

		guard started.started else {
			throw CakedClientError.failed(started.reason.isEmpty ? String(localized: "Unable to start \(name)") : started.reason)
		}

		return started.hasAddress ? started.address : nil
	}

	public func stop(name: String, force: Bool = false) async throws {
		let reply = try await client.stop(
			.with {
				$0.force = force
				$0.names = .with { $0.list = [name] }
			}, callOptions: callOptions(timeLimit: .timeout(.seconds(120))))

		let stop = reply.vms.stop

		if let object = stop.objects.first(where: { $0.name == name }), object.stopped == false {
			throw CakedClientError.failed(object.reason.isEmpty ? String(localized: "Unable to stop \(name)") : object.reason)
		}

		guard stop.success || stop.objects.contains(where: { $0.name == name && $0.stopped }) else {
			throw CakedClientError.failed(stop.reason.isEmpty ? String(localized: "Unable to stop \(name)") : stop.reason)
		}
	}

	public func suspend(name: String) async throws {
		let reply = try await client.suspend(.with { $0.names = [name] }, callOptions: callOptions(timeLimit: .timeout(.seconds(120))))
		let suspend = reply.vms.suspend

		if let object = suspend.objects.first(where: { $0.name == name }), object.suspended == false {
			throw CakedClientError.failed(object.reason.isEmpty ? String(localized: "Unable to suspend \(name)") : object.reason)
		}

		guard suspend.success || suspend.objects.contains(where: { $0.name == name && $0.suspended }) else {
			throw CakedClientError.failed(suspend.reason.isEmpty ? String(localized: "Unable to suspend \(name)") : suspend.reason)
		}
	}

	public func restart(name: String, force: Bool = false, waitIPTimeout: Int32 = 120) async throws {
		let reply = try await client.restart(
			.with {
				$0.names = [name]
				$0.force = force
				$0.waitIptimeout = waitIPTimeout
			}, callOptions: callOptions(timeLimit: .timeout(.seconds(Int64(waitIPTimeout) + 120))))

		let restart = reply.vms.restarted

		if let object = restart.objects.first(where: { $0.name == name }), object.restarted == false {
			throw CakedClientError.failed(object.reason.isEmpty ? String(localized: "Unable to restart \(name)") : object.reason)
		}

		guard restart.success || restart.objects.contains(where: { $0.name == name && $0.restarted }) else {
			throw CakedClientError.failed(restart.reason.isEmpty ? String(localized: "Unable to restart \(name)") : restart.reason)
		}
	}

	/// Installs the agent of a running VM, or updates it, like `cakectl agent install`: the service does it over SSH.
	/// `sshTimeout` is how long it waits for the guest's SSH server; the call itself lasts as long as the install.
	public func installAgent(name: String, sshTimeout: Int32 = 30) async throws {
		let reply = try await client.installAgent(
			.with {
				$0.name = name
				$0.timeout = sshTimeout
			}, callOptions: callOptions(timeLimit: .timeout(.seconds(600))))
		let agent = reply.vms.installedAgent

		guard agent.installed else {
			throw CakedClientError.failed(agent.reason.isEmpty ? String(localized: "Unable to update the agent of \(name)") : agent.reason)
		}
	}

	public func delete(name: String) async throws {
		let reply = try await client.delete(.with { $0.names = .with { $0.list = [name] } }, callOptions: callOptions(timeLimit: .timeout(.seconds(120))))
		let delete = reply.vms.delete

		if let object = delete.objects.first(where: { $0.name == name }), object.deleted == false {
			throw CakedClientError.failed(object.reason.isEmpty ? String(localized: "Unable to delete \(name)") : object.reason)
		}

		guard delete.success || delete.objects.contains(where: { $0.name == name && $0.deleted }) else {
			throw CakedClientError.failed(delete.reason.isEmpty ? String(localized: "Unable to delete \(name)") : delete.reason)
		}
	}

	// MARK: - Networks and tasks

	public func networks() async throws -> [NetworkSummary] {
		let reply = try await client.networks(.with { $0.command = .infos }, callOptions: callOptions())
		let list = reply.networks.list

		guard list.success else {
			throw CakedClientError.failed(list.reason.isEmpty ? String(localized: "Unable to list the networks") : list.reason)
		}

		return list.networks.map(NetworkSummary.init)
	}

	public func tasks() async throws -> [TaskSummary] {
		let reply = try await client.listTasks(Caked_Empty(), callOptions: callOptions())

		return reply.tasks.list.tasks.map { TaskSummary(id: $0.id, title: $0.title) }
	}

	public func cancelTask(id: String) async throws {
		let reply = try await client.cancelTask(.with { $0.id = id }, callOptions: callOptions())
		let cancelled = reply.tasks.cancelled

		guard cancelled.success else {
			throw CakedClientError.failed(cancelled.reason.isEmpty ? String(localized: "Unable to cancel the task") : cancelled.reason)
		}
	}

	// MARK: - Live status

	/// The service's GrandCentralDispatcher stream: every VM status change, screenshot and usage sample, as they happen.
	/// It ends when the connection drops or the task reading it is cancelled.
	public func events() -> AsyncThrowingStream<VirtualMachineEvent, Error> {
		let stream = client.grandCentralDispatcher(Caked_Empty(), callOptions: callOptions(timeLimit: TimeLimit.none))

		return AsyncThrowingStream { continuation in
			let task = Task {
				do {
					for try await reply in stream {
						for status in reply.status.statuses {
							continuation.yield(VirtualMachineEvent(status))
						}
					}

					continuation.finish()
				} catch {
					continuation.finish(throwing: error)
				}
			}

			continuation.onTermination = { _ in
				task.cancel()
			}
		}
	}

	// MARK: - VNC

	/// The VM's VNC password and display size. Fails when the VM has no VNC server: it isn't running, or isn't run by
	/// this service.
	public func vncEndpoint(name: String) async throws -> VNCEndpoint {
		let reply = try await client.vncInfos(.with { $0.name = name }, callOptions: callOptions())

		guard let endpoint = VNCEndpoint(reply) else {
			throw CakedClientError.failed(String(localized: "\(name) has no VNC server: it isn't running, or it wasn't started by this caked service"))
		}

		return endpoint
	}

	/// A loopback listener that carries VNC connections to the VM through the service (`VncTunnel`). Call `start()`,
	/// then connect a VNC client to 127.0.0.1 and `port`; `stop()` when done.
	public func vncRelay(name: String) -> VNCRelay {
		let nioClient = Caked_ServiceNIOClient(channel: connection, defaultCallOptions: client.defaultCallOptions)

		return VNCRelay(client: nioClient, callOptions: callOptions(timeLimit: TimeLimit.none, metadata: [(Self.vmNameMetadataKey, name)]), group: Self.eventLoopGroup)
	}

	// MARK: - Shell

	/// Opens an interactive shell in the VM through its agent (the `Execute` stream, as `cakectl sh`).
	public func openShell(name: String, user: String? = nil, rows: Int, cols: Int, startIfStopped: Bool = true) -> ShellSession {
		var metadata = [(Self.vmNameMetadataKey, name)]

		if startIfStopped == false {
			metadata.append((Self.noStartMetadataKey, "true"))
		}

		if let user, user.isEmpty == false {
			metadata.append((Self.shellUserMetadataKey, user))
		}

		let call = client.makeExecuteCall(callOptions: callOptions(timeLimit: TimeLimit.none, metadata: metadata))

		return ShellSession(call: call, rows: rows, cols: cols)
	}
}

/// Keeps the last TLS error of a connection (gRPC reports the call failure, not why the connection failed).
final class TransportErrorRecorder: ClientErrorDelegate, @unchecked Sendable {
	private let lock = NSLock()
	private var tlsError: Error?

	var lastTLSError: Error? {
		lock.withLock { tlsError }
	}

	func didCatchError(_ error: Error, logger: Logger, file: StaticString, line: Int) {
		if error is NIOSSLError || error is BoringSSLError {
			lock.withLock { tlsError = error }
		}
	}
}

/// A short message for an error of a call, for the user.
public enum ErrorText {
	public static func describeTLS(_ error: Error) -> String {
		let text = String(describing: error)

		// The service sent a TLS alert: it is the service that refused us. Seen against a real service (TLS 1.3, the client
		// finishes its handshake first, so this shows up on the first call): a certificate deleted with `caked auth delete`
		// or from another CA gives CERTIFICATE_UNKNOWN, none at all gives CERTIFICATE_REQUIRED.
		if text.contains("ALERT_CERTIFICATE_REQUIRED") {
			return String(localized: "The service requires a client certificate. Choose TLS + client certificate and import one made with `caked auth create`")
		}

		if text.contains("ALERT_CERTIFICATE_UNKNOWN") || text.contains("ALERT_BAD_CERTIFICATE") || text.contains("ALERT_UNKNOWN_CA") || text.contains("ALERT_CERTIFICATE_EXPIRED") || text.contains("ALERT_CERTIFICATE_REVOKED") || text.contains("ALERT_UNSUPPORTED_CERTIFICATE") {
			return String(localized: "The service refused this client certificate: it was deleted or has expired, or another CA issued it. Create a new one with `caked auth create`")
		}

		// This side could not verify the service's certificate against the CA that was imported.
		if text.contains("CERTIFICATE_VERIFY_FAILED") {
			return String(localized: "The TLS handshake failed: the service's certificate was not issued by the CA imported here")
		}

		if text.contains("certificate") {
			return String(localized: "The TLS handshake failed: the certificates don't match (wrong CA, or a client certificate the service doesn't accept)")
		}

		if text.contains("WRONG_VERSION_NUMBER") || text.contains("unexpectedEOF") {
			return String(localized: "The TLS handshake failed: the service may not use TLS")
		}

		return String(localized: "The TLS handshake failed")
	}

	public static func describe(_ error: Error) -> String {
		if let status = error as? GRPCStatusTransformable {
			let status = status.makeGRPCStatus()

			switch status.code {
			case .unauthenticated:
				return String(localized: "The password was refused")
			case .unavailable:
				if let message = status.message, message.isEmpty == false {
					return String(localized: "The service can't be reached: \(message)")
				}

				return String(localized: "The service can't be reached")
			case .deadlineExceeded:
				return String(localized: "The service did not answer in time")
			case .unimplemented:
				return String(localized: "This caked service is too old for this request")
			default:
				if let message = status.message, message.isEmpty == false {
					return message
				}

				return String(describing: status.code)
			}
		}

		if let error = error as? LocalizedError, let description = error.errorDescription {
			return description
		}

		return String(describing: error)
	}
}
