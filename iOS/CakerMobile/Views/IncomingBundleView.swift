//
//  IncomingBundleView.swift
//  CakerMobile
//
//  A `.cakerauth` file opened in the app (AirDrop, Files, an attachment): ask for its pairing code and which server it is for,
//  then open that server's editor with the certificate filled in, so it can be reviewed, tested and saved.
//
import CakerMobileKit
import SwiftUI

struct IncomingBundleView: View {
	let bundle: IncomingBundle
	/// Called with the editor to open, once the bundle is unlocked.
	let onUnlocked: (ServerEditorRequest) -> Void

	@Environment(AppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	@State private var code = ""
	/// The server to update, `nil` for a new one.
	@State private var target: UUID?
	@State private var chosen = false
	@State private var working = false
	@State private var failure: String?

	private var header: ClientAuthBundle { bundle.header }

	var body: some View {
		NavigationStack {
			Form {
				Section {
					LabeledContent("Certificate", value: header.name)

					if let expiresAt = header.expiresAt {
						LabeledContent("Valid until", value: expiresAt.formatted(date: .abbreviated, time: .omitted))
					}

					if let host = header.service?.host {
						LabeledContent("Service", value: header.service?.port.map { "\(host):\($0)" } ?? host)
					}
				}

				Section {
					Picker("Server", selection: $target) {
						Text("New server").tag(UUID?.none)

						ForEach(model.servers) { server in
							Text(server.name.isEmpty ? server.host : server.name).tag(UUID?.some(server.id))
						}
					}
					.pickerStyle(.inline)
					.labelsHidden()
				} header: {
					Text("Use it for")
				}

				if header.encryption != nil {
					Section {
						TextField("XXXX-XXXX-XXXX", text: $code)
							// A pass phrase of your own is case sensitive, and a generated code is matched in any case.
							.textInputAutocapitalization(.never)
							.autocorrectionDisabled()
					} header: {
						Text("Pairing code")
					} footer: {
						Text("The code `cakectl auth create --icloud` printed.")
					}
				}

				if let failure {
					Section {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
					}
				}
			}
			.disabled(working)
			.navigationTitle("Client Certificate")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						IncomingBundle.discardCopy(at: bundle.url)
						dismiss()
					}
				}

				ToolbarItem(placement: .confirmationAction) {
					Button("Import") {
						unlock()
					}
					.disabled(working || (header.encryption != nil && code.isEmpty))
				}
			}
			.onAppear(perform: chooseTarget)
		}
		.interactiveDismissDisabled(working)
	}

	/// Starts on the server this certificate is meant for (same CA, else same host), else a new one.
	private func chooseTarget() {
		guard chosen == false else {
			return
		}

		chosen = true

		let best = model.servers
			.map { server -> (ServerProfile, Int) in
				let fingerprint = model.secrets(for: server.id).caCertificatePEM.flatMap(ClientAuthBundle.fingerprint(ofCertificatePEM:))

				return (server, AuthBundleEntry.relevance(of: header.service, host: server.host, caFingerprint: fingerprint))
			}
			.filter { $0.1 > 0 }
			.max { $0.1 < $1.1 }

		target = best?.0.id
	}

	private func unlock() {
		working = true
		failure = nil

		let url = bundle.url
		let code = self.code

		Task {
			defer { working = false }

			do {
				let opened = try await Task.detached { try ICloudAuthLibrary.open(fileAt: url, code: code) }.value

				onUnlocked(request(for: opened.contents))
				IncomingBundle.discardCopy(at: url)
				dismiss()
			} catch {
				failure = error.localizedDescription
			}
		}
	}

	private func request(for contents: ClientAuthBundle.Contents) -> ServerEditorRequest {
		if let id = target, var profile = model.servers.first(where: { $0.id == id }) {
			var secrets = model.secrets(for: id)

			profile.security = .mutualTLS
			secrets.caCertificatePEM = contents.caCertificatePEM
			secrets.clientCertificatePEM = contents.clientCertificatePEM
			secrets.clientKeyPEM = contents.clientKeyPEM

			return ServerEditorRequest(profile: profile, secrets: secrets, isNew: false)
		}

		var secrets = ServerSecrets()

		secrets.caCertificatePEM = contents.caCertificatePEM
		secrets.clientCertificatePEM = contents.clientCertificatePEM
		secrets.clientKeyPEM = contents.clientKeyPEM

		let profile = ServerProfile(name: header.name, host: header.service?.host ?? "", port: header.service?.port ?? ServerProfile.defaultPort, security: .mutualTLS)

		return ServerEditorRequest(profile: profile, secrets: secrets, isNew: true)
	}
}
