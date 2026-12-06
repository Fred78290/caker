import Foundation
import XCTest

@testable import CakedLib

/// Deleting a cached stream image or a network removes its files, not only its entry.
final class CacheAndNetworkCleanupTests: XCTestCase {
	private var root: URL!

	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: root)
	}

	/// What `DeleteHandler` does for a `ubuntu://` or `images://` entry: the image's purgeable, found by fingerprint,
	/// deletes the entry and its `<fingerprint>/disk.img` folder. `deleteCache` alone left the image on disk.
	func testDeletingAStreamImageRemovesItsFolderAndEntry() throws {
		let cache = try SimpleStreamsImageCache(name: "cloud-images.example.com", root: root, runMode: .user)
		let folder = cache.baseURL.appendingPathComponent("abc123", isDirectory: true)

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		XCTAssertTrue(FileManager.default.createFile(atPath: folder.appendingPathComponent("disk.img").path, contents: Data("disk".utf8)))
		try cache.addCache(name: "Ubuntu 26.04 LTS", fingerprint: "abc123", url: URL(string: "https://cloud-images.example.com/disk.img")!, kind: .image, alias: nil)
		try cache.addCache(name: "images.json", fingerprint: "etag-1", url: URL(string: "https://cloud-images.example.com/images.json")!, kind: .index, alias: ["images.json"])

		let purgeables = try cache.purgeables(remote: "ubuntu")

		XCTAssertNil(purgeables.first { $0.fingerprint == "etag-1" }, "an index is not an image: it has no folder to delete")

		let image = try XCTUnwrap(purgeables.first { $0.fingerprint == "abc123" })

		try image.delete()

		XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
		XCTAssertNil(cache.getCache(fingerprint: "abc123"))
		XCTAssertNotNil(cache.getCache(fingerprint: "etag-1"), "only the deleted image goes")
	}

	/// The web UI's remote browser flagged images as cached because `findCache(fingerprintOrAlias:)` is a substring match and
	/// Ubuntu's one-letter series aliases (`b`, `c`, `d`...) are contained in nearly every fingerprint.
	func testAnImageIsCachedOnlyByItsOwnFingerprintAndOnlyWithItsDisk() throws {
		let cache = try SimpleStreamsImageCache(name: "cloud-images.example.com", root: root, runMode: .user)
		XCTAssertEqual(cache.ext, "img")
		let url = URL(string: "https://cloud-images.example.com/disk.img")!
		let present = "9930a57427ad0000000000000000000000000000000000000000000000000000"
		let interrupted = "1111111111111111111111111111111111111111111111111111111111111111"
		let other = "64ac5f17050c0000000000000000000000000000000000000000000000000000"
		let folder = cache.baseURL.appendingPathComponent(present, isDirectory: true)

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		XCTAssertTrue(FileManager.default.createFile(atPath: folder.appendingPathComponent("disk.img").path, contents: Data("disk".utf8)))
		try cache.addCache(name: "bionic", fingerprint: present, url: url, kind: .image, alias: ["18.04", "b", "bionic"])
		// An entry is recorded before the download starts: an interrupted pull has no disk.
		try cache.addCache(name: "xenial", fingerprint: interrupted, url: url, kind: .image, alias: ["16.04", "x", "xenial"])

		XCTAssertTrue(cache.isImageCached(fingerprint: present))
		XCTAssertFalse(cache.isImageCached(fingerprint: interrupted), "an entry without its disk is not cached")
		XCTAssertFalse(cache.isImageCached(fingerprint: other), "an image whose fingerprint (or alias letter) only appears inside another one is not cached")
	}

	func testDeletingANetworkRemovesItsFolder() throws {
		let home = try Home(root, runMode: .user)
		let folder = home.networkDirectory.appendingPathComponent("lab", isDirectory: true)

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		XCTAssertTrue(FileManager.default.createFile(atPath: folder.appendingPathComponent("dhcpd_leases").path, contents: Data()))

		NetworksHandler.removeNetworkDirectory(networkName: "lab", home: home)

		XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
	}

	func testANetworkNameNeverReachesOutsideTheNetworksFolder() throws {
		let home = try Home(root, runMode: .user)
		let outside = root.appendingPathComponent("keep", isDirectory: true)

		try FileManager.default.createDirectory(at: home.networkDirectory, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

		for name in ["", ".", "..", "../keep", "a/b"] {
			NetworksHandler.removeNetworkDirectory(networkName: name, home: home)
		}

		XCTAssertTrue(FileManager.default.fileExists(atPath: home.networkDirectory.path))
		XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
	}
}
