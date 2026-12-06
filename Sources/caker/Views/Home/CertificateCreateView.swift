//
//  CertificateCreateView.swift
//  Caker
//
//  Issues a client certificate (a new one, or the renewal of one) and hands it over: as an encrypted `.cakerauth` bundle in iCloud
//  that the iPhone/iPad app and Caker.app import, and/or as a certificate file in a folder. The private key exists only here, once.
//
import CakedLib
import GRPCLib
import SwiftUI
import UniformTypeIdentifiers

struct CertificateCreateView: View {
	private enum Protection: String, CaseIterable, Identifiable {
		case pairingCode
		case passphrase
		case none

		var id: String { rawValue }
	}

	@Environment(\.dismissGlassedSheet) private var dismiss

	let renewing: ClientCertificateRecord?
	let existingNames: Set<String>
	let onChanged: () -> Void

	@State private var name: String
	@State private var days = ClientCertificateStore.defaultValidityDays
	@State private var putInICloud: Bool
	@State private var protection: Protection = .pairingCode
	@State private var passphrase = ""
	@State private var saveFiles = false
	@State private var folder: URL? = nil
	@State private var choosingFolder = false
	@State private var deleteOld = false
	@State private var working = false
	@State private var error: String? = nil
	@State private var result: ClientAuthCreated? = nil
	@State private var oldDeletion: String? = nil

	private let iCloudAvailable = ICloudAuthLocation.isAvailable()

	init(renewing: ClientCertificateRecord?, existingNames: Set<String>, onChanged: @escaping () -> Void) {
		self.renewing = renewing
		self.existingNames = existingNames
		self.onChanged = onChanged
		self._name = State(initialValue: renewing.map { CertificatesHandler.renewalName(for: $0.name, existing: existingNames) } ?? ClientAuthDelivery.defaultName(address: CertificatesHandler.serviceAddress(AppState.shared.connectionManager.serviceURL), existing: existingNames))
		self._putInICloud = State(initialValue: ICloudAuthLocation.isAvailable())
	}

	/// Why the form can't be submitted yet, nil when it can.
	private var problem: String? {
		if name.isEmpty {
			return String(localized: "Enter a name")
		}

		do {
			try ClientCertificateStore.validate(name: name)
			try ClientCertificateStore.validate(days: days)
		} catch {
			return error.localizedDescription
		}

		if existingNames.contains(name) {
			return String(localized: "A certificate with this name already exists")
		}

		if putInICloud, protection == .passphrase, passphrase.trimmingCharacters(in: .whitespacesAndNewlines).count < ClientAuthDeliveryOptions.minimumPassphraseLength {
			return String(format: String(localized: "The pass phrase needs at least %lld characters"), ClientAuthDeliveryOptions.minimumPassphraseLength)
		}

		if (putInICloud == false || saveFiles) && folder == nil {
			return String(localized: "Choose a folder for the certificate file")
		}

		return nil
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text(renewing == nil ? "New client certificate" : "Renew client certificate")
				.font(.headline)

			if let result {
				self.resultView(result)
			} else {
				self.form
			}
		}
		.padding()
		.frame(width: 520)
		.fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { picked in
			if case .success(let url) = picked {
				folder = url
			}
		}
		.glassedSheetDismissDisabled(working)
	}

	private var form: some View {
		VStack(alignment: .leading, spacing: 12) {
			if let renewing {
				Text("This issues a new certificate to replace \"\(renewing.name)\". The old one keeps working until you delete it.")
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

			LabeledContent("Name") {
				TextField("my-phone", text: $name)
					.withTextFieldStyle(.roundedBorder)
					.disableAutocorrection(true)
			}

			LabeledContent("Valid for") {
				HStack {
					TextField("", value: $days, format: .number)
						.withTextFieldStyle(.roundedBorder)
						.frame(width: 70)
					Stepper("", value: $days, in: 1...ClientCertificateStore.maximumValidityDays, step: 30)
						.labelsHidden()
					Text("days")
						.foregroundStyle(.secondary)
				}
			}

			Divider()

			Toggle("Put it in iCloud", isOn: $putInICloud)
				.disabled(iCloudAvailable == false)

			if iCloudAvailable == false {
				Text("iCloud is not available: sign in to iCloud and turn iCloud Drive on in System Settings. The certificate file is written instead.")
					.font(.caption)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			} else if putInICloud {
				// The label goes above the segments: beside them it is squeezed to "P…".
				Text("Protected by")
					.font(.subheadline)

				Picker("Protected by", selection: $protection) {
					Text("Pairing code").tag(Protection.pairingCode)
					Text("My pass phrase").tag(Protection.passphrase)
					Text("Nothing").tag(Protection.none)
				}
				.labelsHidden()
				.pickerStyle(.segmented)
				.frame(maxWidth: .infinity)

				switch protection {
				case .pairingCode:
					Text("A pairing code is generated and shown once: type it when you import the certificate.")
						.font(.caption)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				case .passphrase:
					SecureField("Pass phrase", text: $passphrase)
						.withTextFieldStyle(.roundedBorder)
				case .none:
					Text("Anyone who can read your iCloud files gets the private key.")
						.font(.caption)
						.foregroundStyle(.red)
						.fixedSize(horizontal: false, vertical: true)
				}
			}

			if putInICloud {
				Toggle("Also save the certificate file", isOn: $saveFiles)
			}

			if putInICloud == false || saveFiles {
				HStack {
					Button("Choose Folder…") {
						choosingFolder = true
					}
					.withButtonStyle(.bordered)

					Text(folder?.path(percentEncoded: false) ?? String(localized: "No folder chosen"))
						.font(.caption)
						.foregroundStyle(.secondary)
						.lineLimit(1)
						.truncationMode(.middle)
				}
			}

			if let renewing {
				Toggle("Delete \"\(renewing.name)\" once the new certificate is created", isOn: $deleteOld)
			}

			if let error {
				Text(error)
					.font(.caption)
					.foregroundStyle(.red)
					.fixedSize(horizontal: false, vertical: true)
			} else if let problem, name.isEmpty == false {
				Text(problem)
					.font(.caption)
					.foregroundStyle(.orange)
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack {
				if working {
					ProgressView()
						.controlSize(.small)
				}

				Spacer()

				Button("Cancel") {
					dismiss()
				}
				.withButtonStyle(.bordered)
				.disabled(working)

				Button("Create") {
					self.create()
				}
				.withButtonStyle(.borderedProminent)
				.keyboardShortcut(.defaultAction)
				.disabled(problem != nil || working)
			}
		}
	}

	private func resultView(_ created: ClientAuthCreated) -> some View {
		VStack(alignment: .leading, spacing: 10) {
			Label {
				Text("Certificate \"\(created.name)\" created, it expires \(created.expires).")
			} icon: {
				Image(systemName: "checkmark.circle.fill")
					.foregroundStyle(.green)
			}

			if let icloud = created.icloud {
				Divider()

				Text("iCloud bundle")
					.font(.subheadline.weight(.semibold))

				Text(icloud.bundle)
					.font(.caption.monospaced())
					.textSelection(.enabled)
					.lineLimit(2)
					.truncationMode(.middle)

				if let code = icloud.pairingCode {
					HStack {
						Text(code)
							.font(.system(size: 20, weight: .semibold, design: .monospaced))
							.textSelection(.enabled)

						Button("Copy") {
							NSPasteboard.general.clearContents()
							NSPasteboard.general.setString(code, forType: .string)
						}
						.withButtonStyle(.bordered)
					}

					Text("This pairing code is shown only once. Type it when you import the certificate on the iPhone, iPad or another Mac.")
						.font(.caption)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				} else if icloud.encrypted {
					Text("Use the pass phrase you chose when you import the certificate.")
						.font(.caption)
						.foregroundStyle(.secondary)
				} else {
					Text("The bundle is not encrypted.")
						.font(.caption)
						.foregroundStyle(.red)
				}

				Button("Show in Finder") {
					NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: icloud.bundle)])
				}
				.withButtonStyle(.bordered)
			}

			if let files = created.files {
				Divider()

				Text("Certificate file")
					.font(.subheadline.weight(.semibold))

				Text(files.combined)
					.font(.caption.monospaced())
					.textSelection(.enabled)
					.fixedSize(horizontal: false, vertical: true)
			}

			if let oldDeletion {
				Divider()

				Text(oldDeletion)
					.font(.callout)
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack {
				Spacer()

				Button("Done") {
					dismiss()
				}
				.withButtonStyle(.borderedProminent)
				.keyboardShortcut(.defaultAction)
			}
		}
	}

	private func create() {
		let client = AppState.shared.connectionManager.serviceClient
		let runMode = AppState.shared.connectionManager.connectionMode.runMode
		let address = CertificatesHandler.serviceAddress(AppState.shared.connectionManager.serviceURL)
		let name = self.name
		let days = self.days
		let toICloud = putInICloud && iCloudAvailable
		let protection = self.protection
		let passphrase = self.passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
		let output = (toICloud == false || saveFiles) ? folder : nil
		let old = deleteOld ? renewing : nil

		working = true
		error = nil

		Task {
			do {
				let outcome = try await Task.detached { () -> (ClientAuthCreated, String?) in
					var arguments: [String] = []

					if toICloud == false {
						arguments.append("--no-icloud")
					} else if protection == .passphrase {
						arguments += ["--passphrase", passphrase]
					} else if protection == .none {
						arguments.append("--no-encryption")
					}

					let options = try ClientAuthDeliveryOptions.parse(arguments)
					let issued = try CertificatesHandler.create(client: client, runMode: runMode, name: name, days: days)
					let scoped = output?.startAccessingSecurityScopedResource() ?? false

					defer {
						if scoped {
							output?.stopAccessingSecurityScopedResource()
						}
					}

					let created: ClientAuthCreated

					do {
						created = try ClientAuthDelivery.deliver(issued, output: output, options: options, force: false, address: address)
					} catch {
						// The private key is lost: don't leave a certificate nobody can use.
						_ = try? CertificatesHandler.delete(client: client, runMode: runMode, fingerprint: issued.record.fingerprint)
						throw error
					}

					var note: String?

					if let old {
						do {
							try CertificatesHandler.delete(client: client, runMode: runMode, fingerprint: old.fingerprint)
							ICloudAuthLocation.removeBundle(name: old.name, fingerprint: old.fingerprint)
							note = String(format: String(localized: "The old certificate \"%@\" was deleted."), old.name)
						} catch {
							note = String(format: String(localized: "The old certificate \"%@\" could not be deleted: %@"), old.name, error.localizedDescription)
						}
					}

					return (created, note)
				}.value

				result = outcome.0
				oldDeletion = outcome.1
			} catch {
				self.error = error.localizedDescription
			}

			working = false
			onChanged()
		}
	}
}
