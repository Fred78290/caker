//
//  TVReceiveCertificateView.swift
//  CakerMobile
//
//  Apple TV's way to get a client certificate: it waits for the `.cakerauth` file on the local network (`BundleReceiver`),
//  then asks for its pairing code.
//
#if os(tvOS)
import CakerMobileKit
import SwiftUI

struct ReceiveCertificateView: View {
	let onOpened: (ClientAuthBundle, ClientAuthBundle.Contents) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var address: String?
	@State private var bundle: ClientAuthBundle?
	@State private var code = ""
	@State private var working = false
	@State private var failure: String?
	/// Changes to wait for another file.
	@State private var attempt = 0

	var body: some View {
		NavigationStack {
			Form {
				if let bundle {
					unlockSection(bundle)
				} else {
					waitingSection
				}

				if let failure {
					Section {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
					}
				}
			}
			.spacedLabels()
			.navigationTitle("Receive a Certificate")
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						dismiss()
					}
				}
			}
			.task(id: attempt) {
				await receive()
			}
		}
	}

	private var waitingSection: some View {
		Section {
			if let address {
				Text("On the Mac or phone that has the file, open this address in a browser and choose it:")

				Text(address)
					.font(.title2.monospaced())

				Text(verbatim: "curl --data-binary @<name>.cakerauth \(address)/upload")
					.font(.caption.monospaced())
					.foregroundStyle(.secondary)

				HStack(spacing: 16) {
					ProgressView()
					Text("Waiting for the file…")
				}
			} else if failure == nil {
				ProgressView()
			}
		} footer: {
			Text("Both devices must be on the same network. Apple TV listens only while this screen is open, and accepts only the encrypted bundle.")
		}
	}

	private func unlockSection(_ bundle: ClientAuthBundle) -> some View {
		Section {
			LabeledContent("Certificate", value: bundle.name)

			if let expiresAt = bundle.expiresAt {
				LabeledContent("Valid until", value: expiresAt.formatted(date: .abbreviated, time: .omitted))
			}

			TextField("XXXX-XXXX-XXXX", text: $code)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()

			Button("Import") {
				unlock(bundle)
			}
			.disabled(working || code.isEmpty)

			Button("Receive Another File") {
				self.bundle = nil
				failure = nil
				code = ""
				attempt += 1
			}
			.disabled(working)
		} header: {
			Text("Pairing code")
		} footer: {
			Text("The code `cakectl auth create` printed.")
		}
	}

	/// Listens until a file arrives or the screen goes away.
	private func receive() async {
		guard bundle == nil else {
			return
		}

		address = nil

		guard let host = BundleReceiver.localAddresses().first else {
			failure = String(localized: "This Apple TV has no network address.")
			return
		}

		let receiver = BundleReceiver(
			page: BundleReceiver.Page(
				title: String(localized: "Send a certificate to Apple TV"),
				instructions: String(localized: "Choose the .cakerauth file. It is encrypted: type its pairing code on the Apple TV."),
				sending: String(localized: "Sending…"),
				unreachable: String(localized: "Could not reach the Apple TV."),
				received: String(localized: "Received. Type the pairing code on the Apple TV."),
				notABundle: String(localized: "This is not a .cakerauth file."),
				notEncrypted: String(localized: "This bundle is not encrypted, so it is not accepted over the network.")))

		defer {
			receiver.stop()
		}

		receiver.start()

		for await event in receiver.events {
			switch event {
			case .listening(let port):
				address = "http://\(host):\(port)"
			case .received(let received):
				// The answer to the upload is still on its way.
				try? await Task.sleep(for: .seconds(1))
				bundle = received
				return
			case .failed(let reason):
				failure = reason
			}
		}
	}

	private func unlock(_ bundle: ClientAuthBundle) {
		working = true
		failure = nil

		let code = self.code

		Task {
			defer { working = false }

			do {
				let contents = try await Task.detached { try bundle.open(code: code) }.value

				onOpened(bundle, contents)
				dismiss()
			} catch {
				failure = error.localizedDescription
			}
		}
	}
}
#endif
