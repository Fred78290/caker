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

	/// What the file picker is used for: the CA of a TLS server, or the `<name>.cakercert` file `auth create` wrote.
	private enum ImportTarget: Equatable {
		case all
		case slot(PEMSlot)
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
	@State private var importing: ImportTarget?
	@State private var credentialProblems: [CredentialProblem] = []
	@State private var certificateInfo: CertificateInfo?
	@State private var testResult: TestResult?
	@State private var importError: String?
	@State private var importingFromICloud = false
	/// Apple TV only: waiting for a certificate sent over the local network.
	@State private var receiving = false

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
		profile.isValid && (profile.security != .mutualTLS || (editedSecrets.hasClientCertificate && blockingProblems.isEmpty))
	}

	/// What stops a save: parts that don't fit together. A missing part is already visible in its row, an expired
	/// certificate is only a warning (the user may be about to replace it).
	private var blockingProblems: [CredentialProblem] {
		credentialProblems.filter { problem in
			switch problem {
			case .missingCertificate, .missingKey:
				return false
			case .unreadableCA:
				return true
			case .unreadableCertificate, .unreadableKey, .keyDoesNotMatchCertificate, .notSignedByCA:
				return profile.security == .mutualTLS
			}
		}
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
					// A TLS server with a password only needs the CA; a client certificate comes in one `.cakercert` file, never piece by piece.
					pemRow(String(localized: "CA certificate"), value: secrets.caCertificatePEM, slot: .ca, importable: profile.security != .mutualTLS)

					if profile.security == .mutualTLS {
						pemRow(String(localized: "Client certificate"), value: secrets.clientCertificatePEM, slot: .certificate, importable: false)
						pemRow(String(localized: "Client key"), value: secrets.clientKeyPEM, slot: .key, importable: false)
						certificateStatus

						Button("Import from iCloud…", systemImage: "icloud.and.arrow.down") {
							importingFromICloud = true
						}

						#if os(tvOS)
						Button("Receive from a Computer or Phone…", systemImage: "wave.3.left") {
							receiving = true
						}
						#else
						Button("Import Certificate File…", systemImage: "square.and.arrow.down") {
							importing = .all
						}
						#endif
					}
				} header: {
					Text("Certificates")
				} footer: {
					#if os(tvOS)
					if profile.security == .mutualTLS {
						Text("Run `cakectl auth create <name>` on the Mac, then import the certificate from iCloud with the pairing code it prints, or send the `<name>.cakerauth` file it saves in iCloud Drive to this Apple TV. It stays in this Apple TV's keychain.")
							// The form gives a footer one line on Apple TV.
							.fixedSize(horizontal: false, vertical: true)
					} else if profile.security == .tls {
						Text("Without the CA, the server certificate is not verified (caked signs it with its own CA).")
					}
					#else
					if profile.security == .mutualTLS {
						Text("Run `cakectl auth create <name>` on the Mac and import the certificate from iCloud with the pairing code it prints, or import the `<name>.cakercert` file it writes. It stays in this device's keychain. Deleting the certificate on the Mac stops new connections with it.")
					} else if profile.security == .tls {
						Text("Without the CA, the server certificate is not verified (caked signs it with its own CA).")
					}
					#endif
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
			.spacedLabels()
			.navigationTitle(request.isNew ? "New Server" : "Edit Server")
			.inlineNavigationTitle()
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
			#if os(tvOS)
			.formSheet(isPresented: $receiving) {
				ReceiveCertificateView { header, contents in
					applyBundle(header: header, contents: contents)
				}
			}
			#else
			.fileImporter(
				isPresented: Binding(get: { importing != nil }, set: { if $0 == false { importing = nil } }),
				allowedContentTypes: importing == .all ? Self.certificateFileTypes : [.x509Certificate, .data, .plainText, .text],
				allowsMultipleSelection: false
			) { result in
				importPEM(result)
			}
			#endif
			.formSheet(isPresented: $importingFromICloud) {
				ICloudImportView(host: profile.host, caFingerprint: ClientAuthBundle.fingerprint(ofCertificatePEM: secrets.caCertificatePEM ?? "")) { imported in
					applyBundle(header: imported.header, contents: imported.contents)
				}
			}
			.alert(
				"Import failed",
				isPresented: Binding(get: { importError != nil }, set: { if $0 == false { importError = nil } }),
				actions: { Button("OK", role: .cancel) {} },
				message: { Text(importError ?? "") }
			)
			.onChange(of: secrets, initial: true) { refreshCredentials() }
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
				.spacedLabels()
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

	/// `<name>.cakercert`, declared by the app (`com.aldunelabs.caker.cert`); the extension covers a picker that doesn't know the type.
	private static let certificateFileTypes: [UTType] = [UTType("com.aldunelabs.caker.cert"), UTType(filenameExtension: ClientCredentials.combinedFileExtension)].compactMap { $0 }

	private func pemRow(_ title: String, value: String?, slot: PEMSlot, importable: Bool) -> some View {
		HStack {
			VStack(alignment: .leading) {
				Text(title)
				Text(value == nil ? String(localized: "Not set") : String(localized: "Imported"))
					.font(.caption)
					.foregroundStyle(value == nil ? Color.secondary : Color.green)
			}

			Spacer()

			// On Apple TV the row itself takes the focus, so it can't hold buttons: clearing is in its context menu.
			#if !os(tvOS)
			if value != nil {
				Button("Clear", role: .destructive) {
					set(nil, for: slot)
				}
				.buttonStyle(.borderless)
			}

			if importable {
				Button("Import…") {
					importing = .slot(slot)
				}
				.buttonStyle(.borderless)
			}
			#endif
		}
		.readableRow()
		#if os(tvOS)
		.contextMenu {
			if value != nil {
				Button("Clear", role: .destructive) {
					set(nil, for: slot)
				}
			}
		}
		#endif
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

	private func importPEM(_ result: Result<[URL], Error>) {
		guard let target = importing else {
			return
		}

		importing = nil

		do {
			var texts: [String] = []

			for url in try result.get() {
				let accessing = url.startAccessingSecurityScopedResource()

				defer {
					if accessing {
						url.stopAccessingSecurityScopedResource()
					}
				}

				guard let text = String(data: try Data(contentsOf: url), encoding: .utf8), text.contains("-----BEGIN ") else {
					importError = String(localized: "\(url.lastPathComponent) is not a PEM file.")
					return
				}

				texts.append(text)
			}

			apply(texts, to: target)
		} catch {
			importError = error.localizedDescription
		}
	}

	/// Sorts what was imported and fills the parts it holds. For a single slot the file must be of that kind.
	private func apply(_ texts: [String], to target: ImportTarget) {
		let found: ClientCredentials

		do {
			found = try ClientCredentials.classify(texts)
		} catch {
			importError = error.localizedDescription
			return
		}

		switch target {
		case .slot(let slot):
			let value: String?

			switch slot {
			case .ca: value = found.caCertificatePEM
			case .certificate: value = found.clientCertificatePEM
			case .key: value = found.clientKeyPEM
			}

			guard let value else {
				switch slot {
				case .ca: importError = String(localized: "The file holds no CA certificate.")
				case .certificate: importError = String(localized: "The file holds no client certificate.")
				case .key: importError = String(localized: "The file holds no private key.")
				}

				return
			}

			set(value, for: slot)

		case .all:
			guard found.caCertificatePEM != nil, found.clientCertificatePEM != nil, found.clientKeyPEM != nil else {
				importError = String(localized: "The file must hold the CA, the client certificate and its private key.")
				return
			}

			if let value = found.caCertificatePEM {
				secrets.caCertificatePEM = value
			}

			if let value = found.clientCertificatePEM {
				secrets.clientCertificatePEM = value
				profile.security = .mutualTLS
			}

			if let value = found.clientKeyPEM {
				secrets.clientKeyPEM = value
			}

			if profile.name.isEmpty, let name = ClientCredentials(secrets).certificateInfo()?.name {
				profile.name = name
			}
		}

		testResult = nil
	}

	/// What came out of a `.cakerauth` bundle: its three PEM texts go through the same path as imported files, and the bundle's
	/// service hint fills the address of a server that has none yet.
	private func applyBundle(header: ClientAuthBundle, contents: ClientAuthBundle.Contents) {
		apply([contents.caCertificatePEM, contents.clientCertificatePEM, contents.clientKeyPEM], to: .all)

		if profile.host.isEmpty, let host = header.service?.host {
			profile.host = host

			if let port = header.service?.port {
				profile.port = port
			}
		}

		if profile.name.isEmpty {
			profile.name = header.name
		}
	}

	private func refreshCredentials() {
		let credentials = ClientCredentials(secrets)

		certificateInfo = credentials.certificateInfo()
		credentialProblems = credentials.isEmpty ? [] : credentials.problems()
	}

	@ViewBuilder
	private var certificateStatus: some View {
		if let info = certificateInfo {
			VStack(alignment: .leading, spacing: 2) {
				if let name = info.name {
					Text(name)
				}

				switch info.state {
				case .valid:
					Label("Valid until \(info.notAfter.formatted(date: .abbreviated, time: .omitted))", systemImage: "checkmark.seal.fill")
						.foregroundStyle(.green)
				case .expiresSoon(let days):
					Label("Expires in \(days) days, on \(info.notAfter.formatted(date: .abbreviated, time: .omitted))", systemImage: "exclamationmark.triangle.fill")
						.foregroundStyle(.orange)
				case .expired:
					Label("Expired on \(info.notAfter.formatted(date: .abbreviated, time: .omitted)). Create a new one with `caked auth create`", systemImage: "xmark.octagon.fill")
						.foregroundStyle(.red)
				case .notYetValid:
					Label("Not valid before \(info.notBefore.formatted(date: .abbreviated, time: .shortened)). Check the date of this device", systemImage: "clock.badge.exclamationmark.fill")
						.foregroundStyle(.red)
				}
			}
			.font(.caption)
			.readableRow()
		}

		ForEach(blockingProblems, id: \.self) { problem in
			Label(problem.message, systemImage: "xmark.octagon.fill")
				.foregroundStyle(.red)
				.font(.caption)
				.readableRow()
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

extension CredentialProblem {
	var message: String {
		switch self {
		case .missingCertificate:
			return String(localized: "There is no client certificate.")
		case .missingKey:
			return String(localized: "There is no private key.")
		case .unreadableCertificate:
			return String(localized: "The client certificate can't be read.")
		case .unreadableKey:
			return String(localized: "The private key can't be read.")
		case .unreadableCA:
			return String(localized: "The CA certificate can't be read.")
		case .keyDoesNotMatchCertificate:
			return String(localized: "The private key is not the one of this certificate.")
		case .notSignedByCA:
			return String(localized: "This certificate was not issued by the CA above.")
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
