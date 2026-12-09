import Foundation
import GRPCLib
import XCTest

final class HomeCacheTests: XCTestCase {
	/// Parallel first lookups used to write the cache dictionary at the same time and crash the process.
	func testParallelLookupsWithAnEmptyCacheAgree() throws {
		let expected = try Utils.getHome(runMode: .user).path(percentEncoded: false)

		DispatchQueue.concurrentPerform(iterations: 4000) { index in
			if index % 8 == 0 {
				Utils.resetHomeCache()
			}

			let home = try? Utils.getHome(runMode: .user).path(percentEncoded: false)

			XCTAssertEqual(home, expected)
		}
	}

	/// The home is printed the same before and after its directory exists (a trailing slash used to appear once it did).
	func testHomePathDoesNotDependOnTheDirectoryExisting() throws {
		let home = FileManager.default.temporaryDirectory.appendingPathComponent(".cake-home-\(UUID().uuidString)").path(percentEncoded: false)
		let previous = ProcessInfo.processInfo.environment["CAKE_HOME"]

		setenv("CAKE_HOME", home, 1)
		Utils.resetHomeCache()

		defer {
			if let previous {
				setenv("CAKE_HOME", previous, 1)
			} else {
				unsetenv("CAKE_HOME")
			}

			Utils.resetHomeCache()
			try? FileManager.default.removeItem(atPath: home)
		}

		let before = try Utils.getHome(runMode: .user, createItIfNotExists: false).path(percentEncoded: false)

		try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
		Utils.resetHomeCache()

		let after = try Utils.getHome(runMode: .user).path(percentEncoded: false)

		XCTAssertEqual(before, after)
	}
}
