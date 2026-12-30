//
//  ComposeUpTests.swift
//  CakerTests
//

import Foundation
import GRPCLib
import os
import XCTest
import Yams

@testable import CakedLib
@testable import caker

/// `compose up`: every VM is built before any is started. In `.app` mode Caker runs `up`, `down` and `rm` as
/// `caked compose …`. Everything happens in a temporary cake home.
final class ComposeUpTests: XCTestCase {
	private var home: URL!
	private var previousHome: String?

	override func setUpWithError() throws {
		self.home = FileManager.default.temporaryDirectory.appendingPathComponent("compose-up-\(UUID().uuidString.prefix(8))", isDirectory: true)

		try FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)

		self.previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		setenv("CAKE_HOME", self.home.path(percentEncoded: false), 1)
		Utils.resetHomeCache()

		let used = try Utils.getHome(runMode: .user).lastPathComponent

		guard used == self.home.lastPathComponent else {
			throw ServiceError("the tests must not run on the cake home \(used)")
		}
	}

	override func tearDown() {
		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(at: self.home)
	}

	/// The files of a stopped VM, as far as `find` and the compose bookkeeping look.
	@discardableResult private static func makeVirtualMachine(_ name: String, runMode: Utils.RunMode) throws -> VMLocation {
		let location = StorageLocation(runMode: runMode).location(name)

		try FileManager.default.createDirectory(at: location.rootURL, withIntermediateDirectories: true)
		try "{\"version\": 1}".write(to: location.configURL, atomically: true, encoding: .utf8)
		try "{\"instance-id\": \"i-\(name)\", \"vncPassword\": \"vnc\"}".write(to: location.cakeURL, atomically: true, encoding: .utf8)
		try Data().write(to: location.diskURL)
		try Data().write(to: location.nvramURL)

		return location
	}

	// MARK: - Build everything, then start

	/// Records what `up` does, and makes the files of a built VM instead of building one.
	private final class Recorder: @unchecked Sendable {
		var events: [String] = []
		var autostart: [String: Bool] = [:]
		var failingBuild: String? = nil
		var failingStart: String? = nil
		/// The event at which the task running `up` is cancelled.
		var cancelAt: String? = nil
		var running: Set<String> = []
		var failingDelete: String? = nil
		/// How the cloud-init of a VM ends, `finished` unless said otherwise.
		var cloudInit: [String: ComposeHandler.CloudInitOutcome] = [:]

		private func record(_ event: String) {
			self.events.append(event)

			if event == self.cancelAt {
				withUnsafeCurrentTask { $0?.cancel() }
			}
		}
		/// What someone else does while a VM builds.
		var whileBuilding: ((String) -> Void)? = nil

		var operations: ComposeHandler.VirtualMachineOperations {
			ComposeHandler.VirtualMachineOperations(
				build: { options, runMode, _ in
					self.record("build \(options.name)")
					self.autostart[options.name] = options.autostart
					self.whileBuilding?(options.name)

					if options.name == self.failingBuild {
						return BuildedReply(name: options.name, builded: false, reason: "no disk space")
					}

					do {
						try ComposeUpTests.makeVirtualMachine(options.name, runMode: runMode)
					} catch {
						return BuildedReply(name: options.name, builded: false, reason: error.localizedDescription)
					}

					return BuildedReply(name: options.name, builded: true, reason: "")
				},
				start: { location, built, _, _ in
					let started = location.name != self.failingStart

					if started {
						self.running.insert(location.name)
					}

					self.record("start \(location.name) \(built ? "new" : "existing")")

					return StartedReply(name: location.name, ip: "", started: started, reason: started ? "" : "no IP")
				},
				waitCloudInit: { location, _, _ in
					self.record("cloud-init \(location.name)")

					return self.cloudInit[location.name] ?? .finished
				},
				isRunning: { self.running.contains($0.name) },
				stop: { name, force, _ in
					self.record("stop \(name) \(force ? "forced" : "graceful")")
					self.running.remove(name)

					return StoppedObject(name: name, stopped: true, reason: "")
				},
				delete: { name, runMode in
					self.record("delete \(name)")

					let deleted = name != self.failingDelete

					if deleted {
						try? FileManager.default.removeItem(at: StorageLocation(runMode: runMode).location(name).rootURL)
					}

					return DeleteReply(objects: [DeletedObject(source: "vm", name: name, deleted: deleted, reason: deleted ? "" : "disk is locked")], success: true, reason: "")
				})
		}
	}

	/// `web` depends on `db`, which depends on `cache`: they start in the reverse order of their names.
	private func stack() -> ComposeFile {
		func service(dependsOn: [String]) -> ComposeService {
			var service = ComposeService()

			service.image = "ubuntu:26.04"
			service.dependsOn = dependsOn.isEmpty ? nil : .list(dependsOn)

			return service
		}

		return ComposeFile(name: "order", services: ["web": service(dependsOn: ["db"]), "db": service(dependsOn: ["cache"]), "cache": service(dependsOn: [])])
	}

	private func up(_ status: inout ComposeFileDatabase.ComposeFileStatus, _ recorder: Recorder) async -> ComposeReplyUp {
		await ComposeHandler.up(compose: &status, services: [], waitIPTimeout: 1, runMode: .user, operations: recorder.operations)
	}

	func testEveryVMIsBuiltBeforeAnyIsStarted() async {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()
		let reply = await up(&status, recorder)

		XCTAssertTrue(reply.success, reply.reason)
		XCTAssertEqual(
			recorder.events,
			[
				"build compose-order-cache", "build compose-order-db", "build compose-order-web",
				"start compose-order-cache new", "cloud-init compose-order-cache",
				"start compose-order-db new", "cloud-init compose-order-db",
				"start compose-order-web new", "cloud-init compose-order-web",
			])
		XCTAssertEqual(status.installed.keys.sorted(), ["cache", "db", "web"])
	}

	func testVirtualMachinesStartWithCakedUnlessTheFileSaysNo() async throws {
		func built(root: Bool?, web: Bool?) async -> [String: Bool] {
			var compose = stack()

			compose.name = "auto-\(UUID().uuidString.prefix(6))"
			compose.autostart = root
			compose.services["web"]?.autostart = web

			var status = ComposeFileDatabase.ComposeFileStatus(composeFile: compose)
			let recorder = Recorder()

			_ = await up(&status, recorder)

			return Dictionary(uniqueKeysWithValues: recorder.autostart.map { (String($0.key.split(separator: "-").last ?? ""), $0.value) })
		}

		let unset = await built(root: nil, web: nil)
		let off = await built(root: false, web: nil)
		let offButOne = await built(root: false, web: true)
		let onButOne = await built(root: nil, web: false)

		XCTAssertEqual(unset, ["cache": true, "db": true, "web": true])
		XCTAssertEqual(off, ["cache": false, "db": false, "web": false])
		XCTAssertEqual(offButOne, ["cache": false, "db": false, "web": true])
		XCTAssertEqual(onButOne, ["cache": true, "db": true, "web": false])

		let decoded = try YAMLDecoder().decode(ComposeFile.self, from: "name: p\nautostart: false\nservices: {}\n")

		XCTAssertEqual(decoded.autostart, false)
		XCTAssertFalse(decoded.defaultAutostart)
	}

	func testAChangedRootAutostartIsReportedForTheServicesThatFollowIt() {
		let previous = stack()
		var current = previous

		current.autostart = false
		current.services["web"]?.autostart = true

		var before = previous
		before.services["web"]?.autostart = true

		let installed = Dictionary(uniqueKeysWithValues: previous.services.keys.map { ($0, ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: $0)) })

		XCTAssertEqual(ComposeHandler.changedServices(previous: before, current: current, installed: installed), ["cache", "db"])
	}

	// MARK: - Cancel

	/// Runs `up` in a task of its own: the one a recorder cancels.
	private func cancellableUp(_ status: ComposeFileDatabase.ComposeFileStatus, _ recorder: Recorder) async -> (status: ComposeFileDatabase.ComposeFileStatus, reply: ComposeReplyUp) {
		await Task {
			var status = status
			let reply = await self.up(&status, recorder)

			return (status, reply)
		}.value
	}

	func testCancellingWhileBuildingDeletesWhatWasBuiltAndStartsNothing() async throws {
		let recorder = Recorder()

		recorder.cancelAt = "build compose-order-db"

		let (status, reply) = await cancellableUp(ComposeFileDatabase.ComposeFileStatus(composeFile: stack()), recorder)

		XCTAssertFalse(reply.success)
		XCTAssertEqual(
			recorder.events,
			["build compose-order-cache", "build compose-order-db", "delete compose-order-db", "delete compose-order-cache"])
		XCTAssertTrue(status.installed.isEmpty)
		XCTAssertFalse(StorageLocation(runMode: .user).exists("compose-order-cache"))
		XCTAssertTrue(reply.reason.contains("compose-order-cache"), reply.reason)
	}

	func testCancellingWhileStartingStopsWhatUpStartedAndOnlyDeletesWhatItBuilt() async throws {
		// `cache` and `db` exist already; `db` is running before `up`
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())

		for service in ["cache", "db"] {
			try Self.makeVirtualMachine("compose-order-\(service)", runMode: .user)
			status.installed[service] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-order-\(service)")
		}

		let recorder = Recorder()

		recorder.running = ["compose-order-db"]
		recorder.cancelAt = "start compose-order-web new"

		let (after, reply) = await cancellableUp(status, recorder)

		XCTAssertFalse(reply.success)
		XCTAssertEqual(
			recorder.events,
			[
				"build compose-order-web",
				"start compose-order-cache existing", "cloud-init compose-order-cache",
				"start compose-order-db existing", "cloud-init compose-order-db",
				"start compose-order-web new",
				"stop compose-order-cache forced",
				"stop compose-order-web forced", "delete compose-order-web",
			])
		XCTAssertEqual(after.installed.keys.sorted(), ["cache", "db"])
		XCTAssertEqual(recorder.running, ["compose-order-db"])
		XCTAssertTrue(StorageLocation(runMode: .user).exists("compose-order-cache"))
	}

	func testAVirtualMachineThatCannotBeDeletedStaysInTheProject() async {
		let recorder = Recorder()

		recorder.cancelAt = "build compose-order-db"
		recorder.failingDelete = "compose-order-db"

		let (status, reply) = await cancellableUp(ComposeFileDatabase.ComposeFileStatus(composeFile: stack()), recorder)

		XCTAssertEqual(status.installed.keys.sorted(), ["db"])
		XCTAssertTrue(reply.reason.contains("disk is locked"), reply.reason)
	}

	func testCancellingLeavesAloneAVirtualMachineThatTookTheNameOfOneOfTheUp() async throws {
		let recorder = Recorder()

		// While `db` builds, someone else replaces the `cache` this `up` has just built
		recorder.whileBuilding = { name in
			guard name == "compose-order-db" else {
				return
			}

			let location = StorageLocation(runMode: .user).location("compose-order-cache")

			try? "{\"instance-id\": \"i-other\", \"vncPassword\": \"vnc\"}".write(to: location.cakeURL, atomically: true, encoding: .utf8)
			withUnsafeCurrentTask { $0?.cancel() }
		}

		let (status, reply) = await cancellableUp(ComposeFileDatabase.ComposeFileStatus(composeFile: stack()), recorder)

		XCTAssertFalse(reply.success)
		XCTAssertFalse(recorder.events.contains("delete compose-order-cache"), "\(recorder.events)")
		XCTAssertTrue(recorder.events.contains("delete compose-order-db"), "\(recorder.events)")
		XCTAssertTrue(StorageLocation(runMode: .user).exists("compose-order-cache"))
		XCTAssertTrue(status.installed.isEmpty)
		XCTAssertTrue(reply.reason.contains("compose-order-cache was replaced"), reply.reason)
	}

	func testCancellingKeepsTheRecordOfAVirtualMachineThatCannotBeRead() async throws {
		let recorder = Recorder()

		// While `db` builds, the `cache` this `up` has just built loses its disk
		recorder.whileBuilding = { name in
			guard name == "compose-order-db" else {
				return
			}

			try? FileManager.default.removeItem(at: StorageLocation(runMode: .user).location("compose-order-cache").diskURL)
			withUnsafeCurrentTask { $0?.cancel() }
		}

		let (status, reply) = await cancellableUp(ComposeFileDatabase.ComposeFileStatus(composeFile: stack()), recorder)

		XCTAssertFalse(reply.success)
		XCTAssertFalse(recorder.events.contains("delete compose-order-cache"), "\(recorder.events)")
		XCTAssertEqual(status.installed.keys.sorted(), ["cache"])
		XCTAssertTrue(reply.reason.contains("Failed to read VM compose-order-cache"), reply.reason)
	}

	func testOnlyOneBuildAtATimeWritesIntoAFinalLocation() throws {
		let storage = StorageLocation(runMode: .user)
		let first = try XCTUnwrap(BuildHandler.lockFinalLocation(storage.location("mac"), runMode: .user))

		XCTAssertNil(try BuildHandler.lockFinalLocation(storage.location("mac"), runMode: .user))
		XCTAssertNotNil(try BuildHandler.lockFinalLocation(storage.location("other"), runMode: .user))

		try first.unlock()

		XCTAssertNotNil(try BuildHandler.lockFinalLocation(storage.location("mac"), runMode: .user))
	}

	func testOnlyTheUnfinishedFolderThisBuildMadeIsRemoved() throws {
		let storage = StorageLocation(runMode: .user)
		let complete = try Self.makeVirtualMachine("complete", runMode: .user)
		let unfinished = storage.location("unfinished")

		try FileManager.default.createDirectory(at: unfinished.rootURL, withIntermediateDirectories: true)

		BuildHandler.removeUnfinishedBuild(unfinished, createdHere: false)
		BuildHandler.removeUnfinishedBuild(complete, createdHere: true)

		XCTAssertTrue(FileManager.default.fileExists(atPath: unfinished.rootURL.path(percentEncoded: false)))
		XCTAssertTrue(storage.exists("complete"))

		BuildHandler.removeUnfinishedBuild(unfinished, createdHere: true)

		XCTAssertFalse(FileManager.default.fileExists(atPath: unfinished.rootURL.path(percentEncoded: false)))
	}

	func testACancelledUpLeavesTheRegistryAsItFoundIt() async throws {
		let database = try Home(runMode: .user).composeFileDatabase()
		let recorder = Recorder()

		recorder.cancelAt = "build compose-order-db"

		// A new project is not registered
		_ = try await Task {
			try await ComposeHandler.up(database: database, compose: self.stack(), replaceDefinition: true, services: [], waitIPTimeout: 1, runMode: .user, operations: recorder.operations)
		}.value

		XCTAssertNil(database.get("order"))

		// A registered one keeps its definition and its VMs
		_ = try await ComposeHandler.up(database: database, compose: stack(), replaceDefinition: true, services: ["cache"], waitIPTimeout: 1, runMode: .user, operations: Recorder().operations)

		var edited = stack()

		edited.services["cache"]?.image = "ubuntu:24.04"

		let second = Recorder()

		second.cancelAt = "build compose-order-db"

		let replacement = edited

		_ = try await Task {
			try await ComposeHandler.up(database: database, compose: replacement, replaceDefinition: true, services: [], waitIPTimeout: 1, runMode: .user, operations: second.operations)
		}.value

		let registered = try XCTUnwrap(database.get("order"))

		XCTAssertEqual(registered.installed.keys.sorted(), ["cache"])
		XCTAssertEqual(registered.composeFile.services["cache"]?.image, "ubuntu:26.04")
	}

	func testTheWaitForAnIPEndsWhenTheTaskIsCancelledAndTheStartAsksForIt() async throws {
		let location = try Self.makeVirtualMachine("booting", runMode: .user)
		let config = try location.config()

		config.macAddress = "52:54:00:00:00:01"
		try config.save()
		try location.writePID()

		let waiting = Task {
			try VMLocation.$stopsIPWaitWhenCancelled.withValue(true) {
				try location.waitIPWithLease(config: config, wait: 30, runMode: .user)
			}
		}

		try await Task.sleep(for: .milliseconds(300))
		waiting.cancel()

		do {
			_ = try await waiting.value
			XCTFail("the wait went on")
		} catch is CancellationError {
		}
	}

	func testEachVMIsRecordedAsSoonAsItIsBuilt() async {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		var recorded: [[String]] = []

		_ = await ComposeHandler.up(compose: &status, services: [], waitIPTimeout: 1, runMode: .user, recorded: { recorded.append($0.installed.keys.sorted()) }, operations: Recorder().operations)

		XCTAssertEqual(recorded, [["cache"], ["cache", "db"], ["cache", "db", "web"]])
	}

	/// `rm` without `--stop` keeps a running VM, and says what to do.
	func testRmSaysHowToRemoveARunningVM() throws {
		let location = try Self.makeVirtualMachine("compose-busy-app", runMode: .user)
		let source = self.home.appendingPathComponent("running.c")
		let executable = self.home.appendingPathComponent(Home.cakedCommandName)

		try "#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)

		let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path(percentEncoded: false), source.path(percentEncoded: false)])

		compiler.waitUntilExit()
		try XCTSkipIf(compiler.terminationStatus != 0, "No C compiler")

		let running = try Process.run(executable, arguments: [])

		defer {
			running.terminate()
		}

		try "\(running.processIdentifier)".write(to: location.pidFile, atomically: true, encoding: .utf8)

		var service = ComposeService()

		service.image = "ubuntu:26.04"

		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: ComposeFile(name: "busy", services: ["app": service]))

		status.installed["app"] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-busy-app")

		let reply = ComposeHandler.rm(compose: &status, services: [], stop: false, force: false, runMode: .user)

		XCTAssertFalse(reply.success)
		XCTAssertTrue(reply.reason.contains("--stop"), reply.reason)
		XCTAssertNotNil(status.installed["app"])
		XCTAssertTrue(FileManager.default.fileExists(atPath: location.rootURL.path(percentEncoded: false)))
	}

	/// A forced stop doesn't depend on the guest: the stand-in for `vmrun` ignores SIGINT, which asks it to shut down.
	func testAForcedStopDoesNotWaitForTheGuest() throws {
		let location = try Self.makeVirtualMachine("compose-stuck-app", runMode: .user)
		let source = self.home.appendingPathComponent("stuck.c")
		let executable = self.home.appendingPathComponent(Home.cakedCommandName)

		try "#include <signal.h>\n#include <stdio.h>\n#include <unistd.h>\nint main(void) { signal(SIGINT, SIG_IGN); puts(\"ready\"); fflush(stdout); sleep(30); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)

		let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path(percentEncoded: false), source.path(percentEncoded: false)])

		compiler.waitUntilExit()
		try XCTSkipIf(compiler.terminationStatus != 0, "No C compiler")

		let running = Process()
		let output = Pipe()

		running.executableURL = executable
		running.standardOutput = output
		try running.run()

		defer {
			kill(running.processIdentifier, SIGKILL)
		}

		// Only now is SIGINT ignored
		XCTAssertFalse(output.fileHandleForReading.availableData.isEmpty)
		try "\(running.processIdentifier)".write(to: location.pidFile, atomically: true, encoding: .utf8)

		let start = Date()
		let stopped = StopHandler.stopVM(name: "compose-stuck-app", force: true, runMode: .user)

		XCTAssertTrue(stopped.stopped, stopped.reason)
		XCTAssertLessThan(Date().timeIntervalSince(start), 10)
		XCTAssertFalse(FileManager.default.fileExists(atPath: location.pidFile.path(percentEncoded: false)))
	}

	func testUpReportsItsSteps() async {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()
		var steps: [String] = []

		_ = await ComposeHandler.up(compose: &status, services: [], waitIPTimeout: 1, runMode: .user, operations: recorder.operations) { value in
			if case .step(let message) = value {
				steps.append(message)
			}
		}

		XCTAssertEqual(steps.count, 9, "\(steps)")
		XCTAssertTrue(steps.first?.contains("cache") == true, "\(steps)")
		XCTAssertTrue(steps.last?.contains("web") == true, "\(steps)")
	}

	func testTheReporterPassesOnEachPercentOnceAndNotTheEndOfABuild() {
		var reported: [ComposeProgress] = []
		let reporter = ComposeProgressReporter { reported.append($0) }
		let context = ProgressObserver.ProgressHandlerContext()

		reporter.report(.step("build"))
		reporter.report(.progress(context, 0.101))
		reporter.report(.progress(context, 0.102))
		reporter.report(.progress(context, 0.111))
		reporter.report(.terminated(.success(nil), nil))
		reporter.report(.progress(context, 1e18))

		XCTAssertEqual(reported, [.step("build"), .fraction(0.101), .fraction(0.111), .fraction(1)])

		for progress in reported {
			XCTAssertEqual(ComposeProgress(progress.caked), progress)
		}
	}

	/// `.app` mode: the lines the child appends to the progress file reach the caller, all of them, before the reply.
	func testAppModeFollowsTheProgressOfTheChild() async throws {
		let caked = self.home.appendingPathComponent("fake-caked")

		try """
		#!/bin/sh
		for argument in "$@"; do
			case "$argument" in
				--progress-file=*) progress="${argument#*=}" ;;
				--reply-file=*) reply="${argument#*=}" ;;
			esac
		done
		echo '{"step":{"_0":"building"}}' >> "$progress"
		sleep 0.5
		echo '{"fraction":{"_0":0.5}}' >> "$progress"
		echo '{"name":"followed","success":true,"reason":""}' > "$reply"
		""".write(to: caked, atomically: true, encoding: .utf8)
		try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caked.path(percentEncoded: false))

		let reported = OSAllocatedUnfairLock<[ComposeProgress]>(initialState: [])
		let reply = try await ComposeHandler.upWithCaked(name: "followed", services: [], waitIPTimeout: 1, runMode: .app, executable: caked) { progress in
			reported.withLock { $0.append(progress) }
		}

		XCTAssertTrue(reply.success, reply.reason)
		XCTAssertEqual(reported.withLock { $0 }, [.step("building"), .fraction(0.5)])
	}

	/// `.app` mode: cancelling the task asks the child to stop, and its reply is still the result.
	func testAppModeCancelsTheChildAndWaitsForItsReply() async throws {
		let caked = self.home.appendingPathComponent("fake-caked")

		try """
		#!/bin/sh
		for argument in "$@"; do
			case "$argument" in
				--cancel-file=*) cancel="${argument#*=}" ;;
				--reply-file=*) reply="${argument#*=}" ;;
			esac
		done
		for attempt in $(seq 100); do
			if [ -e "$cancel" ]; then
				echo '{"name":"followed","success":false,"reason":"Cancelled"}' > "$reply"
				exit 0
			fi
			sleep 0.1
		done
		echo '{"name":"followed","success":true,"reason":"never cancelled"}' > "$reply"
		""".write(to: caked, atomically: true, encoding: .utf8)
		try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caked.path(percentEncoded: false))

		let up = Task {
			try await ComposeHandler.upWithCaked(name: "followed", services: [], waitIPTimeout: 1, runMode: .app, executable: caked)
		}

		try await Task.sleep(for: .milliseconds(500))
		up.cancel()

		let reply = try await up.value

		XCTAssertFalse(reply.success)
		XCTAssertEqual(reply.reason, "Cancelled")
	}

	func testAFailedBuildStartsNothingAndKeepsWhatWasBuilt() async {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()

		recorder.failingBuild = "compose-order-db"

		let reply = await up(&status, recorder)

		XCTAssertFalse(reply.success)
		XCTAssertEqual(reply.reason, "no disk space")
		XCTAssertEqual(recorder.events, ["build compose-order-cache", "build compose-order-db"])
		XCTAssertEqual(status.installed.keys.sorted(), ["cache"], "the next up must start it, not build it again")

		recorder.failingBuild = nil
		recorder.events = []

		let again = await up(&status, recorder)

		XCTAssertTrue(again.success, again.reason)
		XCTAssertEqual(
			recorder.events,
			[
				"build compose-order-db", "build compose-order-web",
				"start compose-order-cache existing", "cloud-init compose-order-cache",
				"start compose-order-db new", "cloud-init compose-order-db",
				"start compose-order-web new", "cloud-init compose-order-web",
			])
	}

	func testAFailedStartKeepsEveryBuiltVM() async {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()

		recorder.failingStart = "compose-order-cache"

		let reply = await up(&status, recorder)

		XCTAssertFalse(reply.success)
		XCTAssertTrue(reply.reason.contains("no IP"), reply.reason)
		XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start") }, ["start compose-order-cache new"])
		XCTAssertEqual(status.installed.keys.sorted(), ["cache", "db", "web"])
	}

	/// Builds take minutes: a VM checked before them can be another one by the time it is started.
	func testAVMReplacedWhileAnotherBuildsIsNotStarted() async throws {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()
		let cache = try Self.makeVirtualMachine("compose-order-cache", runMode: .user)

		status.installed["cache"] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-order-cache")

		recorder.whileBuilding = { name in
			if name == "compose-order-db" {
				try? "{\"instance-id\": \"i-another\"}".write(to: cache.cakeURL, atomically: true, encoding: .utf8)
			}
		}

		let reply = await up(&status, recorder)

		XCTAssertTrue(reply.reason.contains("compose-order-cache"), reply.reason)
		XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start") }, ["start compose-order-db new", "start compose-order-web new"])
	}

	func testAProjectComesUpOnlyOnceAtATime() async throws {
		let database = try Home(runMode: .user).composeFileDatabase()
		let recorder = Recorder()
		let held = try XCTUnwrap(ComposeHandler.lock(project: "order", runMode: .user))
		let refused = try await ComposeHandler.up(database: database, compose: stack(), replaceDefinition: true, services: [], waitIPTimeout: 1, runMode: .user, operations: recorder.operations)

		XCTAssertFalse(refused.success)
		XCTAssertTrue(refused.reason.contains("order"), refused.reason)
		XCTAssertTrue(recorder.events.isEmpty, "\(recorder.events)")
		XCTAssertNil(database.get("order"))

		try held.unlock()

		let reply = try await ComposeHandler.up(database: database, compose: stack(), replaceDefinition: true, services: [], waitIPTimeout: 1, runMode: .user, operations: recorder.operations)

		XCTAssertTrue(reply.success, reply.reason)
	}

	// MARK: - Cloud-init

	func testAServiceWhoseCloudInitDoesNotEndHoldsTheNextOnesBack() async {
		for outcome in [ComposeHandler.CloudInitOutcome.timedOut, .stopped, .unreachable] {
			var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
			let recorder = Recorder()

			recorder.cloudInit["compose-order-cache"] = outcome

			let reply = await up(&status, recorder)

			XCTAssertFalse(reply.success, "\(outcome)")
			XCTAssertTrue(reply.reason.contains("compose-order-cache"), reply.reason)
			XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start") }, ["start compose-order-cache new"], "\(outcome)")

			for service in ["cache", "db", "web"] {
				try? FileManager.default.removeItem(at: StorageLocation(runMode: .user).location("compose-order-\(service)").rootURL)
			}
		}
	}

	func testCloudInitErrorsAreReportedButDoNotStopUp() async {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()

		recorder.cloudInit["compose-order-db"] = .failed

		let reply = await up(&status, recorder)

		XCTAssertTrue(reply.success, reply.reason)
		XCTAssertTrue(reply.reason.contains("cloud-init-output.log"), reply.reason)
		XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start") }.count, 3)
	}

	func testASilentAgentDoesNotHoldBackTheServicesAfterAnExistingVM() async throws {
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: stack())
		let recorder = Recorder()

		try Self.makeVirtualMachine("compose-order-cache", runMode: .user)
		status.installed["cache"] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-order-cache")
		recorder.cloudInit["compose-order-cache"] = .unreachable

		let reply = await up(&status, recorder)

		XCTAssertTrue(reply.success, reply.reason)
		XCTAssertTrue(reply.reason.contains("compose-order-cache"), reply.reason)
		XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start") }.count, 3)
	}

	func testCancellingDuringCloudInitUndoesUp() async {
		let recorder = Recorder()

		recorder.cancelAt = "cloud-init compose-order-cache"

		let (status, reply) = await cancellableUp(ComposeFileDatabase.ComposeFileStatus(composeFile: stack()), recorder)

		XCTAssertFalse(reply.success)
		XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start") }, ["start compose-order-cache new"])
		XCTAssertEqual(recorder.events.filter { $0.hasPrefix("delete") }.count, 3)
		XCTAssertTrue(status.installed.isEmpty)
	}

	private func wait(_ states: [String?], timeout: TimeInterval = 5, unanswered: TimeInterval = 5, running: Bool = true) async -> ComposeHandler.CloudInitOutcome {
		var states = states

		return await ComposeHandler.waitCloudInit(unansweredTimeout: unanswered, timeout: timeout, interval: 0.01, isRunning: { running }) {
			let state = states.count > 1 ? states.removeFirst() : states[0]

			guard let state else {
				throw ServiceError("no agent")
			}

			return state
		}
	}

	func testTheWaitForCloudInitLastsUntilItEnds() async {
		let finished = await wait(["running\n", nil, "running\n", "done\n"])
		let none = await wait(["none\n"])
		let failed = await wait(["running\n", "error\n"])
		let unreachable = await wait([nil], unanswered: 0.05)
		let timedOut = await wait(["running"], timeout: 0.05)
		let stopped = await wait(["running"], running: false)
		let cancelled = await Task {
			withUnsafeCurrentTask { $0?.cancel() }

			return await self.wait(["running"])
		}.value

		XCTAssertEqual(finished, .finished)
		XCTAssertEqual(none, .finished)
		XCTAssertEqual(failed, .failed)
		XCTAssertEqual(unreachable, .unreachable)
		XCTAssertEqual(timedOut, .timedOut)
		XCTAssertEqual(stopped, .stopped)
		XCTAssertEqual(cancelled, .cancelled)
	}

	/// The script the guest runs, with a stand-in `cloud-init`.
	func testTheGuestSaysWhereCloudInitIs() throws {
		let tool = self.home.appendingPathComponent("cloud-init")
		let result = self.home.appendingPathComponent("result.json")

		/// `errors` is the list the result file holds once the boot is over, nil while it isn't.
		func ask(_ status: String?, errors: String?) throws -> String {
			try? FileManager.default.removeItem(at: tool)
			try? FileManager.default.removeItem(at: result)

			if let status {
				try "#!/bin/sh\necho 'status: \(status)'\n".write(to: tool, atomically: true, encoding: .utf8)
				try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path(percentEncoded: false))
			}

			if let errors {
				try "{\n \"v1\": {\n  \"datasource\": \"NoCloud\",\n  \"errors\": \(errors)\n }\n}\n".write(to: result, atomically: true, encoding: .utf8)
			}

			let process = Process()
			let output = Pipe()

			process.executableURL = URL(fileURLWithPath: "/bin/sh")
			process.arguments = ["-c", ComposeHandler.cloudInitProbe(resultPath: result.path(percentEncoded: false))]
			process.environment = ["PATH": "\(self.home.path(percentEncoded: false)):/usr/bin:/bin"]
			process.standardOutput = output
			try process.run()

			let data = output.fileHandleForReading.readDataToEndOfFile()

			process.waitUntilExit()

			return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
		}

		let failure = "[\n   \"('scripts_user', RuntimeError())\"\n  ]"

		XCTAssertEqual(try ask(nil, errors: nil), "none")
		XCTAssertEqual(try ask("disabled", errors: nil), "none")
		XCTAssertEqual(try ask("running", errors: nil), "running")
		XCTAssertEqual(try ask("done", errors: nil), "running", "between two stages")
		XCTAssertEqual(try ask("error", errors: nil), "running", "errors can be reported before the end")
		XCTAssertEqual(try ask("done", errors: "[]"), "done")
		XCTAssertEqual(try ask("degraded done", errors: "[]"), "done")
		XCTAssertEqual(try ask("error", errors: failure), "error")
		XCTAssertEqual(try ask("running", errors: failure), "error", "the status can lag behind the result file")
	}

	// MARK: - `.app` mode

	/// The `caked` this test run was built with, next to the test bundle.
	private func builtCaked() throws -> URL {
		let url = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("caked")

		guard FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) else {
			throw XCTSkip("caked is not built next to the tests")
		}

		return url
	}

	/// The real child, on a definition it refuses before building anything: its reply comes back through the file,
	/// and nothing of what was written for it stays.
	func testAppModeRunsCakedComposeUp() async throws {
		let caked = try builtCaked()
		var service = ComposeService()

		service.image = "alias:no-such-image"

		let compose = ComposeFile(name: "appmode", services: ["web": service])
		let reply = try await ComposeHandler.upWithCaked(compose: compose, services: ["web"], waitIPTimeout: 7, replaceDefinition: true, runMode: .app, executable: caked)

		XCTAssertEqual(reply.name, "appmode")
		XCTAssertFalse(reply.success)
		XCTAssertTrue(reply.reason.contains("no-such-image"), reply.reason)

		let temporaryFiles = try FileManager.default.contentsOfDirectory(atPath: Home(runMode: .app).temporaryDirectory.path(percentEncoded: false))

		XCTAssertEqual(temporaryFiles.filter { $0.hasPrefix("compose-") }, [])
	}

	/// An error `caked` exits with is its reply's reason.
	func testAppModeReportsAnErrorOfCaked() async throws {
		let caked = try builtCaked()
		let reply = try await ComposeHandler.upWithCaked(compose: ComposeFile(name: "", services: [:]), services: [], waitIPTimeout: 1, replaceDefinition: true, runMode: .app, executable: caked)

		XCTAssertFalse(reply.success)
		XCTAssertEqual(reply.reason, String(localized: "compose name must not be empty"))
	}

	/// Keeping the registered definition starts the project by name, so the one passed is not what runs.
	func testAppModeKeepsTheRegisteredDefinition() async throws {
		let caked = try builtCaked()
		var registered = ComposeService()

		registered.image = "ubuntu:26.04"

		let database = try Home(runMode: .app).composeFileDatabase()

		try database.upsert("kept", ComposeFileDatabase.ComposeFileStatus(composeFile: ComposeFile(name: "kept", services: ["old": registered])))

		// `added` is only in the definition passed here: asking for it fails as unknown, before anything is built.
		let reply = try await ComposeHandler.upWithCaked(compose: ComposeFile(name: "kept", services: ["added": registered]), services: ["added"], waitIPTimeout: 1, replaceDefinition: false, runMode: .app, executable: caked)

		XCTAssertFalse(reply.success)
		XCTAssertTrue(reply.reason.contains("added"), reply.reason)
		XCTAssertEqual(try Home(runMode: .app).composeFileDatabase().get("kept")?.composeFile.services.keys.sorted(), ["old"])
	}

	/// The sidebar's "Start": by name, on the registered definition; an unregistered project is a failed reply.
	func testAppModeStartsARegisteredProjectByName() async throws {
		let caked = try builtCaked()
		var service = ComposeService()

		service.image = "alias:no-such-image"

		try Home(runMode: .app).composeFileDatabase().upsert("byname", ComposeFileDatabase.ComposeFileStatus(composeFile: ComposeFile(name: "byname", services: ["web": service])))

		// The registered definition is what runs: it is refused before anything is built.
		let reply = try await ComposeHandler.upWithCaked(name: "byname", services: [], waitIPTimeout: 1, runMode: .app, executable: caked)

		XCTAssertEqual(reply.name, "byname")
		XCTAssertFalse(reply.success)
		XCTAssertTrue(reply.reason.contains("no-such-image"), reply.reason)

		let unknown = try await ComposeHandler.upWithCaked(name: "unregistered", services: [], waitIPTimeout: 1, runMode: .app, executable: caked)

		XCTAssertFalse(unknown.success)
		XCTAssertEqual(unknown.reason, String(format: String(localized: "compose %@ not found"), "unregistered"))
	}

	/// A key file is only needed to build a VM: one removed since must not keep an existing VM from starting.
	func testAppModeNeedsNoKeyFileForAVMAlreadyBuilt() async throws {
		let caked = try builtCaked()
		let missing = self.home.appendingPathComponent("removed.pub").path(percentEncoded: false)
		var web = ComposeService()

		web.image = "ubuntu:26.04"
		web.sshAuthorizedKey = missing

		// Refused before anything is built or started, which shows the file was let through
		var bad = ComposeService()

		bad.image = "alias:no-such-image"

		let compose = ComposeFile(name: "keys", services: ["web": web, "bad": bad])
		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: compose)

		try Self.makeVirtualMachine("compose-keys-web", runMode: .app)
		status.installed["web"] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-keys-web")
		try Home(runMode: .app).composeFileDatabase().upsert("keys", status)

		let built = try await ComposeHandler.upWithCaked(compose: compose, services: [], waitIPTimeout: 1, replaceDefinition: true, runMode: .app, executable: caked)

		XCTAssertFalse(built.success)
		XCTAssertTrue(built.reason.contains("no-such-image"), built.reason)

		let toBuild = try await ComposeHandler.upWithCaked(compose: ComposeFile(name: "newkeys", services: ["web": web]), services: [], waitIPTimeout: 1, replaceDefinition: true, runMode: .app, executable: caked)

		XCTAssertFalse(toBuild.success)
		XCTAssertTrue(toBuild.reason.contains("removed.pub"), toBuild.reason)
	}

	/// Stop and Delete, on a project whose VM is stopped: the real child stops nothing, then deletes the VM and
	/// the registration.
	func testAppModeStopsAndDeletesThroughCaked() async throws {
		let caked = try builtCaked()
		let location = try Self.makeVirtualMachine("compose-gone-web", runMode: .app)
		var service = ComposeService()

		service.image = "ubuntu:26.04"

		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: ComposeFile(name: "gone", services: ["web": service]))

		status.installed["web"] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-gone-web")
		try Home(runMode: .app).composeFileDatabase().upsert("gone", status)

		let down = try await ComposeHandler.downWithCaked(name: "gone", services: [], force: false, runMode: .app, executable: caked)

		XCTAssertEqual(down.name, "gone")
		XCTAssertTrue(down.success, down.reason)

		let rm = try await ComposeHandler.rmWithCaked(name: "gone", services: [], stop: true, force: false, runMode: .app, executable: caked)

		XCTAssertTrue(rm.success, rm.reason)
		XCTAssertFalse(FileManager.default.fileExists(atPath: location.rootURL.path(percentEncoded: false)))
		XCTAssertNil(try Home(runMode: .app).composeFileDatabase().get("gone"))

		let again = try await ComposeHandler.rmWithCaked(name: "gone", services: [], stop: false, force: false, runMode: .app, executable: caked)

		XCTAssertFalse(again.success)
		XCTAssertFalse(again.reason.isEmpty)
	}

	/// A refused delete must not close the window of a VM that is still there.
	@MainActor func testOnlyTheDeletedVirtualMachinesAreForgotten() throws {
		try Self.makeVirtualMachine("compose-half-kept", runMode: .app)

		let services = ["kept", "gone"].map { ComposeServiceInfo(name: $0, image: "ubuntu:26.04", status: "", running: false) }
		let deleted = ComposeView.deletedVirtualMachines(of: ComposeReplyList.ComposeInfo(name: "half", services: services))

		XCTAssertEqual(deleted, [StorageLocation(runMode: .app).location("compose-half-gone").rootURL])
	}

	/// `caked` refuses to stop a VM the app runs itself: only those are picked for the app to stop, and never one
	/// that has taken the name of a project's VM.
	func testServicesRunByTheAppAreTheProjectsVMsRunByACakerProcess() throws {
		var service = ComposeService()

		service.image = "ubuntu:26.04"

		var status = ComposeFileDatabase.ComposeFileStatus(composeFile: ComposeFile(name: "mine", services: ["app": service, "daemon": service, "off": service, "replaced": service]))

		for serviceName in ["app", "daemon", "off"] {
			status.installed[serviceName] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-compose-mine-\(serviceName)")
		}

		status.installed["replaced"] = ComposeFileDatabase.ServiceStatus(createdAt: Date(), instanceIdentifier: "i-the-one-before")

		var standIns: [Process] = []

		defer {
			standIns.forEach { $0.terminate() }
		}

		// Processes are told apart by the name of their executable
		let source = self.home.appendingPathComponent("standin.c")

		try "#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)

		for processName in [Home.cakerCommandName, Home.cakedCommandName] {
			let executable = self.home.appendingPathComponent(processName)
			let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path(percentEncoded: false), source.path(percentEncoded: false)])

			compiler.waitUntilExit()
			try XCTSkipIf(compiler.terminationStatus != 0, "No C compiler")
		}

		for (serviceName, processName) in [("app", Home.cakerCommandName), ("daemon", Home.cakedCommandName), ("replaced", Home.cakerCommandName)] {
			let process = try Process.run(self.home.appendingPathComponent(processName), arguments: [])
			let location = try Self.makeVirtualMachine("compose-mine-\(serviceName)", runMode: .app)

			standIns.append(process)
			try "\(process.processIdentifier)".write(to: location.pidFile, atomically: true, encoding: .utf8)
		}

		try Self.makeVirtualMachine("compose-mine-off", runMode: .app)

		XCTAssertEqual(ComposeHandler.servicesRunByTheApp(status, services: [], runMode: .app), ["app"])
		XCTAssertEqual(ComposeHandler.servicesRunByTheApp(status, services: ["daemon", "off"], runMode: .app), [])
	}

	/// A `caked` that leaves without a reply is an error, not a success.
	func testAppModeFailsWhenCakedDoesNotReply() async throws {
		do {
			_ = try await ComposeHandler.upWithCaked(compose: ComposeFile(name: "silent", services: [:]), services: [], waitIPTimeout: 1, replaceDefinition: true, runMode: .app, executable: URL(fileURLWithPath: "/usr/bin/false"))
			XCTFail("expected an error")
		} catch {
			XCTAssertTrue(error.reason.contains("1"), error.reason)
		}
	}
}
