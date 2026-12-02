import Foundation
import XCTest

@testable import GRPCLib

/// `ClientAuthBundle` is compiled into `GRPCLib` (what `caked auth create --icloud` writes) and, through a symbolic link, into the
/// iOS app's kit (what it reads). The full set of checks is in the kit's tests; this one proves the same file works here, and that
/// what the Mac writes is what the codec reads back.
final class ClientAuthBundleTests: XCTestCase {
	private let contents = ClientAuthBundle.Contents(caCertificatePEM: "ca", clientCertificatePEM: "certificate", clientKeyPEM: "key")

	func testEncryptedFileRoundTrip() throws {
		let code = ClientAuthBundle.generatePairingCode()
		let bundle = try ClientAuthBundle.seal(contents, name: "my-auth", expiresAt: Date().addingTimeInterval(86400), service: .init(host: "mac.local", port: 5101), code: code, iterations: 1_000)
		let file = try ClientAuthBundle.decode(bundle.encoded())

		XCTAssertEqual(file.fileName, "my-auth.cakerauth")
		XCTAssertEqual(try file.open(code: code.lowercased()), contents)
		XCTAssertThrowsError(try file.open(code: "0000-0000-0000")) { XCTAssertEqual($0 as? ClientAuthBundle.BundleError, .wrongCodeOrModified) }
		XCTAssertThrowsError(try file.open(code: nil)) { XCTAssertEqual($0 as? ClientAuthBundle.BundleError, .codeRequired) }
	}

	func testPlainFileRoundTrip() throws {
		let bundle = try ClientAuthBundle.seal(contents, name: "plain", code: nil)

		XCTAssertNil(bundle.encryption)
		XCTAssertEqual(try ClientAuthBundle.decode(bundle.encoded()).open(code: nil), contents)
	}
}
