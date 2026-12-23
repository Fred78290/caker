//
//  CreateVirtualMachineView.swift
//  CakerMobile
//
//  A new VM, like Caker.app's wizard: an image from caked's catalog, a URL or the image cache, resources, account, options.
//
import CakerMobileKit
import SwiftUI
import UniformTypeIdentifiers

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
	@State private var cachedID: String
	@State private var cacheError: String?
	@State private var running = false
	@State private var steps: [String] = []
	@State private var fraction: Double?
	@State private var failure: String?
	@State private var importingTemplate = false
	@State private var templateName: String?
	@State private var templateError: String?

	init(session: ServerSession, preset: CachedImage? = nil, onCreated: @escaping (String) -> Void = { _ in }) {
		self.session = session
		self.preset = preset
		self.onCreated = onCreated

		var draft = VirtualMachineDraft(name: Self.randomName())

		// The variables of the last unattended installation, like the Mac's stored provisioning variables.
		draft.provisionVariables = ProvisionVariableStore().load()

		if let preset, let fqn = preset.fqn.first, let source = preset.buildSource {
			draft.image = fqn
			draft.imageSource = source
			Self.applyInstallerDefaults(&draft)
		}

		self._draft = State(initialValue: draft)
		self._source = State(initialValue: preset == nil ? .catalog : .cached)
		self._cachedID = State(initialValue: preset?.id ?? "")
	}

	/// The cache entries a VM can be built from (Caker.app's "Image cache" list, its create button enabled).
	private var buildableCachedImages: [CachedImage] {
		session.cachedImages.filter { $0.buildSource != nil }
	}

	/// The chosen entry: the one picked in the list, else the one the form was opened from.
	private var cachedImage: CachedImage? {
		session.cachedImages.first { $0.id == cachedID } ?? (preset?.id == cachedID ? preset : nil)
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

	/// Why Create is disabled, nil when the form can be sent.
	private var blockingProblem: String? {
		// While the VM is being created it shows up in the service's list (built, not started yet): that is this very creation.
		if running {
			return nil
		}

		return urlError ?? draft.problem(existingNames: Set(session.virtualMachines.map(\.name)), capabilities: session.capabilities)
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
						Section {
							TextField("Name", text: $draft.name)
								.textInputAutocapitalization(.never)
								.autocorrectionDisabled()
						} header: {
							Text("Name")
						} footer: {
							// What blocks Create, where it is seen without scrolling to the options.
							VStack(alignment: .leading, spacing: 4) {
								if let problem = blockingProblem {
									Label(problem, systemImage: "exclamationmark.triangle.fill")
										.font(.footnote)
										.foregroundStyle(.red)
								}

								// The longest name depends on the service (the length of its cake home).
								if let limit = session.capabilities?.maxVirtualMachineNameLength {
									Text("\(draft.name.count)/\(limit)")
										.font(.caption.monospacedDigit())
										.foregroundStyle(draft.name.count > limit ? Color.red : Color.secondary)
								}
							}
						}

						imageSection
						resourcesSection
						portsSection
						sharesSection
						accountSection
						optionsSection
						provisioningSection
					}
					.disabled(running)
				}
				.spacedLabels()
				.onChange(of: running) {
					if running {
						withAnimation {
							proxy.scrollTo(Self.progressID, anchor: .top)
						}
					}
				}
			}
			.navigationTitle("New Virtual Machine")
			.inlineNavigationTitle()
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
						.disabled(blockingProblem != nil)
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

				Text("Cached").tag(Source.cached)
			}
			.pickerStyle(.segmented)
			.onChange(of: source) {
				applySource()

				if source == .cached {
					Task { await loadCache() }
				}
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
				if buildableCachedImages.isEmpty && preset == nil {
					Text(cacheError ?? String(localized: "The image cache has nothing to build a VM from yet. Images caked downloads appear here."))
						.foregroundStyle(.secondary)
				} else {
					Picker("Image", selection: $cachedID) {
						Text("Choose…").tag("")

						ForEach(buildableCachedImages) { image in
							Text("\(image.kindLabel) · \(image.name)").tag(image.id)
						}
					}
					.pickerStyle(.navigationLink)
					.onChange(of: cachedID) {
						applySource()
					}
				}

				if let cachedImage {
					Text(cachedImage.fqn.first ?? "")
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
			ValueStepper(value: $draft.cpuCount, range: 1...32) {
				LabeledContent("CPUs", value: "\(draft.cpuCount)")
			}

			ValueStepper(value: $draft.memoryMiB, range: 512...131_072, step: 512) {
				LabeledContent("Memory", value: ByteCountFormatter.string(fromByteCount: Int64(draft.memoryMiB) * 1_048_576, countStyle: .memory))
			}

			ValueStepper(value: $draft.diskGiB, range: 5...4096, step: 5) {
				LabeledContent("Disk", value: "\(draft.diskGiB) GB")
			}

			if ImageReference.isInstaller(draft.imageSource) {
				Picker("Disk format", selection: $draft.diskFormat) {
					Text("Default").tag(ProtoDiskFormat?.none)
					Text("Raw").tag(ProtoDiskFormat?.some(.rawDisk))
					Text("ASIF").tag(ProtoDiskFormat?.some(.asifDisk))
				}
			}

			Picker("Display size", selection: $draft.displaySize) {
				Text("Default").tag(DisplaySize?.none)

				ForEach(Self.displayPresets, id: \.self) { size in
					Text("\(size.width) × \(size.height)").tag(DisplaySize?.some(size))
				}
			}
		}
	}

	private static let displayPresets = [
		DisplaySize(width: 1280, height: 720), DisplaySize(width: 1280, height: 800), DisplaySize(width: 1440, height: 900), DisplaySize(width: 1920, height: 1080),
		DisplaySize(width: 2560, height: 1440), DisplaySize(width: 3840, height: 2160),
	]

	private var portsSection: some View {
		Section {
			ForEach($draft.portForwards) { $forward in
				VStack(alignment: .leading, spacing: 4) {
					if forward.kind == .port {
						HStack {
							TextField("Mac port", text: $forward.host)
								.keyboardType(.numberPad)

							Image(systemName: "arrow.right")
								.foregroundStyle(.secondary)

							TextField("VM port", text: $forward.guest)
								.keyboardType(.numberPad)

							Picker("Protocol", selection: $forward.proto) {
								ForEach(PortForward.Proto.allCases, id: \.self) { proto in
									Text(proto.rawValue).tag(proto)
								}
							}
							.labelsHidden()
						}
					} else {
						HStack {
							Image(systemName: "powerplug")
								.foregroundStyle(.secondary)

							VStack(alignment: .leading) {
								TextField("Socket on the Mac (~/.docker/run/docker.sock)", text: $forward.hostPath)
								TextField("Socket in the VM (/var/run/docker.sock)", text: $forward.guestPath)
									.foregroundStyle(.secondary)
							}
							.textInputAutocapitalization(.never)
							.autocorrectionDisabled()
							.font(.callout.monospaced())

							Picker("Protocol", selection: $forward.proto) {
								ForEach([PortForward.Proto.tcp, .udp], id: \.self) { proto in
									Text(proto.rawValue).tag(proto)
								}
							}
							.labelsHidden()
						}
					}

					if let problem = forward.problem(capabilities: session.capabilities) {
						Text(problem)
							.font(.caption)
							.foregroundStyle(.red)
					}
				}
			}
			.onDelete { offsets in
				draft.portForwards.remove(atOffsets: offsets)
			}

			Button("Add Port", systemImage: "plus.circle") {
				draft.portForwards.append(PortForward())
			}

			Button("Add Unix Socket", systemImage: "powerplug") {
				draft.portForwards.append(PortForward(hostPath: "", guestPath: ""))
			}

			Menu("Add a Known Service", systemImage: "list.bullet.circle") {
				ForEach(KnownService.Category.allCases, id: \.self) { category in
					Menu(category.title) {
						ForEach(KnownService.services(in: category)) { service in
							Button(service.isSocket ? service.name : "\(service.name) (\(String(service.guestPort)))") {
								addKnownService(service)
							}
						}
					}
				}
			}
		} header: {
			Text("Port forwarding")
		} footer: {
			Text("A port of the Mac that reaches a port of the VM. Leave the VM port empty to use the same number. A Unix socket links a socket of the Mac to one of the VM.")
		}
	}

	/// Adds the service's forward on a free port of the Mac, replacing the empty row that was just added, if any.
	private func addKnownService(_ service: KnownService) {
		draft.portForwards.removeAll { $0.isBlank }

		let used = Set(draft.portForwards.filter { $0.kind == .port }.compactMap { Int($0.host) })

		draft.portForwards.append(PortForward(service: service, avoiding: used))
	}

	private var sharesSection: some View {
		Section {
			ForEach($draft.directoryShares) { $share in
				VStack(alignment: .leading, spacing: 4) {
					TextField("Folder on the Mac (~/Projects)", text: $share.source)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()

					TextField("Folder in the VM (optional)", text: $share.destination)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.foregroundStyle(.secondary)

					Toggle("Read only", isOn: $share.readOnly)

					if let problem = share.problem {
						Text(problem)
							.font(.caption)
							.foregroundStyle(.red)
					}
				}
			}
			.onDelete { offsets in
				draft.directoryShares.remove(atOffsets: offsets)
			}

			Button("Add Shared Folder", systemImage: "plus.circle") {
				draft.directoryShares.append(DirectoryShare())
			}
		} header: {
			Text("Shared folders")
		} footer: {
			Text("The folder is a path on the Mac that runs caked. Without a folder in the VM, caked mounts it in a place of its own.")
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
			Toggle("Dynamic port forwarding", isOn: $draft.dynamicPortForwarding)
			Toggle("Predictable network interface names", isOn: $draft.ifnames)

			if draft.imageSource == .ipsw {
				Toggle("Suspendable", isOn: $draft.suspendable)
			}

			if draft.supportsSeamless {
				Toggle("Seamless windows", isOn: $draft.seamless)
			}
		} header: {
			Text("Options")
		} footer: {
			VStack(alignment: .leading, spacing: 4) {
				if draft.supportsSeamless {
					Text("Seamless windows show the Linux guest's windows on the Mac. The guest needs a cakeagent with seamless support.")
				}

				if let problem = blockingProblem {
					Text(problem)
						.foregroundStyle(.red)
				}
			}
		}
	}

	/// The unattended installation of an ISO or a macOS installer: PackerLite drives the installer with a template.
	@ViewBuilder
	private var provisioningSection: some View {
		if ImageReference.isInstaller(draft.imageSource) {
			Section {
				Toggle("Unattended installation", isOn: $draft.autoinstall)

				if draft.usesProvisioning {
					if draft.imageSource == .iso {
						templateRows
					}

					variableRows
				}
			} header: {
				Text("Provisioning")
			} footer: {
				if draft.usesProvisioning {
					Text(
						draft.imageSource == .iso
							? "caked drives the installer with a PackerLite template. Leave the template empty to use the built-in one of the distribution; give one for another distribution or to change the steps. Variables fill the ${var.name} of the template."
							: "Variables fill the ${var.name} of the macOS template.")
				}
			}
			// No file picker on Apple TV: there the built-in template of the distribution is used.
			#if !os(tvOS)
			.fileImporter(isPresented: $importingTemplate, allowedContentTypes: [.yaml, .plainText, .text]) { result in
				importTemplate(result)
			}
			#endif
		}
	}

	@ViewBuilder
	private var templateRows: some View {
		if draft.provisionTemplate.isEmpty {
			#if !os(tvOS)
			Button("Import Template…", systemImage: "doc.badge.gearshape") {
				importingTemplate = true
			}
			#endif
		} else {
			LabeledContent("Template", value: templateName ?? String(localized: "Custom"))

			Button("Remove Template", systemImage: "xmark.circle", role: .destructive) {
				draft.provisionTemplate = ""
				templateName = nil
			}
		}

		if let templateError {
			Text(templateError)
				.font(.caption)
				.foregroundStyle(.red)
		}
	}

	@ViewBuilder
	private var variableRows: some View {
		ForEach($draft.provisionVariables) { $variable in
			VStack(alignment: .leading, spacing: 4) {
				TextField("Name", text: $variable.key)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()

				Group {
					if variable.isSecret {
						SecureField("Value", text: $variable.value)
					} else {
						TextField("Value", text: $variable.value)
					}
				}
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				.foregroundStyle(.secondary)

				if let problem = variable.problem {
					Text(problem)
						.font(.caption)
						.foregroundStyle(.red)
				}
			}
		}
		.onDelete { offsets in
			draft.provisionVariables.remove(atOffsets: offsets)
		}

		Button("Add Variable", systemImage: "plus.circle") {
			draft.provisionVariables.append(ProvisionVariable())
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

	private func loadCache() async {
		do {
			try await session.reloadCachedImages()
			cacheError = nil

			// An entry removed from the cache since it was chosen must not stay submit-ready. Only while the Cached source is
			// still the one showing: the user may have switched while the reload was pending.
			if source == .cached, cachedID.isEmpty == false, cachedImage == nil {
				cachedID = ""
				applySource()
			}
		} catch {
			guard Task.isCancelled == false else {
				return
			}

			cacheError = error.localizedDescription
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
			if let cachedImage, let fqn = cachedImage.fqn.first, let source = cachedImage.buildSource {
				draft.catalogID = nil
				draft.image = fqn
				draft.imageSource = source
			} else {
				draft.catalogID = nil
				draft.image = ""
			}
		}

		Self.applyInstallerDefaults(&draft)
	}

	private func importTemplate(_ result: Result<URL, Error>) {
		templateError = nil

		do {
			let url = try result.get()
			let scoped = url.startAccessingSecurityScopedResource()

			defer {
				if scoped {
					url.stopAccessingSecurityScopedResource()
				}
			}

			let data = try Data(contentsOf: url)

			guard data.count <= VirtualMachineDraft.maximumTemplateBytes, let text = String(data: data, encoding: .utf8) else {
				templateError = String(localized: "This file is not a provisioning template")
				return
			}

			draft.provisionTemplate = text
			templateName = url.lastPathComponent
		} catch {
			templateError = error.localizedDescription
		}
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

				ProvisionVariableStore().save(draft.usedProvisionVariables)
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


extension KnownService.Category {
	var title: String {
		switch self {
		case .remoteAccess: String(localized: "Remote access")
		case .web: String(localized: "Web")
		case .database: String(localized: "Databases")
		case .messaging: String(localized: "Messaging")
		case .files: String(localized: "File sharing")
		case .infrastructure: String(localized: "Infrastructure")
		}
	}
}
