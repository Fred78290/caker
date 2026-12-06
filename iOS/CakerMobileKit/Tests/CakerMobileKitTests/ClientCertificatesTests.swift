import XCTest

@testable import CakerMobileKit

final class ClientCertificatesTests: XCTestCase {
	private func entry(name: String = "phone", days: Int, created: Date = Date(timeIntervalSinceNow: -3600)) -> ClientCertificateEntry {
		ClientCertificateEntry(name: name, fingerprint: String(repeating: "ab", count: 32), createdAt: created, expiresAt: Date().addingTimeInterval(TimeInterval(days) * 86400))
	}

	func testNameRulesMatchCaked() {
		XCTAssertNil(ClientCertificateRules.problem(name: "phone"))
		XCTAssertNil(ClientCertificateRules.problem(name: "my-phone_2.local"))
		XCTAssertNotNil(ClientCertificateRules.problem(name: ""))
		XCTAssertNotNil(ClientCertificateRules.problem(name: ".hidden"))
		XCTAssertNotNil(ClientCertificateRules.problem(name: "-dash"))
		XCTAssertNotNil(ClientCertificateRules.problem(name: "with space"))
		XCTAssertNotNil(ClientCertificateRules.problem(name: "slash/name"))
		XCTAssertNotNil(ClientCertificateRules.problem(name: String(repeating: "a", count: 65)))
		XCTAssertNil(ClientCertificateRules.problem(name: String(repeating: "a", count: 64)))
		// `ca.pem` is the CA written beside the certificate, in any case.
		XCTAssertNotNil(ClientCertificateRules.problem(name: "ca"))
		XCTAssertNotNil(ClientCertificateRules.problem(name: "CA"))
	}

	func testValidityRules() {
		XCTAssertNil(ClientCertificateRules.problem(days: 1))
		XCTAssertNil(ClientCertificateRules.problem(days: ClientCertificateRules.maximumDays))
		XCTAssertNotNil(ClientCertificateRules.problem(days: 0))
		XCTAssertNotNil(ClientCertificateRules.problem(days: ClientCertificateRules.maximumDays + 1))
	}

	func testRenewalNameAddsTheDateAndReplacesAnEarlierOne() {
		var calendar = Calendar(identifier: .gregorian)

		calendar.timeZone = TimeZone.current

		let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12))!

		XCTAssertEqual(ClientCertificateRules.renewalName(for: "phone", existing: [], now: now, calendar: calendar), "phone-20261203")
		// The date of an earlier renewal is replaced, not stacked.
		XCTAssertEqual(ClientCertificateRules.renewalName(for: "phone-20250101", existing: [], now: now, calendar: calendar), "phone-20261203")
		XCTAssertEqual(ClientCertificateRules.renewalName(for: "phone-20250101-2", existing: [], now: now, calendar: calendar), "phone-20261203")
	}

	func testRenewalNameIsUniqueAndValid() {
		let now = Date()
		let first = ClientCertificateRules.renewalName(for: "phone", existing: [], now: now)
		let second = ClientCertificateRules.renewalName(for: "phone", existing: [first], now: now)
		let third = ClientCertificateRules.renewalName(for: "phone", existing: [first, second], now: now)

		XCTAssertEqual(Set([first, second, third]).count, 3)

		for name in [first, second, third] {
			XCTAssertNil(ClientCertificateRules.problem(name: name), name)
		}
	}

	func testRenewalNameStaysWithinTheLengthLimit() {
		let long = String(repeating: "a", count: ClientCertificateRules.maximumNameLength)
		let name = ClientCertificateRules.renewalName(for: long, existing: [])

		XCTAssertLessThanOrEqual(name.count, ClientCertificateRules.maximumNameLength)
		XCTAssertNil(ClientCertificateRules.problem(name: name))

		// Even after many renewals on the same day.
		var existing = Set<String>()

		for _ in 0..<20 {
			let next = ClientCertificateRules.renewalName(for: long, existing: existing)

			XCTAssertLessThanOrEqual(next.count, ClientCertificateRules.maximumNameLength)
			XCTAssertTrue(existing.insert(next).inserted)
		}
	}

	func testStateFollowsTheExpiry() {
		XCTAssertEqual(entry(days: 200).state(), .valid)
		XCTAssertEqual(entry(days: 3).state(), .expiresSoon(days: 3))
		XCTAssertEqual(entry(days: -1).state(), .expired)
	}

	func testSortedNewestFirstFingerprintIsShort() {
		XCTAssertEqual(entry(days: 1).shortFingerprint.count, 12)
		XCTAssertEqual(entry(days: 1).id, String(repeating: "ab", count: 32))
	}

	func testIsCertificateMatchesByFingerprintNotByName() throws {
		let fingerprint = try XCTUnwrap(ClientAuthBundle.fingerprint(ofCertificatePEM: CredentialFixtures.phoneCertPEM))
		let hex = String(fingerprint.dropFirst("sha256:".count))
		let phone = ClientCertificateEntry(name: "renamed", fingerprint: hex, createdAt: Date(), expiresAt: Date())
		let other = ClientCertificateEntry(name: "phone", fingerprint: String(repeating: "00", count: 32), createdAt: Date(), expiresAt: Date())

		XCTAssertTrue(phone.isCertificate(pem: CredentialFixtures.phoneCertPEM))
		XCTAssertFalse(other.isCertificate(pem: CredentialFixtures.phoneCertPEM))
		XCTAssertFalse(phone.isCertificate(pem: CredentialFixtures.tabletCertPEM))
		XCTAssertFalse(phone.isCertificate(pem: nil))
		XCTAssertFalse(phone.isCertificate(pem: "not a certificate"))
	}

	func testWriteFilesMakesPrivateFilesAndDiscardRemovesThem() throws {
		let issued = IssuedClientCertificate(
			entry: entry(name: "phone", days: 30),
			certificatePEM: CredentialFixtures.phoneCertPEM,
			keyPEM: CredentialFixtures.phoneKeyPEM,
			caCertificatePEM: CredentialFixtures.caPEM)

		let files = try issued.writeFiles()

		XCTAssertEqual(files.map(\.lastPathComponent), ["phone.pem", "phone.key", "ca.pem"])

		for file in files {
			let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))

			XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, file.lastPathComponent)
		}

		let directory = files[0].deletingLastPathComponent()
		let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path(percentEncoded: false))

		XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
		XCTAssertEqual(try String(contentsOf: files[1], encoding: .utf8), CredentialFixtures.phoneKeyPEM)

		IssuedClientCertificate.discard(files)

		XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
	}

	func testIssuedContentsCarryTheThreePEMTexts() {
		let issued = IssuedClientCertificate(entry: entry(days: 30), certificatePEM: "cert", keyPEM: "key", caCertificatePEM: "ca")

		XCTAssertEqual(issued.contents, ClientAuthBundle.Contents(caCertificatePEM: "ca", clientCertificatePEM: "cert", clientKeyPEM: "key"))
	}
}
