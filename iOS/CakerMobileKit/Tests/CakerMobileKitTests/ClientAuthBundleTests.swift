import Foundation
import Testing

@testable import CakerMobileKit

@Suite("Client auth bundle")
struct ClientAuthBundleTests {
	typealias F = CredentialFixtures

	static let contents = ClientAuthBundle.Contents(caCertificatePEM: F.caPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM)
	/// Few rounds: the rounds are part of the file, so what is checked is the same code path, only faster.
	static let fast = 1_000

	private func seal(code: String?, name: String = "phone", expiresAt: Date? = Date(timeIntervalSince1970: 2_000_000_000)) throws -> ClientAuthBundle {
		try ClientAuthBundle.seal(Self.contents, name: name, createdAt: Date(timeIntervalSince1970: 1_800_000_000), expiresAt: expiresAt, service: .init(host: "mac.local", port: 5101), code: code, iterations: Self.fast)
	}

	@Test("An encrypted bundle opens with its pairing code, typed any way")
	func roundTripWithPairingCode() throws {
		let code = ClientAuthBundle.generatePairingCode()
		let bundle = try seal(code: code)

		#expect(bundle.encryption?.kdf == "pbkdf2-sha256")
		#expect(try bundle.open(code: code) == Self.contents)
		#expect(try bundle.open(code: code.lowercased()) == Self.contents)
		#expect(try bundle.open(code: code.replacingOccurrences(of: "-", with: " ")) == Self.contents)
		#expect(try bundle.open(code: "  " + code + "\n") == Self.contents)
	}

	@Test("The private key is not readable in an encrypted bundle")
	func keyIsNotInTheFile() throws {
		let text = try String(decoding: seal(code: "4F7K-9QX2-M8TD").encoded(), as: UTF8.self)

		#expect(text.contains("PRIVATE KEY") == false)
		#expect(text.contains("MIGHAgEAMBMG") == false)
		#expect(text.contains("\"name\" : \"phone\""))
	}

	@Test("A pass phrase of your own works as typed")
	func customPassphrase() throws {
		let bundle = try seal(code: "correct horse battery staple")

		#expect(try bundle.open(code: "correct horse battery staple") == Self.contents)
		#expect(throws: ClientAuthBundle.BundleError.wrongCodeOrModified) { try bundle.open(code: "Correct horse battery staple") }
	}

	@Test("A wrong or missing code is refused")
	func wrongCode() throws {
		let bundle = try seal(code: "4F7K-9QX2-M8TD")

		#expect(throws: ClientAuthBundle.BundleError.wrongCodeOrModified) { try bundle.open(code: "4F7K-9QX2-M8TE") }
		#expect(throws: ClientAuthBundle.BundleError.codeRequired) { try bundle.open(code: nil) }
		#expect(throws: ClientAuthBundle.BundleError.codeRequired) { try bundle.open(code: "") }
	}

	@Test("A modified payload or header is detected, so an expiry can't be hidden")
	func tampering() throws {
		let code = "4F7K-9QX2-M8TD"
		let bundle = try seal(code: code)

		var payload = bundle
		payload.payload[payload.payload.startIndex + 3] ^= 0x01

		var name = bundle
		name.name = "admin"

		var expiry = bundle
		expiry.expiresAt = Date(timeIntervalSince1970: 4_000_000_000)

		var rounds = bundle
		rounds.encryption?.iterations += 1

		for changed in [payload, name, expiry, rounds] {
			#expect(throws: ClientAuthBundle.BundleError.wrongCodeOrModified) { try changed.open(code: code) }
		}
	}

	@Test("Without encryption the contents are only encoded")
	func noEncryption() throws {
		let bundle = try seal(code: nil)

		#expect(bundle.encryption == nil)
		#expect(try bundle.open(code: nil) == Self.contents)
		#expect(try bundle.open(code: "ignored") == Self.contents)
		#expect(String(decoding: try bundle.encoded(), as: UTF8.self).contains("encryption") == false)
	}

	@Test("The file round-trips, with whole-second dates")
	func fileRoundTrip() throws {
		let bundle = try ClientAuthBundle.seal(Self.contents, name: "phone", createdAt: Date(timeIntervalSince1970: 1_800_000_000.75), expiresAt: nil, code: "abc", iterations: Self.fast)
		let decoded = try ClientAuthBundle.decode(bundle.encoded())

		#expect(decoded == bundle)
		#expect(decoded.createdAt == Date(timeIntervalSince1970: 1_800_000_000))
		#expect(decoded.expiresAt == nil)
		#expect(try decoded.open(code: "abc") == Self.contents)
	}

	@Test("Anything that is not a bundle is malformed; a newer format says so")
	func unreadableFiles() throws {
		#expect(throws: ClientAuthBundle.BundleError.malformed) { try ClientAuthBundle.decode(Data("hello".utf8)) }
		#expect(throws: ClientAuthBundle.BundleError.malformed) { try ClientAuthBundle.decode(Data("{}".utf8)) }
		#expect(throws: ClientAuthBundle.BundleError.unsupportedVersion(2)) { try ClientAuthBundle.decode(Data(#"{"version": 2, "something": "new"}"#.utf8)) }

		var newer = try seal(code: nil)
		newer.version = 3

		#expect(throws: ClientAuthBundle.BundleError.unsupportedVersion(3)) { try newer.open(code: nil) }
	}

	@Test("A file can't ask for an absurd number of rounds")
	func hostileIterations() throws {
		var bundle = try seal(code: "abc")
		bundle.encryption?.iterations = 2_000_000_000

		#expect(throws: ClientAuthBundle.BundleError.unsupportedEncryption) { try bundle.open(code: "abc") }
		#expect(throws: ClientAuthBundle.BundleError.unsupportedEncryption) {
			try ClientAuthBundle.seal(Self.contents, name: "x", code: "abc", iterations: 10)
		}

		var other = try seal(code: "abc")
		other.encryption?.kdf = "scrypt"

		#expect(throws: ClientAuthBundle.BundleError.unsupportedEncryption) { try other.open(code: "abc") }
	}

	@Test("Generated pairing codes have the shape, normalize and differ")
	func pairingCodes() {
		let codes = (0..<50).map { _ in ClientAuthBundle.generatePairingCode() }

		#expect(Set(codes).count == 50)

		for code in codes {
			#expect(code.count == 14 && code.split(separator: "-").map(\.count) == [4, 4, 4])
			#expect(ClientAuthBundle.looksLikePairingCode(code))
			#expect(ClientAuthBundle.normalizedPairingCode(code) == code.replacingOccurrences(of: "-", with: ""))
			#expect(code.contains(where: { "ILOU".contains($0) }) == false)
		}

		#expect(ClientAuthBundle.normalizedPairingCode("4f7k 9qx2-m8td") == "4F7K9QX2M8TD")
		#expect(ClientAuthBundle.normalizedPairingCode("O1IL") == "0111")
		#expect(ClientAuthBundle.looksLikePairingCode("hello world") == false)
	}

	@Test("A pairing code typed with look-alike letters still opens the bundle")
	func lookAlikeLetters() throws {
		let bundle = try seal(code: "1111-0000-ABCD")

		#expect(try bundle.open(code: "ILIL-OOOO-abcd") == Self.contents)
	}

	@Test("The default number of rounds works too")
	func defaultRounds() throws {
		let bundle = try ClientAuthBundle.seal(Self.contents, name: "phone", code: "4F7K-9QX2-M8TD")

		#expect(bundle.encryption?.iterations == ClientAuthBundle.defaultIterations)
		#expect(try bundle.open(code: "4F7K-9QX2-M8TD") == Self.contents)
	}

	@Test("The file name is the certificate's name, made safe")
	func fileNames() throws {
		#expect(try seal(code: nil, name: "my-auth").fileName == "my-auth.cakerauth")
		#expect(try seal(code: nil, name: "../etc/passwd").fileName == ".._etc_passwd.cakerauth")
		#expect(try seal(code: nil, name: "").fileName == "client.cakerauth")
	}

	@Test("The CA fingerprint is the SHA-256 of its DER, as openssl prints it")
	func fingerprint() {
		#expect(ClientAuthBundle.fingerprint(ofCertificatePEM: F.caPEM) == "sha256:bc225cae67d5b0d14ac6a4feecf88c2b731e92217cc593d95aace48a904086b5")
		#expect(ClientAuthBundle.fingerprint(ofCertificatePEM: "nothing") == nil)
	}
}
