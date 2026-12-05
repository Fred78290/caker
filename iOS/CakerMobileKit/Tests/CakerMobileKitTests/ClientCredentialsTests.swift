import Foundation
import Testing

@testable import CakerMobileKit

@Suite("Client credentials")
struct ClientCredentialsTests {
	typealias F = CredentialFixtures

	@Test("A PEM text is cut into its blocks, whatever surrounds them")
	func splitsBlocks() {
		let text = "Bag Attributes\n  friendlyName: x\n" + F.phoneCertPEM + "\r\n\r\nsome note\r\n" + F.phoneKeyPEM + "\n"
		let blocks = PEMBlock.blocks(in: text)

		#expect(blocks.map(\.label) == ["CERTIFICATE", "PRIVATE KEY"])
		#expect(blocks[0].isCertificate && blocks[1].isPrivateKey)
		#expect(blocks[0].text.hasSuffix("-----END CERTIFICATE-----\n"))
		#expect(blocks[0].text.contains("\r") == false)
	}

	@Test("Files without a final newline, as caked writes them, still split when concatenated")
	func splitsGluedBlocks() throws {
		let glued = F.caPEM.trimmingCharacters(in: .whitespacesAndNewlines) + F.phoneCertPEM.trimmingCharacters(in: .whitespacesAndNewlines) + F.phoneKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines)

		#expect(glued.contains("-----END CERTIFICATE----------BEGIN CERTIFICATE-----"))
		#expect(PEMBlock.blocks(in: glued).map(\.label) == ["CERTIFICATE", "CERTIFICATE", "PRIVATE KEY"])
		#expect(try ClientCredentials.classify([glued]).problems().isEmpty)
	}

	@Test("Base64 pasted on a single line is cut into PEM lines")
	func cutsOneLineBase64() throws {
		let body = PEMBlock.blocks(in: F.phoneCertPEM)[0].text.split(separator: "\n").dropFirst().dropLast().joined()
		let oneLine = "-----BEGIN CERTIFICATE-----\(body)-----END CERTIFICATE-----"

		#expect(PEMBlock.blocks(in: oneLine) == PEMBlock.blocks(in: F.phoneCertPEM))
	}

	@Test("An unterminated block is ignored")
	func ignoresTruncatedBlock() {
		#expect(PEMBlock.blocks(in: "-----BEGIN CERTIFICATE-----\nAAAA\n").isEmpty)
	}

	@Test("The files of one `auth create` are sorted, in any order and in one file or three")
	func classifiesTheThreeFiles() throws {
		let files = [F.caPEM, F.phoneCertPEM, F.phoneKeyPEM]

		for order in [files, files.reversed(), [files[1], files[2], files[0]], [files.joined(separator: "\n")]] {
			let credentials = try ClientCredentials.classify(Array(order))

			#expect(credentials.caCertificatePEM == PEMBlock.blocks(in: F.caPEM)[0].text)
			#expect(credentials.clientCertificatePEM == PEMBlock.blocks(in: F.phoneCertPEM)[0].text)
			#expect(credentials.clientKeyPEM == PEMBlock.blocks(in: F.phoneKeyPEM)[0].text)
			#expect(credentials.problems().isEmpty)
		}
	}

	@Test("A single file gives a single part")
	func classifiesSingleFiles() throws {
		#expect(try ClientCredentials.classify([F.caPEM]).clientCertificatePEM == nil)
		#expect(try ClientCredentials.classify([F.caPEM]).caCertificatePEM != nil)
		#expect(try ClientCredentials.classify([F.phoneCertPEM]).caCertificatePEM == nil)
		#expect(try ClientCredentials.classify([F.phoneKeyPEM]).clientKeyPEM != nil)
	}

	@Test("The same file picked twice is not ambiguous")
	func ignoresDuplicates() throws {
		let credentials = try ClientCredentials.classify([F.caPEM, F.caPEM, F.phoneCertPEM, F.phoneCertPEM])

		#expect(credentials.caCertificatePEM != nil)
		#expect(credentials.clientCertificatePEM == PEMBlock.blocks(in: F.phoneCertPEM)[0].text)
	}

	@Test("Two client certificates, two keys, two CAs or nothing are refused, not guessed")
	func refusesAmbiguity() {
		#expect(throws: ClientCredentialsError.severalCertificates) { try ClientCredentials.classify([F.phoneCertPEM, F.tabletCertPEM]) }
		#expect(throws: ClientCredentialsError.severalKeys) { try ClientCredentials.classify([F.phoneKeyPEM, F.tabletKeyPEM]) }
		#expect(throws: ClientCredentialsError.severalCertificates) { try ClientCredentials.classify([F.caPEM, F.otherCAPEM]) }
		#expect(throws: ClientCredentialsError.nothingFound) { try ClientCredentials.classify(["hello", ""]) }
	}

	@Test("An encrypted key is refused with its own message")
	func refusesEncryptedKey() {
		let encrypted = "-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----\n"

		#expect(throws: ClientCredentialsError.encryptedKey) { try ClientCredentials.classify([F.phoneCertPEM, encrypted]) }
	}

	@Test("A certificate block that isn't a certificate is refused")
	func refusesGarbageCertificate() {
		#expect(throws: ClientCredentialsError.unreadableCertificate) { try ClientCredentials.classify(["-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n"]) }
	}

	@Test("A matching key and certificate, issued by the CA, have no problem; the CA is optional")
	func acceptsGoodCredentials() {
		#expect(ClientCredentials(caCertificatePEM: F.caPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM).problems().isEmpty)
		#expect(ClientCredentials(clientCertificatePEM: F.tabletCertPEM, clientKeyPEM: F.tabletKeyPEM).problems().isEmpty)
	}

	@Test("A certificate dated before its CA existed still verifies against it")
	func acceptsCertificateOlderThanItsCA() {
		#expect(ClientCredentials(caCertificatePEM: F.caPEM, clientCertificatePEM: F.earlyCertPEM, clientKeyPEM: F.earlyKeyPEM).problems().isEmpty)
	}

	@Test("The key of another certificate is caught")
	func detectsKeyMismatch() {
		let credentials = ClientCredentials(caCertificatePEM: F.caPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.tabletKeyPEM)

		#expect(credentials.problems() == [.keyDoesNotMatchCertificate])
	}

	@Test("A certificate from another CA is caught")
	func detectsWrongCA() {
		let credentials = ClientCredentials(caCertificatePEM: F.caPEM, clientCertificatePEM: F.strangerCertPEM, clientKeyPEM: F.phoneKeyPEM)

		#expect(credentials.problems().contains(.notSignedByCA))
		#expect(ClientCredentials(caCertificatePEM: F.otherCAPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM).problems() == [.notSignedByCA])
	}

	@Test("Missing and unreadable parts are reported")
	func reportsMissingParts() {
		#expect(ClientCredentials().problems() == [.missingCertificate, .missingKey])
		#expect(ClientCredentials(clientCertificatePEM: "nope", clientKeyPEM: "nope").problems() == [.unreadableCertificate, .unreadableKey])
		#expect(ClientCredentials(caCertificatePEM: "nope", clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM).problems() == [.unreadableCA])
	}

	@Test("The certificate's name and dates are read, and the state follows the clock")
	func readsNameAndState() throws {
		let now = Date()
		let info = try #require(CertificateInfo(pem: F.phoneCertPEM, now: now))

		#expect(info.name == "phone")
		#expect(info.state == .valid)
		#expect(info.notAfter > now.addingTimeInterval(86400 * 365 * 50))

		let soon = CertificateInfo(name: nil, notBefore: now.addingTimeInterval(-86400), notAfter: now.addingTimeInterval(86400 * 3 - 60), now: now)

		#expect(soon.state == .expiresSoon(days: 3))
		#expect(CertificateInfo(name: nil, notBefore: now.addingTimeInterval(-86400), notAfter: now.addingTimeInterval(-1), now: now).state == .expired)
		#expect(CertificateInfo(name: nil, notBefore: now.addingTimeInterval(60), notAfter: now.addingTimeInterval(86400), now: now).state == .notYetValid)
		#expect(CertificateInfo(name: nil, notBefore: now, notAfter: now.addingTimeInterval(86400 * 14), now: now).state == .valid)
	}

	@Test("A far future clock expires the fixture, and it is still seen as issued by its CA")
	func expiredCertificateStillChecksAgainstItsCA() throws {
		let future = Date().addingTimeInterval(86400 * 365 * 200)
		let secrets = ServerSecrets(caCertificatePEM: F.caPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM)

		#expect(secrets.clientCertificateInfo(now: future)?.state == .expired)
		#expect(ClientCredentials(secrets).problems().isEmpty)
		#expect(ServerSecrets().clientCertificateInfo() == nil)
	}

	/// Opt-in: point `CAKER_MOBILE_TEST_AUTH_DIR` at the directory `caked auth create <name> --days 3 -o <dir>` wrote.
	@Test("The files a real `caked auth create` writes are sorted and valid")
	func realAuthCreateFiles() throws {
		guard let directory = ProcessInfo.processInfo.environment["CAKER_MOBILE_TEST_AUTH_DIR"] else {
			return
		}

		let names = try FileManager.default.contentsOfDirectory(atPath: directory)
		let texts = try names.filter { $0.hasSuffix(".pem") || $0.hasSuffix(".key") }.map { try String(contentsOfFile: directory + "/" + $0, encoding: .utf8) }
		let credentials = try ClientCredentials.classify(texts)
		let info = try #require(credentials.certificateInfo())

		#expect(credentials.caCertificatePEM != nil && credentials.clientKeyPEM != nil)
		#expect(credentials.problems() == [])
		#expect(info.name != nil)
		#expect(info.state != .expired && info.state != .notYetValid)
	}
}
