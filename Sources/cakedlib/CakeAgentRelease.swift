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
			}

			let tag_name: String
			let assets: [Asset]
		}

		guard let release = try? JSONDecoder().decode(Release.self, from: data), components(of: release.tag_name) != nil else {
			return nil
		}

		let published = Set(release.assets.map { $0.name })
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
	struct Record: Codable, Equatable {
		let version: String
		let checkedAt: Date
	}

	/// How long an answer of GitHub is trusted.
	static let timeToLive: TimeInterval = 3600
	/// How long a failed request holds off the next one.
	static let retryDelay: TimeInterval = 300

	private struct State {
		var record: Record?
		var failedAt: Date?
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

		guard let version = self.fetch(), CakeAgentRelease.components(of: version) != nil else {
			self.state.withLock { $0.failedAt = self.now() }

			return self.usable(record)
		}

		let fetched = Record(version: version, checkedAt: self.now())

		self.state.withLock {
			$0.record = fetched
			$0.failedAt = nil
		}

		if let cacheURL, let data = try? JSONEncoder().encode(fetched) {
			try? data.write(to: cacheURL, options: .atomic)
		}

		return self.usable(fetched)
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

	/// The most recent of what this process and the others know.
	private func knownRecord(cacheURL: URL?) -> Record? {
		let stored = cacheURL
			.flatMap { try? Data(contentsOf: $0) }
			.flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
			.flatMap { CakeAgentRelease.components(of: $0.version) != nil ? $0 : nil }

		return self.state.withLock { state in
			if let stored, state.record.map({ $0.checkedAt < stored.checkedAt }) ?? true {
				state.record = stored
			}

			return state.record
		}
	}

	private func isDue(_ record: Record?) -> Bool {
		let now = self.now()

		if let record {
			let age = now.timeIntervalSince(record.checkedAt)

			// A date in the future (the clock moved back) must not freeze the answer
			if age >= 0 && age < Self.timeToLive {
				return false
			}
		}

		guard let failedAt = self.state.withLock({ $0.failedAt }) else {
			return true
		}

		return now.timeIntervalSince(failedAt) >= Self.retryDelay
	}

	private func usable(_ record: Record?) -> String {
		guard let record, CakeAgentRelease.isOlder(record.version, than: self.minimumVersion) == false else {
			return self.minimumVersion
		}

		return record.version
	}
}
