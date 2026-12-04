//
//  ClientAuth.swift
//  Caker
//
//  `caked auth`: client certificates that authenticate gRPC clients (cakectl, Caker.app, the iOS client).
//
import ArgumentParser
import CakeAgentLib
import CakedLib
import Foundation
import GRPCLib

struct ClientAuth: ParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "auth",
		abstract: String(localized: "Manage the client certificates that authenticate gRPC clients"),
		discussion: String(
			localized:
				"Issues client certificates signed by caked's CA. A service listening with TLS and its own certificates (no pass phrase) accepts only caked's own client certificate and the certificates issued here that are not deleted or expired. Deleting a certificate refuses new connections made with it."),
		subcommands: [Create.self, List.self, Delete.self])

	struct Create: ParsableCommand {
		static let configuration = CommandConfiguration(
			abstract: String(localized: "Create a client certificate"),
			discussion: String(localized: "When iCloud is available the certificate goes to iCloud as <name>.cakerauth, protected by a pairing code, for the Caker iOS app to import; the PEM files are then only written in the output directory when one is given. Otherwise, or with --no-icloud, <name>.pem, <name>.key and ca.pem are written in the output directory (the current directory by default). The private key is not kept by caked."))

		@OptionGroup(title: String(localized: "Global options"))
		var common: CommonOptions

		@Argument(help: ArgumentHelp(String(localized: "Certificate name")))
		var name: String

		@Option(name: [.short, .customLong("days")], help: ArgumentHelp(String(localized: "Validity in days")))
		var days: Int = ClientCertificateStore.defaultValidityDays

		@Option(name: [.short, .customLong("output"), .customLong("dir")], help: ArgumentHelp(String(localized: "Directory where the certificate files are written (the current directory, or none when the certificate goes to iCloud)"), valueName: "directory"))
		var output: String?

		@OptionGroup(title: String(localized: "iCloud options"))
		var delivery: ClientAuthDeliveryOptions

		@Flag(name: .shortAndLong, help: ArgumentHelp(String(localized: "Replace existing files")))
		var force: Bool = false

		var outputDirectory: URL? {
			ClientAuthDelivery.outputDirectory(self.output, options: self.delivery)
		}

		func validate() throws {
			Logger.setLevel(self.common.logLevel)

			try ClientCertificateStore.validate(name: self.name)
			try ClientCertificateStore.validate(days: self.days)
			let ca = (try? CertificatesLocation.getCertificats(runMode: self.common.runMode)).flatMap { try? String(contentsOf: $0.caCertURL, encoding: .utf8) }

			try ClientAuthDelivery.checkCanDeliver(name: self.name, output: self.outputDirectory, options: self.delivery, force: self.force, caCertificatePEM: ca)
		}

		func run() throws {
			let certificates = try CertificatesLocation.createCertificats(runMode: self.common.runMode)
			let store = ClientCertificateStore(certificates: certificates)
			let issued = try store.create(name: self.name, days: self.days)

			do {
				Logger.appendNewLine(self.common.format.render(try ClientAuthDelivery.deliver(issued, output: self.outputDirectory, options: self.delivery, force: self.force)))
			} catch {
				// The private key is lost: don't leave a certificate nobody can use.
				_ = try? store.delete(issued.record.fingerprint)
				throw error
			}
		}
	}

	struct List: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: String(localized: "List the client certificates"), aliases: ["ls"])

		@OptionGroup(title: String(localized: "Global options"))
		var common: CommonOptions

		func validate() throws {
			Logger.setLevel(self.common.logLevel)
		}

		func run() throws {
			Logger.appendNewLine(self.common.format.render(try ClientCertificateStore(runMode: self.common.runMode).list()))
		}
	}

	struct Delete: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: String(localized: "Delete a client certificate"), aliases: ["rm"])

		@OptionGroup(title: String(localized: "Global options"))
		var common: CommonOptions

		@Argument(help: ArgumentHelp(String(localized: "Certificate name or fingerprint")))
		var name: String

		func validate() throws {
			Logger.setLevel(self.common.logLevel)
		}

		func run() throws {
			let deleted = try ClientCertificateStore(runMode: self.common.runMode).delete(self.name)
			let removed = ICloudAuthLocation.removeBundle(name: deleted.name, fingerprint: deleted.fingerprint)

			Logger.appendNewLine(self.common.format.render(deleted: deleted, removedBundle: removed))
		}
	}
}
