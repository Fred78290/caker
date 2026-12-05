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

			defer {
				unsetenv(ICloudAuthLibrary.overrideVariable)
				try? FileManager.default.removeItem(at: directory)
			}

			setenv(ICloudAuthLibrary.overrideVariable, directory.path(percentEncoded: false), 1)

			let library = ICloudAuthLibrary(defaults: UserDefaults(suiteName: "icloud-auth-tests-\(UUID().uuidString)")!)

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
