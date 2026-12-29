//
//  ICloudImportView.swift
//  CakerMobile
//
//  Lists the certificates `cakectl auth create <name>` left in iCloud and imports one: pick it, type the pairing code
//  the Mac printed, and its CA, certificate and key go to the server being edited. Apple TV, without iCloud Drive or a
//  file picker, has its own version of the screen.
//
import CakerMobileKit
import SwiftUI

#if !os(tvOS)
import UniformTypeIdentifiers

struct ICloudImportView: View {
	/// What an import hands back: the three PEM texts and the bundle's header (name, service hint).
	typealias Imported = (contents: ClientAuthBundle.Contents, header: ClientAuthBundle)

	/// The server being edited, to put the certificates meant for it first.
	let host: String
	let caFingerprint: String?
	let onImport: (Imported) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var library = ICloudAuthLibrary()
	@State private var removeAfterImport = true
	@State private var prompt: Prompt?
	@State private var code = ""
	@State private var working = false
	@State private var failure: String?
	@State private var imported = false
	@State private var pickingFolder = false
	@State private var pickingFile = false
	@State private var showAll = false

	/// What is waiting for a pairing code: a listed bundle, or a file picked by hand.
	private struct Prompt: Identifiable {
		enum Target {
			case entry(AuthBundleEntry)
			case file(URL)
		}

		let id = UUID()
		let target: Target
		let name: String
		var error: String?
	}

	var body: some View {
		NavigationStack {
			List {
				if let failure {
					Section {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
							.font(.callout)
					}
				}

				Section {
					if library.entries.isEmpty {
						if library.isRefreshing {
							HStack {
								ProgressView()
								Text("Looking in iCloud…")
									.foregroundStyle(.secondary)
							}
						} else if let notice = library.notice {
							Text(notice)
								.font(.callout)
								.foregroundStyle(.secondary)
						}
					}

					if visibleEntries.isEmpty, hiddenCount > 0 {
						Text("No certificate in iCloud fits this server.")
							.font(.callout)
							.foregroundStyle(.secondary)
					}

					ForEach(visibleEntries) { entry in
						Button {
							begin(entry)
						} label: {
							row(entry)
						}
						.buttonStyle(.plain)
						.disabled(working || entry.problem != nil)
					}
				} header: {
					Text("Certificates in iCloud")
				} footer: {
					Text("Pull down to look again. The pairing code is the one `cakectl auth create` printed.")
				}

				if library.needsFolder || library.folderName != nil {
					Section {
						Button("Choose iCloud Drive Folder…", systemImage: "folder") {
							pickingFolder = true
						}

						if let name = library.folderName {
							LabeledContent("Folder", value: name)

							Button("Forget Folder", role: .destructive) {
								library.forgetFolder()

								Task { await library.refresh() }
							}
						}
					} footer: {
						Text("Without an iCloud container, choose the `Caker` folder of iCloud Drive once.")
					}
				}

				if hiddenCount > 0 {
					Section {
						Toggle("Show certificates for other servers, or expired (\(hiddenCount))", isOn: $showAll)
					}
				}

				Section {
					Toggle("Remove from iCloud after import", isOn: $removeAfterImport)
				} footer: {
					Text("Once the key is in this device's keychain it should not stay in the cloud.")
				}
			}
			.refreshable {
				await library.refresh()
			}
			// A certificate's copy can arrive before its file does, and after the screen opened.
			.onReceive(NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification).receive(on: RunLoop.main)) { _ in
				Task { await library.refresh() }
			}
			.overlay {
				if working {
					ProgressView()
						.padding(24)
						.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
				}
			}
			.navigationTitle("Import from iCloud")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						dismiss()
					}
				}

				ToolbarItem(placement: .primaryAction) {
					Menu {
						Button("Choose File…", systemImage: "doc") {
							pickingFile = true
						}

						Button("Choose iCloud Drive Folder…", systemImage: "folder") {
							pickingFolder = true
						}
					} label: {
						Image(systemName: "ellipsis.circle")
					}
				}
			}
			.task {
				await library.refresh()
			}
			.fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
				chooseFolder(result)
			}
			.fileImporter(isPresented: $pickingFile, allowedContentTypes: [.cakerAuthBundle, .json, .data]) { result in
				chooseFile(result)
			}
			.alert(
				"Pairing code",
				isPresented: Binding(get: { prompt != nil }, set: { if $0 == false { prompt = nil } }),
				presenting: prompt
			) { current in
				TextField("XXXX-XXXX-XXXX", text: $code)
					// Never capitalize: a pass phrase of your own is case sensitive, and a generated code is matched in any case.
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()

				Button("Import") {
					unlock(current)
				}

				Button("Cancel", role: .cancel) {
					code = ""
				}
			} message: { current in
				if let error = current.error {
					Text("\(error)\nCode for \(current.name):")
				} else {
					Text("Type the code the Mac printed for \(current.name).")
				}
			}
			.alert(
				"Imported",
				isPresented: Binding(get: { imported }, set: { if $0 == false { imported = false } }),
				actions: {
					Button("OK") { dismiss() }
				},
				message: { Text(failure ?? "") }
			)
		}
	}

	/// The imported CA, else the one of the certificates that name this host.
	private var authority: String? {
		caFingerprint ?? AuthBundleEntry.authority(of: library.entries, host: host)
	}

	private var sortedEntries: [AuthBundleEntry] {
		library.entries.sorted { lhs, rhs in
			let left = lhs.relevance(host: host, caFingerprint: authority)
			let right = rhs.relevance(host: host, caFingerprint: authority)

			return left != right ? left > right : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
		}
	}

	/// The bundles that can be used for this server, or all of them when the user asks.
	private var visibleEntries: [AuthBundleEntry] {
		showAll ? sortedEntries : sortedEntries.filter { $0.isEligible(host: host, caFingerprint: authority) }
	}

	private var hiddenCount: Int {
		sortedEntries.count - sortedEntries.filter { $0.isEligible(host: host, caFingerprint: authority) }.count
	}

	private func row(_ entry: AuthBundleEntry) -> some View {
		HStack(alignment: .top) {
			Image(systemName: icon(entry))
				.foregroundStyle(entry.problem == nil ? Color.accentColor : Color.red)
				.frame(width: 24)

			VStack(alignment: .leading, spacing: 2) {
				HStack {
					Text(entry.name)
						.foregroundStyle(.primary)

					if entry.relevance(host: host, caFingerprint: authority) > 0 {
						Text("This server")
							.font(.caption2)
							.padding(.horizontal, 6)
							.padding(.vertical, 1)
							.background(.green.opacity(0.2), in: Capsule())
							.foregroundStyle(.green)
					}
				}

				if let problem = entry.problem {
					Text(problem)
						.font(.caption)
						.foregroundStyle(.red)
				} else if entry.isDownloaded == false {
					Text("Downloading from iCloud…")
						.font(.caption)
						.foregroundStyle(.secondary)
				} else {
					BundleExpiryText(entry: entry)

					if let service = entry.service, let host = service.host {
						Text(service.port.map { "\(host):\($0)" } ?? host)
							.font(.caption)
							.foregroundStyle(.secondary)
					}
				}
			}

			Spacer()
		}
		.contentShape(Rectangle())
	}

	private func icon(_ entry: AuthBundleEntry) -> String {
		if entry.problem != nil {
			return "exclamationmark.triangle.fill"
		}

		if entry.isDownloaded == false {
			return "icloud.and.arrow.down"
		}

		return entry.isEncrypted ? "lock.fill" : "lock.open.fill"
	}

	// MARK: Actions

	private func begin(_ entry: AuthBundleEntry) {
		failure = nil
		code = ""

		if entry.isEncrypted {
			prompt = Prompt(target: .entry(entry), name: entry.name)
		} else {
			finish(Prompt(target: .entry(entry), name: entry.name), code: nil)
		}
	}

	private func unlock(_ prompt: Prompt) {
		finish(prompt, code: code)
	}

	private func finish(_ prompt: Prompt, code: String?) {
		working = true
		failure = nil

		Task {
			defer { working = false }

			do {
				let result: Imported

				switch prompt.target {
				case .entry(let entry):
					let contents = try await library.open(entry, code: code)

					let header = try entry.header ?? ICloudAuthLibrary.header(ofFileAt: entry.url)

					result = (contents, header)
				case .file(let url):
					let opened = try ICloudAuthLibrary.open(fileAt: url, code: code)

					result = (opened.contents, opened.header)
				}

				onImport(result)
				self.code = ""

				if removeAfterImport, case .entry(let entry) = prompt.target {
					do {
						try await library.remove(entry)
					} catch {
						failure = String(localized: "The certificate was imported, but the file could not be removed from iCloud: \(error.localizedDescription)")
						imported = true
						return
					}
				}

				dismiss()
			} catch let error as ClientAuthBundle.BundleError where error == .wrongCodeOrModified || error == .codeRequired {
				self.code = ""

				var again = prompt

				again.error = error.localizedDescription
				self.prompt = Prompt(target: again.target, name: again.name, error: again.error)
			} catch {
				failure = error.localizedDescription
			}
		}
	}

	private func chooseFolder(_ result: Result<URL, Error>) {
		do {
			try library.chooseFolder(try result.get())

			Task { await library.refresh() }
		} catch {
			failure = error.localizedDescription
		}
	}

	private func chooseFile(_ result: Result<URL, Error>) {
		do {
			let url = try result.get()
			let header = try ICloudAuthLibrary.header(ofFileAt: url)

			code = ""
			failure = nil

			if header.encryption != nil {
				prompt = Prompt(target: .file(url), name: header.name)
			} else {
				finish(Prompt(target: .file(url), name: header.name), code: nil)
			}
		} catch {
			failure = error.localizedDescription
		}
	}
}

extension UTType {
	/// `<name>.cakerauth`, declared in the app's Info.plist.
	static let cakerAuthBundle = UTType(exportedAs: "com.aldunelabs.caker.auth", conformingTo: .json)
}
#else
/// Apple TV's version. It has no iCloud Drive: it lists what `auth create` also put in iCloud key-value storage.
struct ICloudImportView: View {
	/// What an import hands back: the three PEM texts and the bundle's header (name, service hint).
	typealias Imported = (contents: ClientAuthBundle.Contents, header: ClientAuthBundle)

	/// The server being edited, to put the certificates meant for it first.
	let host: String
	let caFingerprint: String?
	let onImport: (Imported) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var library = ICloudAuthLibrary()
	@State private var removeAfterImport = true
	/// The certificate waiting for its pairing code.
	@State private var selected: AuthBundleEntry?
	@State private var code = ""
	@State private var working = false
	@State private var failure: String?
	@State private var showAll = false

	var body: some View {
		NavigationStack {
			Form {
				if let selected {
					unlockSection(selected)
				} else {
					listSections
				}

				if let failure {
					Section {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
					}
				}
			}
			.spacedLabels()
			.navigationTitle("Import from iCloud")
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						dismiss()
					}
				}
			}
			.task {
				await library.refresh()
			}
			// What the Mac wrote can arrive a moment after the screen opens.
			.onReceive(NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification).receive(on: RunLoop.main)) { _ in
				Task { await library.refresh() }
			}
		}
	}

	@ViewBuilder
	private var listSections: some View {
		Section {
			if visibleEntries.isEmpty {
				if library.isRefreshing {
					HStack(spacing: 16) {
						ProgressView()
						Text("Looking in iCloud…")
					}
				} else if hiddenCount > 0 {
					Text("No certificate in iCloud fits this server.")
				} else {
					Text("No certificate in iCloud. Run `cakectl auth create <name>` on the Mac, or open Import from iCloud on your iPhone, then look again.")
						.fixedSize(horizontal: false, vertical: true)
				}
			}

			ForEach(visibleEntries) { entry in
				Button {
					begin(entry)
				} label: {
					row(entry)
				}
				.disabled(working || entry.problem != nil)
			}

			Button("Look Again", systemImage: "arrow.clockwise") {
				Task { await library.refresh() }
			}
			.disabled(library.isRefreshing || working)
		} header: {
			Text("Certificates in iCloud")
		} footer: {
			Text("This Apple TV and the Mac must be signed in to the same iCloud account.")
		}

		if hiddenCount > 0 {
			Section {
				Toggle("Show certificates for other servers, or expired (\(hiddenCount))", isOn: $showAll)
			}
		}

		Section {
			Toggle("Remove from iCloud after import", isOn: $removeAfterImport)
		} footer: {
			Text("Apple TV removes its own copy. The file in iCloud Drive stays until you delete it on the Mac.")
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	private func unlockSection(_ entry: AuthBundleEntry) -> some View {
		Section {
			LabeledContent("Certificate", value: entry.name)

			TextField("XXXX-XXXX-XXXX", text: $code)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()

			Button("Import") {
				unlock(entry)
			}
			.disabled(working || code.isEmpty)

			Button("Choose Another Certificate") {
				selected = nil
				failure = nil
				code = ""
			}
			.disabled(working)
		} header: {
			Text("Pairing code")
		} footer: {
			Text("The code `cakectl auth create` printed.")
		}
	}

	/// The imported CA, else the one of the certificates that name this host.
	private var authority: String? {
		caFingerprint ?? AuthBundleEntry.authority(of: library.entries, host: host)
	}

	private var sortedEntries: [AuthBundleEntry] {
		library.entries.sorted { lhs, rhs in
			let left = lhs.relevance(host: host, caFingerprint: authority)
			let right = rhs.relevance(host: host, caFingerprint: authority)

			return left != right ? left > right : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
		}
	}

	/// The bundles that can be used for this server, or all of them when the user asks.
	private var visibleEntries: [AuthBundleEntry] {
		showAll ? sortedEntries : sortedEntries.filter { $0.isEligible(host: host, caFingerprint: authority) }
	}

	private var hiddenCount: Int {
		sortedEntries.count - sortedEntries.filter { $0.isEligible(host: host, caFingerprint: authority) }.count
	}

	private func row(_ entry: AuthBundleEntry) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 16) {
				Text(entry.name)

				if entry.relevance(host: host, caFingerprint: authority) > 0 {
					Text("This server")
						.font(.caption2)
						.padding(.horizontal, 12)
						.padding(.vertical, 2)
						.statusPill(.green)
				}
			}

			if let problem = entry.problem {
				Text(problem)
					.font(.caption)
					.foregroundStyle(.red)
			} else {
				BundleExpiryText(entry: entry)

				if let service = entry.service, let host = service.host {
					Text(service.port.map { "\(host):\($0)" } ?? host)
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	// MARK: Actions

	private func begin(_ entry: AuthBundleEntry) {
		failure = nil
		code = ""

		if entry.isEncrypted {
			selected = entry
		} else {
			unlock(entry)
		}
	}

	private func unlock(_ entry: AuthBundleEntry) {
		working = true
		failure = nil

		let code = entry.isEncrypted ? self.code : nil

		Task {
			defer { working = false }

			do {
				let contents = try await library.open(entry, code: code)
				let header = try entry.header ?? ICloudAuthLibrary.header(ofFileAt: entry.url)

				onImport((contents, header))

				if removeAfterImport {
					// The certificate is imported either way, and what is left goes once it expires.
					try? await library.remove(entry)
				}

				dismiss()
			} catch {
				failure = error.localizedDescription
			}
		}
	}
}
#endif

/// When a listed certificate ends, for both versions of the list.
private struct BundleExpiryText: View {
	let entry: AuthBundleEntry

	var body: some View {
		switch entry.expiry() {
		case .unknown:
			EmptyView()
		case .valid:
			if let date = entry.expiresAt {
				Text("Valid until \(date.formatted(date: .abbreviated, time: .omitted))")
					.font(.caption)
					.foregroundStyle(.secondary)
			}
		case .expiresSoon(let days):
			Text("Expires in \(days) days")
				.font(.caption)
				.foregroundStyle(.orange)
		case .expired:
			Text("Expired")
				.font(.caption)
				.foregroundStyle(.red)
		}
	}
}
