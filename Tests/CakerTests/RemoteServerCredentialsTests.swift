import Foundation
import GRPCLib
import XCTest

@testable import CakedLib

/// The certificate a remote service is reached with: where it is kept, what is read back, and which bundles are offered.
final class RemoteServerCredentialsTests: XCTestCase {
	private var home: URL!

	override func setUpWithError() throws {
		self.home = FileManager.default.temporaryDirectory.appending(path: "remote-credentials-\(UUID().uuidString)", directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: self.home)
	}

	private let contents = ClientAuthBundle.Contents(
		caCertificatePEM: "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n",
		clientCertificatePEM: "-----BEGIN CERTIFICATE-----\nBBBB\n-----END CERTIFICATE-----\n",
		clientKeyPEM: "-----BEGIN PRIVATE KEY-----\nSECRET\n-----END PRIVATE KEY-----\n")

	func testKeyIsHostAndPortWithoutTrailingDotOrOddCharacters() {
		XCTAssertEqual(RemoteServerCredentials.key(for: URL(string: "tcps://Mac.local.:5102")!), "mac.local-5102")
		XCTAssertEqual(RemoteServerCredentials.key(for: URL(string: "tcps://192.168.1.5")!), "192.168.1.5-\(Caked.defaultServicePort)")
		XCTAssertEqual(RemoteServerCredentials.key(for: URL(string: "tcps://[fe80::1]:5102")!), "fe80__1-5102")
	}

	func testSaveWritesPrivateFilesAndReadsThemBack() throws {
		let url = URL(string: "tcps://studio.local:5102")!

		XCTAssertNil(RemoteServerCredentials.location(for: url, home: self.home))

		try RemoteServerCredentials.save(self.contents, for: url, home: self.home)

		let location = try XCTUnwrap(RemoteServerCredentials.location(for: url, home: self.home))

		for file in [location.caCertURL, location.clientCertURL, location.clientKeyURL] {
			let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))

			XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, file.lastPathComponent)
		}

		let folder = try FileManager.default.attributesOfItem(atPath: location.clientKeyURL.deletingLastPathComponent().path(percentEncoded: false))

		XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)

		let credentials = try XCTUnwrap(RemoteServerCredentials.credentials(for: url, home: self.home))

		XCTAssertEqual(credentials.clientCertificatePEM, self.contents.clientCertificatePEM)
		XCTAssertEqual(credentials.clientKeyPEM, self.contents.clientKeyPEM)
		XCTAssertEqual(credentials.caCertificatePEM, self.contents.caCertificatePEM)
	}

	func testCredentialsAreKeptPerService() throws {
		let first = URL(string: "tcps://one.local:5102")!
		let second = URL(string: "tcps://two.local:5102")!

		try RemoteServerCredentials.save(self.contents, for: first, home: self.home)

		XCTAssertNotNil(RemoteServerCredentials.location(for: first, home: self.home))
		XCTAssertNil(RemoteServerCredentials.location(for: second, home: self.home))
		XCTAssertNil(RemoteServerCredentials.location(for: URL(string: "tcps://one.local:5103")!, home: self.home))

		RemoteServerCredentials.remove(for: first, home: self.home)

		XCTAssertNil(RemoteServerCredentials.location(for: first, home: self.home))
	}

	func testSavingAgainReplacesTheFiles() throws {
		let url = URL(string: "tcps://studio.local:5102")!
		var other = self.contents

		other.clientKeyPEM = "-----BEGIN PRIVATE KEY-----\nOTHER\n-----END PRIVATE KEY-----\n"

		try RemoteServerCredentials.save(self.contents, for: url, home: self.home)
		try RemoteServerCredentials.save(other, for: url, home: self.home)

		XCTAssertEqual(RemoteServerCredentials.credentials(for: url, home: self.home)?.clientKeyPEM, other.clientKeyPEM)
	}

	func testBundlesAreListedWithTheirHeaderAndOpenWithTheirCode() throws {
		let code = ClientAuthBundle.generatePairingCode()
		let bundle = try ClientAuthBundle.seal(
			self.contents, name: "phone", expiresAt: Date().addingTimeInterval(86400 * 30), service: .init(host: "studio.local", port: 5102), code: code, iterations: 1_000)

		try bundle.encoded().write(to: self.home.appending(path: bundle.fileName))
		try Data("not a bundle".utf8).write(to: self.home.appending(path: "broken.cakerauth"))
		try Data("x".utf8).write(to: self.home.appending(path: "readme.txt"))
		try Data().write(to: self.home.appending(path: ".later.cakerauth.icloud"))

		let files = AuthBundleLibrary.list(in: self.home)

		XCTAssertEqual(files.count, 3)

		let phone = try XCTUnwrap(files.first { $0.name == "phone" })

		XCTAssertTrue(phone.isEncrypted)
		XCTAssertEqual(phone.relevance(host: "Studio.local."), 1)
		XCTAssertEqual(phone.relevance(host: "other.local"), 0)
		XCTAssertEqual(try AuthBundleLibrary.open(phone, code: code), self.contents)
		XCTAssertThrowsError(try AuthBundleLibrary.open(phone, code: "AAAA-AAAA-AAAA"))

		let later = try XCTUnwrap(files.first { $0.isDownloaded == false })

		XCTAssertEqual(later.name, "later")
		XCTAssertThrowsError(try AuthBundleLibrary.open(later, code: nil))
		XCTAssertNil(files.first { $0.name == "broken" }?.header)
	}

	/// Against a real service: `CAKER_REMOTE_TEST_ADDRESS=tcps://127.0.0.1:6199` and `CAKER_REMOTE_TEST_DIR` holding the
	/// `ca.pem`, `<name>.pem` and `<name>.key` of `caked auth create <name>`. The certificate saved for the service is the one used.
	func testSavedCertificateReachesAMutualTLSService() async throws {
		let environment = ProcessInfo.processInfo.environment

		guard let address = environment["CAKER_REMOTE_TEST_ADDRESS"], let directory = environment["CAKER_REMOTE_TEST_DIR"], let name = environment["CAKER_REMOTE_TEST_NAME"] else {
			throw XCTSkip("CAKER_REMOTE_TEST_ADDRESS, CAKER_REMOTE_TEST_DIR and CAKER_REMOTE_TEST_NAME are not set")
		}

		let url = try XCTUnwrap(URL(string: address))
		let folder = URL(fileURLWithPath: directory, isDirectory: true)
		let imported = try ClientCredentials.classify(
			[try String(contentsOf: folder.appending(path: "ca.pem")), try String(contentsOf: folder.appending(path: "\(name).pem")), try String(contentsOf: folder.appending(path: "\(name).key"))])

		XCTAssertTrue(imported.problems().isEmpty)
		XCTAssertEqual(imported.certificateInfo()?.name, name)

		try RemoteServerCredentials.save(
			ClientAuthBundle.Contents(caCertificatePEM: try XCTUnwrap(imported.caCertificatePEM), clientCertificatePEM: try XCTUnwrap(imported.clientCertificatePEM), clientKeyPEM: try XCTUnwrap(imported.clientKeyPEM)),
			for: url, runMode: .user)

		defer { RemoteServerCredentials.remove(for: url, runMode: .user) }

		let client = try ServiceHandler.createCakedServiceClient(serviceURL: url, runMode: .user)

		_ = try await client.checkReliability(.init()).response.get()
	}
}
