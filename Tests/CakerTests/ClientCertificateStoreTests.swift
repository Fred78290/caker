import CakeAgentLib
import Foundation
import GRPCLib
import NIOSSL
import Synchronization
import X509
import XCTest

@testable import CakedLib

/// Covers `ClientCertificateStore` (the `auth create/list/delete` registry) and `ClientCertificateVerifier`
/// (the TLS check caked's gRPC service runs on a client certificate). Everything runs on temporary
/// certificate directories; no service is started.
final class ClientCertificateStoreTests: XCTestCase {
	// Generating the RSA CA is slow, so one CA (and a foreign one) is shared by every test.
	nonisolated(unsafe) private static var caHome: URL!
	nonisolated(unsafe) private static var foreignHome: URL!

	private var certificates: CertificatesLocation!
	private var store: ClientCertificateStore!

	override class func setUp() {
		super.setUp()

		let root = FileManager.default.temporaryDirectory.appending(path: "ClientCertificateStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)

		Self.caHome = root.appending(path: "ca", directoryHint: .isDirectory)
		Self.foreignHome = root.appending(path: "foreign", directoryHint: .isDirectory)

		_ = try! CertificatesLocation(certHome: Self.caHome).createCertificats(subject: "Test")
		_ = try! CertificatesLocation(certHome: Self.foreignHome).createCertificats(subject: "Foreign")
	}

	override class func tearDown() {
		try? FileManager.default.removeItem(at: Self.caHome.deletingLastPathComponent())
		super.tearDown()
	}

	override func setUpWithError() throws {
		self.certificates = CertificatesLocation(certHome: Self.caHome)
		self.store = ClientCertificateStore(certificates: self.certificates)

		try? FileManager.default.removeItem(at: self.certificates.clientsRegistryURL)
	}

	private func der(_ pem: String) throws -> [UInt8] {
		try NIOSSLCertificate(bytes: Array(pem.utf8), format: .pem).toDERBytes()
	}

	private func der(file: URL) throws -> [UInt8] {
		try self.der(String(contentsOf: file, encoding: .utf8))
	}

	private func temporaryDirectory() -> URL {
		let url = FileManager.default.temporaryDirectory.appending(path: "ClientCertificateOutput-\(UUID().uuidString)", directoryHint: .isDirectory)

		self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }

		return url
	}

	// MARK: - Store

	func testCreateListDelete() throws {
		let issued = try self.store.create(name: "laptop", days: 30)

		XCTAssertEqual(issued.record.name, "laptop")
		XCTAssertEqual(issued.record.fingerprint, try ClientCertificateStore.fingerprint(pem: issued.certificatePEM))
		XCTAssertEqual(issued.record.expiresAt.timeIntervalSince(issued.record.createdAt), 30 * 86400, accuracy: 1)
		XCTAssertTrue(issued.privateKeyPEM.contains("PRIVATE KEY"))
		XCTAssertEqual(issued.caCertificatePEM, try String(contentsOf: self.certificates.caCertURL, encoding: .utf8))

		let certificate = try Certificate(pemEncoded: issued.certificatePEM)

		XCTAssertEqual(certificate.issuer, try Certificate(pemEncoded: issued.caCertificatePEM).subject)
		XCTAssertEqual(try certificate.extensions.extendedKeyUsage, try ExtendedKeyUsage([.clientAuth]))
		XCTAssertEqual(try certificate.extensions.basicConstraints, .notCertificateAuthority)

		XCTAssertEqual(try self.store.list(), [issued.record])
		XCTAssertFalse(try String(contentsOf: self.certificates.clientsRegistryURL, encoding: .utf8).contains("PRIVATE KEY"), "the private key must not be stored")

		XCTAssertEqual(try self.store.delete("laptop"), issued.record)
		XCTAssertEqual(try self.store.list(), [])
	}

	func testDeleteByFingerprintAndUnknownName() throws {
		let issued = try self.store.create(name: "ci", days: 1)

		XCTAssertThrowsError(try self.store.delete("nope"))
		XCTAssertEqual(try self.store.delete(issued.record.fingerprint.uppercased()), issued.record)
	}

	func testDuplicateNameIsRefused() throws {
		_ = try self.store.create(name: "phone", days: 1)

		XCTAssertThrowsError(try self.store.create(name: "phone", days: 1))
		XCTAssertEqual(try self.store.list().count, 1)
	}

	func testNameAndDaysValidation() {
		for name in ["", ".hidden", "-flag", "a/b", "with space", "é", String(repeating: "a", count: 65)] {
			XCTAssertThrowsError(try ClientCertificateStore.validate(name: name), name)
		}

		for name in ["a", "my-laptop_1.home", String(repeating: "a", count: 64)] {
			XCTAssertNoThrow(try ClientCertificateStore.validate(name: name), name)
		}

		XCTAssertThrowsError(try ClientCertificateStore.validate(days: 0))
		XCTAssertThrowsError(try ClientCertificateStore.validate(days: ClientCertificateStore.maximumValidityDays + 1))
		XCTAssertNoThrow(try ClientCertificateStore.validate(days: 1))
	}

	func testCertificateCannotOutliveTheCA() throws {
		// The test CA is valid ten years from its creation, so ten years from now is past its end.
		XCTAssertThrowsError(try self.store.create(name: "forever", days: ClientCertificateStore.maximumValidityDays))
		XCTAssertEqual(try self.store.list(), [])
	}

	func testRegeneratingTheCAForgetsIssuedCertificates() throws {
		let home = self.temporaryDirectory()
		let certificates = try CertificatesLocation(certHome: home).createCertificats(subject: "Regen")
		let store = ClientCertificateStore(certificates: certificates)

		_ = try store.create(name: "old", days: 1)
		_ = try certificates.createCertificats(subject: "Regen", true)

		XCTAssertEqual(try store.list(), [])
	}

	func testReservedAndCollidingNames() throws {
		for name in ["ca", "CA", "Ca"] {
			XCTAssertThrowsError(try ClientCertificateStore.validate(name: name), name)
			XCTAssertThrowsError(try self.store.create(name: name, days: 1), name)
		}

		XCTAssertNoThrow(try ClientCertificateStore.validate(name: "ca2"))
		XCTAssertNoThrow(try ClientCertificateStore.validate(name: "laptop"))
		XCTAssertThrowsError(try IssuedClientCertificate.checkCanWrite(name: "ca", to: self.temporaryDirectory(), force: true))

		// Names that differ by case would share files on a case-insensitive volume.
		_ = try self.store.create(name: "Laptop", days: 1)

		XCTAssertThrowsError(try self.store.create(name: "laptop", days: 1))
		XCTAssertEqual(try self.store.list().map(\.name), ["Laptop"])
	}

	func testWriteRefusesANameTheServiceMadeUp() throws {
		let issued = try self.store.create(name: "real", days: 1)

		for name in ["ca", "../escape", "a/b", ""] {
			let forged = IssuedClientCertificate(
				record: ClientCertificateRecord(name: name, fingerprint: "00", serial: "01", createdAt: Date(), expiresAt: Date()),
				certificatePEM: issued.certificatePEM, privateKeyPEM: issued.privateKeyPEM, caCertificatePEM: issued.caCertificatePEM)
			let directory = self.temporaryDirectory()

			XCTAssertThrowsError(try forged.write(to: directory, force: true), name)
			XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)), "nothing is written for '\(name)'")
		}
	}

	func testShellQuotedUsageLine() {
		XCTAssertEqual(Format.shellQuoted("/tmp/out/laptop.pem"), "/tmp/out/laptop.pem")
		XCTAssertEqual(Format.shellQuoted("/tmp/my certs/laptop.pem"), "'/tmp/my certs/laptop.pem'")
		XCTAssertEqual(Format.shellQuoted("/tmp/it's/a.pem"), "'/tmp/it'\\''s/a.pem'")
		XCTAssertEqual(Format.shellQuoted("$(id)"), "'$(id)'")
		XCTAssertEqual(Format.shellQuoted(""), "''")

		let files = IssuedClientCertificate.Files(name: "x", fingerprint: "ff", expires: "soon", combined: "/a b/x.cakercert")
		let text = Format.text.render(files)

		XCTAssertTrue(text.contains("--cakercert '/a b/x.cakercert'"), text)
		XCTAssertFalse(text.contains("--ca-cert"), text)
		XCTAssertTrue(Format.json.render(files).contains("\"/a b/x.cakercert\""), "JSON keeps the plain path")
	}

	// MARK: - Cache invalidation

	func testAnotherProcessDeletionIsSeenEvenWhenTheModificationDateIsUnchanged() throws {
		let reader = ClientCertificateStore(certificates: self.certificates)
		let issued = try self.store.create(name: "cached", days: 10)
		let registryPath = self.certificates.clientsRegistryURL.path(percentEncoded: false)

		// A whole-second date, as a coarse file system clock gives.
		let seen = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))

		try FileManager.default.setAttributes([.modificationDate: seen], ofItemAtPath: registryPath)

		XCTAssertTrue(reader.isAuthorized(fingerprint: issued.record.fingerprint), "now cached by `reader`")

		// Another store (another process) deletes it, and the file system gives the new file the date
		// `reader` already saw: a date-only check would keep the deleted record.
		try ClientCertificateStore(certificates: self.certificates).delete("cached")
		try FileManager.default.setAttributes([.modificationDate: seen], ofItemAtPath: registryPath)

		XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: registryPath)[.modificationDate] as? Date, seen)
		XCTAssertFalse(reader.isAuthorized(fingerprint: issued.record.fingerprint))
	}

	// MARK: - CA identity and locking

	func testOwnCAIsRecognizedByContentNotByPath() throws {
		let directory = self.temporaryDirectory()

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		let copy = directory.appending(path: "copy-of-ca.pem")

		try FileManager.default.copyItem(at: self.certificates.caCertURL, to: copy)

		XCTAssertTrue(ServiceHandler.isOwnCA(caCert: self.certificates.caCertURL.path(percentEncoded: false), certificates: self.certificates))
		XCTAssertTrue(ServiceHandler.isOwnCA(caCert: copy.path(percentEncoded: false), certificates: self.certificates), "a byte-identical copy is still caked's CA")
		XCTAssertFalse(ServiceHandler.isOwnCA(caCert: CertificatesLocation(certHome: Self.foreignHome).caCertURL.path(percentEncoded: false), certificates: self.certificates))
		XCTAssertFalse(ServiceHandler.isOwnCA(caCert: directory.appending(path: "missing.pem").path(percentEncoded: false), certificates: self.certificates))
	}

	func testCARegenerationWaitsForTheClientsLock() throws {
		let home = self.temporaryDirectory()
		let certificates = try CertificatesLocation(certHome: home).createCertificats(subject: "Locked")
		let before = try Data(contentsOf: certificates.caCertURL)
		let finished = expectation(description: "regenerated")
		let held = DispatchSemaphore(value: 0)
		let release = DispatchSemaphore(value: 0)

		let workerError = Mutex<Error?>(nil)

		// Someone is issuing (holding the lock) with the current CA.
		DispatchQueue.global().async {
			do {
				try certificates.withClientsLock {
					held.signal()
					release.wait()
				}
			} catch {
				workerError.withLock { $0 = error }
				held.signal()
			}
		}

		// A bounded wait: the test must fail, not hang, if the worker can't take the lock.
		guard held.wait(timeout: .now() + 30) == .success else {
			return XCTFail("the first worker never acquired the clients lock")
		}

		if let error = workerError.withLock({ $0 }) {
			release.signal()
			return XCTFail("the first worker failed to take the clients lock: \(error)")
		}

		DispatchQueue.global().async {
			_ = try? certificates.createCertificats(subject: "Locked", true)
			finished.fulfill()
		}

		Thread.sleep(forTimeInterval: 1)
		XCTAssertEqual(try Data(contentsOf: certificates.caCertURL), before, "the CA is not replaced while the lock is held")

		release.signal()
		wait(for: [finished], timeout: 60)

		XCTAssertNotEqual(try Data(contentsOf: certificates.caCertURL), before)
	}

	func testConcurrentFirstCallersKeepOneLockFile() throws {
		let certificates = CertificatesLocation(certHome: self.temporaryDirectory())
		let inodes = Mutex<Set<UInt64>>([])
		let failures = Mutex<[Error]>([])

		DispatchQueue.concurrentPerform(iterations: 16) { _ in
			do {
				try certificates.withClientsLock {
					let attributes = try FileManager.default.attributesOfItem(atPath: certificates.clientsLockURL.path(percentEncoded: false))

					inodes.withLock { _ = $0.insert((attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0) }
				}
			} catch {
				failures.withLock { $0.append(error) }
			}
		}

		XCTAssertTrue(failures.withLock { $0 }.isEmpty)
		XCTAssertEqual(inodes.withLock { $0 }.count, 1, "every caller locks the same lock file")
	}

	// MARK: - Verifier

	func testVerifierAcceptsIssuedAndOwnClientCertificates() throws {
		let verifier = try ClientCertificateVerifier(store: self.store)
		let issued = try self.store.create(name: "remote", days: 10)

		XCTAssertTrue(verifier.verify(chain: [try self.der(issued.certificatePEM)]))
		XCTAssertTrue(verifier.verify(chain: [try self.der(file: self.certificates.clientCertURL)]), "caked's own client certificate keeps working")
	}

	func testVerifierRefusesDeletedCertificate() throws {
		let verifier = try ClientCertificateVerifier(store: self.store)
		let issued = try self.store.create(name: "revoked", days: 10)
		let chain = [try self.der(issued.certificatePEM)]

		XCTAssertTrue(verifier.verify(chain: chain))

		// Deleted by another store instance, like `caked auth delete` while the service runs.
		try ClientCertificateStore(certificates: self.certificates).delete("revoked")

		XCTAssertFalse(verifier.verify(chain: chain))
	}

	func testVerifierRefusesExpiredCertificate() throws {
		let verifier = try ClientCertificateVerifier(store: self.store)
		let issued = try self.store.create(name: "old", days: 1, now: Date().addingTimeInterval(-3 * 86400))

		XCTAssertFalse(verifier.verify(chain: [try self.der(issued.certificatePEM)]))
		XCTAssertFalse(self.store.isAuthorized(fingerprint: issued.record.fingerprint))
		XCTAssertTrue(self.store.isAuthorized(fingerprint: issued.record.fingerprint, at: Date().addingTimeInterval(-2.5 * 86400)), "registered and within its period")
	}

	func testVerifierRefusesServerAndForeignCertificates() throws {
		let verifier = try ClientCertificateVerifier(store: self.store)
		let foreign = CertificatesLocation(certHome: Self.foreignHome)
		let foreignIssued = try ClientCertificateStore(certificates: foreign).create(name: "foreign", days: 1)

		XCTAssertFalse(verifier.verify(chain: [try self.der(file: self.certificates.serverCertURL)]), "signed by the CA but not a client certificate caked issued")
		XCTAssertFalse(verifier.verify(chain: [try self.der(file: foreign.clientCertURL)]))
		XCTAssertFalse(verifier.verify(chain: [try self.der(foreignIssued.certificatePEM)]))
		XCTAssertFalse(verifier.verify(chain: []))
	}

	func testVerifierRefusesRegisteredFingerprintFromAnotherCA() throws {
		// A certificate whose fingerprint is somehow in the registry is still refused when another CA signed it.
		let foreign = CertificatesLocation(certHome: Self.foreignHome)
		let foreignIssued = try ClientCertificateStore(certificates: foreign).create(name: "copied", days: 1)
		let encoder = JSONEncoder()

		encoder.dateEncodingStrategy = .iso8601

		struct Registry: Encodable { let version = 1; let certificates: [ClientCertificateRecord] }

		try encoder.encode(Registry(certificates: [foreignIssued.record])).write(to: self.certificates.clientsRegistryURL)

		XCTAssertTrue(self.store.isAuthorized(fingerprint: foreignIssued.record.fingerprint))
		XCTAssertFalse(try ClientCertificateVerifier(store: self.store).verify(chain: [try self.der(foreignIssued.certificatePEM)]))
	}

	// MARK: - Files

	func testWriteFiles() throws {
		let directory = self.temporaryDirectory()
		let issued = try self.store.create(name: "files", days: 1)
		let files = try issued.write(to: directory, force: false)

		// `<name>.cakercert` holds the three in one PEM file, private like the key, and reads back as the same credentials.
		XCTAssertTrue(files.combined.hasSuffix("/files.cakercert"))
		XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: files.combined)[.posixPermissions] as? Int, 0o600)

		let credentials = try ClientCredentials.classify([String(contentsOfFile: files.combined, encoding: .utf8)])

		XCTAssertEqual(credentials.clientCertificatePEM?.trimmingCharacters(in: .whitespacesAndNewlines), issued.certificatePEM.trimmingCharacters(in: .whitespacesAndNewlines))
		XCTAssertEqual(credentials.clientKeyPEM?.trimmingCharacters(in: .whitespacesAndNewlines), issued.privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines))
		XCTAssertEqual(credentials.caCertificatePEM?.trimmingCharacters(in: .whitespacesAndNewlines), issued.caCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines))
		XCTAssertEqual(credentials.problems(), [])

		// Only that one file is written, and `cakectl --cakercert` splits it into files a NIOSSL client identity loads from.
		XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)), ["files.cakercert"])

		let split = try CombinedCredentialFiles(contentsOf: files.combined)

		XCTAssertNoThrow(try GRPCLibClientIdentity.load(cert: split.tlsCert, key: split.tlsKey))
		XCTAssertEqual(try String(contentsOfFile: split.caCert, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), issued.caCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines))
		XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: split.tlsKey)[.posixPermissions] as? Int, 0o600)
		XCTAssertThrowsError(try CombinedCredentialFiles(contentsOf: directory.appending(path: "missing.cakercert").path(percentEncoded: false)))

		XCTAssertThrowsError(try IssuedClientCertificate.checkCanWrite(name: "files", to: directory, force: false))
		XCTAssertNoThrow(try IssuedClientCertificate.checkCanWrite(name: "files", to: directory, force: true))
		XCTAssertThrowsError(try issued.write(to: directory, force: false))
		XCTAssertNoThrow(try issued.write(to: directory, force: true))

		// Another certificate can go in the same directory.
		let other = try self.store.create(name: "other", days: 1)

		XCTAssertNoThrow(try IssuedClientCertificate.checkCanWrite(name: "other", to: directory, force: false))
		XCTAssertNoThrow(try other.write(to: directory, force: false))
	}

	func testGrpcConversionRoundTrip() throws {
		let issued = try self.store.create(name: "wire", days: 2)
		let back = IssuedClientCertificate(issued.caked)

		XCTAssertEqual(back.record.name, issued.record.name)
		XCTAssertEqual(back.record.fingerprint, issued.record.fingerprint)
		XCTAssertEqual(back.record.serial, issued.record.serial)
		XCTAssertEqual(back.record.expiresAt.timeIntervalSince1970, issued.record.expiresAt.timeIntervalSince1970, accuracy: 1)
		XCTAssertEqual(back.certificatePEM, issued.certificatePEM)
		XCTAssertEqual(back.privateKeyPEM, issued.privateKeyPEM)
		XCTAssertEqual(back.caCertificatePEM, issued.caCertificatePEM)
	}
}

/// Loads a certificate and key the way `GRPCTLSConfiguration.makeClientConfiguration` does.
private enum GRPCLibClientIdentity {
	static func load(cert: String, key: String) throws {
		_ = try NIOSSLCertificate.fromPEMFile(cert)
		_ = try NIOSSLPrivateKey(file: key, format: .pem)
	}
}
