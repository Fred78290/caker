import CakeAgentLib
import Foundation
@preconcurrency import GRPC
import GRPCLib
import Logging
import NIOCore
import NIOSSL

/// Tells whether the agent of a running VM refuses this host's credentials, before a shell or a command waits for it.
/// A refused certificate ends the TLS connection, which looks to gRPC like an agent that isn't up yet: a call without a
/// deadline then reconnects for ever. Only the connection's own error tells them apart.
public enum AgentAuthentication {
	/// Keeps the errors of the probe's connection.
	private final class Errors: ClientErrorDelegate, @unchecked Sendable {
		private let lock = NSLock()
		private var caught: [Error] = []

		var all: [Error] {
			lock.withLock { caught }
		}

		func didCatchError(_ error: Error, logger: Logging.Logger, file: StaticString, line: Int) {
			lock.withLock { caught.append(error) }
		}
	}

	/// This host refusing the guest's certificate, or the alerts the guest sends about the host's one.
	private static let refusals = ["CERTIFICATE_VERIFY_FAILED", "ALERT_UNKNOWN_CA", "ALERT_BAD_CERTIFICATE", "ALERT_CERTIFICATE_", "ALERT_DECRYPT_ERROR"]

	static func failureReason(name: String) -> String {
		String(format: String(localized: "Authentication with the agent of VM %@ failed. Reinstall it with: cakectl agent install %@"), name, name)
	}

	/// Whether the agent of the VM, or this host, refuses the other's credentials. Blocks: not for an event loop.
	public static func isRefused(location: VMLocation, runMode: Utils.RunMode) -> Bool {
		(try? self.probe(location: location, runMode: runMode, timeout: 3).wait()) ?? false
	}

	/// Throws when the agent, or this host, refuses the other's credentials. Anything else returns: an agent that is not
	/// listening yet is what the caller already waits for.
	public static func check(location: VMLocation, runMode: Utils.RunMode, timeout: Int64 = 3) async throws {
		if try await self.probe(location: location, runMode: runMode, timeout: timeout).get() {
			throw ServiceError(self.failureReason(name: location.name))
		}
	}

	static func check(name: String, listeningAddress: URL, caCert: String, tlsCert: String, tlsKey: String, magicKey: String?, pinnedCA: String?, timeout: Int64 = 3) async throws {  // swiftlint:disable:this function_parameter_count
		if try await self.probe(listeningAddress: listeningAddress, caCert: caCert, tlsCert: tlsCert, tlsKey: tlsKey, magicKey: magicKey, pinnedCA: pinnedCA, timeout: timeout).get() {
			throw ServiceError(self.failureReason(name: name))
		}
	}

	private static func probe(location: VMLocation, runMode: Utils.RunMode, timeout: Int64) throws -> EventLoopFuture<Bool> {
		let certificates = try CertificatesLocation.createAgentCertificats(runMode: runMode)
		let agent = CakeConfig.agentCredentials(directory: location.rootURL)

		return try self.probe(
			listeningAddress: location.agentURL,
			caCert: certificates.caCertURL.path(percentEncoded: false),
			tlsCert: certificates.clientCertURL.path(percentEncoded: false),
			tlsKey: certificates.clientKeyURL.path(percentEncoded: false),
			magicKey: agent?.magicKey,
			pinnedCA: agent?.ca,
			timeout: timeout)
	}

	// The TLS settings are those of `CakeAgentHelper.createClient`, which gives no way to see a connection's errors.
	private static func probe(listeningAddress: URL, caCert: String, tlsCert: String, tlsKey: String, magicKey: String?, pinnedCA: String?, timeout: Int64) throws -> EventLoopFuture<Bool> {  // swiftlint:disable:this function_parameter_count
		let errors = Errors()
		let target: ConnectionTarget =
			listeningAddress.scheme == "tcp"
			? .hostAndPort(listeningAddress.host ?? "127.0.0.1", listeningAddress.port ?? 5000)
			: .unixDomainSocket(listeningAddress.path(percentEncoded: false))
		var configuration = ClientConnection.Configuration.default(target: target, eventLoopGroup: Utilities.group.next())
		let trustRoots: NIOSSLTrustRoots

		if let pinnedCA, pinnedCA.isEmpty == false {
			trustRoots = .certificates(try NIOSSLCertificate.fromPEMBytes(Array(pinnedCA.utf8)))
		} else {
			trustRoots = .certificates([try NIOSSLCertificate(file: caCert, format: .pem)])
		}

		configuration.tlsConfiguration = GRPCTLSConfiguration.makeClientConfigurationBackedByNIOSSL(
			certificateChain: [.certificate(try NIOSSLCertificate(file: tlsCert, format: .pem))],
			privateKey: .privateKey(try NIOSSLPrivateKey(file: tlsKey, format: .pem)),
			trustRoots: trustRoots,
			certificateVerification: .noHostnameVerification)
		configuration.connectionBackoff = ConnectionBackoff(minimumConnectionTimeout: TimeInterval(timeout), retries: .none)
		configuration.errorDelegate = errors

		let connection = ClientConnection(configuration: configuration)
		var options = CallOptions(timeLimit: .timeout(.seconds(timeout)))

		if let magicKey, magicKey.isEmpty == false {
			options.customMetadata.add(name: "authorization", value: "Bearer \(magicKey)")
		}

		// The cheapest call there is; an agent without it answers "unimplemented", which still means it let us in.
		let call = CakeAgentClient(channel: connection).ping(.with { $0.message = "authentication" }, callOptions: options)

		return call.status.map { Optional($0.code) }.recover { _ in nil }.flatMap { code in
			let refused = errors.all.contains { error in
				let description = String(describing: error)

				return self.refusals.contains { description.contains($0) }
			}
			let unauthenticated = code == .unauthenticated

			return connection.close().recover { _ in }.map { refused || unauthenticated }
		}
	}
}

extension CakeAgentEnvironment {
	/// Fails at once when the agent refuses these options' credentials, instead of letting the call that follows wait for it.
	public func checkAgentAuthentication() async throws {
		guard self.options.insecure == false, let address = self.options.address.flatMap({ URL(string: $0) }),
			let caCert = self.options.caCert, let tlsCert = self.options.tlsCert, let tlsKey = self.options.tlsKey
		else {
			return
		}

		try await AgentAuthentication.check(
			name: self.name,
			listeningAddress: address,
			caCert: (caCert as NSString).expandingTildeInPath,
			tlsCert: (tlsCert as NSString).expandingTildeInPath,
			tlsKey: (tlsKey as NSString).expandingTildeInPath,
			magicKey: self.options.magicKey,
			pinnedCA: self.options.pinnedCA)
	}
}
