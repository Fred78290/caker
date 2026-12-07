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
}
