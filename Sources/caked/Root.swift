import ArgumentParser
import CakeAgentLib
import CakedLib
import Darwin
import Foundation
import GRPC
import GRPCLib
import Logging
import Network
import NIO

struct CommonOptions: ParsableArguments {
	@Option(name: [.customLong("log-level")], help: ArgumentHelp(String(localized: "Log level")))
	var logLevel: CakeAgentLib.Logger.LogLevel = .info

	@Option(help: ArgumentHelp(String(localized: "Cake home path"), visibility: .hidden))
	var home: String? = nil

	@Flag(help: ArgumentHelp(String(localized: "Emulate sandbox"), visibility: .hidden))
	var sandbox: Bool = false

	@Flag(help: ArgumentHelp(String(localized: "Output format: text or json")))
	var format: Format = .text

	@Flag(
		name: [.customLong("system"), .customShort("s")],
		help: ArgumentHelp(
			String(localized: "Act as system agent, need sudo"),
			discussion: String(localized: "Using this argument tell caked to act as system agent, which means it will run as a daemon. This option is useful when you want to run caked as a launchd service"), visibility: .hidden))
	var asSystem: Bool = false

	var runMode: Utils.RunMode {
		self.asSystem ? .system : .user
	}

	func validate() throws {
		Logger.setLevel(self.logLevel)

		Utils.RunMode.current = self.runMode

		if self.sandbox {
			Bundle.isApplicationSandboxed = true
		}

		if let home = self.home {
			setenv("CAKE_HOME", home, 1)
		}
	}
}

@main
struct Root: ParsableCommand {
	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	static let sigintSrc: any DispatchSourceSignal = {
		signal(SIGINT, SIG_IGN)
		let sigintSrc = DispatchSource.makeSignalSource(signal: SIGINT)

		sigintSrc.setEventHandler {
			Utilities.group.shutdownGracefully { error in
				if let error = error {
					exit(withError: error)
				}
			}

			Foundation.exit(130)
		}

		sigintSrc.activate()

		return sigintSrc
	}()

	private static func discussion() -> String {
		#if XDEBUG
			print("wait for attachement of the debugger (lldb attach \(getpid())) and press enter to continue...")
			_ = readLine()
		#endif

		let vmNetworking: Bool = CakedLib.NetworksHandler.hasVMNetEntitlement

		return "Caked \(CI.version) - " + String(localized: "Hypervisor running VM on macOS with a focus on security, performance and integration, with vmnet networking: \(vmNetworking ? "true" : "false")")
	}

	nonisolated(unsafe)
		static var configuration = CommandConfiguration(
			commandName: "\(Home.cakedCommandName)",
			usage: "\(Home.cakedCommandName) <subcommand>",
			discussion: discussion(),
			version: CI.version,
			subcommands: [
				Agent.self,
				Aliases.self,
				Apps.self,
				Build.self,
				Provision.self,
				Certificates.self,
				ClientAuth.self,
				Configure.self,
				Delete.self,
				Down.self,
				Duplicate.self,
				EnvInit.self,
				Exec.self,
				ImagesManagement.self,
				Infos.self,
				Launch.self,
				ListObjects.self,
				Mount.self,
				Networks.self,
				Purge.self,
				Record.self,
				Remote.self,
				Rename.self,
				Service.self,
				Sh.self,
				Spawn.self,
				SpawnAndStart.self,
				Start.self,
				Stop.self,
				Suspend.self,
				Restart.self,
				Template.self,
				Umount.self,
				Up.self,
				VMRun.self,
				WaitIP.self,
				Import.self,
				Login.self,
				Logout.self,
				Push.self,
				Pull.self,
				VNC.self,
				SetOptions.self,
				GetOptions.self,
				Convert.self,
				Sandbox.self,
				Compose.self,
				CakeHome.self,
			])

	static func parse() throws -> ParsableCommand? {
		do {
			return try parseAsRoot()
		} catch {
			if let e: ValidationError = error as? ValidationError {
				Logger.appendNewLine("ValidationError: \(e.localizedDescription)")
			} else {
				Logger.appendNewLine(error.localizedDescription)
			}
			return nil
		}
	}

	private static func tryForkCommand() throws -> Bool {
		var arguments: [String] = []

		guard let command = CommandLine.arguments.first else {
			return false
		}

		arguments.append(contentsOf: CommandLine.arguments.dropFirst())

		guard arguments.first == "fork" else {
			return false
		}

		let process = Process()
		let executable: URL

		if FileManager.default.fileExists(atPath: command) {
			executable = URL(fileURLWithPath: command)
		} else {
			executable = try Bundle.main.caked()
		}

		process.executableURL = executable
		process.standardInput = FileHandle.standardInput
		process.standardOutput = FileHandle.standardOutput
		process.standardError = FileHandle.standardError
		process.arguments = Array(arguments[1...arguments.count - 1])

		try process.run()

		// The child runs the command, this process has nothing left to do
		return true
	}

	/// Works around a Network.framework bug seen on macOS 27.2.1 (26B131): when networkd's
	/// settings change, the notify handler can create Network.framework's implicit context
	/// for the first time while it holds the settings lock, and creating that context takes
	/// the same lock again (`_os_unfair_lock_recursive_abort` under
	/// `networkd_settings_update_from_token_locked`). It killed `caked networks run`
	/// processes (vmnet sets up that settings watch) when a VM's interface attached, which
	/// tore down their network. `nw_parameters_create()` creates the implicit context, a
	/// one-time initialization, so doing it first keeps the handler from ever running it.
	private static func initializeNetworkFrameworkContext() {
		_ = nw_parameters_create()
	}

	public static func main() async throws {
		#if USE_SETUID
			SudoCaked.dropSetuidPrivilegesIfUnauthorized()
		#endif

		// The sandboxed Caker.app starts caked through a link, see `Bundle.createLaunchLink`
		#if APPSTORE
			Bundle.executeAgainIfLaunchedThroughLink()
		#endif

		initializeNetworkFrameworkContext()

		#if !APPSTORE
			configuration.subcommands.append(Relocate.self)
		#endif

		#if SPARKLE
			configuration.subcommands.append(CheckUpdate.self)
		#endif

		#if USE_AUTHORIZATION_HELPER
			configuration.subcommands.append(AuthorizationCommand.self)
		#endif

		#if DEBUG
			configuration.subcommands.append(SeamlessDemo.self)
		#endif

		if try tryForkCommand() {
			return
		}

		// Set up logging to stderr
		LoggingSystem.bootstrap { label in
			StreamLogHandler.standardError(label: label)
		}

		// Set line-buffered output for stdout
		setlinebuf(stdout)

		// Parse and run command
		do {
			var command = try parseAsRoot()

			if var asyncCommand = command as? AsyncParsableCommand {
				try await asyncCommand.run()
			} else {
				try command.run()
			}

			try? await Utilities.group.shutdownGracefully()
		} catch {
			try? await Utilities.group.shutdownGracefully()

			if let err = error as? GRPCStatus {
				let description = err.code == .unavailable || err.code == .cancelled ? "Connection refused" : err.description
				FileHandle.standardError.write("\(description)\n".data(using: .utf8)!)
				Foundation.exit(Int32(err.code.rawValue))
			}

			if let shellError = error as? ShellError {
				//fputs("\(shellError.error)\n", stderr)

				Foundation.exit(shellError.terminationStatus)
			}

			if let errorWithExitCode = error as? HasExitCode {
				Foundation.exit(errorWithExitCode.exitCode)
			}

			// Handle any other exception, including ArgumentParser's ones
			exit(withError: error)
		}
	}
}

extension Root {
	/// Replaces the default Ctrl-C handler (which exits at once): the first Ctrl-C calls `cancel` and says
	/// so on stderr, as the cleanup that follows can take a while; a second Ctrl-C exits without waiting.
	/// For commands whose cancellation cleans up after itself, such as `duplicate`, `template create`,
	/// `push`, `build` and `provision`.
	@discardableResult
	static func cancelOnInterrupt(_ cancel: @escaping () -> Void) -> DispatchSourceSignal {
		Root.sigintSrc.cancel()
		signal(SIGINT, SIG_IGN)

		let sigintSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)

		sigintSrc.setEventHandler {
			Self.notice(String(localized: "Cancelling… Press Ctrl-C again to quit without waiting."))

			cancel()

			sigintSrc.setEventHandler {
				Self.notice(String(localized: "Quit without waiting: the cleanup was not finished."))
				Foundation.exit(128)
			}
		}

		sigintSrc.activate()

		return sigintSrc
	}

	/// Runs `operation` in a task that the first Ctrl-C cancels, see `cancelOnInterrupt`.
	static func runCancellingOnInterrupt<T: Sendable>(_ operation: @escaping @Sendable () async -> T) async -> T {
		let task = Task {
			await operation()
		}
		let sigintSrc = Self.cancelOnInterrupt {
			task.cancel()
		}

		defer {
			sigintSrc.cancel()
		}

		return await task.value
	}

	/// A line on stderr, on its own line even when a progress bar was being drawn, and out of the
	/// command's own output (which a script may parse).
	private static func notice(_ message: String) {
		FileHandle.standardError.write(Data("\n\(message)\n".utf8))
	}
}
