//
//  RemoteCertificateSection.swift
//  Caker
//
//  The client certificate a remote caked service is reached with: import the files `caked auth create` wrote, or the
//  `.cakerauth` bundle it left in iCloud (the same mechanism as the iPhone/iPad app), check them, and keep them for that service.
//
import CakedLib
import GRPCLib
import SwiftUI
import UniformTypeIdentifiers

/// What the section shows and does for one service address. The files are kept for the service when `save(for:)` runs, which the
/// connect button calls before it tries the connection.
@MainActor
@Observable
final class RemoteCertificateModel {
	/// The certificate saved for the service, or just imported and not yet saved.
	private(set) var credentials: ClientCredentials?
	private(set) var isSaved = false
	/// Set by an import: the files are saved when the user connects.
	private(set) var hasPendingImport = false
	private(set) var problems: [String] = []
	var error: String?

	/// The iCloud bundle the imported certificate came from, to delete once the certificate is saved.
	private var bundleToDelete: URL?

	/// A `.cakerauth` file picked by hand, waiting for its pairing code. Its bytes were copied to a temporary file: the security scope
	/// of the picked one ends with the import.
	var pendingBundle: AuthBundleFile?

	var iCloudFiles: [AuthBundleFile] = []
	var iCloudNotice: String?

	var hasCertificate: Bool { credentials?.clientCertificatePEM != nil }

	var info: CertificateInfo? { credentials?.certificateInfo() }

	var isUsable: Bool { hasCertificate && problems.isEmpty }

	/// Reads what is saved for this service, forgetting an import that was not saved.
	func load(for serviceURL: URL?) {
		hasPendingImport = false
		bundleToDelete = nil
		error = nil

		guard let serviceURL, let saved = RemoteServerCredentials.credentials(for: serviceURL, runMode: .user) else {
			credentials = nil
			isSaved = false
			problems = []

			return
		}

		credentials = saved
		isSaved = true
		problems = Self.describe(saved.problems())
	}

	/// The kinds of file "Import Files…" offers: the PEM files `caked auth create` writes (and the usual names of a certificate),
	/// and the `.cakerauth` bundle, which asks for its pairing code.
	static var importableTypes: [UTType] {
		(["pem", "crt", "cer", "key", ClientCredentials.combinedFileExtension, ClientAuthBundle.fileExtension].compactMap { UTType(filenameExtension: $0) } + [.x509Certificate, .plainText]).reduce(into: []) { types, type in
			if types.contains(type) == false {
				types.append(type)
			}
		}
	}

	/// Sorts the files the user picked: PEM files (any number, any order) into CA, certificate and key, or one `.cakerauth` bundle.
	func importFiles(_ urls: [URL]) {
		error = nil

		do {
			if let bundle = urls.first(where: { $0.pathExtension.lowercased() == ClientAuthBundle.fileExtension }) {
				guard urls.count == 1 else {
					throw ServiceError(String(localized: "A .cakerauth bundle is imported on its own, with its pairing code"))
				}

				let accessing = bundle.startAccessingSecurityScopedResource()

				defer {
					if accessing {
						bundle.stopAccessingSecurityScopedResource()
					}
				}

				let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ClientAuthBundle.fileExtension)", directoryHint: .notDirectory)

				try FileManager.default.copyItem(at: bundle, to: copy)

				do {
					pendingBundle = try AuthBundleFile(contentsOf: copy)
				} catch {
					try? FileManager.default.removeItem(at: copy)
					throw error
				}

				return
			}

			var texts: [String] = []

			for url in urls {
				let accessing = url.startAccessingSecurityScopedResource()

				defer {
					if accessing {
						url.stopAccessingSecurityScopedResource()
					}
				}

				texts.append(try String(contentsOf: url, encoding: .utf8))
			}

			use(try ClientCredentials.classify(texts))
			bundleToDelete = nil
		} catch {
			self.error = error.localizedDescription
		}
	}

	/// Forgets the picked bundle and deletes its temporary copy.
	func discardPendingBundle() {
		if let url = pendingBundle?.url {
			try? FileManager.default.removeItem(at: url)
		}

		pendingBundle = nil
	}

	func use(_ imported: ClientCredentials) {
		credentials = imported
		isSaved = false
		hasPendingImport = true
		problems = Self.describe(imported.problems())
	}

	/// Keeps the imported certificate for the service. Nothing to do when there is none, or it was already saved.
	func save(for serviceURL: URL) throws {
		guard hasPendingImport, let credentials, let certificate = credentials.clientCertificatePEM, let key = credentials.clientKeyPEM, problems.isEmpty else {
			return
		}

		try RemoteServerCredentials.save(
			ClientAuthBundle.Contents(caCertificatePEM: credentials.caCertificatePEM ?? "", clientCertificatePEM: certificate, clientKeyPEM: key),
			for: serviceURL, runMode: .user)

		hasPendingImport = false
		isSaved = true

		deletePendingBundle()
	}

	/// Deletes the iCloud bundle of the certificate that was just saved, when the user asked for it. The certificate is safe either
	/// way: a bundle that can't be deleted is only reported.
	private func deletePendingBundle() {
		guard let url = bundleToDelete else {
			return
		}

		bundleToDelete = nil

		var coordinationError: NSError?
		var removalError: Error?

		NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { target in
			do {
				try FileManager.default.removeItem(at: target)
			} catch {
				removalError = error
			}
		}

		if let failure = coordinationError ?? removalError {
			self.error = String(format: String(localized: "The certificate was saved, but the bundle could not be deleted from iCloud: %@"), failure.localizedDescription)
		}
	}

	func remove(for serviceURL: URL?) {
		bundleToDelete = nil

		if let serviceURL {
			RemoteServerCredentials.remove(for: serviceURL, runMode: .user)
		}

		credentials = nil
		isSaved = false
		hasPendingImport = false
		problems = []
		error = nil
	}

	func refreshICloud() {
		let directories = AuthBundleLibrary.directories()

		guard directories.isEmpty == false else {
			iCloudFiles = []
			iCloudNotice = String(localized: "iCloud is not available: sign in to iCloud and turn iCloud Drive on in System Settings.")

			return
		}

		iCloudFiles = AuthBundleLibrary.list(in: directories)
		iCloudNotice = iCloudFiles.isEmpty ? String(localized: "No bundle found. Run `caked auth create <name>` on the server: it leaves <name>.cakerauth in iCloud.") : nil
	}

	/// Opens a bundle and uses its certificate. With `deleteAfterUse` the bundle is deleted from iCloud when `save(for:)` has kept the
	/// certificate; cancelling, or importing something else first, leaves it where it is.
	func open(_ file: AuthBundleFile, code: String?, deleteAfterUse: Bool = false) -> Bool {
		do {
			let contents = try AuthBundleLibrary.open(file, code: code)

			use(ClientCredentials(caCertificatePEM: contents.caCertificatePEM, clientCertificatePEM: contents.clientCertificatePEM, clientKeyPEM: contents.clientKeyPEM))

			// Deleted once the certificate is saved for the service, not before: until then it only lives in memory.
			bundleToDelete = deleteAfterUse ? file.url : nil

			return true
		} catch {
			self.error = error.localizedDescription

			return false
		}
	}

	static func describe(_ problems: [CredentialProblem]) -> [String] {
		problems.map {
			switch $0 {
			case .missingCertificate:
				String(localized: "The client certificate is missing")
			case .missingKey:
				String(localized: "The private key is missing")
			case .unreadableCertificate:
				String(localized: "The client certificate can't be read")
			case .unreadableKey:
				String(localized: "The private key can't be read")
			case .keyDoesNotMatchCertificate:
				String(localized: "The private key is not the one of this certificate")
			case .notSignedByCA:
				String(localized: "The certificate was not issued by this CA")
			case .unreadableCA:
				String(localized: "The CA certificate can't be read")
			}
		}
	}
}

struct RemoteCertificateSection: View {
	@Bindable var model: RemoteCertificateModel
	/// The address of the service, nil while it is incomplete.
	let serviceURL: URL?

	@State private var importing = false
	@State private var showingICloud = false

	private var statusColor: Color {
		guard model.isUsable, let state = model.info?.state else {
			return .red
		}

		switch state {
		case .valid:
			return .green
		case .expiresSoon:
			return .orange
		case .expired, .notYetValid:
			return .red
		}
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Client certificate")
				.font(.subheadline.weight(.semibold))

			if model.hasCertificate {
				HStack(spacing: 8) {
					GlossyCircle(color: statusColor)
						.frame(width: 10, height: 10)

					VStack(alignment: .leading, spacing: 2) {
						Text(model.info?.name ?? String(localized: "Client certificate"))

						if let info = model.info {
							Text(Self.validity(info))
								.font(.caption)
								.foregroundStyle(info.state == .valid ? Color.secondary : statusColor)
						}

						Text(model.isSaved ? String(localized: "Saved for this service") : String(localized: "Will be saved when you connect"))
							.font(.caption)
							.foregroundStyle(.secondary)
					}

					Spacer()

					Button("Remove", role: .destructive) {
						model.remove(for: serviceURL)
					}
					.withButtonStyle(.bordered)
				}

				ForEach(model.problems, id: \.self) { problem in
					Label(problem, systemImage: "exclamationmark.triangle.fill")
						.font(.caption)
						.foregroundStyle(.red)
				}
			} else {
				Text("No certificate: this Mac's own certificate is used, if the service accepts it.")
					.font(.caption)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack {
				Button("Import Files…") {
					importing = true
				}
				.withButtonStyle(.bordered)
				.frame(maxWidth: .infinity)

				Button("Import from iCloud…") {
					model.error = nil
					model.refreshICloud()
					showingICloud = true
				}
				.withButtonStyle(.bordered)
				.frame(maxWidth: .infinity)
			}

			if let error = model.error {
				Text(error)
					.font(.caption)
					.foregroundStyle(.red)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.fileImporter(isPresented: $importing, allowedContentTypes: RemoteCertificateModel.importableTypes, allowsMultipleSelection: true) { result in
			switch result {
			case .success(let urls):
				model.importFiles(urls)
			case .failure(let error):
				model.error = error.localizedDescription
			}
		}
		.glassedSheet(item: $model.pendingBundle, onDismiss: { model.discardPendingBundle() }) { file in
			RemoteCertificateBundleView(model: model, file: file)
		}
		.glassedSheet(isPresented: $showingICloud) {
			RemoteCertificateICloudView(model: model, host: serviceURL?.host(percentEncoded: false))
		}
		.onChange(of: serviceURL) {
			// A different service has its own certificate; an import that is not saved yet goes with the address typed.
			if model.hasPendingImport == false {
				model.load(for: serviceURL)
			}
		}
	}

	static func validity(_ info: CertificateInfo) -> String {
		let date = info.notAfter.formatted(date: .abbreviated, time: .omitted)

		switch info.state {
		case .valid:
			return String(format: String(localized: "Valid until %@"), date)
		case .expiresSoon(let days):
			return String(format: String(localized: "Expires in %lld days (%@)"), days, date)
		case .expired:
			return String(format: String(localized: "Expired on %@"), date)
		case .notYetValid:
			return String(format: String(localized: "Not valid before %@"), info.notBefore.formatted(date: .abbreviated, time: .omitted))
		}
	}
}

/// The bundles `caked auth create` left in iCloud: pick one, enter its pairing code.
struct RemoteCertificateICloudView: View {
	@Environment(\.dismissGlassedSheet) private var dismiss

	@Bindable var model: RemoteCertificateModel
	let host: String?

	@State private var selection: AuthBundleFile.ID?
	@State private var code = ""
	@State private var deleteAfterUse = false

	@State private var showAll = false

	private var allFiles: [AuthBundleFile] {
		model.iCloudFiles.sorted { $0.relevance(host: host) > $1.relevance(host: host) }
	}

	/// Whether a bundle can be used for this server: not expired, and not made for another host. A bundle that is still downloading, or
	/// that names no host, can't be judged and stays; with no host to compare to (a manual address not typed yet) every bundle stays.
	private func isEligible(_ file: AuthBundleFile) -> Bool {
		guard let header = file.header else {
			return true
		}

		if let expiresAt = header.expiresAt, expiresAt <= Date() {
			return false
		}

		guard host != nil, header.service?.host != nil else {
			return true
		}

		return file.relevance(host: host) > 0
	}

	/// What the list shows: the eligible bundles, or all of them when the user asks.
	private var files: [AuthBundleFile] {
		showAll ? allFiles : allFiles.filter(isEligible)
	}

	private var hiddenCount: Int {
		allFiles.count - allFiles.filter(isEligible).count
	}

	private var selected: AuthBundleFile? {
		files.first { $0.id == selection }
	}

	private var canUse: Bool {
		guard let selected, selected.isDownloaded, selected.header != nil else {
			return false
		}

		return selected.isEncrypted == false || code.isEmpty == false
	}

	/// Keeps the selection while its file is still listed, else picks the bundle made for this service (or the first readable one).
	private func selectDefaultIfNeeded() {
		if let selection, files.contains(where: { $0.id == selection }) {
			return
		}

		selection = files.first { $0.relevance(host: host) > 0 && $0.header != nil }?.id ?? files.first { $0.header != nil }?.id
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("iCloud certificates")
				.font(.headline)

			if let notice = model.iCloudNotice {
				Text(notice)
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

			if files.isEmpty, hiddenCount > 0 {
				Text("No certificate in iCloud fits this server.")
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			if files.isEmpty == false {
				List(files, selection: $selection) { file in
					VStack(alignment: .leading, spacing: 2) {
						HStack {
							Text(file.name)

							if file.relevance(host: host) > 0 {
								Text("This service")
									.font(.caption2)
									.padding(.horizontal, 6)
									.background(.green.opacity(0.2), in: Capsule())
							}
						}

						if file.isDownloaded == false {
							Text("Downloading from iCloud…")
								.font(.caption)
								.foregroundStyle(.secondary)
						} else if let header = file.header {
							Text(Self.detail(header))
								.font(.caption)
								.foregroundStyle(.secondary)
						} else {
							Text("Not a Caker bundle")
								.font(.caption)
								.foregroundStyle(.red)
						}
					}
					.tag(file.id)
				}
				.frame(height: 160)
			}

			if selected?.isEncrypted == true {
				SecureField("Pairing code (XXXX-XXXX-XXXX)", text: $code)
					.withTextFieldStyle(.roundedBorder)
					.disableAutocorrection(true)
			}

			if hiddenCount > 0 {
				Toggle(String(format: String(localized: "Show certificates for other servers, or expired (%lld)"), hiddenCount), isOn: $showAll)
					.toggleStyle(.checkbox)
					.onChange(of: showAll) {
						selectDefaultIfNeeded()
					}
			}

			Toggle("Delete the bundle from iCloud after use", isOn: $deleteAfterUse)
				.toggleStyle(.checkbox)

			if let error = model.error {
				Text(error)
					.font(.caption)
					.foregroundStyle(.red)
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack {
				Button("Refresh") {
					model.error = nil
					model.refreshICloud()
					selectDefaultIfNeeded()
				}
				.withButtonStyle(.bordered)

				Spacer()

				Button("Cancel") {
					dismiss()
				}
				.withButtonStyle(.bordered)

				Button("Use") {
					if let selected, model.open(selected, code: selected.isEncrypted ? code : nil, deleteAfterUse: deleteAfterUse) {
						dismiss()
					}
				}
				.withButtonStyle(.borderedProminent)
				.keyboardShortcut(.defaultAction)
				.disabled(canUse == false)
			}
		}
		.padding()
		.frame(width: 420)
		.onAppear {
			selectDefaultIfNeeded()
		}
	}

	static func detail(_ header: ClientAuthBundle) -> String {
		var parts: [String] = []

		if let expiresAt = header.expiresAt {
			parts.append(String(format: String(localized: "Valid until %@"), expiresAt.formatted(date: .abbreviated, time: .omitted)))
		}

		if let host = header.service?.host {
			parts.append(host)
		}

		parts.append(header.encryption == nil ? String(localized: "No pairing code") : String(localized: "Pairing code required"))

		return parts.joined(separator: " · ")
	}
}


/// The pairing code of a `.cakerauth` bundle picked with "Import Files…".
struct RemoteCertificateBundleView: View {
	@Environment(\.dismissGlassedSheet) private var dismiss

	@Bindable var model: RemoteCertificateModel
	let file: AuthBundleFile

	@State private var code = ""

	private var canUse: Bool {
		file.isEncrypted == false || code.isEmpty == false
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("Client certificate bundle")
				.font(.headline)

			VStack(alignment: .leading, spacing: 2) {
				Text(file.name)

				if let header = file.header {
					Text(RemoteCertificateICloudView.detail(header))
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}

			if file.isEncrypted {
				SecureField("Pairing code (XXXX-XXXX-XXXX)", text: $code)
					.withTextFieldStyle(.roundedBorder)
					.disableAutocorrection(true)
			}

			if let error = model.error {
				Text(error)
					.font(.caption)
					.foregroundStyle(.red)
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack {
				Spacer()

				Button("Cancel") {
					dismiss()
				}
				.withButtonStyle(.bordered)

				Button("Use") {
					if model.open(file, code: file.isEncrypted ? code : nil) {
						dismiss()
					}
				}
				.withButtonStyle(.borderedProminent)
				.keyboardShortcut(.defaultAction)
				.disabled(canUse == false)
			}
		}
		.padding()
		.frame(width: 400)
	}
}
