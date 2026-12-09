import Foundation
import XCTest

@testable import CakedLib

final class AgentInstallThroughAgentTests: XCTestCase {
	private func run(_ script: String) throws -> (status: Int32, output: String) {
		let process = Process()
		let pipe = Pipe()

		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-c", script]
		process.standardOutput = pipe
		process.standardError = pipe
		try process.run()
		process.waitUntilExit()

		return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
	}

	func testLauncherIsValidShell() throws {
		let result = try run("sh -n <<'EOF'\n\(VMLocation.agentInstallLauncher())\nEOF")

		XCTAssertEqual(result.status, 0, result.output)
	}

	func testLauncherHandsTheInstallOverToADetachedUnit() {
		let launcher = VMLocation.agentInstallLauncher()

		XCTAssertTrue(launcher.contains("systemd-run --no-block"), "the service stop must not kill the install")
		XCTAssertTrue(launcher.contains("setsid"), "no systemd: a detached shell")
		XCTAssertTrue(launcher.contains(VMLocation.agentInstallScriptPath))
		XCTAssertTrue(launcher.contains(VMLocation.agentInstallStatusPath))
	}

	/// The part of the launcher that runs the script: the status file appears only once the install is over, with its exit code,
	/// and the script (which holds the agent's private key) is removed.
	func testInstallStatusIsRecordedAndTheScriptRemoved() throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-install-\(UUID().uuidString)")

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }

		let script = directory.appendingPathComponent("install.sh").path
		let status = directory.appendingPathComponent("status").path
		let log = directory.appendingPathComponent("install.log").path

		try "echo working; exit 3".write(toFile: script, atomically: true, encoding: .utf8)

		// The work line of the launcher, with the guest paths replaced by the temporary ones
		let work = VMLocation.agentInstallLauncher()
			.split(separator: "\n").first { $0.hasPrefix("work=") }!
			.replacingOccurrences(of: VMLocation.agentInstallScriptPath, with: script)
			.replacingOccurrences(of: VMLocation.agentInstallStatusPath, with: status)
			.replacingOccurrences(of: VMLocation.agentInstallLogPath, with: log)

		let result = try run("\(work); eval \"$work\"")

		XCTAssertEqual(result.status, 0, result.output)
		XCTAssertEqual(try String(contentsOfFile: status, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "3")
		XCTAssertTrue(try String(contentsOfFile: log, encoding: .utf8).contains("working"))
		XCTAssertFalse(FileManager.default.fileExists(atPath: script))
	}
}
