//
//  CreateVirtualMachineView.swift
//  CakerMobile
//
//  A new VM, like Caker.app's wizard: an image from caked's catalog, a URL or the image cache, resources, account, options.
//
import CakerMobileKit
import SwiftUI

struct CreateVirtualMachineView: View {
	private enum Source: String, CaseIterable, Identifiable {
		case catalog
		case url
		case cached

		var id: String { rawValue }
	}

	let session: ServerSession
	let preset: CachedImage?
	let onCreated: (String) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var draft: VirtualMachineDraft
	@State private var source: Source
	@State private var catalog: [CatalogImage] = []
	@State private var catalogID = ""
	@State private var catalogError: String?
	@State private var urlText = ""
	@State private var running = false
	@State private var steps: [String] = []
	@State private var fraction: Double?
	@State private var failure: String?

	init(session: ServerSession, preset: CachedImage? = nil, onCreated: @escaping (String) -> Void = { _ in }) {
		self.session = session
		self.preset = preset
		self.onCreated = onCreated

		var draft = VirtualMachineDraft(name: Self.randomName())

		if let preset, let fqn = preset.fqn.first, let source = preset.buildSource {
			draft.image = fqn
			draft.imageSource = source
			Self.applyInstallerDefaults(&draft)
		}

		self._draft = State(initialValue: draft)
		self._source = State(initialValue: preset == nil ? .catalog : .cached)
	}

	private static let progressID = "progress"

	/// A name like Caker.app gives a new VM, so a VM can be created without typing one.
	static func randomName() -> String {
		let letters = Array("abcdefghijkmnopqrstuvwxyz")

		return "vm-" + String((0..<5).map { _ in letters.randomElement()! })
	}

	/// An installer gets more resources than a cloud image needs, like the Mac wizard's ISO/IPSW branches.
	static func applyInstallerDefaults(_ draft: inout VirtualMachineDraft) {
		guard ImageReference.isInstaller(draft.imageSource) else {
			return
		}

		draft.cpuCount = max(draft.cpuCount, 4)
		draft.memoryMiB = max(draft.memoryMiB, 4096)
		draft.diskGiB = max(draft.diskGiB, draft.imageSource == .ipsw ? 40 : 30)
	}

	private var catalogByCategory: [(title: String, images: [CatalogImage])] {
		let titles = ["cloud": String(localized: "Cloud images"), "iso": String(localized: "Installers (ISO)"), "ipsw": String(localized: "macOS")]

		return ["cloud", "iso", "ipsw"].compactMap { category in
			let images = catalog.filter { $0.category == category }

			return images.isEmpty ? nil : (titles[category] ?? category, images)
		}
	}

	private var urlError: String? {
		guard source == .url, urlText.isEmpty == false else {
			return nil
		}

		do {
			_ = try ImageReference.source(of: urlText)
			return nil
		} catch {
			return error.localizedDescription
		}
	}

	var body: some View {
		NavigationStack {
			ScrollViewReader { proxy in
				Form {
					// First, so it can be seen while caked works: the fields below are disabled then, and a disabled form
					// can't be scrolled to its end.
					if running || failure != nil {
						progressSection
							.id(Self.progressID)
					}

					Group {
						Section("Name") {
							TextField("Name", text: $draft.name)
								.textInputAutocapitalization(.never)
								.autocorrectionDisabled()
						}

						imageSection
						resourcesSection
						accountSection
						optionsSection
					}
					.disabled(running)
				}
				.onChange(of: running) {
					if running {
						withAnimation {
							proxy.scrollTo(Self.progressID, anchor: .top)
						}
					}
				}
			}
			.navigationTitle("New Virtual Machine")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						dismiss()
					}
					.disabled(running)
				}

				ToolbarItem(placement: .confirmationAction) {
					if running {
						ProgressView()
					} else {
						Button("Create") {
							create()
						}
						.disabled(draft.problem != nil || urlError != nil)
					}
				}
			}
			.task {
				await loadCatalog()
			}
		}
		.interactiveDismissDisabled(running)
	}

	// MARK: Sections

	@ViewBuilder
	private var imageSection: some View {
		Section {
			Picker("Source", selection: $source) {
				Text("Catalog").tag(Source.catalog)
				Text("URL").tag(Source.url)

				if preset != nil {
					Text("Cached").tag(Source.cached)
				}
			}
			.pickerStyle(.segmented)
			.onChange(of: source) {
				applySource()
			}

			switch source {
			case .catalog:
				if catalog.isEmpty {
					if let catalogError {
						Text(catalogError)
							.foregroundStyle(.secondary)
					} else {
						ProgressView()
					}
				} else {
					Picker("Image", selection: $catalogID) {
						Text("Choose…").tag("")

						ForEach(catalogByCategory, id: \.title) { group in
							Section(group.title) {
								ForEach(group.images) { image in
									Text(image.label).tag(image.id)
								}
							}
						}
					}
					.pickerStyle(.navigationLink)
					.onChange(of: catalogID) {
						applySource()
					}
				}
			case .url:
				TextField("https://…/image.img, oci://…, images:alpine/3.21", text: $urlText, axis: .vertical)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.keyboardType(.URL)
					.onChange(of: urlText) {
						applySource()
					}

				if let urlError {
					Text(urlError)
						.font(.caption)
						.foregroundStyle(.red)
				}
			case .cached:
				if let preset {
					LabeledContent(preset.kindLabel, value: preset.name)
					Text(preset.fqn.first ?? "")
						.font(.caption.monospaced())
						.foregroundStyle(.secondary)
				}
			}
		} header: {
			Text("Image")
		} footer: {
			Text("caked downloads the image on the Mac, unless it is already in its cache.")
		}
	}

	private var resourcesSection: some View {
		Section("Resources") {
			Stepper(value: $draft.cpuCount, in: 1...32) {
				LabeledContent("CPUs", value: "\(draft.cpuCount)")
			}

			Stepper(value: $draft.memoryMiB, in: 512...131_072, step: 512) {
				LabeledContent("Memory", value: ByteCountFormatter.string(fromByteCount: Int64(draft.memoryMiB) * 1_048_576, countStyle: .memory))
			}

			Stepper(value: $draft.diskGiB, in: 5...4096, step: 5) {
				LabeledContent("Disk", value: "\(draft.diskGiB) GB")
			}
		}
	}

	private var accountSection: some View {
		Section {
			TextField("User", text: $draft.user)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()

			SecureField("Password", text: $draft.password)

			Toggle("SSH with password", isOn: $draft.sshPasswordAuthentication)

			TextField("SSH public key (optional)", text: $draft.sshAuthorizedKey, axis: .vertical)
				.font(.caption.monospaced())
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				.lineLimit(1...4)
		} header: {
			Text("Account")
		} footer: {
			Text("Without a key, caked puts its own (and the Mac's) public keys in the VM.")
		}
	}

	private var optionsSection: some View {
		Section {
			Toggle("Start after creating", isOn: $draft.start)
			Toggle("Start with the service", isOn: $draft.autostart)
			Toggle("Nested virtualization", isOn: $draft.nested)

			if ImageReference.isInstaller(draft.imageSource) {
				Toggle("Unattended installation", isOn: $draft.autoinstall)
			}
		} header: {
			Text("Options")
		} footer: {
			if let problem = draft.problem {
				Text(problem)
					.foregroundStyle(.red)
			}
		}
	}

	private var progressSection: some View {
		Section("Progress") {
			if let fraction {
				ProgressView(value: fraction)
			}

			ForEach(Array(steps.suffix(6).enumerated()), id: \.offset) { _, step in
				Text(step)
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			if let failure {
				Label(failure, systemImage: "xmark.octagon.fill")
					.foregroundStyle(.red)
			}
		}
	}

	// MARK: Actions

	private func loadCatalog() async {
		do {
			catalog = try await session.loadCatalog()

			if catalog.isEmpty {
				catalogError = String(localized: "This caked service has no catalog: give the image's URL.")
			} else if catalogID.isEmpty, preset == nil, let first = catalog.first(where: { $0.category == "cloud" }) ?? catalog.first {
				catalogID = first.id
				applySource()
			}
		} catch {
			catalogError = error.localizedDescription
		}
	}

	private func applySource() {
		switch source {
		case .catalog:
			guard let image = catalog.first(where: { $0.id == catalogID }) else {
				draft.catalogID = nil
				draft.image = ""
				return
			}

			draft.catalogID = image.id
			draft.image = image.url
			draft.imageSource = image.imageSource
			draft.cpuCount = max(draft.cpuCount, image.minCPU)
			draft.memoryMiB = max(draft.memoryMiB, image.minMemoryMiB)
		case .url:
			draft.catalogID = nil
			draft.image = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
			draft.imageSource = (try? ImageReference.source(of: urlText)) ?? .cloud
		case .cached:
			if let preset, let fqn = preset.fqn.first, let source = preset.buildSource {
				draft.catalogID = nil
				draft.image = fqn
				draft.imageSource = source
			}
		}

		Self.applyInstallerDefaults(&draft)
	}

	private func create() {
		let draft = self.draft

		running = true
		failure = nil
		steps = [String(localized: "Sending the request…")]
		fraction = nil

		Task {
			do {
				try await session.call { connection in
					try await connection.createVirtualMachine(draft) { event in
						Task { @MainActor in
							switch event {
							case .step(let step):
								steps.append(step)
							case .progress(let value):
								fraction = min(max(value, 0), 1)
							case .done:
								steps.append(String(localized: "Done"))
							}
						}
					}
				}

				await session.refresh()
				onCreated(draft.name)
				dismiss()
			} catch {
				failure = error.localizedDescription
			}

			running = false
		}
	}
}
