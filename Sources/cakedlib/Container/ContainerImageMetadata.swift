//
//  ContainerImageMetadata.swift
//  Caker
//
import ContainerizationOCI
import Foundation

/// What a VM keeps about the container image it was built from (`container.json` in its folder).
struct ContainerImageMetadata: Codable, Equatable {
	static let fileName = "container.json"

	var reference: String
	var user: String
	var entrypoint: [String]
	var command: [String]
	var environment: [String]
	var workingDirectory: String
	var stopSignal: String
	/// Added to the kernel command line (`--kernel-cmdline`)
	var kernelCommandLine: String?
	/// The agent's credentials, from the moment the disk is written until the VM's configuration takes them
	var magicKey: String?
	var agentCA: String?

	init(reference: String, user: String = "", entrypoint: [String] = [], command: [String] = [], environment: [String] = [], workingDirectory: String = "", stopSignal: String = "TERM") {
		self.reference = reference
		self.user = user
		self.entrypoint = entrypoint
		self.command = command
		self.environment = environment
		self.workingDirectory = workingDirectory
		self.stopSignal = stopSignal
	}

	/// The image's own configuration, with the variables given at build time (`--env`) on top.
	init(reference: String, config: ContainerizationOCI.ImageConfig?, environment: [String]) {
		self.init(
			reference: reference,
			user: config?.user ?? "",
			entrypoint: config?.entrypoint ?? [],
			command: config?.cmd ?? [],
			environment: (config?.env ?? []) + environment,
			workingDirectory: config?.workingDir ?? "",
			stopSignal: ContainerInit.stopSignal(config?.stopSignal))
	}

	static func url(in directory: URL) -> URL {
		directory.appendingPathComponent(Self.fileName, isDirectory: false)
	}

	static func load(from directory: URL) throws -> ContainerImageMetadata? {
		let url = Self.url(in: directory)

		guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
			return nil
		}

		return try JSONDecoder().decode(ContainerImageMetadata.self, from: Data(contentsOf: url))
	}

	func save(to directory: URL) throws {
		let encoder = JSONEncoder()

		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		let url = Self.url(in: directory)
		let temporary = directory.appendingPathComponent(".container.\(UUID().uuidString).json")

		// Written aside then renamed, so that a failure leaves the previous file. The environment may hold
		// passwords (`--env POSTGRES_PASSWORD=...`): only its owner reads it
		guard FileManager.default.createFile(atPath: temporary.path(percentEncoded: false), contents: try encoder.encode(self), attributes: [.posixPermissions: 0o600]),
			rename(temporary.path(percentEncoded: false), url.path(percentEncoded: false)) == 0
		else {
			try? FileManager.default.removeItem(at: temporary)

			throw ServiceError(String(localized: "Unable to write the container image description"))
		}
	}
}
