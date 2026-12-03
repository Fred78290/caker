import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPC
import GRPCLib

/// One line of `cakectl capabilities`.
struct CapabilityEntry: Codable {
	let name: String
	let value: String
}

struct Capabilities: GrpcParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "capabilities",
		abstract: String(localized: "Show the limits of the connected caked"),
		discussion: String(localized: "Shows the maximum length of virtual machine and network names, the longest unix socket path, whether caked is the sandboxed App Store build and where it can create sockets. Each --socket-path is checked the way caked would when it is used to forward a socket or as a socket device.")
	)

	@OptionGroup(title: String(localized: "Client options"))
	var options: Client.Options

	@Option(name: .customLong("socket-path"), help: ArgumentHelp(String(localized: "A host unix socket path to check, repeatable")))
	var socketPaths: [String] = []

	func run(client: CakedServiceClient, arguments: [String], callOptions: CallOptions?) throws -> String {
		let request = Caked_CapabilitiesRequest.with { $0.socketPaths = self.socketPaths }
		let reply = try client.capabilities(request, callOptions: callOptions).response.wait().capabilities

		var entries: [CapabilityEntry] = [
			.init(name: "version", value: reply.version),
			.init(name: "architecture", value: reply.architecture),
			.init(name: "sandboxed", value: String(reply.sandboxed)),
			.init(name: "cake home", value: reply.cakeHome),
			.init(name: "user home", value: reply.userHome),
			.init(name: "max virtual machine name length", value: String(reply.maxVirtualMachineNameLength)),
			.init(name: "max network name length", value: String(reply.maxNetworkNameLength)),
			.init(name: "max socket path length", value: String(reply.maxSocketPathLength)),
			.init(name: "socket directories", value: reply.socketDirectories.isEmpty ? "anywhere" : reply.socketDirectories.joined(separator: ", ")),
			.init(name: "macOS guests", value: String(reply.supportsMacOsguests)),
			.init(name: "Windows guests", value: String(reply.supportsWindowsGuests)),
			.init(name: "disk formats", value: reply.diskFormats.joined(separator: ", ")),
		]

		for check in reply.socketPaths {
			entries.append(.init(name: "socket \(check.path)", value: check.valid ? "ok (\(check.resolved))" : check.reason))
		}

		return self.options.format.renderList(entries)
	}
}
