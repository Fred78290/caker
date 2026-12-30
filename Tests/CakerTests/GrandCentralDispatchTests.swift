import GRPC
import NIOCore
import NIOPosix
import Synchronization
import XCTest

@testable import CakedLib
@testable import GRPCLib
@testable import caked

final class GrandCentralDispatchTests: XCTestCase {
	private var directory: URL!

	override func setUpWithError() throws {
		self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("gcd-tests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: self.directory)
	}

	private func screenshot(_ name: String, _ data: Data?) throws -> URL {
		let url = self.directory.appendingPathComponent("\(name).png")

		if let data {
			try data.write(to: url)
		}

		return url
	}

	/// A VM's folder can be reported as created and removed at once: what is on disk decides.
	func testTheFolderTellsWhetherAVirtualMachineIsNewOrDeleted() throws {
		let folder = self.directory.appendingPathComponent("vm.cakedvm", isDirectory: true)
		let location = VMLocation(rootURL: folder, template: false)

		XCTAssertEqual(GrandCentralDispatch.virtualMachineFolderStatus(folder), .deleted)

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

		XCTAssertNil(GrandCentralDispatch.virtualMachineFolderStatus(folder))

		for url in [location.configURL, location.diskURL, location.nvramURL] {
			try Data().write(to: url)
		}

		XCTAssertEqual(GrandCentralDispatch.virtualMachineFolderStatus(folder), .new)
	}

	/// `compose` removes VMs from the service's own process, which a watcher leaves out unless told not to.
	func testTheWatcherOfVirtualMachinesSeesWhatItsOwnProcessRemoves() throws {
		let root = self.directory.resolvingSymlinksInPath()
		let folder = root.appendingPathComponent("vm.cakedvm", isDirectory: true)

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

		let removed = expectation(description: "removal")
		let watcher = DirWatcher([root.path(percentEncoded: false)], ignoreSelf: false)

		removed.assertForOverFulfill = false
		watcher.queue = DispatchQueue(label: "test.watcher")
		watcher.callback = { event in
			if event.dirRemoved && URL(filePath: event.path).lastPathComponent == "vm.cakedvm" {
				removed.fulfill()
			}
		}
		watcher.start()

		defer {
			watcher.stop()
		}

		try FileManager.default.removeItem(at: folder)

		wait(for: [removed], timeout: 10)
	}

	/// A client subscribing gets every VM's status, then the screenshot each running VM last saved:
	/// the VM only sends a new one when its picture changes.
	func testConnectRepliesSendTheLastScreenshotOfRunningVMs() throws {
		let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
		let replies = GrandCentralDispatch.connectReplies([
			(name: "running", status: .running(.caked), screenshotURL: try self.screenshot("running", png)),
			(name: "stopped", status: .stopped, screenshotURL: try self.screenshot("stopped", Data([9]))),
			(name: "blank", status: .running(.caked), screenshotURL: try self.screenshot("blank", nil)),
		])

		XCTAssertEqual(replies.count, 2)
		XCTAssertEqual(replies[0].status.statuses.map(\.name), ["blank", "running", "stopped"])
		XCTAssertEqual(replies[0].status.statuses.map(\.status), [.running, .running, .stopped])

		let screenshots = replies[1].status.statuses

		XCTAssertEqual(screenshots.map(\.name), ["running"])
		XCTAssertEqual(screenshots.first?.screenshot, png)
	}

	func testConnectRepliesWithoutScreenshotOnlySendStatuses() throws {
		let replies = GrandCentralDispatch.connectReplies([
			(name: "vm", status: .running(.caked), screenshotURL: try self.screenshot("vm", nil))
		])

		XCTAssertEqual(replies.count, 1)
		XCTAssertEqual(replies[0].status.statuses.map(\.name), ["vm"])
	}

	/// A VM that starts while no client is subscribed must keep its update stream: the service used to end
	/// the call at once, which stopped the VM's updater for good.
	func testUpdateStreamStaysOpenWithoutListeners() throws {
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
		let testCase = GrpcTestCase()
		let address = URL(string: "tcp://127.0.0.1:\(Int.random(in: 9700..<9800))")

		defer {
			XCTAssertNoThrow(try group.syncShutdownGracefully())
		}

		let server = try testCase.createServer(listeningAddress: address, on: group, tls: false)

		defer {
			XCTAssertNoThrow(try server.close().wait())
		}

		let client = try testCase.createClient(listeningAddress: address, on: group, tls: false)

		defer {
			XCTAssertNoThrow(try client.channel.close().wait())
		}

		let ended = Mutex(false)
		let call = client.grandCentralUpdate(callOptions: .init(timeLimit: .none))

		call.status.whenComplete { _ in
			ended.withLock { $0 = true }
		}

		try call.sendMessage(
			.with {
				$0.name = "gcd-test-\(UUID().uuidString)"
				$0.usage = .init()
			}
		).wait()

		Thread.sleep(forTimeInterval: 0.5)

		XCTAssertFalse(ended.withLock { $0 }, "the service ended the VM's update stream while nobody listened")

		try call.sendMessage(
			.with {
				$0.name = "gcd-test"
				$0.usage = .init()
			}
		).wait()

		try call.sendEnd().wait()

		let status = try call.status.wait()

		XCTAssertTrue(status.isOk, "\(status)")
	}
}
