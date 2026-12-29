import ArgumentParser
import CakeAgentLib
import Foundation
import GRPCLib
import XCTest

@testable import CakedLib

/// `auth create` through iCloud: where the bundle goes, what it holds, and what the options refuse. No iCloud account is needed: the
/// tests use `--icloud-dir`, a plain directory.
final class ClientAuthDeliveryTests: XCTestCase {
	private var directory: URL!

	override func setUpWithError() throws {
		self.directory = FileManager.default.temporaryDirectory.appending(path: "client-auth-delivery-\(UUID().uuidString)", directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: self.directory)
	}

	private func issued(_ name: String = "phone") -> IssuedClientCertificate {
		IssuedClientCertificate(
			record: ClientCertificateRecord(name: name, fingerprint: "ab:cd", serial: "01", createdAt: Date(timeIntervalSince1970: 1_800_000_000), expiresAt: Date(timeIntervalSince1970: 1_900_000_000)),
			certificatePEM: "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n",
			privateKeyPEM: "-----BEGIN PRIVATE KEY-----\nSECRETKEYBYTES\n-----END PRIVATE KEY-----\n",
			caCertificatePEM: "-----BEGIN CERTIFICATE-----\nBBBB\n-----END CERTIFICATE-----\n")
	}

	private func options(_ arguments: [String]) throws -> ClientAuthDeliveryOptions {
		try ClientAuthDeliveryOptions.parse(["--icloud-dir", self.directory.appending(path: "cloud").path(percentEncoded: false)] + arguments)
	}

	func testBundleHoldsTheCertificateAndOpensWithTheGeneratedPairingCode() throws {
		let options = try self.options([])
		let created = try ClientAuthDelivery.deliver(self.issued(), output: nil, options: options, force: false, address: "tcps://192.168.1.5:5102")
		let icloud = try XCTUnwrap(created.icloud)
		let code = try XCTUnwrap(icloud.pairingCode)
		let data = try Data(contentsOf: URL(fileURLWithPath: icloud.bundle))
		let bundle = try ClientAuthBundle.decode(data)

		XCTAssertNil(created.files)
		XCTAssertEqual(icloud.location, .custom)
		XCTAssertTrue(icloud.encrypted)
		XCTAssertTrue(icloud.bundle.hasSuffix("/cloud/phone-abcd.cakerauth"))
		XCTAssertEqual(bundle.name, "phone")
		XCTAssertEqual(bundle.expiresAt, Date(timeIntervalSince1970: 1_900_000_000))
		XCTAssertEqual(bundle.service?.host, "192.168.1.5")
		XCTAssertEqual(bundle.service?.port, 5102)
		XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("SECRETKEYBYTES"))
		XCTAssertEqual(try bundle.open(code: code).clientKeyPEM, self.issued().privateKeyPEM)
		XCTAssertThrowsError(try bundle.open(code: "0000-0000-0000"))
	}

	func testOwnPassphraseIsNotEchoedAndNoEncryptionIsClear() throws {
		let own = try ClientAuthDelivery.deliver(self.issued("own"), output: nil, options: self.options(["--passphrase", "correct horse"]), force: false)

		XCTAssertTrue(try XCTUnwrap(own.icloud).encrypted)
		XCTAssertNil(try XCTUnwrap(own.icloud).pairingCode)
		XCTAssertEqual(try ClientAuthBundle.decode(Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(own.icloud).bundle))).open(code: "correct horse").clientCertificatePEM, self.issued().certificatePEM)

		let clear = try ClientAuthDelivery.deliver(self.issued("clear"), output: nil, options: self.options(["--no-encryption"]), force: false)
		let bundle = try ClientAuthBundle.decode(Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(clear.icloud).bundle)))

		XCTAssertFalse(try XCTUnwrap(clear.icloud).encrypted)
		XCTAssertNil(bundle.encryption)
		XCTAssertEqual(try bundle.open(code: nil).clientKeyPEM, self.issued().privateKeyPEM)
	}

	func testCertificateFileIsWrittenAlongsideTheICloudBundle() throws {
		let output = self.directory.appending(path: "pem")
		let options = try self.options([])

		// The current directory by default, iCloud or not.
		XCTAssertNotNil(ClientAuthDelivery.outputDirectory(nil, options: options))

		let created = try ClientAuthDelivery.deliver(self.issued(), output: output, options: options, force: false)

		XCTAssertNotNil(created.files)
		XCTAssertTrue(FileManager.default.fileExists(atPath: output.appending(path: "phone.cakercert").path(percentEncoded: false)))
		XCTAssertNotNil(created.icloud)
	}

	func testReissuingTheNameWritesAnotherBundleInsteadOfReplacing() throws {
		let options = try self.options([])
		let first = try ClientAuthDelivery.deliver(self.issuedBy("AAAA", fingerprint: "aaaa1111"), output: nil, options: options, force: false)
		let second = try ClientAuthDelivery.deliver(self.issuedBy("AAAA", fingerprint: "aaaa3333"), output: nil, options: options, force: false)

		XCTAssertNotEqual(first.icloud?.bundle, second.icloud?.bundle)
		XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(first.icloud?.bundle)))
		XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(second.icloud?.bundle)))
	}

	func testBundleIsRemovedWhenThePEMFilesCannotBeWritten() throws {
		let blocker = self.directory.appending(path: "blocker")

		try Data("file".utf8).write(to: blocker)

		let options = try self.options([])

		XCTAssertThrowsError(try ClientAuthDelivery.deliver(self.issued(), output: blocker.appending(path: "sub"), options: options, force: false))
		XCTAssertFalse(ICloudAuthLocation.hasBundle(name: "phone", override: options.icloudDirectory))
	}

	func testDeleteRemovesTheBundleAndListMarksIt() throws {
		let options = try self.options([])
		let record = self.issued().record

		_ = try ClientAuthDelivery.deliver(self.issued(), output: nil, options: options, force: false)

		XCTAssertTrue(ICloudAuthLocation.hasBundle(name: "phone", override: options.icloudDirectory))
		XCTAssertFalse(ICloudAuthLocation.hasBundle(name: "tablet", override: options.icloudDirectory))
		XCTAssertTrue(record.row(iCloudBundle: true).status.contains("iCloud"))
		XCTAssertFalse(record.row().status.contains("iCloud"))

		let removed = ICloudAuthLocation.removeBundle(name: "phone", override: options.icloudDirectory)

		XCTAssertEqual(removed?.lastPathComponent, "phone-abcd.cakerauth")
		XCTAssertFalse(ICloudAuthLocation.hasBundle(name: "phone", override: options.icloudDirectory))
		XCTAssertNil(ICloudAuthLocation.removeBundle(name: "phone", override: options.icloudDirectory))
		XCTAssertNil(ICloudAuthLocation.removeBundle(name: "../phone", override: options.icloudDirectory))
	}

	func testTheEnvironmentChoosesTheDirectoryWhenNoFlagIsGiven() throws {
		let target = self.directory.appending(path: "from-env").path(percentEncoded: false)

		setenv(ICloudAuthLocation.environmentOverride, target, 1)
		defer { unsetenv(ICloudAuthLocation.environmentOverride) }

		let location = try ICloudAuthLocation.resolve()

		XCTAssertEqual(location.kind, .custom)
		XCTAssertEqual(location.directory.path(percentEncoded: false).replacingOccurrences(of: "/private", with: ""), target.replacingOccurrences(of: "/private", with: ""))
	}

	func testServiceHint() {
		let local = ProcessInfo.processInfo.hostName

		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: "tcps://mac.local:6000", caCertificatePEM: "").host, "mac.local")
		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: "tcps://mac.local:6000", caCertificatePEM: "").port, 6000)
		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: "tcps://mac.local", caCertificatePEM: "").port, Caked.defaultServicePort)
		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: "tcp://127.0.0.1:5105", caCertificatePEM: "").host, local)
		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: "tcp://127.0.0.1:5105", caCertificatePEM: "").port, 5105)
		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: "unix:///tmp/caked.sock", caCertificatePEM: "").host, local)
		XCTAssertEqual(ClientAuthDelivery.serviceHint(address: nil, caCertificatePEM: "").host, local)
		XCTAssertNil(ClientAuthDelivery.serviceHint(address: nil, caCertificatePEM: "not a certificate").caFingerprint)
	}

	func testOptionsRefuseWhatDoesNotFit() throws {
		XCTAssertNoThrow(try ClientAuthDeliveryOptions.parse([]))
		XCTAssertNoThrow(try ClientAuthDeliveryOptions.parse(["--no-icloud"]))
		XCTAssertNoThrow(try ClientAuthDeliveryOptions.parse(["--passphrase", "long enough"]))
		XCTAssertNoThrow(try ClientAuthDeliveryOptions.parse(["--icloud-dir", "/tmp/x"]))
		XCTAssertThrowsError(try ClientAuthDeliveryOptions.parse(["--passphrase", "short"]))
		XCTAssertThrowsError(try ClientAuthDeliveryOptions.parse(["--no-encryption", "--passphrase", "long enough"]))
		XCTAssertThrowsError(try ClientAuthDeliveryOptions.parse(["--no-icloud", "--passphrase", "long enough"]))
		XCTAssertThrowsError(try ClientAuthDeliveryOptions.parse(["--no-icloud", "--no-encryption"]))
		XCTAssertThrowsError(try ClientAuthDeliveryOptions.parse(["--no-icloud", "--icloud-dir", "/tmp/x"]))
		XCTAssertThrowsError(try ClientAuthDeliveryOptions.parse(["--icloud"]))
	}

	func testICloudIsTheDefaultWhenAvailableAndOptOutWins() throws {
		let plain = try ClientAuthDeliveryOptions.parse([])

		XCTAssertTrue(plain.delivers(iCloudAvailable: true))
		XCTAssertFalse(plain.delivers(iCloudAvailable: false))

		let optOut = try ClientAuthDeliveryOptions.parse(["--no-icloud"])

		XCTAssertFalse(optOut.delivers(iCloudAvailable: true))
		XCTAssertFalse(optOut.delivers(iCloudAvailable: false))

		// Asking for an iCloud bundle is never replaced by PEM files, even when iCloud looks unavailable.
		for arguments in [["--icloud-dir", "/tmp/x"], ["--passphrase", "long enough"], ["--no-encryption"]] {
			XCTAssertTrue(try ClientAuthDeliveryOptions.parse(arguments).delivers(iCloudAvailable: false), "\(arguments)")
		}
	}

	func testDefaultNameIsCakerDashServiceHost() {
		XCTAssertEqual(ClientAuthDelivery.defaultName(address: "tcps://sandbox.example.com:5101"), "Caker-sandbox")
		XCTAssertEqual(ClientAuthDelivery.defaultName(address: "tcp://192.168.1.20:5101"), "Caker-192.168.1.20")
		XCTAssertEqual(ClientAuthDelivery.defaultName(address: "tcp://sandbox:5101", existing: ["Caker-sandbox", "Caker-sandbox-2"]), "Caker-sandbox-3")
		XCTAssertNoThrow(try ClientCertificateStore.validate(name: ClientAuthDelivery.defaultName()))
	}

	func testNoICloudWritesOnlyTheCertificateFileInTheOutputDirectory() throws {
		let output = self.directory.appending(path: "pem")
		let options = try ClientAuthDeliveryOptions.parse(["--no-icloud"])

		XCTAssertEqual(ClientAuthDelivery.outputDirectory(nil, options: options)?.lastPathComponent, FileManager.default.currentDirectoryPath.components(separatedBy: "/").last)

		let created = try ClientAuthDelivery.deliver(self.issued(), output: output, options: options, force: false)

		XCTAssertNil(created.icloud)
		XCTAssertNotNil(created.files)
		XCTAssertTrue(FileManager.default.fileExists(atPath: output.appending(path: "phone.cakercert").path(percentEncoded: false)))
	}

	func testAvailabilityProbeCreatesNothing() throws {
		let missing = self.directory.appending(path: "not-yet").path(percentEncoded: false)

		XCTAssertTrue(ICloudAuthLocation.isAvailable(override: missing))
		XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
		XCTAssertFalse(ICloudAuthLocation.hasBundle(name: "phone", override: missing))
		XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
	}

	func testOutputText() throws {
		let created = try ClientAuthDelivery.deliver(self.issued(), output: nil, options: self.options([]), force: false)
		let text = Format.text.render(created)
		let code = try XCTUnwrap(created.icloud?.pairingCode)

		XCTAssertTrue(text.contains("Pairing code: \(code)"))
		XCTAssertTrue(text.contains("phone-abcd.cakerauth"))
		XCTAssertFalse(text.contains("SECRETKEYBYTES"))
		XCTAssertTrue(Format.json.render(created).contains(code))

		let clear = try ClientAuthDelivery.deliver(self.issued("clear"), output: nil, options: self.options(["--no-encryption"]), force: false)

		XCTAssertTrue(Format.text.render(clear).contains("not encrypted"))
		XCTAssertTrue(Format.text.render(deleted: self.issued().record, removedBundle: URL(fileURLWithPath: "/tmp/phone.cakerauth")).contains("/tmp/phone.cakerauth"))
	}
}

/// Two services issuing a certificate with the same name share the iCloud folder.
extension ClientAuthDeliveryTests {
	private func issuedBy(_ ca: String, fingerprint: String, name: String = "local") -> IssuedClientCertificate {
		IssuedClientCertificate(
			record: ClientCertificateRecord(name: name, fingerprint: fingerprint, serial: "01", createdAt: Date(timeIntervalSince1970: 1_800_000_000), expiresAt: Date(timeIntervalSince1970: 1_900_000_000)),
			certificatePEM: "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n",
			privateKeyPEM: "-----BEGIN PRIVATE KEY-----\nKEY\n-----END PRIVATE KEY-----\n",
			caCertificatePEM: "-----BEGIN CERTIFICATE-----\n\(ca)\n-----END CERTIFICATE-----\n")
	}

	func testBundleNameHoldsTheCertificateFingerprint() throws {
		let options = try self.options([])
		let first = try ClientAuthDelivery.deliver(self.issuedBy("AAAA", fingerprint: "aaaa1111"), output: nil, options: options, force: false)
		let second = try ClientAuthDelivery.deliver(self.issuedBy("BBBB", fingerprint: "bbbb2222"), output: nil, options: options, force: true)

		XCTAssertEqual(URL(fileURLWithPath: try XCTUnwrap(first.icloud?.bundle)).lastPathComponent, "local-aaaa1111.cakerauth")
		XCTAssertEqual(URL(fileURLWithPath: try XCTUnwrap(second.icloud?.bundle)).lastPathComponent, "local-bbbb2222.cakerauth")
	}

	func testDeleteRemovesOnlyTheBundleOfThatServicesCertificate() throws {
		let options = try self.options([])
		let first = try ClientAuthDelivery.deliver(self.issuedBy("AAAA", fingerprint: "aaaa1111"), output: nil, options: options, force: false)
		let second = try ClientAuthDelivery.deliver(self.issuedBy("BBBB", fingerprint: "bbbb2222"), output: nil, options: options, force: false)
		let override = options.icloudDirectory

		XCTAssertTrue(ICloudAuthLocation.hasBundle(name: "local", fingerprint: "aaaa1111", override: override))
		XCTAssertTrue(ICloudAuthLocation.hasBundle(name: "local", fingerprint: "bbbb2222", override: override))
		XCTAssertFalse(ICloudAuthLocation.hasBundle(name: "local", fingerprint: "cccc3333", override: override))

		let removed = ICloudAuthLocation.removeBundle(name: "local", fingerprint: "bbbb2222", override: override)

		XCTAssertEqual(removed?.path(percentEncoded: false), second.icloud?.bundle)
		XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(first.icloud?.bundle)))
		XCTAssertFalse(ICloudAuthLocation.hasBundle(name: "local", fingerprint: "bbbb2222", override: override))
	}

	func testBundleWithoutFingerprintIsStillFoundByName() throws {
		let options = try self.options([])
		let location = try ICloudAuthLocation.resolve(override: options.icloudDirectory)
		let legacy = try ClientAuthBundle.seal(.init(caCertificatePEM: "ca", clientCertificatePEM: "c", clientKeyPEM: "k"), name: "old", code: nil)

		try legacy.encoded().write(to: location.bundleURL(name: "old"))

		XCTAssertTrue(ICloudAuthLocation.hasBundle(name: "old", fingerprint: "anything", override: options.icloudDirectory))
		XCTAssertNotNil(ICloudAuthLocation.removeBundle(name: "old", fingerprint: "anything", override: options.icloudDirectory))
	}
}

/// iCloud key-value storage, as a dictionary.
private final class MemoryKeyValueStorage: ClientAuthKeyValueStorage {
	var values: [String: Any] = [:]
	var dictionaryRepresentation: [String: Any] { self.values }

	func set(_ data: Data?, forKey key: String) { self.values[key] = data }
	func removeObject(forKey key: String) { self.values[key] = nil }
	var synchronizes = true
	func synchronize() -> Bool { self.synchronizes }
}

/// The copy of the bundle in iCloud key-value storage, where an Apple TV finds it.
extension ClientAuthDeliveryTests {
	func testEncryptedBundleAlsoGoesToKeyValueStorageUntilTheCertificateIsDeleted() throws {
		let storage = MemoryKeyValueStorage()
		let options = try self.options([])
		let created = try ClientAuthDelivery.deliver(self.issued(), output: nil, options: options, force: false, keyValueStorage: { _ in storage })
		let icloud = try XCTUnwrap(created.icloud)

		XCTAssertTrue(icloud.appleTV)
		XCTAssertEqual(storage.values.keys.sorted(), ["cakerauth.abcd"])
		XCTAssertEqual(storage.values["cakerauth.abcd"] as? Data, try Data(contentsOf: URL(fileURLWithPath: icloud.bundle)))
		XCTAssertTrue(Format.text.render(created).contains("Apple TV"))

		ICloudAuthLocation.removeBundle(name: "phone", fingerprint: "ab:cd", override: options.icloudDirectory, keyValueStorage: { _ in storage })

		XCTAssertEqual(storage.values.keys.sorted(), ["cakerauth-removed.abcd"])
		XCTAssertFalse(FileManager.default.fileExists(atPath: icloud.bundle))
	}

	func testUnencryptedBundleGoesToKeyValueStorageToo() throws {
		let storage = MemoryKeyValueStorage()
		let created = try ClientAuthDelivery.deliver(self.issued(), output: nil, options: self.options(["--no-encryption"]), force: false, keyValueStorage: { _ in storage })
		let icloud = try XCTUnwrap(created.icloud)

		XCTAssertTrue(icloud.appleTV)
		XCTAssertFalse(icloud.encrypted)
		XCTAssertEqual(storage.values["cakerauth.abcd"] as? Data, try Data(contentsOf: URL(fileURLWithPath: icloud.bundle)))
		XCTAssertTrue(Format.text.render(created).contains("Apple TV"))
	}

	func testExpiredCopiesAreDroppedWhenAnotherIsStored() throws {
		let storage = MemoryKeyValueStorage()
		let contents = ClientAuthBundle.Contents(caCertificatePEM: "ca", clientCertificatePEM: "c", clientKeyPEM: "k")
		let old = try ClientAuthBundle.seal(contents, name: "old", expiresAt: Date(timeIntervalSince1970: 1_000), certificateFingerprint: "aaaa", code: "long enough", iterations: 1_000)
		let new = try ClientAuthBundle.seal(contents, name: "new", certificateFingerprint: "bbbb", code: "long enough", iterations: 1_000)

		XCTAssertTrue(ClientAuthKeyValue.save(old, to: storage, now: Date(timeIntervalSince1970: 0)))
		XCTAssertTrue(ClientAuthKeyValue.save(new, to: storage))
		XCTAssertEqual(storage.values.keys.sorted(), ["cakerauth.bbbb"])
	}

	func testKeyValueCopyIsRemovedWhenThePEMFilesCannotBeWritten() throws {
		let storage = MemoryKeyValueStorage()
		let blocker = self.directory.appending(path: "blocker")

		try Data("file".utf8).write(to: blocker)

		let options = try self.options([])

		XCTAssertThrowsError(try ClientAuthDelivery.deliver(self.issued(), output: blocker.appending(path: "sub"), options: options, force: false, keyValueStorage: { _ in storage }))
		XCTAssertTrue(ClientAuthKeyValue.entries(in: storage).isEmpty)
	}

	func testAStorageThatFailsToSynchronizeKeepsNothing() throws {
		let storage = MemoryKeyValueStorage()

		storage.synchronizes = false

		let created = try ClientAuthDelivery.deliver(self.issued(), output: nil, options: self.options([]), force: false, keyValueStorage: { _ in storage })

		XCTAssertFalse(try XCTUnwrap(created.icloud).appleTV)
		XCTAssertTrue(storage.values.isEmpty)
	}

	func testARemovedCopyIsNotStoredAgain() throws {
		let storage = MemoryKeyValueStorage()
		let contents = ClientAuthBundle.Contents(caCertificatePEM: "ca", clientCertificatePEM: "c", clientKeyPEM: "k")
		let bundle = try ClientAuthBundle.seal(contents, name: "tv", expiresAt: Date(timeIntervalSince1970: 2_000), certificateFingerprint: "cccc", code: "long enough", iterations: 1_000)
		let before = Date(timeIntervalSince1970: 1_000)

		XCTAssertTrue(ClientAuthKeyValue.save(bundle, to: storage, now: before))
		ClientAuthKeyValue.remove(certificateFingerprint: "cccc", from: storage, now: before)
		XCTAssertFalse(ClientAuthKeyValue.save(bundle, to: storage, now: before))

		// Put back by a device that hadn't heard of the removal: hidden at once, dropped by the next pruning.
		storage.set(try bundle.encoded(), forKey: "cakerauth.cccc")
		XCTAssertTrue(ClientAuthKeyValue.entries(in: storage).isEmpty)
		ClientAuthKeyValue.prune(storage, now: before)
		XCTAssertEqual(storage.values.keys.sorted(), ["cakerauth-removed.cccc"])

		// The mark goes once the certificate has expired.
		ClientAuthKeyValue.prune(storage, now: Date(timeIntervalSince1970: 3_000))
		XCTAssertTrue(storage.values.isEmpty)
	}

	func testAChosenDirectoryOrAnUnsignedProcessHasNoKeyValueStorage() {
		XCTAssertNil(ICloudKeyValue.storage(override: self.directory.path(percentEncoded: false)))
		// The test runner isn't signed with the entitlement.
		XCTAssertNil(ICloudKeyValue.storage(override: nil))
	}
}
