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
			discussion: String(localized: "Writes <name>.pem, <name>.key and ca.pem in the output directory. The private key is not kept by caked."))

		@OptionGroup(title: String(localized: "Global options"))
		var common: CommonOptions

		@Argument(help: ArgumentHelp(String(localized: "Certificate name")))
		var name: String

		@Option(name: [.short, .customLong("days")], help: ArgumentHelp(String(localized: "Validity in days")))
		var days: Int = ClientCertificateStore.defaultValidityDays

		@Option(name: [.short, .customLong("output")], help: ArgumentHelp(String(localized: "Directory where the certificate files are written"), valueName: "directory"))
		var output: String = "."

		@Flag(name: .shortAndLong, help: ArgumentHelp(String(localized: "Replace existing files")))
		var force: Bool = false

		var outputDirectory: URL {
			URL(fileURLWithPath: NSString(string: self.output).expandingTildeInPath).standardizedFileURL
		}

		func validate() throws {
			Logger.setLevel(self.common.logLevel)

			try ClientCertificateStore.validate(name: self.name)
			try ClientCertificateStore.validate(days: self.days)
			try IssuedClientCertificate.checkCanWrite(name: self.name, to: self.outputDirectory, force: self.force)
		}

		func run() throws {
			let certificates = try CertificatesLocation.createCertificats(runMode: self.common.runMode)
			let store = ClientCertificateStore(certificates: certificates)
			let issued = try store.create(name: self.name, days: self.days)

			do {
				Logger.appendNewLine(self.common.format.render(try issued.write(to: self.outputDirectory, force: self.force)))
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

			Logger.appendNewLine(self.common.format.render(deleted: deleted))
		}
	}
}
