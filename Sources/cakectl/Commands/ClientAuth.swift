//
//  ClientAuth.swift
//  Caker
//
//  `cakectl auth`: client certificates that authenticate gRPC clients, issued by the connected caked.
//
import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPC
import GRPCLib

struct ClientAuth: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "auth",
		abstract: String(localized: "Manage the client certificates that authenticate gRPC clients"),
		discussion: String(
			localized:
				"Issues client certificates signed by the connected caked's CA. A service listening with TLS and its own certificates (no pass phrase) accepts only caked's own client certificate and the certificates issued here that are not deleted or expired. Deleting a certificate refuses new connections made with it."),
		subcommands: [Create.self, List.self, Delete.self])

	static func certificateReply(_ client: CakedServiceClient, _ request: Caked_CertificateRequest, _ callOptions: CallOptions?) throws -> Caked_Reply.CertificateReply {
		let reply = try client.certificate(request, callOptions: callOptions).response.wait().certificates

		guard reply.success else {
			throw GrpcError(code: 1, reason: reply.reason)
		}

		return reply
	}

	struct Create: GrpcParsableCommand {
		static let configuration = CommandConfiguration(
			abstract: String(localized: "Create a client certificate"),
			discussion: String(localized: "<name>.cakercert (certificate, private key and CA in one PEM file) is written in the output directory (the current directory by default). When iCloud is available the certificate also goes to iCloud as <name>.cakerauth, protected by a pairing code, for the Caker iOS app to import (--no-icloud to skip it). The private key is not kept by caked."))

		@OptionGroup(title: String(localized: "Client options"))
		var options: Client.Options

		@Argument(help: ArgumentHelp(String(localized: "Certificate name (Caker-<service host name> by default)")))
		var certificateName: String?

		/// The name given, else `Caker-<host name of the service>`.
		var name: String {
			self.certificateName ?? ClientAuthDelivery.defaultName(address: self.options.address)
		}

		@Option(name: [.short, .customLong("days")], help: ArgumentHelp(String(localized: "Validity in days")))
		var days: Int = ClientCertificateStore.defaultValidityDays

		@Option(name: [.short, .customLong("output"), .customLong("dir")], help: ArgumentHelp(String(localized: "Directory where the certificate file is written (the current directory by default, also when the certificate goes to iCloud)"), valueName: "directory"))
		var output: String?

		@OptionGroup(title: String(localized: "iCloud options"))
		var delivery: ClientAuthDeliveryOptions

		@Flag(name: .shortAndLong, help: ArgumentHelp(String(localized: "Replace existing files")))
		var force: Bool = false

		var outputDirectory: URL? {
			ClientAuthDelivery.outputDirectory(self.output, options: self.delivery)
		}

		func validate() throws {
			try ClientCertificateStore.validate(name: self.name)
			try ClientCertificateStore.validate(days: self.days)
			try ClientAuthDelivery.checkCanDeliver(name: self.name, output: self.outputDirectory, options: self.delivery, force: self.force)
		}

		func run(client: CakedServiceClient, arguments: [String], callOptions: CallOptions?) throws -> String {
			let reply = try ClientAuth.certificateReply(
				client,
				.with {
					$0.command = .authCreate
					$0.authCreateRequest = .with {
						$0.name = self.name
						$0.days = Int32(self.days)
					}
				}, callOptions)

			guard case .authCreated(let created) = reply.response else {
				throw GrpcError(code: 1, reason: String(localized: "caked returned no certificate, it may be too old for `auth create`"))
			}

			let issued = IssuedClientCertificate(created)

			do {
				return self.options.format.render(try ClientAuthDelivery.deliver(issued, output: self.outputDirectory, options: self.delivery, force: self.force, address: self.options.address))
			} catch {
				// The private key is lost: don't leave a certificate nobody can use.
				_ = try? ClientAuth.certificateReply(
					client,
					.with {
						$0.command = .authDelete
						$0.deleteRequest = .with { $0.name = issued.record.fingerprint }
					}, callOptions)

				throw error
			}
		}
	}

	struct List: GrpcParsableCommand {
		static let configuration = CommandConfiguration(abstract: String(localized: "List the client certificates"), aliases: ["ls"])

		@OptionGroup(title: String(localized: "Client options"))
		var options: Client.Options

		func run(client: CakedServiceClient, arguments: [String], callOptions: CallOptions?) throws -> String {
			let reply = try ClientAuth.certificateReply(client, .with { $0.command = .authList }, callOptions)

			return self.options.format.render(reply.authList.certificates.map { ClientCertificateRecord($0) })
		}
	}

	struct Delete: GrpcParsableCommand {
		static let configuration = CommandConfiguration(abstract: String(localized: "Delete a client certificate"), aliases: ["rm"])

		@OptionGroup(title: String(localized: "Client options"))
		var options: Client.Options

		@Argument(help: ArgumentHelp(String(localized: "Certificate name or fingerprint")))
		var name: String

		func run(client: CakedServiceClient, arguments: [String], callOptions: CallOptions?) throws -> String {
			let reply = try ClientAuth.certificateReply(
				client,
				.with {
					$0.command = .authDelete
					$0.deleteRequest = .with { $0.name = self.name }
				}, callOptions)

			let deleted = ClientCertificateRecord(reply.authDeleted)

			return self.options.format.render(deleted: deleted, removedBundle: ICloudAuthLocation.removeBundle(name: deleted.name, fingerprint: deleted.fingerprint))
		}
	}
}
