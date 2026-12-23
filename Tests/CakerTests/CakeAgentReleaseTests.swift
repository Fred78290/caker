//
//  CakeAgentReleaseTests.swift
//  CakerTests
//
//  Never talks to GitHub: the resolver is given its answers and a temporary cache file.
//

import Foundation
import Synchronization
import XCTest

@testable import CakedLib

final class CakeAgentReleaseTests: XCTestCase {
	private final class GitHub: Sendable {
		private let state: Mutex<(answer: String?, requests: Int, now: Date)>

		init(answer: String?) {
			self.state = Mutex((answer: answer, requests: 0, now: Date(timeIntervalSince1970: 1_000_000)))
		}

		var requests: Int { state.withLock { $0.requests } }
		var now: Date { state.withLock { $0.now } }

		func answers(_ answer: String?) { state.withLock { $0.answer = answer } }
		func wait(_ interval: TimeInterval) { state.withLock { $0.now.addTimeInterval(interval) } }

		func latest() -> String? {
			state.withLock {
				$0.requests += 1

				return $0.answer
			}
		}

		func resolver() -> CakeAgentReleaseResolver {
			CakeAgentReleaseResolver(minimumVersion: "v1.0.10", fetch: { self.latest() }, now: { self.now })
		}
	}

	private var cacheURL: URL!

	override func setUp() {
		super.setUp()
		cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("cakeagent-release-\(UUID().uuidString).json")
	}

	override func tearDown() {
		try? FileManager.default.removeItem(at: cacheURL)
		try? FileManager.default.removeItem(at: cacheURL.appendingPathExtension("lock"))
		super.tearDown()
	}

	func testLatestReleaseIsAskedOnceUntilItExpires() {
		let github = GitHub(answer: "v1.0.20")
		let resolver = github.resolver()

		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.20")

		github.answers("v1.0.21")
		github.wait(CakeAgentReleaseResolver.timeToLive - 1)
		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(github.requests, 1)

		github.wait(2)
		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.21")
		XCTAssertEqual(github.requests, 2)
	}

	func testAnotherProcessReusesTheCacheFile() {
		let github = GitHub(answer: "v1.0.20")

		XCTAssertEqual(github.resolver().latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(github.resolver().latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(github.requests, 1)
	}

	func testUnreachableGitHubFallsBackToTheMinimumThenHoldsOff() {
		let github = GitHub(answer: nil)
		let resolver = github.resolver()

		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.10")
		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.10")
		XCTAssertEqual(github.requests, 1)

		github.answers("v1.0.20")
		github.wait(CakeAgentReleaseResolver.retryDelay)
		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.20")
	}

	func testAFailureHoldsOffTheOtherProcessesToo() {
		let github = GitHub(answer: nil)

		XCTAssertEqual(github.resolver().latestVersion(cacheURL: cacheURL), "v1.0.10")
		XCTAssertEqual(github.resolver().latestVersion(cacheURL: cacheURL), "v1.0.10")
		XCTAssertEqual(github.requests, 1)

		github.answers("v1.0.20")
		github.wait(CakeAgentReleaseResolver.retryDelay)
		XCTAssertEqual(github.resolver().latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(github.requests, 2)
	}

	func testAFailureKeepsAnAnswerWrittenWhileItWaited() {
		let github = GitHub(answer: "v1.0.20")
		let cacheURL: URL = self.cacheURL
		// Another process gets its answer while this one is still asking, then this one fails
		let slow = CakeAgentReleaseResolver(minimumVersion: "v1.0.10", fetch: {
			_ = github.resolver().latestVersion(cacheURL: cacheURL)

			return nil
		}, now: { github.now })

		XCTAssertEqual(slow.latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(github.resolver().latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(github.requests, 1)
	}

	func testAnAnswerArrivingAfterAFailureIsSeenAtTheNextLook() {
		let github = GitHub(answer: nil)
		let waiting = github.resolver()
		let cacheURL: URL = self.cacheURL
		// The other request fails while this one is still on its way
		let slow = CakeAgentReleaseResolver(minimumVersion: "v1.0.10", fetch: {
			XCTAssertEqual(waiting.latestVersion(cacheURL: cacheURL), "v1.0.10")

			return "v1.0.20"
		}, now: { github.now })

		XCTAssertEqual(slow.latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertEqual(waiting.latestVersion(cacheURL: cacheURL), "v1.0.20")
	}

	func testNothingIsWrittenWithoutTheLock() throws {
		let lockPath = cacheURL.appendingPathExtension("lock").path(percentEncoded: false)

		XCTAssertTrue(FileManager.default.createFile(atPath: lockPath, contents: nil, attributes: [.posixPermissions: 0]))

		XCTAssertEqual(GitHub(answer: "v1.0.20").resolver().latestVersion(cacheURL: cacheURL), "v1.0.20")
		XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path(percentEncoded: false)))
	}

	func testUnreachableGitHubKeepsTheLastAnswer() {
		let github = GitHub(answer: "v1.0.20")
		let resolver = github.resolver()

		_ = resolver.latestVersion(cacheURL: cacheURL)
		github.answers(nil)
		github.wait(CakeAgentReleaseResolver.timeToLive)

		XCTAssertEqual(resolver.latestVersion(cacheURL: cacheURL), "v1.0.20")
	}

	func testReleaseOlderThanTheMinimumIsNotUsed() {
		XCTAssertEqual(GitHub(answer: "v1.0.9").resolver().latestVersion(cacheURL: cacheURL), "v1.0.10")
	}

	func testAnythingButAReleaseTagIsRefused() throws {
		try Data(#"{"version":"v1.0.99; rm -rf /","checkedAt":0}"#.utf8).write(to: cacheURL)

		XCTAssertEqual(GitHub(answer: "v1.0.30/../x").resolver().latestVersion(cacheURL: cacheURL), "v1.0.10")
	}

	func testVersionsCompareByNumber() {
		XCTAssertTrue(CakeAgentRelease.isOlder("v1.0.9", than: "v1.0.10"))
		XCTAssertFalse(CakeAgentRelease.isOlder("v1.0.10", than: "v1.0.10"))
		XCTAssertFalse(CakeAgentRelease.isOlder("v1.1.0", than: "v1.0.99"))
		XCTAssertTrue(CakeAgentRelease.isOlder("v0.0.0-unset", than: "v1.0.10"))
		XCTAssertTrue(CakeAgentRelease.isOlder("", than: "v1.0.10"))
	}

	func testReleaseIsUsedOnlyOnceItsAgentsArePublished() {
		func answer(_ assets: [String], failed: String? = nil) -> Data {
			let list = assets.map { #"{"name":"\#($0)","state":"\#($0 == failed ? "starter" : "uploaded")"}"# }.joined(separator: ",")

			return Data(#"{"tag_name":"v1.0.20","assets":[\#(list)]}"#.utf8)
		}

		let all = ["cakeagent-linux-arm64", "cakeagent-darwin-arm64", "cakeagent-windows-arm64.exe"]

		XCTAssertEqual(CakeAgentRelease.releaseVersion(from: answer(all), arch: "arm64"), "v1.0.20")
		XCTAssertNil(CakeAgentRelease.releaseVersion(from: answer(Array(all.dropLast())), arch: "arm64"))
		XCTAssertNil(CakeAgentRelease.releaseVersion(from: answer(all, failed: all.last), arch: "arm64"))
		XCTAssertNil(CakeAgentRelease.releaseVersion(from: answer(all), arch: "amd64"))
		XCTAssertNil(CakeAgentRelease.releaseVersion(from: Data(#"{"message":"rate limit"}"#.utf8), arch: "arm64"))
	}
}
