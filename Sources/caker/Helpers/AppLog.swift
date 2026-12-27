//
//  AppLog.swift
//  Caker
//

import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib

/// Caker.app's own log: what it prints, and what the processes it starts print on the output they inherit,
/// also goes to `~/Library/Logs/caker.log`.
@MainActor
enum AppLog {
	static let url = URL(fileURLWithPath: Utils.getOutputLog(runMode: .app)).deletingLastPathComponent().appendingPathComponent("caker.log")

	private static var tee: TeeStandardIOWrapper?

	/// The output the app was started with. A process that stays after the app quits gets these rather than the
	/// capture: `caked` writes with `FileHandle.write`, which raises on a pipe nobody reads any more.
	static var originalOutput: FileHandle { tee?.originalOutput ?? .standardOutput }
	static var originalError: FileHandle { tee?.originalError ?? .standardError }

	static func start() {
		guard tee == nil else {
			return
		}

		// stdout becomes a pipe: without this `print` output would wait in a buffer
		setlinebuf(stdout)

		do {
			tee = try TeeStandardIOWrapper(logURL: url)
		} catch {
			Logger("AppLog").warn(String(format: String(localized: "Unable to log to %@: %@"), url.path(percentEncoded: false), error.localizedDescription))
		}
	}

	static func stop() {
		guard let tee else {
			return
		}

		fflush(stdout)
		// Lets the tee read what is still in its pipes
		usleep(100_000)

		tee.stop()
		self.tee = nil
	}
}
