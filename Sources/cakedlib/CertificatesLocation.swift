import Foundation
import GRPCLib

public struct CertificatesLocation: Codable {
	public let certHome: URL
	public let caCertURL: URL
	public let caKeyURL: URL
	public let clientKeyURL: URL
	public let clientCertURL: URL
	public let serverKeyURL: URL
	public let serverCertURL: URL

	public var files: [URL] {
		[
			self.caCertURL,
			self.caKeyURL,
			self.clientKeyURL,
			self.clientCertURL,
			self.serverKeyURL,
			self.serverCertURL,
		]
	}

	public init(certHome: URL) {
		self.certHome = certHome
		self.caCertURL = URL(fileURLWithPath: "ca.pem", relativeTo: certHome).absoluteURL
		self.caKeyURL = URL(fileURLWithPath: "ca.key", relativeTo: certHome).absoluteURL
		self.clientKeyURL = URL(fileURLWithPath: "client.key", relativeTo: certHome).absoluteURL
		self.clientCertURL = URL(fileURLWithPath: "client.pem", relativeTo: certHome).absoluteURL
		self.serverKeyURL = URL(fileURLWithPath: "server.key", relativeTo: certHome).absoluteURL
		self.serverCertURL = URL(fileURLWithPath: "server.pem", relativeTo: certHome).absoluteURL
	}

	/// Registry of the client certificates issued with this CA (`ClientCertificateStore`).
	public var clientsRegistryURL: URL {
		URL(fileURLWithPath: "clients.json", relativeTo: self.certHome).absoluteURL
	}

	/// Lock shared by everything that changes the CA or the registry of issued client certificates.
	public var clientsLockURL: URL {
		URL(fileURLWithPath: "clients.lock", relativeTo: self.certHome).absoluteURL
	}

	/// Runs `body` holding the exclusive file lock that serializes issuing, deleting and listing client
	/// certificates with regenerating the CA (a new CA invalidates every issued certificate).
	public func withClientsLock<T>(_ body: () throws -> T) throws -> T {
		try FileManager.default.createDirectory(at: self.certHome, withIntermediateDirectories: true)

		let path = self.clientsLockURL.path(percentEncoded: false)

		// O_EXCL creates the file only if it is absent and never replaces an existing one: concurrent
		// first-time callers all end up locking the same inode (`createFile` could swap it atomically).
		let created = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)

		if created >= 0 {
			close(created)
		} else if errno != EEXIST {
			throw FileLockError.Failed("failed to create \(path): \(String(cString: strerror(errno)))")
		}

		let fileLock = try FileLock(lockURL: self.clientsLockURL)

		try fileLock.lock()
		defer { try? fileLock.unlock() }

		return try body()
	}

	public func isValid() -> Bool {
		self.files.allSatisfy {
			FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
		}
	}

	public func createCertificats(subject: String, numberOfYears: Int = 10, _ force: Bool = false) throws -> CertificatesLocation {
		if force || self.isValid() == false {
			// Under the lock `ClientCertificateStore` issues with: a certificate can't be signed by a CA
			// that is replaced right after, and the registry reset goes with the new CA.
			try self.withClientsLock {
				if force || self.isValid() == false {
					try RSAKeyGenerator.generateClientServerCertificate(
						subject: subject, numberOfYears: numberOfYears,
						caKeyURL: self.caKeyURL, caCertURL: self.caCertURL,
						serverKeyURL: self.serverKeyURL, serverCertURL: self.serverCertURL,
						clientKeyURL: self.clientKeyURL, clientCertURL: self.clientCertURL)

					// Certificates issued with the previous CA can no longer be verified.
					try? FileManager.default.removeItem(at: self.clientsRegistryURL)
				}
			}
		}

		return self
	}

	public static func getCertificats(_ certHome: String = "certs", runMode: Utils.RunMode) throws -> CertificatesLocation {
		try CertificatesLocation(certHome: Utils.getHome(runMode: runMode).appending(path: certHome, directoryHint: .isDirectory))
	}

	public static func createCertificats(runMode: Utils.RunMode, force: Bool = false) throws -> CertificatesLocation {
		let certs = try getCertificats(runMode: runMode)

		return try certs.createCertificats(subject: "Caker", force)
	}

	public static func createAgentCertificats(runMode: Utils.RunMode, force: Bool = false) throws -> CertificatesLocation {
		let certs = try getCertificats("agent", runMode: runMode)

		return try certs.createCertificats(subject: "CakeAgent", force)
	}
}
