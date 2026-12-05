//
//  AppModel.swift
//  CakerMobile
//
import CakerMobileKit
import Foundation
import Observation

/// The servers the user saved and the one being browsed.
@MainActor
@Observable
final class AppModel {
	private let store: ServerStore

	private(set) var servers: [ServerProfile] = []
	/// The client certificate of each server that uses one (name, dates, state), read once from the keychain rather than
	/// by every row each time it is drawn. Refreshed when servers change and when the app comes back (a certificate ends
	/// while the app sits in the background).
	private(set) var certificates: [UUID: CertificateInfo] = [:]
	/// The session of the last server opened. Only one server is connected at a time, and it stays connected when the
	/// user goes back to the list (on iPhone that deselects it): the list keeps showing it connected and reopening it
	/// is instant. Opening another server replaces it; editing or removing its server ends it.
	private(set) var session: ServerSession?
	var lastError: String?
	/// A `.cakerauth` file the app was opened with (AirDrop, Files, a mail attachment), waiting for a pairing code and a server.
	var incomingBundle: IncomingBundle?

	var selectedServerID: UUID? {
		didSet {
			guard selectedServerID != oldValue, let selectedServerID else {
				return
			}

			guard let session, session.profile.id == selectedServerID else {
				openSession(selectedServer)
				return
			}

			// The same server again: keep its connection, unless it failed or dropped (reopening is how to retry).
			switch session.state {
			case .failed, .disconnected:
				session.connect()
			case .connecting, .connected:
				break
			}
		}
	}

	/// The session of the selected server, nil while none is selected (the session itself may still be up).
	var selectedSession: ServerSession? {
		guard let session, session.profile.id == selectedServerID else {
			return nil
		}

		return session
	}

	init(store: ServerStore = ServerStore()) {
		self.store = store
		self.servers = store.profiles()
		refreshCertificates()
	}

	var selectedServer: ServerProfile? {
		servers.first { $0.id == selectedServerID }
	}

	func refreshCertificates() {
		var infos: [UUID: CertificateInfo] = [:]

		for server in servers where server.security == .mutualTLS {
			if let info = secrets(for: server.id).clientCertificateInfo() {
				infos[server.id] = info
			}
		}

		certificates = infos
	}

	func secrets(for id: UUID) -> ServerSecrets {
		(try? store.secrets(for: id)) ?? ServerSecrets()
	}

	func save(_ profile: ServerProfile, secrets: ServerSecrets) {
		do {
			try store.save(profile, secrets: secrets)
			servers = store.profiles()
			refreshCertificates()

			// A changed server reconnects with its new settings.
			if profile.id == session?.profile.id {
				openSession(servers.first { $0.id == profile.id })
			}
		} catch {
			lastError = error.localizedDescription
		}
	}

	/// Makes a server use a certificate the service just issued: the CA, certificate and key replace the stored ones, the server
	/// switches to mutual TLS and the session reconnects with them. The password is kept: a service that has one accepts either.
	func useCertificate(_ issued: IssuedClientCertificate, for id: UUID) {
		guard var profile = servers.first(where: { $0.id == id }) else {
			return
		}

		var secrets = self.secrets(for: id)

		secrets.caCertificatePEM = issued.caCertificatePEM
		secrets.clientCertificatePEM = issued.certificatePEM
		secrets.clientKeyPEM = issued.keyPEM
		profile.security = .mutualTLS

		save(profile, secrets: secrets)
	}

	func remove(_ id: UUID) {
		do {
			if id == selectedServerID {
				selectedServerID = nil
			}

			if id == session?.profile.id {
				openSession(nil)
			}

			try store.remove(id)
			servers = store.profiles()
			refreshCertificates()
		} catch {
			lastError = error.localizedDescription
		}
	}

	func move(fromOffsets source: IndexSet, toOffset destination: Int) {
		do {
			try store.move(fromOffsets: source, toOffset: destination)
			servers = store.profiles()
		} catch {
			lastError = error.localizedDescription
		}
	}

	/// Ends the current session and connects to `profile`, or stays disconnected when it is nil.
	private func openSession(_ profile: ServerProfile?) {
		session?.disconnect()
		session = nil

		guard let profile else {
			return
		}

		let session = ServerSession(profile: profile, secrets: secrets(for: profile.id))

		self.session = session
		session.connect()
	}

	/// Handles a file the system opened in the app: a `.cakerauth` bundle, or a `.cakercert` (certificate, key and CA in one PEM file).
	func receive(_ url: URL) {
		guard url.isFileURL else {
			return
		}

		let fileExtension = url.pathExtension.lowercased()

		do {
			switch fileExtension {
			case ClientAuthBundle.fileExtension:
				incomingBundle = IncomingBundle(url: url, header: try ICloudAuthLibrary.header(ofFileAt: url))
			case ClientCredentials.combinedFileExtension:
				// Wrapped into an unencrypted bundle in a private temporary folder, so IncomingBundleView takes it from there.
				let wrapped = try IncomingBundle.wrap(combinedPEMAt: url)

				IncomingBundle.discardCopy(at: url)
				incomingBundle = IncomingBundle(url: wrapped, header: try ICloudAuthLibrary.header(ofFileAt: wrapped))
			default:
				return
			}
		} catch {
			lastError = error.localizedDescription
			IncomingBundle.discardCopy(at: url)
		}
	}

	/// The app went to the background: iOS would cut the streams anyway.
	func pause() {
		session?.pause()
	}

	func resume() {
		refreshCertificates()
		session?.resume()
	}
}

/// A certificate bundle that came from outside the app, read as far as its header.
struct IncomingBundle: Identifiable {
	let id = UUID()
	let url: URL
	let header: ClientAuthBundle

	/// The folder the app keeps the bundles it made out of a `.cakercert` in.
	private static let wrappedFolder = "CakerIncoming"

	/// The system copies an opened file into the app's `Inbox`, and a `.cakercert` is wrapped into a temporary bundle: both hold the
	/// private key and are not needed afterwards.
	static func discardCopy(at url: URL) {
		let path = url.path(percentEncoded: false)

		if path.contains("/Inbox/") {
			try? FileManager.default.removeItem(at: url)
		} else if path.contains("/\(wrappedFolder)/") {
			// One folder per file: remove it with the bundle.
			try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
		}
	}

	/// Reads a `.cakercert` and seals its three PEM blocks into an unencrypted `.cakerauth` in a private temporary folder.
	static func wrap(combinedPEMAt url: URL) throws -> URL {
		let text = try String(contentsOf: url, encoding: .utf8)
		let credentials = try ClientCredentials.classify([text])

		guard let ca = credentials.caCertificatePEM, let certificate = credentials.clientCertificatePEM, let key = credentials.clientKeyPEM else {
			throw ClientCredentialsError.nothingFound
		}

		let info = credentials.certificateInfo()
		let name = url.deletingPathExtension().lastPathComponent
		let bundle = try ClientAuthBundle.seal(
			ClientAuthBundle.Contents(caCertificatePEM: ca, clientCertificatePEM: certificate, clientKeyPEM: key),
			name: name,
			expiresAt: info?.notAfter,
			service: ClientAuthBundle.ServiceHint(caFingerprint: ClientAuthBundle.fingerprint(ofCertificatePEM: ca)),
			certificateFingerprint: ClientAuthBundle.fingerprint(ofCertificatePEM: certificate),
			code: nil)
		let folder = FileManager.default.temporaryDirectory.appending(path: wrappedFolder, directoryHint: .isDirectory).appending(path: UUID().uuidString, directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

		let file = folder.appending(path: "\(name).\(ClientAuthBundle.fileExtension)", directoryHint: .notDirectory)

		try bundle.encoded().write(to: file, options: [.atomic, .completeFileProtection])

		return file
	}
}
