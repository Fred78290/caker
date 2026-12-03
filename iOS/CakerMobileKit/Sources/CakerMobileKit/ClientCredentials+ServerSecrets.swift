//
//  ClientCredentials+ServerSecrets.swift
//  CakerMobileKit
//
//  The parts of `ClientCredentials` (shared with the Mac app, in GRPCLib) that know the kit's `ServerSecrets`.
//
import Foundation

extension ClientCredentials {
	public init(_ secrets: ServerSecrets) {
		self.init(caCertificatePEM: secrets.caCertificatePEM, clientCertificatePEM: secrets.clientCertificatePEM, clientKeyPEM: secrets.clientKeyPEM)
	}
}

extension ServerSecrets {
	/// The client certificate's name, dates and state, when there is a certificate to read.
	public func clientCertificateInfo(now: Date = Date()) -> CertificateInfo? {
		ClientCredentials(self).certificateInfo(now: now)
	}
}
