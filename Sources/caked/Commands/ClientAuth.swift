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
			discussion: String(localized: "<name>.cakercert (certificate, private key and CA in one PEM file) is written in the output directory (the current directory by default). When iCloud is available the certificate also goes to iCloud as <name>.cakerauth, protected by a pairing code, for the Caker iOS app to import (--no-icloud to skip it). The private key is not kept by caked."))

		@OptionGroup(title: String(localized: "Global options"))
		var common: CommonOptions

		@Argument(help: ArgumentHelp(String(localized: "Certificate name (Caker-<host name> by default)")))
		var certificateName: String?

		/// The name given, else `Caker-<host name>` (unique among the issued certificates).
		var name: String {
			self.certificateName ?? ClientAuthDelivery.defaultName(existing: Set((try? ClientCertificateStore(runMode: self.common.runMode).list().map(\.name)) ?? []))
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
			Logger.setLevel(self.common.logLevel)

			try ClientCertificateStore.validate(name: self.name)
			try ClientCertificateStore.validate(days: self.days)
			try ClientAuthDelivery.checkCanDeliver(name: self.name, output: self.outputDirectory, options: self.delivery, force: self.force)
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
