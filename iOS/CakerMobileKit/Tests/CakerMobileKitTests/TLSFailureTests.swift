import Foundation
import NIOSSL
import Testing

@testable import CakerMobileKit

@Suite("TLS failures")
struct TLSFailureTests {
	typealias F = CredentialFixtures

	private let secrets = ServerSecrets(caCertificatePEM: F.caPEM, clientCertificatePEM: F.phoneCertPEM, clientKeyPEM: F.phoneKeyPEM)

	private func message(_ configuration: () throws -> Any?) -> String? {
		do {
			_ = try configuration()
			return nil
		} catch {
			return error.localizedDescription
		}
	}

	@Test("A valid certificate builds a mutual TLS configuration")
	func validCertificate() throws {
		#expect(try CakedConnection.tlsConfiguration(.mutualTLS, secrets: secrets) != nil)
	}

	@Test("Mutual TLS without an imported CA uses system roots instead of disabling verification")
	func mutualTLSWithoutImportedCA() throws {
		let secrets = ServerSecrets(
			clientCertificatePEM: F.phoneCertPEM,
			clientKeyPEM: F.phoneKeyPEM
		)
		#expect(try CakedConnection.tlsConfiguration(.mutualTLS, secrets: secrets) != nil)
	}

	@Test("Only a password connection without a CA skips the check of the service's certificate")
	func serverVerification() {
		// caked signs with its own CA, which is not a system root: verifying here would refuse every such service.
		#expect(CakedConnection.serverVerification(.tls, hasCA: false) == .none)
		#expect(CakedConnection.serverVerification(.tls, hasCA: true) == .noHostnameVerification)
		#expect(CakedConnection.serverVerification(.mutualTLS, hasCA: false) == .noHostnameVerification)
		#expect(CakedConnection.serverVerification(.mutualTLS, hasCA: true) == .noHostnameVerification)
	}

	@Test("An expired client certificate is refused before connecting, with its date")
	func expiredCertificate() throws {
		let future = Date().addingTimeInterval(86400 * 365 * 200)
		let text = try #require(message { try CakedConnection.tlsConfiguration(.mutualTLS, secrets: secrets, now: future) })

		#expect(text.contains("expired on"))
		#expect(text.contains("caked auth create"))
	}

	@Test("A certificate that is not valid yet is refused, and says to check the clock")
	func notYetValidCertificate() throws {
		let past = Date(timeIntervalSince1970: 1_000_000_000)
		let text = try #require(message { try CakedConnection.tlsConfiguration(.mutualTLS, secrets: secrets, now: past) })

		#expect(text.contains("not valid before"))
		#expect(text.contains("date of this device"))
	}

	@Test("The date only matters when a client certificate is used")
	func otherSecurityModes() throws {
		let future = Date().addingTimeInterval(86400 * 365 * 200)

		#expect(try CakedConnection.tlsConfiguration(.tls, secrets: secrets, now: future) != nil)
		#expect(try CakedConnection.tlsConfiguration(.plain, secrets: secrets, now: future) == nil)
	}

	private struct Alert: Error, CustomStringConvertible {
		let description: String
	}

	/// The error codes are the ones captured against a real service (TLS 1.3, BoringSSL through swift-nio-ssl).
	@Test("The service's alerts and this side's verification failure are told apart")
	func alerts() {
		let unknown = ErrorText.describeTLS(Alert(description: "sslError([Error: 268436502 error:10000416:SSL routines:OPENSSL_internal:SSLV3_ALERT_CERTIFICATE_UNKNOWN at tls_record.cc:484])"))
		let required = ErrorText.describeTLS(Alert(description: "sslError([Error: 268436572 error:1000045c:SSL routines:OPENSSL_internal:TLSV1_ALERT_CERTIFICATE_REQUIRED at tls_record.cc:484])"))
		let verify = ErrorText.describeTLS(Alert(description: "handshakeFailed(sslError([Error: 268435581 error:1000007d:SSL routines:OPENSSL_internal:CERTIFICATE_VERIFY_FAILED at handshake.cc:1]))"))
		let version = ErrorText.describeTLS(Alert(description: "sslError(WRONG_VERSION_NUMBER)"))

		#expect(unknown.contains("refused this client certificate"))
		#expect(unknown.contains("caked auth create"))
		#expect(required.contains("requires a client certificate"))
		#expect(verify.contains("not issued by the CA imported here"))
		#expect(version.contains("may not use TLS"))
		#expect(Set([unknown, required, verify, version]).count == 4)
	}

	@Test("An unknown TLS error still gets the generic message")
	func generic() {
		#expect(ErrorText.describeTLS(Alert(description: "something else")) == "The TLS handshake failed")
	}
}
