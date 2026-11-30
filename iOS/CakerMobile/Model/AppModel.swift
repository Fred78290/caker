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
	/// The session of the selected server. Only one server is connected at a time.
	private(set) var session: ServerSession?
	var lastError: String?

	var selectedServerID: UUID? {
		didSet {
			guard selectedServerID != oldValue else {
				return
			}

			openSession()
		}
	}

	init(store: ServerStore = ServerStore()) {
		self.store = store
		self.servers = store.profiles()
	}

	var selectedServer: ServerProfile? {
		servers.first { $0.id == selectedServerID }
	}

	func secrets(for id: UUID) -> ServerSecrets {
		(try? store.secrets(for: id)) ?? ServerSecrets()
	}

	func save(_ profile: ServerProfile, secrets: ServerSecrets) {
		do {
			try store.save(profile, secrets: secrets)
			servers = store.profiles()

			// A changed server reconnects with its new settings.
			if profile.id == selectedServerID {
				openSession()
			}
		} catch {
			lastError = error.localizedDescription
		}
	}

	func remove(_ id: UUID) {
		do {
			if id == selectedServerID {
				selectedServerID = nil
			}

			try store.remove(id)
			servers = store.profiles()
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

	private func openSession() {
		session?.disconnect()
		session = nil

		guard let profile = selectedServer else {
			return
		}

		let session = ServerSession(profile: profile, secrets: secrets(for: profile.id))

		self.session = session
		session.connect()
	}

	/// The app went to the background: iOS would cut the streams anyway.
	func pause() {
		session?.pause()
	}

	func resume() {
		session?.resume()
	}
}
