//
//  ServerEditorView.swift
//  CakerMobile
//
import CakerMobileKit
import SwiftUI
import UniformTypeIdentifiers

struct ServerEditorView: View {
	private enum PEMSlot: String, Identifiable {
		case ca
		case certificate
		case key

		var id: String { rawValue }
	}

	private enum TestResult: Equatable {
		case running
		case success(Int)
		case failure(String)
	}

	let request: ServerEditorRequest
	let onSave: (ServerProfile, ServerSecrets) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var profile: ServerProfile
	@State private var secrets: ServerSecrets
	@State private var address = ""
	@State private var password: String
	@State private var importing: PEMSlot?
	@State private var testResult: TestResult?
	@State private var importError: String?

	init(request: ServerEditorRequest, onSave: @escaping (ServerProfile, ServerSecrets) -> Void) {
		self.request = request
		self.onSave = onSave
		self._profile = State(initialValue: request.profile)
		self._secrets = State(initialValue: request.secrets)
		self._password = State(initialValue: request.secrets.password ?? "")
	}

	private var editedSecrets: ServerSecrets {
		var secrets = self.secrets

		secrets.password = password.isEmpty ? nil : password

		return secrets
	}

	private var canSave: Bool {
		profile.isValid && (profile.security != .mutualTLS || editedSecrets.hasClientCertificate)
	}

	var body: some View {
		NavigationStack {
			Form {
				if request.isNew {
					Section {
						HStack {
							TextField("tcps://:password@host:5101", text: $address)
								.textInputAutocapitalization(.never)
								.autocorrectionDisabled()
								.keyboardType(.URL)

							Button("Fill") {
								applyAddress()
							}
							.disabled(address.isEmpty)
						}
					} header: {
						Text("Service address")
					} footer: {
						Text("Paste the address `caked service listen` prints to fill the fields below.")
					}
				}

				Section("Server") {
					TextField("Name", text: $profile.name)

					TextField("Host name or IP address", text: $profile.host)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.keyboardType(.URL)

					TextField("Port", value: $profile.port, format: .number.grouping(.never))
						.keyboardType(.numberPad)

					Picker("Security", selection: $profile.security) {
						ForEach([ServerSecurity.tls, .mutualTLS, .plain]) { security in
							Text(security.title).tag(security)
						}
					}
				}

				Section {
					SecureField("Pass phrase", text: $password)
						.textContentType(.password)
				} header: {
					Text("Password")
				} footer: {
					if profile.security == .plain && password.isEmpty == false {
						Text("Without TLS the password is sent in clear on the network.")
							.foregroundStyle(.orange)
					} else {
						Text("The `--pass-phrase` of the service. Leave empty if it has none.")
					}
				}

				Section {
					pemRow(String(localized: "CA certificate"), value: secrets.caCertificatePEM, slot: .ca)

					if profile.security == .mutualTLS {
						pemRow(String(localized: "Client certificate"), value: secrets.clientCertificatePEM, slot: .certificate)
						pemRow(String(localized: "Client key"), value: secrets.clientKeyPEM, slot: .key)
					}
				} header: {
					Text("Certificates")
				} footer: {
					if profile.security == .mutualTLS {
						Text("PEM files from the Mac running caked (its client certificate, key and CA). They stay in this device's keychain.")
					} else if profile.security == .tls {
						Text("Without the CA, the server certificate is not verified (caked signs it with its own CA).")
					}
				}
				.disabled(profile.security == .plain)

				Section {
					Button {
						test()
					} label: {
						HStack {
							Text("Test Connection")
							Spacer()
							testStatus
						}
					}
					.disabled(canSave == false || testResult == .running)
				}
			}
			.navigationTitle(request.isNew ? "New Server" : "Edit Server")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						dismiss()
					}
				}

				ToolbarItem(placement: .confirmationAction) {
					Button("Save") {
						var profile = self.profile

						profile.host = profile.host.trimmingCharacters(in: .whitespaces)

						if profile.name.trimmingCharacters(in: .whitespaces).isEmpty {
							profile.name = profile.host
						}

						onSave(profile, editedSecrets)
						dismiss()
					}
					.disabled(canSave == false)
				}
			}
			.fileImporter(
				isPresented: Binding(get: { importing != nil }, set: { if $0 == false { importing = nil } }),
				allowedContentTypes: [.x509Certificate, .data, .plainText, .text]
			) { result in
				importPEM(result)
			}
			.alert(
				"Import failed",
				isPresented: Binding(get: { importError != nil }, set: { if $0 == false { importError = nil } }),
				actions: { Button("OK", role: .cancel) {} },
				message: { Text(importError ?? "") }
			)
			.onChange(of: profile) { testResult = nil }
			.onChange(of: password) { testResult = nil }
		}
	}

	@ViewBuilder
	private var testStatus: some View {
		switch testResult {
		case .running:
			ProgressView()
		case .success(let count):
			Label("\(count) VMs", systemImage: "checkmark.circle.fill")
				.foregroundStyle(.green)
				.labelStyle(.titleAndIcon)
		case .failure(let reason):
			Label(reason, systemImage: "xmark.octagon.fill")
				.foregroundStyle(.red)
				.lineLimit(3)
				.font(.caption)
		case nil:
			EmptyView()
		}
	}

	private func pemRow(_ title: String, value: String?, slot: PEMSlot) -> some View {
		HStack {
			VStack(alignment: .leading) {
				Text(title)
				Text(value == nil ? String(localized: "Not set") : String(localized: "Imported"))
					.font(.caption)
					.foregroundStyle(value == nil ? Color.secondary : Color.green)
			}

			Spacer()

			if value != nil {
				Button("Clear", role: .destructive) {
					set(nil, for: slot)
				}
				.buttonStyle(.borderless)
			}

			Button("Import…") {
				importing = slot
			}
			.buttonStyle(.borderless)
		}
	}

	private func set(_ value: String?, for slot: PEMSlot) {
		switch slot {
		case .ca:
			secrets.caCertificatePEM = value
		case .certificate:
			secrets.clientCertificatePEM = value
		case .key:
			secrets.clientKeyPEM = value
		}

		testResult = nil
	}

	private func importPEM(_ result: Result<URL, Error>) {
		guard let slot = importing else {
			return
		}

		importing = nil

		do {
			let url = try result.get()
			let accessing = url.startAccessingSecurityScopedResource()

			defer {
				if accessing {
					url.stopAccessingSecurityScopedResource()
				}
			}

			let data = try Data(contentsOf: url)

			guard let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN ") else {
				importError = String(localized: "\(url.lastPathComponent) is not a PEM file.")
				return
			}

			if slot == .key, text.contains("PRIVATE KEY") == false {
				importError = String(localized: "\(url.lastPathComponent) holds no private key.")
				return
			}

			if slot != .key, text.contains("CERTIFICATE") == false {
				importError = String(localized: "\(url.lastPathComponent) holds no certificate.")
				return
			}

			set(text, for: slot)
		} catch {
			importError = error.localizedDescription
		}
	}

	private func applyAddress() {
		guard let parsed = ServerProfile.parse(address) else {
			importError = String(localized: "Use an address like tcps://:password@host:5101.")
			return
		}

		profile.host = parsed.profile.host
		profile.port = parsed.profile.port
		profile.security = parsed.profile.security

		if profile.name.isEmpty {
			profile.name = parsed.profile.name
		}

		if let value = parsed.password {
			password = value
		}

		address = ""
	}

	private func test() {
		let profile = self.profile
		let secrets = self.editedSecrets

		testResult = .running

		Task {
			let connection: CakedConnection

			do {
				connection = try CakedConnection(profile: profile, secrets: secrets, connectionTimeout: 5)
			} catch {
				testResult = .failure(ErrorText.describe(error))
				return
			}

			connection.callTimeout = .seconds(10)

			do {
				testResult = .success(try await connection.listVirtualMachines().count)
			} catch {
				testResult = .failure(connection.describe(error))
			}

			await connection.close()
		}
	}
}

extension ServerSecurity {
	var title: String {
		switch self {
		case .tls:
			return String(localized: "TLS + password")
		case .mutualTLS:
			return String(localized: "TLS + client certificate")
		case .plain:
			return String(localized: "No TLS")
		}
	}
}
