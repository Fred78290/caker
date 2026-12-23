import CakeAgentLib
import Foundation
import GRPCLib
import Synchronization

/// The cakeagent release the guests get: the latest one published on GitHub. Its tag is also the version the agent
/// reports (`v<BASE_VERSION>.<commit count>`).
public enum CakeAgentRelease {
	/// The oldest release this build works with. It is what gets installed while GitHub has never answered (offline,
	/// rate limited), and a published release older than it is never used.
	public static let minimumVersion = "v1.0.353"

	private static let latestReleaseURL = URL(string: "https://api.github.com/repos/Fred78290/cakeagent/releases/latest")!

	private static let shared = CakeAgentReleaseResolver(minimumVersion: minimumVersion, fetch: { fetchLatestVersion() })

	/// The latest release, asking GitHub when the known answer is more than an hour old. May block for a few seconds:
	/// not for the main thread. Read it once per operation, so that everything it installs and checks is the same release.
	public static func latestVersion(runMode: Utils.RunMode) -> String {
		shared.latestVersion(cacheURL: cacheURL(runMode: runMode))
	}

	/// What is already known, without waiting: an old answer is refreshed in the background. For the main thread.
	public static func knownVersion(runMode: Utils.RunMode) -> String {
		shared.knownVersion(cacheURL: cacheURL(runMode: runMode))
	}

	/// Where a release publishes `asset`, such as `cakeagent-linux-arm64`.
	static func downloadURL(version: String, asset: String) -> URL? {
		URL(string: "https://github.com/Fred78290/cakeagent/releases/download/\(version)/\(asset)")
	}

	/// True when a guest running `version` needs nothing from a host that installs `expected`: the same build, or a newer
	/// release. A host whose answer is older than the guest's agent must not downgrade it.
	public static func isCurrent(_ version: String, expected: String) -> Bool {
		version == expected || (components(of: version) != nil && components(of: expected) != nil && isOlder(version, than: expected) == false)
	}

	/// True when `version` is older than `reference`, or isn't a release at all (a development build of the agent).
	public static func isOlder(_ version: String, than reference: String) -> Bool {
		guard let version = components(of: version) else {
			return true
		}

		guard let reference = components(of: reference) else {
			return false
		}

		return version.lexicographicallyPrecedes(reference)
	}

	/// The numbers of a `v1.2.3` tag, `nil` for anything else. The tag ends up in a URL and in a script the guest runs
	/// as root, so nothing else is accepted from GitHub or from the cache file.
	static func components(of version: String) -> [Int]? {
		guard version.hasPrefix("v") else {
			return nil
		}

		let parts = version.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
		let numbers = parts.compactMap { part in
			part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
		}

		return parts.count == 3 && numbers.count == 3 ? numbers : nil
	}

	/// The tag of a `releases/latest` answer, `nil` unless the release already carries every agent this host can ask
	/// for: the assets are uploaded after the release is created.
	static func releaseVersion(from data: Data, arch: String) -> String? {
		struct Release: Decodable {
			struct Asset: Decodable {
				let name: String
				let state: String
			}

			let tag_name: String
			let assets: [Asset]
		}

		guard let release = try? JSONDecoder().decode(Release.self, from: data), components(of: release.tag_name) != nil else {
			return nil
		}

		// An upload that failed leaves an empty asset behind, under the same name and in another state
		let published = Set(release.assets.filter { $0.state == "uploaded" }.map { $0.name })
		let needed = ["cakeagent-linux-\(arch)", "cakeagent-darwin-\(arch)", "cakeagent-windows-\(arch).exe"]

		return needed.allSatisfy { published.contains($0) } ? release.tag_name : nil
	}

	private static func cacheURL(runMode: Utils.RunMode) -> URL? {
		(try? Home(runMode: runMode))?.cakeHomeDirectory.appendingPathComponent("cakeagent-release.json", isDirectory: false)
	}

	private static func fetchLatestVersion() -> String? {
		var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)

		request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

		let answer = Mutex<Data?>(nil)
		let done = DispatchSemaphore(value: 0)
		let task = URLSession.shared.dataTask(with: request) { data, response, _ in
			if let http = response as? HTTPURLResponse, http.statusCode == 200 {
				answer.withLock { $0 = data }
			}

			done.signal()
		}

		task.resume()

		if done.wait(timeout: .now() + 6) == .timedOut {
			task.cancel()
		}

		guard let data = answer.withLock({ $0 }), let version = releaseVersion(from: data, arch: Architecture.current().rawValue) else {
			Logger("CakeAgentRelease").warn("Unable to get the latest cakeagent release from GitHub")

			return nil
		}

		return version
	}
}

/// Remembers the latest release, in memory and in a file of the cake home that the other processes (each VM, each
/// command) read, so GitHub is asked about once an hour: it limits anonymous callers to 60 requests an hour.
final class CakeAgentReleaseResolver: Sendable {
	/// What is in the cache file: the last answer, and the last failure to get one, which holds off every process.
	struct Record: Codable, Equatable {
		var version: String?
		var checkedAt: Date?
		var failedAt: Date?
	}

	/// How long an answer of GitHub is trusted.
	static let timeToLive: TimeInterval = 3600
	/// How long a failed request holds off the next one.
	static let retryDelay: TimeInterval = 300

	private struct State {
		var record = Record()
		var refreshing = false
	}

	private let state = Mutex(State())
	private let minimumVersion: String
	private let fetch: @Sendable () -> String?
	private let now: @Sendable () -> Date

	init(minimumVersion: String, fetch: @escaping @Sendable () -> String?, now: @escaping @Sendable () -> Date = { Date() }) {
		self.minimumVersion = minimumVersion
		self.fetch = fetch
		self.now = now
	}

	func latestVersion(cacheURL: URL?) -> String {
		let record = self.knownRecord(cacheURL: cacheURL)

		guard self.isDue(record) else {
			return self.usable(record)
		}

		let version = self.fetch().flatMap { CakeAgentRelease.components(of: $0) != nil ? $0 : nil }
		let now = self.now()

		let updated = self.withCacheLock(cacheURL) { locked in
			// Another process may have written while this one was asking: a failure must not erase its answer
			_ = self.knownRecord(cacheURL: cacheURL)

			let updated = self.state.withLock { state -> Record in
				if let version {
					state.record = Record(version: version, checkedAt: now)
				} else {
					state.record.failedAt = now
				}

				return state.record
			}

			// Without the lock, writing could erase what another process has just written
			if locked, let cacheURL, let data = try? JSONEncoder().encode(updated) {
				try? data.write(to: cacheURL, options: .atomic)
			}

			return updated
		}

		return self.usable(updated)
	}

	func knownVersion(cacheURL: URL?) -> String {
		let record = self.knownRecord(cacheURL: cacheURL)

		if self.isDue(record) {
			let start = self.state.withLock { state -> Bool in
				defer { state.refreshing = true }

				return state.refreshing == false
			}

			if start {
				DispatchQueue.global(qos: .utility).async {
					_ = self.latestVersion(cacheURL: cacheURL)
					self.state.withLock { $0.refreshing = false }
				}
			}
		}

		return self.usable(record)
	}

	/// Runs `body`, telling it whether this process is now the only one that may rewrite the cache file.
	private func withCacheLock<T>(_ cacheURL: URL?, _ body: (_ locked: Bool) -> T) -> T {
		guard let cacheURL else {
			return body(false)
		}

		// Read-only is enough to lock, and works on a lock file a root process created
		let descriptor = open(cacheURL.appendingPathExtension("lock").path(percentEncoded: false), O_RDONLY | O_CREAT | O_CLOEXEC, 0o644)

		guard descriptor >= 0 else {
			return body(false)
		}

		// Closing releases the lock
		defer { close(descriptor) }

		var result: Int32

		repeat {
			result = flock(descriptor, LOCK_EX)
		} while result != 0 && errno == EINTR

		return body(result == 0)
	}

	/// The most recent of what this process and the others know.
	private func knownRecord(cacheURL: URL?) -> Record {
		let stored = cacheURL
			.flatMap { try? Data(contentsOf: $0) }
			.flatMap { try? JSONDecoder().decode(Record.self, from: $0) }

		return self.state.withLock { state in
			guard let stored else {
				return state.record
			}

			if let version = stored.version, CakeAgentRelease.components(of: version) != nil, let checkedAt = stored.checkedAt,
				state.record.checkedAt.map({ $0 < checkedAt }) ?? true
			{
				state.record.version = version
				state.record.checkedAt = checkedAt
			}

			if let failedAt = stored.failedAt, state.record.failedAt.map({ $0 < failedAt }) ?? true {
				state.record.failedAt = failedAt
			}

			return state.record
		}
	}

	private func isDue(_ record: Record) -> Bool {
		let now = self.now()

		// A date in the future (the clock moved back) must not freeze the answer
		func isWithin(_ date: Date?, _ interval: TimeInterval) -> Bool {
			date.map { (0..<interval).contains(now.timeIntervalSince($0)) } ?? false
		}

		return isWithin(record.checkedAt, Self.timeToLive) == false && isWithin(record.failedAt, Self.retryDelay) == false
	}

	private func usable(_ record: Record) -> String {
		guard let version = record.version, CakeAgentRelease.isOlder(version, than: self.minimumVersion) == false else {
			return self.minimumVersion
		}

		return version
	}
}
