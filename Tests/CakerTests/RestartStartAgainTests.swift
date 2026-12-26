import CakeAgentLib
import Foundation
import GRPC
import GRPCLib
import XCTest

@testable import CakedLib

/// Answers `Shutdown`, the only call a stop makes, as the guest's agent would.
private final class FakeAgent: CallHandlerProvider {
	let serviceName: Substring = "cakeagent.CakeAgentService"

	private let shutdown: @Sendable () -> Void

	init(shutdown: @escaping @Sendable () -> Void) {
		self.shutdown = shutdown
	}

	func handle(method name: Substring, context: CallHandlerContext) -> GRPCServerHandlerProtocol? {
		guard name == "Shutdown" else {
			return nil
		}

		return GRPCAsyncServerHandler(
			context: context,
			requestDeserializer: ProtobufDeserializer<Cakeagent_CakeAgent.Empty>(),
			responseSerializer: ProtobufSerializer<Cakeagent_CakeAgent.RunReply>(),
			interceptors: [],
			wrapping: { [shutdown] (_: Cakeagent_CakeAgent.Empty, _) in
				shutdown()

				return Cakeagent_CakeAgent.RunReply()
			})
	}
}

/// A restart or stop, with a stand-in for `vmrun`: a program named `caked` that only sleeps, and takes its time to leave.
final class RestartStartAgainTests: XCTestCase {
	private var root: URL!
	private var previousHome: String?
	private var vmrun: Process!
	private var location: VMLocation!

	override func setUpWithError() throws {
		previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		root = FileManager.default.temporaryDirectory.appendingPathComponent("restart-\(UUID().uuidString.prefix(8))", isDirectory: true)

		let vm = root.appendingPathComponent("vm", isDirectory: true)

		try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: true)
		try "{\"version\": 1}".write(to: vm.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
		try "{\"vncPassword\": \"vnc\"}".write(to: vm.appendingPathComponent("cake.json"), atomically: true, encoding: .utf8)

		setenv("CAKE_HOME", root.appendingPathComponent("home").path(percentEncoded: false), 1)
		Utils.resetHomeCache()

		// The process is found by its name, which a link would not change
		let source = root.appendingPathComponent("caked.c")
		let executable = root.appendingPathComponent("caked")

		// Asked to stop, it stays two more seconds, as `vmrun` does while it shuts its VM down
		let program = """
			#include <signal.h>
			#include <stdio.h>
			#include <unistd.h>
			static void leave(int number) { sleep(2); signal(number, SIG_DFL); raise(number); }
			int main(int argc, char **argv) { signal(SIGINT, leave); fclose(fopen(argv[1], "w")); sleep(60); return 0; }
			"""
		try program.write(to: source, atomically: true, encoding: .utf8)

		let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path(percentEncoded: false), source.path(percentEncoded: false)])

		compiler.waitUntilExit()
		try XCTSkipIf(compiler.terminationStatus != 0, "No C compiler")

		vmrun = try startStandIn(executable)
		location = VMLocation(rootURL: vm)

		try "\(vmrun.processIdentifier)".write(to: location.pidFile, atomically: true, encoding: .utf8)
	}

	override func tearDown() {
		if vmrun?.isRunning == true {
			vmrun.terminate()
		}

		if let previousHome {
			setenv("CAKE_HOME", previousHome, 1)
		} else {
			unsetenv("CAKE_HOME")
		}

		Utils.resetHomeCache()
		try? FileManager.default.removeItem(at: root)
	}

	private func startStandIn(_ executable: URL) throws -> Process {
		let ready = executable.appendingPathExtension("ready").path(percentEncoded: false)
		let process = try Process.run(executable, arguments: [ready])

		// A signal sent before the program listens would end it at once, and the tests would prove nothing
		let deadline = Date().addingTimeInterval(10)

		while FileManager.default.fileExists(atPath: ready) == false && Date() < deadline {
			Thread.sleep(forTimeInterval: 0.05)
		}

		XCTAssertTrue(FileManager.default.fileExists(atPath: ready))

		return process
	}

	/// A stand-in for Caker running the VM, recorded in `run.pid`.
	private func startApp() throws -> Process {
		let executable = root.appendingPathComponent(Home.cakerCommandName)

		try FileManager.default.copyItem(at: root.appendingPathComponent("caked"), to: executable)

		let app = try startStandIn(executable)

		try "\(app.processIdentifier)".write(to: location.pidFile, atomically: true, encoding: .utf8)

		return app
	}

	private func setAgentInstalled() throws {
		try "{\"vncPassword\": \"vnc\", \"agent\": true}".write(to: location.rootURL.appendingPathComponent("cake.json"), atomically: true, encoding: .utf8)
	}

	private func stopAgent(_ server: Server) {
		try? server.close().wait()
		try? FileManager.default.removeItem(atPath: location.agentURL.path(percentEncoded: false))
	}

	private func restart(startingWith started: StartedReply) throws -> Int {
		var calls = 0

		try location.restartVirtualMachine(startMode: .background, gcd: false, force: true, waitIPTimeout: 1, runMode: .user) { _ in
			calls += 1

			return started
		}

		return calls
	}

	func testTheGivenFunctionStartsTheVMAgain() throws {
		XCTAssertEqual(try restart(startingWith: StartedReply(name: "vm", ip: "10.0.0.2", started: true, reason: "started")), 1)

		vmrun.waitUntilExit()
		XCTAssertEqual(vmrun.terminationReason, .uncaughtSignal)
		XCTAssertFalse(FileManager.default.fileExists(atPath: location.restartURL.path(percentEncoded: false)))
	}

	func testTheVMIsNotStartedAgainBeforeTheOldProcessIsGone() throws {
		let processID = vmrun.processIdentifier
		var stillRunning: Bool?

		try location.restartVirtualMachine(startMode: .background, gcd: false, force: true, waitIPTimeout: 1, runMode: .user) { _ in
			stillRunning = VMLocation.isRunning(processID)

			return StartedReply(name: "vm", ip: "10.0.0.2", started: true, reason: "started")
		}

		XCTAssertEqual(stillRunning, false)
	}

	func testAForcedStopReturnsOnceTheProcessIsGone() throws {
		let processID = vmrun.processIdentifier

		try location.stopVirtualMachine(force: true, runMode: .user)

		XCTAssertFalse(VMLocation.isRunning(processID))
		XCTAssertNil(location.readPID())
	}

	func testAStopThroughTheAgentReturnsOnceTheProcessIsGone() throws {
		let processID = vmrun.processIdentifier
		let pidFile = location.pidFile
		let asked = expectation(description: "The guest was asked to shut down")

		try setAgentInstalled()

		// What `vmrun` does once its guest is down: it removes `run.pid`, then takes a while to leave
		let server = try startAgent(
			FakeAgent {
				try? FileManager.default.removeItem(at: pidFile)
				kill(processID, SIGINT)
				asked.fulfill()
			})

		defer { stopAgent(server) }

		try location.stopVirtualMachine(force: false, runMode: .user)

		// Without the agent's answer the process is signalled instead, which is waited for too
		wait(for: [asked], timeout: 0)
		XCTAssertFalse(VMLocation.isRunning(processID))
	}

	func testAStopGivesUpOnAProcessThatStays() throws {
		let processID = vmrun.processIdentifier
		let pidFile = location.pidFile

		try setAgentInstalled()

		// The guest is down and `run.pid` is gone, but the process never leaves
		let server = try startAgent(FakeAgent { try? FileManager.default.removeItem(at: pidFile) })

		defer { stopAgent(server) }

		let returned = expectation(description: "The stop returned")
		var failure: Error?

		DispatchQueue.global().async { [location] in
			do {
				try location!.stopVirtualMachine(force: false, runMode: .user, exitTimeout: 1)
			} catch {
				failure = error
			}

			returned.fulfill()
		}

		wait(for: [returned], timeout: 20)
		XCTAssertNotNil(failure)
		XCTAssertTrue(VMLocation.isRunning(processID))
	}

	func testAStopDoesNotFollowAStartMadeMeanwhile() throws {
		let processID = vmrun.processIdentifier
		let pidFile = location.pidFile

		try setAgentInstalled()

		let server = try startAgent(
			FakeAgent {
				// The record of a start made as soon as the guest was down
				try? "\(getpid())".write(to: pidFile, atomically: true, encoding: .utf8)
				kill(processID, SIGINT)
			})

		defer { stopAgent(server) }

		try location.stopVirtualMachine(force: false, runMode: .user)

		XCTAssertFalse(VMLocation.isRunning(processID))
		XCTAssertEqual(location.readPID(), getpid())
	}

	/// The app running the VM itself stays once its guest is down: only `run.pid` tells.
	func testAStopOfAVMTheAppRunsWaitsForItsRecordToGo() throws {
		let app = try startApp()

		defer { app.terminate() }

		let pidFile = location.pidFile

		try setAgentInstalled()

		let removed = expectation(description: "The app removed its record")
		let server = try startAgent(
			FakeAgent {
				DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
					removed.fulfill()
					try? FileManager.default.removeItem(at: pidFile)
				}
			})

		defer { stopAgent(server) }

		try location.stopVirtualMachine(force: false, runMode: .user)

		wait(for: [removed], timeout: 0)
		XCTAssertTrue(app.isRunning)
	}

	/// What the app does for a VM it runs itself: the caller is the process recorded in `run.pid`.
	func testAStopOfItsOwnVMWaitsForTheGuest() throws {
		let app = try startApp()

		defer { app.terminate() }

		let processID = app.processIdentifier
		let pidFile = location.pidFile

		try setAgentInstalled()

		let down = expectation(description: "The guest is down")
		let server = try startAgent(
			FakeAgent {
				DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
					down.fulfill()
					try? FileManager.default.removeItem(at: pidFile)
				}
			})

		defer { stopAgent(server) }

		let returned = expectation(description: "The stop returned")

		DispatchQueue.global().async { [location] in
			do {
				try location!.stopVirtualMachine(force: false, runMode: .user, currentProcess: processID)
			} catch {
				XCTFail("\(error)")
			}

			returned.fulfill()
		}

		wait(for: [down, returned], timeout: 20, enforceOrder: true)
	}

	/// Only its guest can stop a VM the calling process runs itself. A stop that can't ask it must not say it
	/// stopped: the VM would then be deleted while up.
	func testAStopOfItsOwnVMThatCannotAskTheGuestFailsAndKeepsTheRecord() throws {
		let app = try startApp()

		defer { app.terminate() }

		// No agent, then forced
		for force in [false, true] {
			XCTAssertThrowsError(try location.stopVirtualMachine(force: force, runMode: .user, currentProcess: app.processIdentifier))
			XCTAssertEqual(location.readPID(), app.processIdentifier)
		}

		XCTAssertTrue(app.isRunning)
	}

	/// The app hears of its guest's stop on the main thread: waiting for it there would never end.
	func testAStopOfItsOwnVMFromTheMainThreadKeepsTheRecord() throws {
		let app = try startApp()

		defer { app.terminate() }

		try setAgentInstalled()

		let asked = expectation(description: "The guest was asked to shut down")
		let server = try startAgent(FakeAgent { asked.fulfill() })

		defer { stopAgent(server) }

		try location.stopVirtualMachine(force: false, runMode: .user, currentProcess: app.processIdentifier)

		wait(for: [asked], timeout: 0)
		XCTAssertEqual(location.readPID(), app.processIdentifier)
	}

	private func startAgent(_ agent: FakeAgent) throws -> Server {
		let certificates = try CertificatesLocation.createAgentCertificats(runMode: .user)
		let socket = location.agentURL.path(percentEncoded: false)
		var configuration = Server.Configuration.default(target: .unixDomainSocket(socket), eventLoopGroup: Utilities.group, serviceProviders: [agent])

		configuration.tlsConfiguration = try GRPCTLSConfiguration.makeServerConfiguration(
			caCert: certificates.caCertURL.path(percentEncoded: false),
			tlsKey: certificates.serverKeyURL.path(percentEncoded: false),
			tlsCert: certificates.serverCertURL.path(percentEncoded: false))

		try? FileManager.default.removeItem(atPath: socket)

		return try Server.start(configuration: configuration).wait()
	}

	/// Both wait for the process: `vmrun` removes its PID file before it is done.
	func testTheProcessIsWaitedForNotItsPIDFile() throws {
		let processID = vmrun.processIdentifier

		try FileManager.default.removeItem(at: location.pidFile)
		XCTAssertThrowsError(try location.waitForExit(ofProcess: processID, timeout: 0.5))

		vmrun.terminate()
		vmrun.waitUntilExit()

		XCTAssertNoThrow(try location.waitForExit(ofProcess: processID, timeout: 5))
	}

	func testOnlyTheRecordOfTheStoppedProcessIsRemoved() throws {
		let processID = vmrun.processIdentifier

		vmrun.terminate()
		vmrun.waitUntilExit()

		try location.waitForExit(ofProcess: processID, timeout: 5)
		XCTAssertNil(location.readPID())

		// Written by a start made since
		try "\(getpid())".write(to: location.pidFile, atomically: true, encoding: .utf8)
		try location.waitForExit(ofProcess: processID, timeout: 5)
		XCTAssertEqual(location.readPID(), getpid())
	}

	func testAVMThatDoesNotStartAgainIsReported() throws {
		XCTAssertThrowsError(try restart(startingWith: StartedReply(name: "vm", ip: "", started: false, reason: "no network"))) { error in
			XCTAssertEqual((error as? ServiceError)?.description, "no network")
		}
	}
}
