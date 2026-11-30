//
//  ServerProfile.swift
//  CakerMobileKit
//
//  A remote caked service the app can connect to.
//
import Foundation

/// How the app talks to a caked service.
///
/// They match the three ways `caked service listen` can be reached over TCP:
/// - `plain`: `tcp://`, no TLS. The password, if the service has one, travels in clear.
/// - `tls`: `tcps://` on a service started with `--pass-phrase`: TLS without a client certificate, the password authenticates.
/// - `mutualTLS`: `tcps://` on a service without a password: TLS with a client certificate signed by the service's CA.
public enum ServerSecurity: String, Codable, CaseIterable, Sendable, Identifiable {
	case plain
	case tls
	case mutualTLS

	public var id: String { rawValue }

	public var usesTLS: Bool {
		self != .plain
	}

	public var urlScheme: String {
		self == .plain ? "tcp" : "tcps"
	}

	/// The mode a service announces in its Bonjour TXT record (`tls` and `secure`, see `ServiceHandler.createServer`):
	/// no TLS is `plain`, TLS with a password `tls`, TLS without one `mutualTLS`. A record without `tls` gives `tls`.
	public init(bonjourTXT txt: [String: Data]) {
		func flag(_ key: String) -> Bool? {
			txt[key].flatMap { String(data: $0, encoding: .utf8) }.map { $0.lowercased() == "true" }
		}

		switch (flag("tls"), flag("secure")) {
		case (false?, _):
			self = .plain
		case (true?, false?):
			self = .mutualTLS
		default:
			self = .tls
		}
	}
}

/// What the app keeps about a server. Secrets (password, certificates) are not part of it: see `ServerSecrets`.
public struct ServerProfile: Codable, Identifiable, Hashable, Sendable {
	public static let defaultPort = 5101

	public var id: UUID
	public var name: String
	public var host: String
	public var port: Int
	public var security: ServerSecurity

	public init(id: UUID = UUID(), name: String, host: String, port: Int = ServerProfile.defaultPort, security: ServerSecurity = .tls) {
		self.id = id
		self.name = name
		self.host = host
		self.port = port
		self.security = security
	}

	/// The address shown to the user, `tcps://host:port`, never with the password.
	public var displayAddress: String {
		var components = URLComponents()

		components.scheme = security.urlScheme
		components.host = host
		components.port = port

		return components.string ?? "\(security.urlScheme)://\(host):\(port)"
	}

	/// Whether the profile can be used to connect.
	public var isValid: Bool {
		host.trimmingCharacters(in: .whitespaces).isEmpty == false && (1...65535).contains(port)
	}

	/// Reads an address like the one `caked service listen` prints, e.g. `tcps://:secret@mac.local:5101`.
	///
	/// `tcp`/`http` give a plain profile, `tcps`/`https` a TLS one (mutual TLS when there is no password).
	/// Returns nil for another scheme or no host.
	public static func parse(_ address: String, name: String? = nil) -> (profile: ServerProfile, password: String?)? {
		var text = address.trimmingCharacters(in: .whitespacesAndNewlines)

		if text.contains("://") == false {
			text = "tcps://" + text
		}

		guard let components = URLComponents(string: text), let host = components.host, host.isEmpty == false else {
			return nil
		}

		let password = components.password.flatMap { $0.isEmpty ? nil : $0 }
		let security: ServerSecurity

		switch components.scheme?.lowercased() {
		case "tcp", "http":
			security = .plain
		case "tcps", "https":
			security = password == nil ? .mutualTLS : .tls
		default:
			return nil
		}

		let profile = ServerProfile(name: name ?? host, host: host, port: components.port ?? defaultPort, security: security)

		return (profile, password)
	}
}

/// The secret part of a server: kept in the keychain, never in the profile list.
public struct ServerSecrets: Codable, Hashable, Sendable {
	/// The service's pass phrase (`caked service listen --pass-phrase`).
	public var password: String?
	/// The CA that signed the service's certificate (PEM). With it the server certificate is verified, without it it isn't
	/// (caked uses its own self-signed CA).
	public var caCertificatePEM: String?
	/// Client certificate and key (PEM), for mutual TLS.
	public var clientCertificatePEM: String?
	public var clientKeyPEM: String?

	public init(password: String? = nil, caCertificatePEM: String? = nil, clientCertificatePEM: String? = nil, clientKeyPEM: String? = nil) {
		self.password = password
		self.caCertificatePEM = caCertificatePEM
		self.clientCertificatePEM = clientCertificatePEM
		self.clientKeyPEM = clientKeyPEM
	}

	public var isEmpty: Bool {
		password == nil && caCertificatePEM == nil && clientCertificatePEM == nil && clientKeyPEM == nil
	}

	public var hasClientCertificate: Bool {
		(clientCertificatePEM?.isEmpty == false) && (clientKeyPEM?.isEmpty == false)
	}
}
