//
//  ReconnectingShellTests.swift
//  CakerMobileKitTests
//
import CakedProtocol
import Foundation
import XCTest

@testable import CakerMobileKit

private final class FakeShell: ShellChannel, @unchecked Sendable {
	let output: AsyncThrowingStream<ShellOutput, Error>
	let continuation: AsyncThrowingStream<ShellOutput, Error>.Continuation
	private let lock = NSLock()
	private var _sent: [Data] = []
	private var _closed = false

	init() {
		(output, continuation) = AsyncThrowingStream.makeStream()
	}

	var sent: [Data] { lock.withLock { _sent } }
	var closed: Bool { lock.withLock { _closed } }

	func send(_ data: Data) { lock.withLock { _sent.append(data) } }
	func resize(rows: Int, cols: Int) {}
	func close() { lock.withLock { _closed = true } }
}

private struct LinkLost: Error {}

@MainActor
private final class Harness {
	var shells: [FakeShell] = []
	var sizes: [Int] = []
	var recoveries: [Bool] = []
	var available: [ShellAvailability] = []
	var checks = 0
	var states: [ShellState] = []
	var received = Data()
	private(set) var shell: ReconnectingShell!

	init() {
		shell = ReconnectingShell(
			rows: 24, cols: 80, delays: [.milliseconds(5)],
			open: { [unowned self] rows, _, recovering in
				let fake = FakeShell()

				shells.append(fake)
				sizes.append(rows)
				recoveries.append(recovering)
				return fake
			},
			availability: { [unowned self] in
				checks += 1
				return available.isEmpty ? .ready : available.removeFirst()
			},
			describe: { _ in "lost" },
			onUpdate: { [unowned self] update in
				switch update {
				case .state(let state):
					states.append(state)
				case .data(let data):
					received.append(data)
				}
			}
		)
	}

	func wait(_ what: String, until condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
		for _ in 0..<400 where condition() == false {
			try? await Task.sleep(for: .milliseconds(5))
		}

		XCTAssertTrue(condition(), "timed out: \(what)", file: file, line: line)
	}

	func connect() async {
		shell.start()
		await wait("first shell") { shells.count == 1 }
		shells[0].continuation.yield(.established(success: true, reason: ""))
		await wait("connected") { shell.state == .connected }
	}
}

@MainActor
final class ReconnectingShellTests: XCTestCase {
	func testLostLinkOpensANewShellWithTheCurrentSize() async {
		let harness = Harness()

		await harness.connect()
		harness.shell.resize(rows: 40, cols: 100)
		harness.shells[0].continuation.finish(throwing: LinkLost())

		await harness.wait("second shell") { harness.shells.count == 2 }
		XCTAssertTrue(harness.shells[0].closed)
		XCTAssertEqual(harness.sizes, [24, 40])
		// Only the first open may start a stopped VM.
		XCTAssertEqual(harness.recoveries, [false, true])

		harness.shells[1].continuation.yield(.data(Data("$ ".utf8)))
		await harness.wait("connected again") { harness.shell.state == .connected }
		harness.shell.send(Data("ls".utf8))

		XCTAssertEqual(harness.shells[1].sent, [Data("ls".utf8)])
		XCTAssertEqual(harness.received, Data("$ ".utf8))
		harness.shell.close()
	}

	func testAStreamEndingWithoutAnExitCodeIsALostLink() async {
		let harness = Harness()

		await harness.connect()
		harness.shells[0].continuation.finish()

		await harness.wait("second shell") { harness.shells.count == 2 }
		harness.shell.close()
	}

	func testNothingIsOpenedWhileTheVMIsNotRunningOrUnreachable() async {
		let harness = Harness()

		harness.available = [.unreachable("down"), .notRunning, .notRunning]
		await harness.connect()
		harness.shells[0].continuation.finish(throwing: LinkLost())

		await harness.wait("second shell") { harness.shells.count == 2 }
		XCTAssertEqual(harness.checks, 4)
		XCTAssertTrue(harness.states.contains(.reconnecting(.unreachable("down"))))
		XCTAssertTrue(harness.states.contains(.reconnecting(.notRunning)))
		harness.shell.close()
	}

	func testAServiceRefusingARecoveryKeepsWaiting() async {
		let harness = Harness()

		await harness.connect()
		harness.shells[0].continuation.finish(throwing: LinkLost())
		await harness.wait("second shell") { harness.shells.count == 2 }
		harness.shells[1].continuation.yield(.established(success: false, reason: "not running"))

		await harness.wait("third shell") { harness.shells.count == 3 }
		XCTAssertEqual(harness.recoveries, [false, true, true])
		harness.shell.close()
	}

	func testExitDoesNotReconnect() async {
		let harness = Harness()

		await harness.connect()
		harness.shells[0].continuation.yield(.exit(3))

		await harness.wait("exited") { harness.shell.state == .exited(3) }
		try? await Task.sleep(for: .milliseconds(50))
		XCTAssertEqual(harness.shells.count, 1)
	}

	func testAShellThatNeverOpenedIsNotRetriedUntilAsked() async {
		let harness = Harness()

		harness.shell.start()
		await harness.wait("first shell") { harness.shells.count == 1 }
		harness.shells[0].continuation.yield(.established(success: false, reason: "no agent"))

		await harness.wait("failed") { harness.shell.state == .failed("no agent") }
		try? await Task.sleep(for: .milliseconds(50))
		XCTAssertEqual(harness.shells.count, 1)
		XCTAssertEqual(harness.checks, 0)

		harness.shell.reconnect()
		await harness.wait("asked again") { harness.shells.count == 2 }
		XCTAssertEqual(harness.checks, 1)
		harness.shell.close()
	}

	func testCloseStopsReconnecting() async {
		let harness = Harness()

		harness.available = Array(repeating: .notRunning, count: 1000)
		await harness.connect()
		harness.shells[0].continuation.finish(throwing: LinkLost())
		await harness.wait("waiting") { harness.checks > 1 }
		harness.shell.close()
		try? await Task.sleep(for: .milliseconds(20))

		let checks = harness.checks

		try? await Task.sleep(for: .milliseconds(50))
		XCTAssertEqual(harness.checks, checks)
		XCTAssertEqual(harness.shells.count, 1)
	}

	/// Why `ServerSession` replaces its connection: one that used up its retries never connects again.
	func testAConnectionThatCannotConnectShutsDownForGood() async throws {
		let profile = ServerProfile(name: "closed", host: "127.0.0.1", port: 1, security: .plain)
		let connection = try CakedConnection(profile: profile, secrets: ServerSecrets())

		XCTAssertFalse(connection.isShutDown)

		do {
			_ = try await connection.listVirtualMachines()
			XCTFail("nothing listens on port 1")
		} catch {}

		for _ in 0..<100 where connection.isShutDown == false {
			try await Task.sleep(for: .milliseconds(100))
		}

		XCTAssertTrue(connection.isShutDown)
		await connection.close()
	}
}
