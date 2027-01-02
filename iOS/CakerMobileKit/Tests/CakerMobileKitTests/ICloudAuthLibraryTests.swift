import Foundation
import Testing

@testable import CakerMobileKit

@Suite("iCloud auth library", .serialized)
struct ICloudAuthLibraryTests {
	typealias F = CredentialFixtures

	static let contents = ClientAuthBundle.Contents(caCertificatePEM: F.caPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM)

	private func directory() throws -> URL {
		let url = FileManager.default.temporaryDirectory.appending(path: "icloud-auth-\(UUID().uuidString)", directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

		return url
	}

	@discardableResult
	private func write(_ name: String, code: String?, expiresAt: Date? = Date().addingTimeInterval(90 * 86400), service: ClientAuthBundle.ServiceHint? = .init(host: "mac.local", port: 5101, caFingerprint: "sha256:aa"), in directory: URL) throws -> URL {
		let bundle = try ClientAuthBundle.seal(Self.contents, name: name, expiresAt: expiresAt, service: service, code: code, iterations: 1_000)
		let url = directory.appending(path: bundle.fileName)

		try bundle.encoded().write(to: url)

		return url
	}

	@Test("A directory lists its bundles with the header, and skips everything else")
	func scanListsBundles() throws {
		let directory = try directory()

		defer { try? FileManager.default.removeItem(at: directory) }

		try write("phone", code: "4F7K-9QX2-M8TD", in: directory)
		try write("tablet", code: nil, in: directory)
		try Data("hello".utf8).write(to: directory.appending(path: "notes.txt"))
		try Data("{}".utf8).write(to: directory.appending(path: "broken.cakerauth"))

		let entries = ICloudAuthLibrary.scan(directory: directory, source: .folder).sorted { $0.name < $1.name }

		#expect(entries.map(\.name) == ["broken", "phone", "tablet"])
		#expect(entries[0].problem != nil && entries[0].header == nil)
		#expect(entries[1].isEncrypted && entries[1].problem == nil && entries[1].isDownloaded)
		#expect(entries[2].isEncrypted == false)
		#expect(entries[1].service?.host == "mac.local")
		#expect(entries.allSatisfy { $0.source == .folder })
	}

	@Test("A file still in the cloud is listed by its real name")
	func placeholders() throws {
		let directory = try directory()

		defer { try? FileManager.default.removeItem(at: directory) }

		try Data().write(to: directory.appending(path: ".my-auth.cakerauth.icloud"))
		try Data().write(to: directory.appending(path: ".other.txt.icloud"))

		let entries = ICloudAuthLibrary.scan(directory: directory, source: .container)

		#expect(entries.count == 1)
		#expect(entries.first?.name == "my-auth")
		#expect(entries.first?.isDownloaded == false)
		#expect(entries.first?.header == nil)
		#expect(entries.first?.url.lastPathComponent == "my-auth.cakerauth")
	}

	@Test("A missing directory is an empty list")
	func missingDirectory() {
		#expect(ICloudAuthLibrary.scan(directory: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"), source: .folder).isEmpty)
	}

	@Test("Expiry states follow the header")
	func expiry() throws {
		let directory = try directory()

		defer { try? FileManager.default.removeItem(at: directory) }

		try write("long", code: nil, expiresAt: Date().addingTimeInterval(100 * 86400), in: directory)
		try write("soon", code: nil, expiresAt: Date().addingTimeInterval(3 * 86400 + 3600), in: directory)
		try write("gone", code: nil, expiresAt: Date().addingTimeInterval(-60), in: directory)
		try write("never", code: nil, expiresAt: nil, in: directory)

		let entries = Dictionary(uniqueKeysWithValues: ICloudAuthLibrary.scan(directory: directory, source: .folder).map { ($0.name, $0) })

		#expect(entries["long"]?.expiry() == .valid(days: 99) || entries["long"]?.expiry() == .valid(days: 100))
		#expect(entries["soon"]?.expiry() == .expiresSoon(days: 3))
		#expect(entries["gone"]?.expiry() == .expired)
		#expect(entries["never"]?.expiry() == .unknown)
	}

	@Test("Relevance prefers the same CA, then the same host")
	func relevance() throws {
		let directory = try directory()

		defer { try? FileManager.default.removeItem(at: directory) }

		try write("a", code: nil, service: .init(host: "other.local", port: 5101, caFingerprint: "sha256:AA"), in: directory)
		try write("b", code: nil, service: .init(host: "MAC.local", port: 5101, caFingerprint: "sha256:bb"), in: directory)
		try write("c", code: nil, service: nil, in: directory)

		let entries = Dictionary(uniqueKeysWithValues: ICloudAuthLibrary.scan(directory: directory, source: .folder).map { ($0.name, $0) })

		#expect(entries["a"]?.relevance(host: "mac.local", caFingerprint: "sha256:aa") == 2)
		#expect(entries["b"]?.relevance(host: "mac.local", caFingerprint: "sha256:aa") == 1)
		#expect(entries["c"]?.relevance(host: "mac.local", caFingerprint: "sha256:aa") == 0)
		#expect(entries["b"]?.relevance(host: "", caFingerprint: nil) == 0)
	}

	@Test("A bundle for another server, or an expired one, is not eligible")
	func eligibility() throws {
		let directory = try directory()

		defer { try? FileManager.default.removeItem(at: directory) }

		try write("same", code: nil, service: .init(host: "mac.local", port: 5101, caFingerprint: "sha256:aa"), in: directory)
		try write("sameCA", code: nil, service: .init(host: "other.local", port: 5101, caFingerprint: "sha256:aa"), in: directory)
		try write("other", code: nil, service: .init(host: "other.local", port: 5101, caFingerprint: "sha256:bb"), in: directory)
		try write("unknown", code: nil, service: nil, in: directory)

		let entries = Dictionary(uniqueKeysWithValues: ICloudAuthLibrary.scan(directory: directory, source: .folder).map { ($0.name, $0) })

		#expect(entries["same"]?.isEligible(host: "mac.local", caFingerprint: "sha256:aa") == true)
		#expect(entries["sameCA"]?.isEligible(host: "mac.local", caFingerprint: "sha256:aa") == true)
		#expect(entries["other"]?.isEligible(host: "mac.local", caFingerprint: "sha256:aa") == false)
		#expect(entries["unknown"]?.isEligible(host: "mac.local", caFingerprint: "sha256:aa") == true)
		// Nothing to compare to: everything stays.
		#expect(entries["other"]?.isEligible(host: "", caFingerprint: nil) == true)
		// Expired: never eligible.
		#expect(entries["same"]?.isEligible(host: "mac.local", caFingerprint: "sha256:aa", now: Date().addingTimeInterval(10 * 365 * 86400)) == false)
	}

	@Test("Opening, a wrong code, and removing a bundle")
	@MainActor
	func openAndRemove() async throws {
		let directory = try directory()

		defer { try? FileManager.default.removeItem(at: directory) }

		try write("phone", code: "4F7K-9QX2-M8TD", in: directory)

		let library = ICloudAuthLibrary(defaults: UserDefaults(suiteName: "icloud-auth-tests-\(UUID().uuidString)")!)
		let entry = try #require(ICloudAuthLibrary.scan(directory: directory, source: .override).first)

		#expect(try await library.open(entry, code: "4f7k 9qx2 m8td") == Self.contents)
		await #expect(throws: ClientAuthBundle.BundleError.wrongCodeOrModified) { try await library.open(entry, code: "0000-0000-0000") }
		await #expect(throws: ClientAuthBundle.BundleError.codeRequired) { try await library.open(entry, code: nil) }

		let direct = try ICloudAuthLibrary.open(fileAt: entry.url, code: "4F7K-9QX2-M8TD")

		#expect(direct.header.name == "phone" && direct.contents == Self.contents)
		#expect(try ICloudAuthLibrary.header(ofFileAt: entry.url).encryption != nil)

		try await library.remove(entry)

		#expect(FileManager.default.fileExists(atPath: entry.url.path(percentEncoded: false)) == false)
	}

	#if DEBUG
		@Test("The override directory of debug builds is listed, with a notice when empty")
		@MainActor
		func overrideDirectory() async throws {
			let directory = try directory()

			defer { try? FileManager.default.removeItem(at: directory) }

			// Passed in rather than set in the environment, which the suites running next to this one read too.
			let library = ICloudAuthLibrary(defaults: UserDefaults(suiteName: "icloud-auth-tests-\(UUID().uuidString)")!, overrideDirectory: directory)

			await library.refresh()

			#expect(library.entries.isEmpty)
			#expect(library.notice != nil)
			#expect(library.needsFolder == false)

			try write("phone", code: nil, in: directory)
			await library.refresh()

			#expect(library.entries.map(\.name) == ["phone"])
			#expect(library.notice == nil)
			#expect(library.entries.first?.source == .override)
		}

		@Test("The environment of a debug build names the override directory")
		func environmentOverride() {
			let variable = ICloudAuthLibrary.overrideVariable

			#expect(ICloudAuthLibrary.environmentOverrideDirectory([variable: "/tmp/auth"])?.lastPathComponent == "auth")
			#expect(ICloudAuthLibrary.environmentOverrideDirectory([variable: ""]) == nil)
			#expect(ICloudAuthLibrary.environmentOverrideDirectory([:]) == nil)
		}
	#endif

	@Test("A chosen folder is remembered and can be forgotten")
	@MainActor
	func folderBookmark() throws {
		let directory = try directory()
		let suite = "icloud-auth-tests-\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!

		defer {
			defaults.removePersistentDomain(forName: suite)
			try? FileManager.default.removeItem(at: directory)
		}

		let library = ICloudAuthLibrary(defaults: defaults)

		try library.chooseFolder(directory)

		#expect(library.folderName == directory.lastPathComponent)
		#expect(ICloudAuthLibrary(defaults: defaults).folderName == directory.lastPathComponent)

		library.forgetFolder()

		#expect(library.folderName == nil)
		#expect(ICloudAuthLibrary(defaults: defaults).folderName == nil)
	}
}

/// iCloud key-value storage, as a dictionary.
private final class MemoryKeyValueStorage: ClientAuthKeyValueStorage {
	var values: [String: Any] = [:]
	var dictionaryRepresentation: [String: Any] { values }

	func set(_ data: Data?, forKey key: String) { values[key] = data }
	func removeObject(forKey key: String) { values[key] = nil }
	func synchronize() -> Bool { true }
}

/// Apple TV has no iCloud Drive: it finds the bundles in key-value storage.
@Suite("iCloud key-value bundles", .serialized)
struct ICloudKeyValueLibraryTests {
	static let fingerprint = String(repeating: "0123456789abcdef", count: 4)
	static let code = "4F7K-9QX2-M8TD"

	private func bundle(_ name: String = "tv", fingerprint: String = fingerprint, expiresIn: TimeInterval = 90 * 86400) throws -> ClientAuthBundle {
		try ClientAuthBundle.seal(ICloudAuthLibraryTests.contents, name: name, expiresAt: Date().addingTimeInterval(expiresIn), certificateFingerprint: fingerprint, code: Self.code, iterations: 1_000)
	}

	private func defaults() -> UserDefaults {
		UserDefaults(suiteName: "icloud-kvs-tests-\(UUID().uuidString)")!
	}

	@Test("A saved bundle has a key within the 64 bytes the storage allows, and what isn't a bundle is skipped")
	func storedEntries() throws {
		let storage = MemoryKeyValueStorage()

		#expect(ClientAuthKeyValue.save(try bundle(), to: storage))
		storage.set(Data("junk".utf8), forKey: ClientAuthKeyValue.keyPrefix + "junk")
		storage.set(Data("junk".utf8), forKey: "other")

		let key = try #require(ClientAuthKeyValue.key(certificateFingerprint: Self.fingerprint))

		#expect(key.utf8.count <= 64)
		#expect(ClientAuthKeyValue.entries(in: storage).map(\.key) == [key])
		#expect(ICloudAuthLibrary.entries(inKeyValue: storage).map(\.name) == ["tv"])
		#expect(ICloudAuthLibrary.entries(inKeyValue: storage).first?.url.lastPathComponent == key)
	}

	@Test("Apple TV lists, opens and removes a stored bundle")
	@MainActor
	func listOpenRemove() async throws {
		let storage = MemoryKeyValueStorage()

		ClientAuthKeyValue.save(try bundle(), to: storage)

		let library = ICloudAuthLibrary(defaults: defaults(), keyValueStorage: storage, hasICloudDrive: false)

		await library.refresh()

		let entry = try #require(library.entries.first { $0.source == .keyValue })

		#expect(entry.name == "tv" && entry.isEncrypted && entry.isDownloaded)
		#expect(library.needsFolder == false && library.notice == nil)
		#expect(try await library.open(entry, code: Self.code) == ICloudAuthLibraryTests.contents)
		await #expect(throws: ClientAuthBundle.BundleError.wrongCodeOrModified) { try await library.open(entry, code: "0000-0000-0000") }

		try await library.remove(entry)

		#expect(ClientAuthKeyValue.entries(in: storage).isEmpty)
		#expect(library.entries.contains { $0.id == entry.id } == false)
	}

	@Test("On iPhone a file stands for its copy, and removing it removes the copy")
	@MainActor
	func removingAFileRemovesTheCopy() async throws {
		let storage = MemoryKeyValueStorage()
		let directory = FileManager.default.temporaryDirectory.appending(path: "icloud-kvs-\(UUID().uuidString)", directoryHint: .isDirectory)
		let sealed = try bundle()

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		defer { try? FileManager.default.removeItem(at: directory) }

		try sealed.encoded().write(to: directory.appending(path: sealed.fileName))
		ClientAuthKeyValue.save(sealed, to: storage)

		let library = ICloudAuthLibrary(defaults: defaults(), keyValueStorage: storage, hasICloudDrive: true)

		try library.chooseFolder(directory)
		await library.refresh()

		#expect(library.entries.map(\.source) == [.folder])

		let entry = try #require(library.entries.first)

		try await library.remove(entry)

		#expect(FileManager.default.fileExists(atPath: entry.url.path(percentEncoded: false)) == false)
		#expect(ClientAuthKeyValue.entries(in: storage).isEmpty)
	}

	@Test("iPhone copies the files it lists for Apple TV, once each, the unencrypted ones too")
	@MainActor
	func sharingListedFiles() async throws {
		let storage = MemoryKeyValueStorage()
		let directory = FileManager.default.temporaryDirectory.appending(path: "icloud-kvs-\(UUID().uuidString)", directoryHint: .isDirectory)
		let sealed = try bundle()
		let clear = try ClientAuthBundle.seal(ICloudAuthLibraryTests.contents, name: "clear", certificateFingerprint: String(repeating: "a", count: 64), code: nil)
		let expired = try bundle("old", fingerprint: String(repeating: "b", count: 64), expiresIn: -60)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		defer { try? FileManager.default.removeItem(at: directory) }

		for bundle in [sealed, clear, expired] {
			try bundle.encoded().write(to: directory.appending(path: bundle.fileName))
		}

		let library = ICloudAuthLibrary(defaults: defaults(), keyValueStorage: storage, hasICloudDrive: true)

		try library.chooseFolder(directory)
		await library.refresh()

		#expect(library.entries.count == 3)
		#expect(ClientAuthKeyValue.entries(in: storage).map(\.bundle.name).sorted() == ["clear", "tv"])

		// What Apple TV does after an import: the file is still listed here, and its copy stays removed.
		ClientAuthKeyValue.remove(certificateFingerprint: Self.fingerprint, from: storage)
		await library.refresh()

		#expect(ClientAuthKeyValue.entries(in: storage).map(\.bundle.name) == ["clear"])

		// Another iPhone, which never listed this file, doesn't put it back either.
		let other = ICloudAuthLibrary(defaults: defaults(), keyValueStorage: storage, hasICloudDrive: true)

		try other.chooseFolder(directory)
		await other.refresh()

		#expect(ClientAuthKeyValue.entries(in: storage).map(\.bundle.name) == ["clear"])
		#expect(storage.values[ClientAuthKeyValue.key(certificateFingerprint: Self.fingerprint)!] == nil)
	}

	@Test("A certificate of the same CA is for this server, whatever name it gives the host")
	func sameServiceUnderAnotherName() throws {
		func entry(_ name: String, host: String, ca: String) throws -> AuthBundleEntry {
			let service = ClientAuthBundle.ServiceHint(host: host, port: 5101, caFingerprint: ca)
			let header = try ClientAuthBundle.seal(ICloudAuthLibraryTests.contents, name: name, service: service, code: Self.code, iterations: 1_000)

			return AuthBundleEntry(url: URL(fileURLWithPath: "/\(name).cakerauth"), source: .folder, header: header, isDownloaded: true, problem: nil)
		}

		let entries = [
			try entry("bonjour", host: "mac.local", ca: "sha256:aa"),
			try entry("router", host: "mac-1.home", ca: "sha256:aa"),
			try entry("elsewhere", host: "other.local", ca: "sha256:bb"),
		]
		let authority = AuthBundleEntry.authority(of: entries, host: "mac.local")

		#expect(authority == "sha256:aa")
		#expect(entries.filter { $0.isEligible(host: "mac.local", caFingerprint: authority) }.map(\.name) == ["bonjour", "router"])
		#expect(AuthBundleEntry.authority(of: entries, host: "") == nil)
		#expect(AuthBundleEntry.authority(of: entries, host: "192.168.1.10") == nil)
	}

	@Test("iPhone lists a copy whose file isn't there, and deletes that file once it arrives after an import")
	@MainActor
	func copyBeforeItsFile() async throws {
		let storage = MemoryKeyValueStorage()
		let directory = FileManager.default.temporaryDirectory.appending(path: "icloud-kvs-\(UUID().uuidString)", directoryHint: .isDirectory)
		let sealed = try bundle()
		let file = directory.appending(path: "tv-0123456789abcdef.cakerauth")

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		defer { try? FileManager.default.removeItem(at: directory) }

		ClientAuthKeyValue.save(sealed, to: storage)

		let library = ICloudAuthLibrary(defaults: defaults(), keyValueStorage: storage, hasICloudDrive: true)

		try library.chooseFolder(directory)
		await library.refresh()

		let copy = try #require(library.entries.first)

		#expect(library.entries.count == 1 && copy.source == .keyValue)
		#expect(try await library.open(copy, code: Self.code) == ICloudAuthLibraryTests.contents)

		// A placeholder of the file, not yet downloaded, is the same certificate.
		let placeholder = AuthBundleEntry(url: file, source: .folder, header: nil, isDownloaded: false, problem: nil)

		#expect(ICloudAuthLibrary.isFile(placeholder, of: copy))

		try await library.remove(copy)

		#expect(ClientAuthKeyValue.entries(in: storage).isEmpty)

		try sealed.encoded().write(to: file)
		await library.refresh()

		#expect(library.entries.isEmpty)
		#expect(ClientAuthKeyValue.entries(in: storage).isEmpty)
		#expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) == false)
	}
}
