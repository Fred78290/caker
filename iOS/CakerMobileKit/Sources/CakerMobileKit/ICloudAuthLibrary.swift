//
//  ICloudAuthLibrary.swift
//  CakerMobileKit
//
//  The `<name>.cakerauth` bundles `caked auth create` leaves in iCloud: where they are, what is listed without opening
//  them, and how to open and remove one. The bundle format itself is `ClientAuthBundle`. Every device also lists the
//  copies in iCloud key-value storage (`ClientAuthKeyValue`), made by `auth create` and by iPhone and iPad, which copy
//  there the files they list: Apple TV has no iCloud Drive, and elsewhere a file can be slow to be sent or received.
//
import Foundation
import Observation

/// One bundle found in iCloud. Its header is readable without the pairing code; a bundle that is still in the cloud is listed by
/// file name only until it is downloaded.
public struct AuthBundleEntry: Identifiable, Equatable, Sendable {
	public enum Source: String, Sendable {
		/// The app's iCloud container, `Documents/Auth`.
		case container
		/// A folder the user picked, normally `iCloud Drive/Caker`.
		case folder
		/// A directory named by `CAKER_ICLOUD_AUTH_DIR` (debug builds only: tests and the simulator).
		case override
		/// iCloud key-value storage, where Apple TV looks. There is no file: `url` only holds the key, as its last component.
		case keyValue
	}

	public enum ExpiryState: Equatable, Sendable {
		case unknown
		case valid(days: Int)
		case expiresSoon(days: Int)
		case expired
	}

	public let url: URL
	public let source: Source
	/// The header, with the payload still sealed. `nil` while the file is not downloaded or when it can't be read.
	public let header: ClientAuthBundle?
	public let isDownloaded: Bool
	/// Why the file can't be used (not a bundle, made by a newer version), `nil` when it is fine or not yet downloaded.
	public let problem: String?

	public var id: String { url.path(percentEncoded: false) }

	public var name: String {
		header?.name ?? String(url.lastPathComponent.dropLast(ClientAuthBundle.fileExtension.count + 1))
	}

	public var isEncrypted: Bool { header?.encryption != nil }
	public var expiresAt: Date? { header?.expiresAt }
	public var service: ClientAuthBundle.ServiceHint? { header?.service }

	public func expiry(now: Date = Date()) -> ExpiryState {
		guard let expiresAt else {
			return .unknown
		}

		guard expiresAt > now else {
			return .expired
		}

		let days = Calendar.current.dateComponents([.day], from: now, to: expiresAt).day ?? 0

		return days < 14 ? .expiresSoon(days: days) : .valid(days: days)
	}

	/// How well this bundle fits a server being edited: 2 when the CA is the same, 1 when the host is the same, else 0.
	public func relevance(host: String, caFingerprint: String?) -> Int {
		Self.relevance(of: service, host: host, caFingerprint: caFingerprint)
	}

	/// Whether the bundle can be used for the server being edited: not expired, and not made for another server. One that is still
	/// downloading or names no server can't be judged and stays, as does any bundle when there is nothing to compare it to.
	public func isEligible(host: String, caFingerprint: String?, now: Date = Date()) -> Bool {
		if expiry(now: now) == .expired {
			return false
		}

		guard host.isEmpty == false || caFingerprint != nil, service?.host != nil || service?.caFingerprint != nil else {
			return true
		}

		return relevance(host: host, caFingerprint: caFingerprint) > 0
	}

	/// The CA of the service at `host`, for a server that has none imported yet: the one of the newest certificate naming that
	/// host. A service goes by several names (`.local`, the name the router gives), and its CA tells they are the same.
	public static func authority(of entries: [AuthBundleEntry], host: String) -> String? {
		entries.filter { $0.relevance(host: host, caFingerprint: nil) > 0 && $0.service?.caFingerprint != nil }
			.max { ($0.header?.createdAt ?? .distantPast) < ($1.header?.createdAt ?? .distantPast) }?
			.service?.caFingerprint
	}

	/// The same for a bundle's service hint, whether it was listed or opened from a file.
	public static func relevance(of service: ClientAuthBundle.ServiceHint?, host: String, caFingerprint: String?) -> Int {
		if let wanted = caFingerprint, let hint = service?.caFingerprint, wanted.caseInsensitiveCompare(hint) == .orderedSame {
			return 2
		}

		if host.isEmpty == false, let hint = service?.host, hint.caseInsensitiveCompare(host) == .orderedSame {
			return 1
		}

		return 0
	}
}

@MainActor
@Observable
public final class ICloudAuthLibrary {
	public nonisolated static let containerIdentifier = "iCloud.com.aldunelabs.caker"
	public nonisolated static let overrideVariable = "CAKER_ICLOUD_AUTH_DIR"
	nonisolated static let folderBookmarkKey = "ICloudAuthFolderBookmark"
	nonisolated static let importedKeysKey = "ICloudAuthImportedKeys"

	public enum LibraryError: Error, LocalizedError, Equatable {
		case notDownloaded

		public var errorDescription: String? {
			switch self {
			case .notDownloaded:
				String(localized: "The file is still downloading from iCloud. Try again in a moment")
			}
		}
	}

	public private(set) var entries: [AuthBundleEntry] = []
	public private(set) var isRefreshing = false
	/// Why the list is empty, or what to do about it. `nil` while there is something to show.
	public private(set) var notice: String?
	/// Whether the list can't work without the user picking the iCloud Drive folder.
	public private(set) var needsFolder = false
	public private(set) var folderName: String?

	private let defaults: UserDefaults
	private let keyValueStorage: ClientAuthKeyValueStorage?
	private let hasICloudDrive: Bool
	/// Listed instead of iCloud when set.
	private let overrideDirectory: URL?

	public init(
		defaults: UserDefaults = .standard, keyValueStorage: ClientAuthKeyValueStorage? = ICloudAuthLibrary.deviceKeyValueStorage, hasICloudDrive: Bool = ICloudAuthLibrary.thisDeviceHasICloudDrive,
		overrideDirectory: URL? = ICloudAuthLibrary.environmentOverrideDirectory()
	) {
		self.defaults = defaults
		self.keyValueStorage = keyValueStorage
		self.hasICloudDrive = hasICloudDrive
		self.overrideDirectory = overrideDirectory
		self.folderName = Self.bookmarkedFolder(defaults)?.lastPathComponent
	}

	/// iCloud key-value storage, `nil` on the Mac (where this package is only built for its tests).
	public nonisolated static var deviceKeyValueStorage: ClientAuthKeyValueStorage? {
		#if os(macOS)
			nil
		#else
			NSUbiquitousKeyValueStore.default
		#endif
	}

	/// iPhone and iPad have the files of iCloud Drive; Apple TV has none.
	public nonisolated static var thisDeviceHasICloudDrive: Bool {
		#if os(tvOS)
			false
		#else
			true
		#endif
	}

	/// The directory `CAKER_ICLOUD_AUTH_DIR` names, in debug builds only.
	public nonisolated static func environmentOverrideDirectory(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
		#if DEBUG
			if let path = environment[overrideVariable], path.isEmpty == false {
				return URL(fileURLWithPath: path, isDirectory: true)
			}
		#endif

		return nil
	}

	// MARK: Folder chosen by the user (the fallback when the app has no iCloud container)

	/// Remembers a folder picked with the document picker, so the next refresh reads it without asking again.
	public func chooseFolder(_ url: URL) throws {
		let accessing = url.startAccessingSecurityScopedResource()

		defer {
			if accessing {
				url.stopAccessingSecurityScopedResource()
			}
		}

		defaults.set(try url.bookmarkData(), forKey: Self.folderBookmarkKey)
		folderName = url.lastPathComponent
	}

	public func forgetFolder() {
		defaults.removeObject(forKey: Self.folderBookmarkKey)
		folderName = nil
	}

	private nonisolated static func bookmarkedFolder(_ defaults: UserDefaults) -> URL? {
		guard let data = defaults.data(forKey: folderBookmarkKey) else {
			return nil
		}

		var stale = false

		return try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
	}

	// MARK: Listing

	/// Looks again, asking iCloud to download what is still in the cloud. Safe to call from `.refreshable`.
	public func refresh() async {
		guard isRefreshing == false else {
			return
		}

		isRefreshing = true

		keyValueStorage?.synchronize()

		let defaults = self.defaults
		let overrideDirectory = self.overrideDirectory
		// Without iCloud Drive the storage is the place to look in, and there is no folder to ask for.
		let listsKeyValue = keyValueStorage != nil && hasICloudDrive == false
		let result = await Task.detached(priority: .userInitiated) { Self.gather(defaults: defaults, listsKeyValue: listsKeyValue, overrideDirectory: overrideDirectory) }.value
		let files = await removingImported(result.entries)

		shareWithAppleTV(files)

		// Read once the files are gathered, so what arrived meanwhile is included. A file that is here stands for its copy.
		let stored = keyValueStorage.map { Self.entries(inKeyValue: $0) } ?? []

		entries = Self.sorted(files + stored.filter { copy in files.contains { Self.isFile($0, of: copy) } == false })
		notice = entries.isEmpty ? result.notice : nil
		needsFolder = result.needsFolder
		isRefreshing = false
	}

	/// Apple TV can't read the files, so iPhone and iPad copy the ones they list to key-value storage. A copy removed since
	/// (by Apple TV after an import, or by `auth delete`) is marked there, and no device puts it back.
	private func shareWithAppleTV(_ listed: [AuthBundleEntry]) {
		guard hasICloudDrive, let keyValueStorage else {
			return
		}

		ClientAuthKeyValue.prune(keyValueStorage)

		let stored = Set(ClientAuthKeyValue.entries(in: keyValueStorage).map(\.key))

		for entry in listed where entry.expiry() != .expired {
			guard let bundle = entry.header, let key = bundle.certificateFingerprint.flatMap(ClientAuthKeyValue.key(certificateFingerprint:)) else {
				continue
			}

			if stored.contains(key) == false {
				ClientAuthKeyValue.save(bundle, to: keyValueStorage)
			}
		}
	}

	/// Deletes the files of certificates that were imported from their copy with removal on, now that they are here.
	private func removingImported(_ files: [AuthBundleEntry]) async -> [AuthBundleEntry] {
		let imported = Set(defaults.stringArray(forKey: Self.importedKeysKey) ?? [])
		var kept: [AuthBundleEntry] = []

		for file in files {
			guard let key = Self.key(of: file), imported.contains(key) else {
				kept.append(file)
				continue
			}

			do {
				try await remove(file)
			} catch {
				kept.append(file)
			}
		}

		return kept
	}

	/// The key of an entry's certificate in the storage, when its header is known.
	private nonisolated static func key(of entry: AuthBundleEntry) -> String? {
		entry.header?.certificateFingerprint.flatMap(ClientAuthKeyValue.key(certificateFingerprint:))
	}

	/// Whether `file` is the certificate of this copy: by its fingerprint, or, while it is still in the cloud, by the digits of
	/// the fingerprint `auth create` ends its name with.
	nonisolated static func isFile(_ file: AuthBundleEntry, of copy: AuthBundleEntry) -> Bool {
		if let own = key(of: file) {
			return own == key(of: copy)
		}

		let digits = copy.url.lastPathComponent.dropFirst(ClientAuthKeyValue.keyPrefix.count).prefix(16)

		return file.url.deletingPathExtension().lastPathComponent.hasSuffix("-\(digits)")
	}

	/// The bundles of the key-value storage. They are whole, so there is nothing to download.
	nonisolated static func entries(inKeyValue storage: ClientAuthKeyValueStorage) -> [AuthBundleEntry] {
		ClientAuthKeyValue.entries(in: storage).compactMap { key, bundle in
			URL(string: "icloud-key-value:///\(key)").map {
				AuthBundleEntry(url: $0, source: .keyValue, header: bundle, isDownloaded: true, problem: nil)
			}
		}
	}

	struct Gathered {
		var entries: [AuthBundleEntry] = []
		var notice: String?
		var needsFolder = false
	}

	/// Everything `refresh` does, off the main thread: the container (which may need to be created or waited for) and the chosen
	/// folder, or the override directory alone.
	nonisolated static func gather(defaults: UserDefaults, listsKeyValue: Bool = false, overrideDirectory: URL? = nil) -> Gathered {
		var found: [AuthBundleEntry] = []
		// The key-value storage is a place to look in: with it there is no folder to ask for.
		var sawLocation = listsKeyValue
		var result = Gathered()

		if let overrideDirectory {
			found += scan(directory: overrideDirectory, source: .override, download: true)
			result.entries = sorted(found)
			result.notice = result.entries.isEmpty ? emptyNotice : nil

			return result
		}

		if let container = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier) {
			let directory = container.appending(path: "Documents/Auth", directoryHint: .isDirectory)

			sawLocation = true
			wakeUp(directory: directory)
			found += scan(directory: directory, source: .container, download: true)
		}

		if let folder = bookmarkedFolder(defaults) {
			let accessing = folder.startAccessingSecurityScopedResource()

			defer {
				if accessing {
					folder.stopAccessingSecurityScopedResource()
				}
			}

			sawLocation = true
			found += scan(directory: folder, source: .folder, download: true)
		}

		var seen = Set<String>()

		result.entries = sorted(found.filter { seen.insert($0.url.lastPathComponent).inserted })

		if sawLocation == false {
			result.needsFolder = true
			result.notice = String(localized: "iCloud is not available for Caker. Sign in to iCloud and turn iCloud Drive on, or choose the Caker folder of iCloud Drive.")
		} else if result.entries.isEmpty {
			result.notice = emptyNotice
		}

		return result
	}

	private nonisolated static var emptyNotice: String {
		String(localized: "No certificate in iCloud. Run `cakectl auth create <name>` on the Mac, wait a moment and pull down to refresh.")
	}

	private nonisolated static func sorted(_ entries: [AuthBundleEntry]) -> [AuthBundleEntry] {
		entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	/// Lists the bundles of a directory. A file that is still in the cloud shows as a hidden `.<name>.icloud` placeholder (or as a
	/// file whose download status is `notDownloaded`): it is listed under its real name and, with `download`, asked for.
	nonisolated static func scan(directory: URL, source: AuthBundleEntry.Source, download: Bool = false) -> [AuthBundleEntry] {
		guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey], options: []) else {
			return []
		}

		let suffix = "." + ClientAuthBundle.fileExtension
		var entries: [AuthBundleEntry] = []

		for item in items {
			var fileName = item.lastPathComponent
			var inCloud = false

			if fileName.hasPrefix("."), fileName.hasSuffix(".icloud") {
				fileName = String(fileName.dropFirst().dropLast(".icloud".count))
				inCloud = true
			}

			guard fileName.hasSuffix(suffix) else {
				continue
			}

			let url = directory.appending(path: fileName, directoryHint: .notDirectory)

			if inCloud == false, (try? item.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus == .notDownloaded {
				inCloud = true
			}

			if inCloud {
				if download {
					try? FileManager.default.startDownloadingUbiquitousItem(at: url)
				}

				entries.append(AuthBundleEntry(url: url, source: source, header: nil, isDownloaded: false, problem: nil))
				continue
			}

			do {
				let header = try ClientAuthBundle.decode(try Data(contentsOf: item))

				entries.append(AuthBundleEntry(url: url, source: source, header: header, isDownloaded: true, problem: nil))
			} catch {
				entries.append(AuthBundleEntry(url: url, source: source, header: nil, isDownloaded: true, problem: error.localizedDescription))
			}
		}

		return entries
	}

	/// iCloud only tells an app about files a peer added once a metadata query runs on them, so run one briefly.
	private nonisolated static func wakeUp(directory: URL) {
		let semaphore = DispatchSemaphore(value: 0)
		let box = QueryBox()

		DispatchQueue.main.async {
			let query = NSMetadataQuery()

			query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
			query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*.\(ClientAuthBundle.fileExtension)")
			box.query = query
			box.observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main) { _ in
				semaphore.signal()
			}

			if query.start() == false {
				semaphore.signal()
			}
		}

		_ = semaphore.wait(timeout: .now() + 4)

		DispatchQueue.main.async {
			box.query?.stop()

			if let observer = box.observer {
				NotificationCenter.default.removeObserver(observer)
			}
		}
	}

	private final class QueryBox: @unchecked Sendable {
		var query: NSMetadataQuery?
		var observer: NSObjectProtocol?
	}

	// MARK: Open and remove

	/// Decrypts a bundle. A file still in the cloud is downloaded first (the coordinated read waits for it).
	public func open(_ entry: AuthBundleEntry, code: String?) async throws -> ClientAuthBundle.Contents {
		if entry.source == .keyValue, let bundle = entry.header {
			return try await Task.detached(priority: .userInitiated) { try bundle.open(code: code) }.value
		}

		let url = entry.url
		let folder = entry.source == .folder ? Self.bookmarkedFolder(defaults) : nil

		return try await Task.detached(priority: .userInitiated) {
			let accessing = folder?.startAccessingSecurityScopedResource() ?? false

			defer {
				if accessing {
					folder?.stopAccessingSecurityScopedResource()
				}
			}

			return try ClientAuthBundle.decode(try Self.coordinatedRead(url)).open(code: code)
		}.value
	}

	/// Opens a bundle the user picked with the document picker.
	public nonisolated static func open(fileAt url: URL, code: String?) throws -> (header: ClientAuthBundle, contents: ClientAuthBundle.Contents) {
		let accessing = url.startAccessingSecurityScopedResource()

		defer {
			if accessing {
				url.stopAccessingSecurityScopedResource()
			}
		}

		let bundle = try ClientAuthBundle.decode(try coordinatedRead(url))

		return (bundle, try bundle.open(code: code))
	}

	/// Reads a bundle's header, to decide whether to ask for a pairing code.
	public nonisolated static func header(ofFileAt url: URL) throws -> ClientAuthBundle {
		let accessing = url.startAccessingSecurityScopedResource()

		defer {
			if accessing {
				url.stopAccessingSecurityScopedResource()
			}
		}

		return try ClientAuthBundle.decode(try coordinatedRead(url))
	}

	/// Deletes the file, so a private key doesn't stay in the cloud once it is in the keychain, and the copy in key-value
	/// storage with it. An entry of that storage removes the copy, and on iPhone and iPad its file once it arrives; Apple TV
	/// can't reach the file.
	public func remove(_ entry: AuthBundleEntry) async throws {
		if entry.source == .keyValue {
			let key = entry.url.lastPathComponent

			// The file isn't here: it goes when it arrives (`removingImported`).
			if hasICloudDrive {
				defaults.set(Set(defaults.stringArray(forKey: Self.importedKeysKey) ?? []).union([key]).sorted(), forKey: Self.importedKeysKey)
			}

			if let keyValueStorage {
				ClientAuthKeyValue.remove(key: key, from: keyValueStorage)
			}
			entries.removeAll { $0.id == entry.id }

			return
		}

		let url = entry.url
		let folder = entry.source == .folder ? Self.bookmarkedFolder(defaults) : nil
		// Read before the file goes, for an entry that was listed while still in the cloud.
		let fingerprint = entry.header?.certificateFingerprint ?? (keyValueStorage == nil ? nil : (try? Self.header(ofFileAt: url))?.certificateFingerprint)

		try await Task.detached(priority: .userInitiated) {
			let accessing = folder?.startAccessingSecurityScopedResource() ?? false

			defer {
				if accessing {
					folder?.stopAccessingSecurityScopedResource()
				}
			}

			try Self.coordinatedDelete(url)
		}.value

		if let fingerprint, let keyValueStorage {
			ClientAuthKeyValue.remove(certificateFingerprint: fingerprint, from: keyValueStorage)
		}

		entries.removeAll { $0.id == entry.id }
	}

	nonisolated static func coordinatedRead(_ url: URL) throws -> Data {
		var coordinationError: NSError?
		var outcome: Result<Data, Error>?

		NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
			outcome = Result { try Data(contentsOf: readable) }
		}

		if let coordinationError {
			throw coordinationError
		}

		return try outcome?.get() ?? { throw LibraryError.notDownloaded }()
	}

	nonisolated static func coordinatedDelete(_ url: URL) throws {
		var coordinationError: NSError?
		var outcome: Result<Void, Error>?

		NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { deletable in
			outcome = Result { try FileManager.default.removeItem(at: deletable) }
		}

		if let coordinationError {
			throw coordinationError
		}

		try outcome?.get()
	}
}
