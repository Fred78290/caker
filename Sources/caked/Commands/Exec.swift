import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPC
import GRPCLib
import NIO

struct Exec: CakeAgentAsyncParsableCommand {	
	static let configuration = ExecOptions.configuration

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@OptionGroup(title: String(localized: "Exec options"))
	var execute: ExecOptions

	@OptionGroup(title: String(localized: "override client agent options"), visibility: .hidden)
	var options: CakeAgentClientOptions

	var createVM: Bool = false

	var logLevel: Logger.LogLevel {
		self.common.logLevel
	}

	var runMode: Utils.RunMode {
		self.common.runMode
	}

	var name: String {
		self.execute.name
	}

	var interceptors: CakeAgentServiceClientInterceptorFactoryProtocol? {
		try? CakeAgentLib.CakeAgentClientInterceptorFactory(inputHandle: FileHandle.standardInput) { method in
			// We need to cancel the signal source for SIGINT when we are in the exec command
			if method == CakeAgentServiceClientMetadata.Methods.execute || method == CakeAgentServiceClientMetadata.Methods.run {
				// This is a workaround for the fact that we can't cancel the signal source in the interceptor
				// because it is not thread safe. So we cancel it here and then we can safely exit.
				Root.sigintSrc.cancel()
			}
			return true
		}
	}

	mutating func validate() throws {
		Logger.setLevel(self.common.logLevel)
		try self.validateOptions(runMode: self.common.runMode)
	}

	func run(on: EventLoopGroup, helper: CakeAgentHelper, callOptions: CallOptions?) async throws {
		// For a VM already running, the start below waits for its address through the agent: refused credentials would
		// hold it until it times out. A VM that isn't up yet passes, and is checked again once started.
		try await self.checkAgentAuthentication()

		guard let result = try? CakedLib.StartHandler.startVM(name: self.execute.name, screenSize: nil, vncPassword: nil, vncPort: nil, waitIPTimeout: self.execute.waitIPTimeout, startMode: self.execute.foreground ? .foreground : .background, gcd: false, recoveryMode: false, runMode: self.common.runMode) else {
			Logger.appendNewLine(self.common.format.render("Failed to start VM"))

			return
		}

		if result.started {
			try await self.checkAgentAuthentication()

			var arguments = self.execute.arguments
			let command = arguments.remove(at: 0)

			do {
				// A configuration that can't be read is an error: an empty user would run the command as the agent's own (root).
				let user = try self.execute.shellUser ?? StorageLocation(runMode: self.common.runMode).find(self.execute.name).config().configuredUser

				Foundation.exit(try await helper.exec(command: command, arguments: arguments, user: user, callOptions: callOptions))
			} catch {
				Logger.appendNewLine(self.common.format.render(error.reason))
			}
		} else {
			Logger.appendNewLine(self.common.format.render(result.reason))
		}
	}
}
