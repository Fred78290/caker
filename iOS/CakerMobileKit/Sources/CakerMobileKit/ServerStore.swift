//
//  ServerStore.swift
//  CakerMobileKit
//
//  Persists server profiles (UserDefaults) and their secrets (keychain).
//
import Foundation
import Security

/// Where the secrets of a server live. The keychain in the app, a dictionary in tests.
public protocol SecretStorage: Sendable {
	func load(_ id: UUID) throws -> ServerSecrets?
	func save(_ secrets: ServerSecrets, for id: UUID) throws
	func remove(_ id: UUID) throws
}

public enum KeychainError: Error, LocalizedError {
	case status(OSStatus)

	public var errorDescription: String? {
		switch self {
		case .status(let status):
			let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
			return "Keychain error: \(message)"
		}
	}
}

/// Generic-password items, one per server, holding its `ServerSecrets` as JSON.
/// Only readable while the device is unlocked, and never synchronized through iCloud.
public struct KeychainSecretStorage: SecretStorage {
	public let service: String

	public init(service: String = "com.aldunelabs.caker.mobile.servers") {
		self.service = service
	}

	private func query(_ id: UUID) -> [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: id.uuidString,
		]
	}

	public func load(_ id: UUID) throws -> ServerSecrets? {
		var query = self.query(id)
		var result: CFTypeRef?

		query[kSecReturnData as String] = true
		query[kSecMatchLimit as String] = kSecMatchLimitOne

		let status = SecItemCopyMatching(query as CFDictionary, &result)

		if status == errSecItemNotFound {
			return nil
		}

		guard status == errSecSuccess, let data = result as? Data else {
			throw KeychainError.status(status)
		}

		return try JSONDecoder().decode(ServerSecrets.self, from: data)
	}

	public func save(_ secrets: ServerSecrets, for id: UUID) throws {
		if secrets.isEmpty {
			try remove(id)
			return
		}

		let data = try JSONEncoder().encode(secrets)
		let attributes: [String: Any] = [
			kSecValueData as String: data,
			kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
		]

		var status = SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary)

		if status == errSecItemNotFound {
			status = SecItemAdd(query(id).merging(attributes) { $1 } as CFDictionary, nil)
		}

		guard status == errSecSuccess else {
			throw KeychainError.status(status)
		}
	}

	public func remove(_ id: UUID) throws {
		let status = SecItemDelete(query(id) as CFDictionary)

		guard status == errSecSuccess || status == errSecItemNotFound else {
			throw KeychainError.status(status)
		}
	}
}

/// Secrets kept in memory, for tests and previews.
public final class InMemorySecretStorage: SecretStorage, @unchecked Sendable {
	private let lock = NSLock()
	private var items: [UUID: ServerSecrets] = [:]

	public init() {}

	public func load(_ id: UUID) throws -> ServerSecrets? {
		lock.withLock { items[id] }
	}

	public func save(_ secrets: ServerSecrets, for id: UUID) throws {
		lock.withLock { items[id] = secrets.isEmpty ? nil : secrets }
	}

	public func remove(_ id: UUID) throws {
		lock.withLock { _ = items.removeValue(forKey: id) }
	}
}

/// The list of servers, in the order the user sees them.
public final class ServerStore: @unchecked Sendable {
	public static let defaultsKey = "CakerMobile.servers"

	private let defaults: UserDefaults
	private let secrets: SecretStorage
	private let lock = NSLock()

	public init(defaults: UserDefaults = .standard, secrets: SecretStorage = KeychainSecretStorage()) {
		self.defaults = defaults
		self.secrets = secrets
	}

	public func profiles() -> [ServerProfile] {
		lock.withLock {
			guard let data = defaults.data(forKey: Self.defaultsKey) else {
				return []
			}

			return (try? JSONDecoder().decode([ServerProfile].self, from: data)) ?? []
		}
	}

	private func write(_ profiles: [ServerProfile]) throws {
		defaults.set(try JSONEncoder().encode(profiles), forKey: Self.defaultsKey)
	}

	/// Adds the profile, or replaces the one with the same id, and stores its secrets.
	public func save(_ profile: ServerProfile, secrets: ServerSecrets) throws {
		try self.secrets.save(secrets, for: profile.id)

		var profiles = self.profiles()

		if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
			profiles[index] = profile
		} else {
			profiles.append(profile)
		}

		try lock.withLock { try write(profiles) }
	}

	public func remove(_ id: UUID) throws {
		try secrets.remove(id)

		let profiles = self.profiles().filter { $0.id != id }

		try lock.withLock { try write(profiles) }
	}

	public func move(fromOffsets source: IndexSet, toOffset destination: Int) throws {
		var profiles = self.profiles()
		let moved = source.sorted().map { profiles[$0] }

		for index in source.sorted(by: >) {
			profiles.remove(at: index)
		}

		let insertAt = destination - source.filter { $0 < destination }.count

		profiles.insert(contentsOf: moved, at: min(max(insertAt, 0), profiles.count))

		try lock.withLock { try write(profiles) }
	}

	public func secrets(for id: UUID) throws -> ServerSecrets {
		try secrets.load(id) ?? ServerSecrets()
	}
}
