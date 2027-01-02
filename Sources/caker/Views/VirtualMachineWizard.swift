//
//  VirtualMachineWizard.swift
//  Caker
//
//  Created by Frederic BOLTZ on 26/06/2025.
//
import CakeAgentLib
import CakedLib
import GRPCLib
import NIO
import Steps
import SwiftUI
import Synchronization
import UniformTypeIdentifiers
import Virtualization

typealias OptionalVMLocation = VMLocation?

extension VMImageEntry {
	/// Raises `config`'s CPU count / memory to this entry's `minCPU`/`minMemoryMiB`, if any —
	/// never lowers a value the user already raised above the minimum.
	func applyMinimumResources(to config: inout VirtualMachineConfig) {
		config.cpuCount = max(config.cpuCount, minCPU)
		config.memorySizeInMoB = max(config.memorySizeInMoB, minMemoryMiB)
	}
}

let groups: [String] = [
	"root",
	"daemon",
	"bin",
	"sys",
	"adm",
	"tty",
	"disk",
	"lp",
	"mail",
	"news",
	"uucp",
	"man",
	"proxy",
	"kmem",
	"dialout",
	"fax",
	"voice",
	"cdrom",
	"floppy",
	"tape",
	"sudo",
	"audio",
	"dip",
	"www-data",
	"backup",
	"operator",
	"list",
	"irc",
	"src",
	"shadow",
	"utmp",
	"video",
	"sasl",
	"plugdev",
	"staff",
	"games",
	"users",
	"nogroup",
	"systemd-journal",
	"systemd-network",
	"crontab",
	"systemd-timesync",
	"input",
	"sgx",
	"kvm",
	"render",
	"messagebus",
	"syslog",
	"systemd-resolve",
	"uuidd",
	"_ssh",
	"rdma",
	"tcpdump",
	"landscape",
	"fwupd-refresh",
	"polkitd",
	"admin",
	"netdev",
]

struct ShortImageInfoComparator: SortComparator {
	var order: SortOrder

	func compare(_ lhs: ShortImageInfo, _ rhs: ShortImageInfo) -> ComparisonResult {
		if lhs.description == rhs.description {
			return .orderedSame
		}

		if order == .forward {
			return lhs.description < rhs.description ? .orderedAscending : .orderedDescending
		}

		return lhs.description > rhs.description ? .orderedAscending : .orderedDescending
	}
}

@Observable class VirtualMachineWizardStateObject {
	var currentStep: WizardModel.SelectedItem
	var configValid: Bool
	var password: String
	var showPassword: Bool
	var imageSource: ImageSource
	var remoteImage: String
	var remoteImages: [ShortImageInfo]
	var selectedRemoteImage: ShortImageInfo.ID
	/// The connected caked's catalog, once it arrives (`VirtualMachineWizard.loadImageCatalog()`).
	var cakedImageCatalog: VMImageArchCatalog? = nil

	/// What the ISO/IPSW/cloud pickers offer: caked's catalog, else this app's own, read live so a
	/// `refreshFromGitHub()` that completes while the wizard is open still shows up.
	var imageCatalog: VMImageArchCatalog {
		self.cakedImageCatalog ?? VMImageCatalog.shared.current
	}
	var cloudImageRelease: VMImageEntry
	var isoImageRelease: VMImageEntry
	#if arch(arm64)
		var ipswRelease: VMImageEntry
	#endif
	var createVM: Bool
	var fractionCompleted: Double
	var createVMMessage: String
	var createVMSubtitle: String
	var rootDisk: String
	var mountPoints: MountPoints
	var showDiskFormat: Bool
	var createVirtualMachineTask: Task<Void, Never>?
	var provisioningTemplate: String
	var provisionVars: ProvisionVariables
	var supportedPlatform: SupportedPlatform
	var windowsProductKey: String
	/// Windows guests: the display driver's frame segment (MiB), which bounds the display size (see `WindowsDisplayLimit`)
	var windowsFrameSegmentMiB: Int
	/// Windows guests: log the account on at every start, not only the first one (`WINDOWS_AUTOLOGON`)
	var windowsAutologon: Bool
	/// Windows guests: only drivers signed by Microsoft (`WINDOWS_WHQL_ONLY`): no sound and no display following the window
	var windowsWhqlOnly: Bool

	#if arch(arm64)
		var ipswCatalog: [VMImageEntry] {
			var catalog = [
				VMImageEntry(id: "", label: String(localized: "Custom"), url: "", minCPU: 4, minMemoryMiB: 4096)
			]

			catalog.append(contentsOf: self.imageCatalog.ipsw)

			return catalog
		}
	#endif

	var isoCatalog: [VMImageEntry] {
		var catalog = [
			VMImageEntry(id: "", label: String(localized: "Custom"), url: "", minCPU: 1, minMemoryMiB: 512)
		]

		catalog.append(contentsOf: self.imageCatalog.iso)

		#if !APPSTORE
			catalog.append(VMImageEntry(id: "windows", label: "Windows", url: "", minCPU: 4, minMemoryMiB: 4096))
		#endif

		return catalog
	}

	init(currentStep: WizardModel.SelectedItem) {
		self.currentStep = currentStep
		self.configValid = false
		self.password = String.empty
		self.showPassword = false
		self.imageSource = .qcow2
		self.remoteImage = "ubuntu"
		self.supportedPlatform = .ubuntu
		self.remoteImages = []
		self.selectedRemoteImage = String.empty
		self.cloudImageRelease = VMImageCatalog.shared.cloudImage("ubuntu2604")
		self.isoImageRelease = VMImageCatalog.shared.isoImage("ubuntu2604Server")
		#if arch(arm64)
			self.ipswRelease = VMImageCatalog.shared.ipswImage("macos27")
		#endif
		self.createVM = false
		self.fractionCompleted = 0
		self.createVMMessage = String.empty
		self.createVMSubtitle = String.empty
		self.rootDisk = String.empty
		self.mountPoints = []
		self.showDiskFormat = false
		self.provisioningTemplate = String.empty
		self.provisionVars = ProvisionVariablesStore.load()
		self.windowsProductKey = ""
		self.windowsFrameSegmentMiB = WindowsInstallationMedia.defaultFrameSegmentMiB
		self.windowsAutologon = false
		self.windowsWhqlOnly = false
	}
}

struct WizardVirtualMachineView: NSViewRepresentable {
	public typealias NSViewType = NSView

	private let virtualMachine: VirtualMachine

	init(_ virtualMachine: VirtualMachine) {
		self.virtualMachine = virtualMachine
	}

	public func makeNSView(context: Context) -> NSViewType {
		guard let vzMachineView = self.virtualMachine.vzMachineView else {
			fatalError("No virtual machine view")
		}

		let view = NSView(frame: vzMachineView.bounds)

		view.wantsLayer = true
		//view.layer?.cornerRadius = 10
		view.layer?.masksToBounds = true

		view.addSubview(vzMachineView)
		// Use Auto Layout to scale-fit the subview to its container
		vzMachineView.translatesAutoresizingMaskIntoConstraints = false
		vzMachineView.automaticallyReconfiguresDisplay = false
		NSLayoutConstraint.activate([
			vzMachineView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			vzMachineView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			vzMachineView.topAnchor.constraint(equalTo: view.topAnchor),
			vzMachineView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])

		return view
	}

	public func updateNSView(_ nsView: NSViewType, context: Context) {
	}
}

struct VirtualMachineWizard: View {
	static let wizardQueue = DispatchQueue(label: "VZVirtualMachineQueue", qos: .userInteractive)

	@Environment(\.dismissGlassedSheet) private var dismissGlassedSheet
	@Environment(\.dismiss) private var dismiss
	@Environment(\.openWindow) private var openWindow

	@State private var config: VirtualMachineConfig
	@State private var model: VirtualMachineWizardStateObject
	@State private var diskSizeValueIsInvalid = false
	@State private var allowsOverrideMinimumResources = false
	@State private var provisioningStarted: Bool = false
	@State private var provisionnedVM: VirtualMachine? = nil
	@State private var provisioningRemoteVM: Bool = false
	@State private var provisionInfos: ProgressObserver.ProvisionInfo? = nil
	@State private var vncState: VNCConnectionAppState? = nil
	@State private var wasCancelled: Bool = false
	@State private var wizardID = UUID()
	@FocusState private var windowsProductKeyFocused: Bool
	@State private var windowsProductKeyInvalid: Bool = false

	private let listHeight: CGFloat = 460
	private let fromPreset: Bool
	private let presetImage: String
	private let presetTemplate: TemplateEntry?
	private let presetRemoteImage: (remote: String, image: ImageInfo)?
	private let presetCachedImage: VirtualMachineInfo?
	private let presetContainer: Bool
	private let connectionManager: ConnectionManager
	private let logger = Logger("VirtualMachineWizard")
	private let currentModel: [WizardModel.ItemView]

	var sheet: Bool = false

	private static let randomNameWords: [String] = {
		let fallback = [
			"swift", "brisk", "calm", "lively", "merry", "noble", "bright", "vivid", "quiet", "bold",
			"otter", "falcon", "lynx", "panda", "tiger", "eagle", "wolf", "orca", "fox", "ibis",
		]

		guard let content = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else {
			return fallback
		}

		let words = content.split(separator: "\n").compactMap { line -> String? in
			guard line.count >= 3, line.count <= 8, line.allSatisfy({ ("a"..."z").contains($0) }) else {
				return nil
			}

			return String(line)
		}

		return words.isEmpty ? fallback : words
	}()

	static func generateRandomVMName() -> String {
		let first = randomNameWords.randomElement() ?? "swift"
		let second = randomNameWords.randomElement() ?? "otter"
		return "\(first)-\(second)"
	}

	init(connectionManager: ConnectionManager, sheet: Bool = false, presetTemplate: TemplateEntry? = nil, presetRemoteImage: (remote: String, image: ImageInfo)? = nil, presetCachedImage: VirtualMachineInfo? = nil, presetContainer: Bool = false) {
		let initial = Self.initialState(presetTemplate: presetTemplate, presetRemoteImage: presetRemoteImage, presetCachedImage: presetCachedImage, presetContainer: presetContainer)

		self.sheet = sheet
		self.connectionManager = connectionManager
		self.presetTemplate = presetTemplate
		self.presetRemoteImage = presetRemoteImage
		self.presetCachedImage = presetCachedImage
		self.presetContainer = presetContainer
		self._config = State(initialValue: initial.config)
		self._model = State(initialValue: initial.model)
		self.fromPreset = initial.presetImage != nil
		self.presetImage = initial.presetImage ?? ""
		self.currentModel = WizardModel.currentModel(container: presetContainer)
	}

	/// The state a new wizard starts with. `presetImage` is nil unless a preset was applied.
	private static func initialState(
		presetTemplate: TemplateEntry?, presetRemoteImage: (remote: String, image: ImageInfo)?, presetCachedImage: VirtualMachineInfo?, presetContainer: Bool
	) -> (config: VirtualMachineConfig, model: VirtualMachineWizardStateObject, presetImage: String?) {
		let model = VirtualMachineWizardStateObject(currentStep: WizardModel.currentModel(container: presetContainer).first!.id)

		if let presetCachedImage, let imageSource = CachedImageKind(cacheType: presetCachedImage.type).imageSource, let fqn = presetCachedImage.fqn.first {
			// A cache entry is built through its FQN (the same alias the LXD REST API/WebUI hand to
			// BuildOptions.image), so the build pipeline resolves it against the cache like any other URL.
			var config = VirtualMachineConfig()
			let kind = CachedImageKind(cacheType: presetCachedImage.type)

			config.vmname = Self.generateRandomVMName()
			config.source = imageSource
			config.imageName = fqn
			config.os = kind.os
			config.autoinstall = false
			config.diskFormat = imageSource.supportedDiskFormat(for: .defaultSupportedFormat)

			switch imageSource {
			case .iso:
				let supportedPlatform = SupportedPlatform(rawValue: fqn)

				// Same rule as the ISO picker: "admin" is already used on debian.
				if supportedPlatform == .debian && config.configuredUser == "admin" {
					config.configuredUser = "administrator"
				}

				config.cpuCount = max(config.cpuCount, model.isoImageRelease.minCPU)
				config.memorySizeInMoB = max(config.memorySizeInMoB, model.isoImageRelease.minMemoryMiB)
				model.showDiskFormat = true
				model.supportedPlatform = supportedPlatform
				config.diskSizeInGiB = max(config.diskSizeInGiB, supportedPlatform == .windows ? 64 : 20)
			case .qcow2:
				config.cpuCount = max(config.cpuCount, model.cloudImageRelease.minCPU)
				config.memorySizeInMoB = max(config.memorySizeInMoB, model.cloudImageRelease.minMemoryMiB)
				model.supportedPlatform = SupportedPlatform(rawValue: fqn)
			#if arch(arm64)
				case .ipsw:
					config.cpuCount = max(config.cpuCount, model.ipswRelease.minCPU)
					config.memorySizeInMoB = max(config.memorySizeInMoB, model.ipswRelease.minMemoryMiB)
					config.diskSizeInGiB = max(config.diskSizeInGiB, 40)
					model.showDiskFormat = true
					model.supportedPlatform = .macos
			#endif
			default:
				break
			}

			model.imageSource = imageSource

			return (config, model, presetCachedImage.name)
		} else if presetContainer {
			// Opened from the containers: a container is built from an OCI (Docker) image
			var config = VirtualMachineConfig()

			config.vmname = Self.generateRandomVMName()
			config.source = .oci
			config.imageName = String.empty
			config.os = .linux
			config.autoinstall = false
			// No password is asked for a container, and Create would wait for one with this on
			config.clearPassword = false
			config.diskFormat = .raw
			model.imageSource = .oci
			model.supportedPlatform = .unknown
			model.showDiskFormat = false

			return (config, model, nil)
		} else if let presetTemplate {
			var config = VirtualMachineConfig()

			config.source = .template
			config.imageName = presetTemplate.fqn
			config.vmname = presetTemplate.name

			model.imageSource = .template

			return (config, model, presetTemplate.name)
		} else if let presetRemoteImage {
			var config = VirtualMachineConfig()

			config.vmname = Self.generateRandomVMName()
			config.source = .stream
			config.diskFormat = .raw
			config.os = .linux
			config.imageName = "\(presetRemoteImage.remote)://\(presetRemoteImage.image.fingerprint)"

			let image = ShortImageInfo(presetRemoteImage.image)

			model.imageSource = .stream
			model.remoteImage = presetRemoteImage.remote
			model.selectedRemoteImage = presetRemoteImage.image.fingerprint
			model.remoteImages = [image]
			model.supportedPlatform = SupportedPlatform(rawValue: presetRemoteImage.image.name)

			return (config, model, image.description)
		} else {
			var config = VirtualMachineConfig()

			config.vmname = Self.generateRandomVMName()
			config.source = .qcow2

			let defaultCloudImage = VMImageCatalog.shared.cloudImage("ubuntu2604")

			config.imageName = defaultCloudImage.url
			config.os = .linux
			defaultCloudImage.applyMinimumResources(to: &config)

			model.imageSource = .qcow2
			model.cloudImageRelease = defaultCloudImage
			model.supportedPlatform = .ubuntu

			return (config, model, nil)
		}
	}

	@ViewBuilder
	func content(_ currentStep: WizardModel.SelectedItem) -> some View {
		switch currentStep {
		case .container:
			chooseContainer()
		case .name:
			chooseVMName()
		case .os:
			chooseOSImage()
		case .cpuAndRam:
			generalSettings()
		case .sharing:
			mountsView()
		case .disk:
			diskAttachementView()
		case .network:
			networksView()
		case .ports:
			forwardPortsView()
		case .sockets:
			socketsView()
		}
	}

	@ViewBuilder
	func Content(currentStep: WizardModel.SelectedItem) -> some View {
		self.content(currentStep).scrollDisabled(true)
	}

	@discardableResult
	private func cleanup() -> Bool {
		let result = self.provisioningStarted

		self.provisionnedVM = nil
		self.provisioningRemoteVM = false
		self.provisionInfos = nil
		self.vncState = nil
		self.model.createVM = false
		self.model.createVMMessage = String.empty
		self.model.createVMSubtitle = String.empty
		self.provisioningStarted = false

		return result
	}

	/// Puts the wizard back in the state `init` builds, with a new `wizardID` for the next build.
	private func resetToInitialState() {
		let initial = Self.initialState(presetTemplate: self.presetTemplate, presetRemoteImage: self.presetRemoteImage, presetCachedImage: self.presetCachedImage, presetContainer: self.presetContainer)

		self.cleanup()
		self.config = initial.config
		self.model = initial.model
		self.wizardID = UUID()
		self.diskSizeValueIsInvalid = false
		self.allowsOverrideMinimumResources = false
		self.wasCancelled = false
		self.validateConfig(config: initial.config)
		self.loadImageCatalog()
	}

	/// Replaces the pickers' local catalog with the connected caked's, so they offer what that caked's
	/// host can build (its architecture, its `<CAKE_HOME>/VMImages.json`). Keeps the local one in `.app`
	/// mode, on error (e.g. a caked without the `Aliases` RPC) or when caked sends nothing usable.
	private func loadImageCatalog() {
		let connectionManager = self.connectionManager

		guard connectionManager.connectionMode != .app else {
			return
		}

		Task {
			do {
				if let catalog = try await connectionManager.loadImageCatalog() {
					self.applyImageCatalog(catalog)
				}
			} catch {
				self.logger.warn("Unable to load the image catalog from caked, using the local one: \(error)")
			}
		}
	}

	/// Switches the pickers to `catalog`, keeping each selection by id (else the category's first entry).
	/// The config follows only while it still uses the previous entry's URL, so a URL the user typed, a
	/// chosen file or a preset image is left alone.
	private func applyImageCatalog(_ catalog: VMImageArchCatalog) {
		guard self.model.createVM == false else {
			return
		}

		let previous: VMImageEntry?

		switch self.model.imageSource {
		case .qcow2: previous = self.model.cloudImageRelease
		case .iso: previous = self.model.isoImageRelease
		#if arch(arm64)
			case .ipsw: previous = self.model.ipswRelease
		#endif
		default: previous = nil
		}

		self.model.cakedImageCatalog = catalog
		self.model.cloudImageRelease = Self.entry(like: self.model.cloudImageRelease, in: catalog.cloud)
		self.model.isoImageRelease = Self.entry(like: self.model.isoImageRelease, in: catalog.iso)
		#if arch(arm64)
			self.model.ipswRelease = Self.entry(like: self.model.ipswRelease, in: catalog.ipsw)
		#endif

		let selected: VMImageEntry?

		switch self.model.imageSource {
		case .qcow2: selected = self.model.cloudImageRelease
		case .iso: selected = self.model.isoImageRelease
		#if arch(arm64)
			case .ipsw: selected = self.model.ipswRelease
		#endif
		default: selected = nil
		}

		if let previous, let selected, self.config.imageName == previous.url {
			self.config.imageName = selected.url
			selected.applyMinimumResources(to: &self.config)
		}

		self.validateConfig(config: self.config)
	}

	private static func entry(like current: VMImageEntry, in entries: [VMImageEntry]) -> VMImageEntry {
		entries.first { $0.id == current.id } ?? entries.first ?? current
	}

	var body: some View {
		if #unavailable(macOS 15.0) {
			HostingWindowFinder { window in
				if let window = window {
					window.standardWindowButton(.zoomButton)?.isEnabled = self.model.createVM == false
					window.standardWindowButton(.closeButton)?.isEnabled = self.model.createVM == false
					window.standardWindowButton(.miniaturizeButton)?.isEnabled = self.model.createVM == false
				}
			}
		}

		self.Body()
			.onReceive(PackerLiteEngine.provisionedStartNotification) { notification in
				self.logger.debug("Notification - provisionedStartNotification")
				if self.isMyNotification(notification), let virtualMachine = notification.object as? VirtualMachine {
					self.provisioningStarted = true

					#if DEBUG_PAKERLITE
						self.openWindow(id: "Debug PackerLite", value: self.wizardID)
					#else
						self.provisionnedVM = virtualMachine
					#endif
				}
			}
			.onReceive(PackerLiteEngine.provisionedTerminatedNotification) { notification in
				self.logger.debug("Notification - provisionedTerminatedNotification")
				if self.isMyNotification(notification) {
					self.provisionnedVM = nil
				}
			}
			#if !APPSTORE
				.onReceive(VMBuilder.WinPEStartNotification) { notification in
					self.logger.debug("Notification - WinPEStartNotification")
					if self.provisioningStarted == false, self.isMyNotification(notification), let virtualMachine = notification.object as? VirtualMachine {
						self.provisioningStarted = true
						self.provisionnedVM = virtualMachine
					}
				}
				.onReceive(VMBuilder.WinPETerminatedNotification) { notification in
					self.logger.debug("Notification - WinPETerminatedNotification")
					if self.isMyNotification(notification), self.config.autoinstall == false {
						self.provisionnedVM = nil
					}
				}
			#endif
			#if arch(arm64)
				.onReceive(VMBuilder.IPSWStartNotification) { notification in
					self.logger.debug("Notification - IPSWStartNotification")
					if self.provisioningStarted == false, self.isMyNotification(notification), let virtualMachine = notification.object as? VirtualMachine {
						self.provisioningStarted = true

						#if DEBUG_PAKERLITE
							self.openWindow(id: "Debug PackerLite", value: self.wizardID)
						#else
							self.provisionnedVM = virtualMachine
						#endif
					}
				}
				.onReceive(VMBuilder.IPSWTerminatedNotification) { notification in
					self.logger.debug("Notification - IPSWTerminatedNotification")
					if self.isMyNotification(notification), self.config.autoinstall == false {
						self.provisionnedVM = nil
					}
				}
			#endif

			.onAppear {
				// The "New virtual machine" window is a `Window` scene: closing and reopening it keeps this
				// view's state and doesn't call init again, so start over as a new wizard. A sheet is a new view.
				if self.sheet == false && self.model.createVM == false {
					self.resetToInitialState()
				} else {
					self.validateConfig(config: self.config)
					self.loadImageCatalog()
				}
			}
			.onDisappear {
				self.model.createVirtualMachineTask?.cancel()
			}
			.windowMinimizeBehavior(self.model.createVM ? .disabled : .automatic)
			.windowDismissBehavior(self.model.createVM ? .disabled : .automatic)
		//.windowResizeBehavior(self.model.createVM ? .disabled : .automatic)
	}

	func isMyNotification(_ notification: Notification) -> Bool {
		notification.userInfo?["wizardID"] as? UUID == self.wizardID
	}

	func TabBar() -> some View {
		let tabBar = MultiplatformTabBar(selection: $model.currentStep, tabPosition: .top, barHorizontalAlignment: .center)

		self.currentModel.forEach { item in
			tabBar.tab(title: item.title, systemName: item.systemImage, tag: item.id) {
				self.Content(currentStep: item.id)
			}
		}

		return tabBar
	}

	@ViewBuilder
	func Body() -> some View {
		if self.sheet {
			VStack(spacing: 12) {
				if let provisionnedVM = self.provisionnedVM {
					GeometryReader { geom in
						WizardVirtualMachineView(provisionnedVM)
							.disabled(true)
							.frame(width: geom.size.width, height: (geom.size.width * CGFloat(config.display.height)) / CGFloat(config.display.width))
					}
				} else if let vncState = self.vncState {
					GeometryReader { geom in
						vncState.view(geom.size)
					}
				} else {
					TabBar()
				}
				Footer()
			}
		} else {
			VStack(spacing: 12) {
				if let provisionnedVM = self.provisionnedVM {
					GeometryReader { geom in
						WizardVirtualMachineView(provisionnedVM)
							.disabled(true)
							.frame(width: geom.size.width, height: (geom.size.width * CGFloat(config.display.height)) / CGFloat(config.display.width))
					}
				} else if let vncState = self.vncState {
					GeometryReader { geom in
						vncState.view(geom.size)
					}
				} else {
					Content(currentStep: self.model.currentStep)
				}
				Footer()
			}
			.toolbar {
				if self.provisionnedVM == nil {
					ToolbarSettings($model.currentStep, items: self.currentModel, placement: .principal)
				}
			}
			.toolbarTitleDisplayMode(.inlineLarge)
		}
	}

	func Footer() -> some View {
		VStack(spacing: 0) {
			if self.model.createVM {
				VStack(alignment: .center, spacing: 6) {
					HStack(spacing: 6) {
						Image(systemName: "gearshape.2")
							.foregroundStyle(.secondary)
							.font(.callout)
						Text(self.model.createVMMessage)
							.font(.callout)
							.foregroundStyle(.secondary)
					}
					ProgressView(value: self.model.fractionCompleted)
						.frame(width: 320)
						.tint(.accentColor)
					Text(self.model.createVMSubtitle)
						.font(.caption)
						.foregroundStyle(.secondary)
				}
				.padding(.vertical, 10)
			}

			Divider()

			HStack {
				HStack(spacing: 6) {
					Button {
						self.previousStep()
					} label: {
						HStack(spacing: 4) {
							Image(systemName: "chevron.left")
							Text("Previous")
						}.frame(width: 90)
					}
					.withButtonStyle(.bordered)
					.disabled(self.hasPrevious == false || self.model.createVM)

					Button {
						self.nextStep()
					} label: {
						HStack(spacing: 4) {
							Text("Next")
							Image(systemName: "chevron.right")
						}.frame(width: 70)
					}
					.withButtonStyle(.bordered)
					.disabled(self.hasNext == false || self.model.createVM)
				}
				.frame(maxWidth: .infinity, alignment: .center)

				HStack(spacing: 8) {
					Button {
						self.closeWindow()
					} label: {
						Text("Cancel").frame(width: 80)
					}
					.withButtonStyle(.bordered)

					AsyncButton { done in
						self.model.createVirtualMachineTask = Task {
							await openVirtualMachine(done)
						}
					} label: {
						Text("Create").frame(width: 80)
					}
					.withButtonStyle(.borderedProminent)
					.disabled(self.model.configValid == false)
				}
			}
			.padding(EdgeInsets(top: 10, leading: 16, bottom: 16, trailing: 16))
		}
		.onChange(of: config) { _, newValue in
			self.validateConfig(config: newValue)
		}
	}

	func generalSettings() -> some View {
		// A container has no screen
		var showSizeView: Bool = self.presetContainer == false

		if self.model.supportedPlatform == .windows && self.model.windowsWhqlOnly {
			showSizeView = false
		}

		return VStack {
			Form {
				self.cpuCountAndMemoryView()
				self.optionsView()
				if showSizeView {
					self.displaySizeView()
				}
			}.formStyle(.grouped)
		}.frame(maxHeight: .infinity)
	}

	/// The CPU/memory floor the sliders (and `validateConfig`) should enforce for the currently
	/// selected image — the entry's own `minCPU`/`minMemoryMiB` for `.iso`/`.qcow2`, the `.ipsw`
	/// case's own fixed minimums, or the generic floor for sources with no catalog entry. Without
	/// this, `applyMinimumResources(to:)` only raises the config once at selection time — the
	/// slider would still let the user drag straight back down below the image's minimum.
	var minimumCPUCount: UInt16 {
		guard allowsOverrideMinimumResources == false else {
			return 1
		}

		switch model.imageSource {
		case .iso: return model.isoImageRelease.minCPU
		case .qcow2: return model.cloudImageRelease.minCPU
		#if arch(arm64)
			case .ipsw: return model.ipswRelease.minCPU
		#endif
		default: return 1
		}
	}

	var minimumMemoryInMiB: UInt64 {
		guard allowsOverrideMinimumResources == false else {
			return 512
		}

		switch model.imageSource {
		case .iso: return model.isoImageRelease.minMemoryMiB
		case .qcow2: return model.cloudImageRelease.minMemoryMiB
		#if arch(arm64)
			case .ipsw: return model.ipswRelease.minMemoryMiB
		#endif
		default: return 512
		}
	}

	func cpuCountAndMemoryView() -> some View {
		Section("CPU & Memory") {
			let cpuLowerBound: UInt16 = self.minimumCPUCount
			let cpuUpperBound: UInt16 = max(cpuLowerBound, UInt16(System.coreCount))
			let cpuRange: ClosedRange<UInt16> = cpuLowerBound...cpuUpperBound
			let memoryLowerBound: UInt64 = self.minimumMemoryInMiB
			let memoryUpperBound: UInt64 = max(memoryLowerBound, ProcessInfo().physicalMemory / MoB)
			let totalMemoryRange: ClosedRange<UInt64> = memoryLowerBound...memoryUpperBound

			VStack(alignment: .leading, spacing: 4) {
				HStack {
					Text("CPU count")
					Spacer()
					if config.cpuCount == 1 {
						Text("1 core")
							.monospacedDigit()
							.foregroundStyle(Color.secondary)
					} else {
						Text("\(config.cpuCount) cores")
							.monospacedDigit()
							.foregroundStyle(Color.secondary)
					}
				}
				VStack {
					Slider(
						value: Binding(
							get: { Double($config.cpuCount.wrappedValue) },
							set: { $config.cpuCount.wrappedValue = UInt16($0.rounded()) }
						),
						in: Double(cpuRange.lowerBound)...Double(cpuRange.upperBound),
						step: 1
					) {
						Text("CPU count")
					}
					.labelsHidden()
					.disabled(self.model.createVM)
					HStack {
						Text("\(cpuRange.lowerBound)").font(.caption).foregroundStyle(Color.secondary)
						Spacer()
						Text("\(cpuRange.upperBound)").font(.caption).foregroundStyle(Color.secondary)
					}
				}
			}
			.padding(.vertical, 2)

			VStack(alignment: .leading, spacing: 4) {
				HStack {
					Text("Memory size")
					Spacer()
					Text(ByteCountFormatter.string(fromByteCount: Int64(config.memorySize), countStyle: .memory))
						.monospacedDigit()
						.foregroundStyle(Color.secondary)
				}
				VStack {
					Slider(
						value: Binding(
							get: { Double($config.memorySizeInMoB.wrappedValue) },
							set: { $config.memorySizeInMoB.wrappedValue = UInt64($0.rounded()) }
						),
						in: Double(totalMemoryRange.lowerBound)...Double(totalMemoryRange.upperBound),
						step: 256
					) {
						Text("Memory size")
					}
					.labelsHidden()
					.disabled(self.model.createVM)
					HStack {
						Text(ByteCountFormatter.string(fromByteCount: Int64(totalMemoryRange.lowerBound * MoB), countStyle: .memory))
							.font(.caption).foregroundStyle(Color.secondary)
						Spacer()
						Text(ByteCountFormatter.string(fromByteCount: Int64(totalMemoryRange.upperBound * MoB), countStyle: .memory))
							.font(.caption).foregroundStyle(Color.secondary)
					}
				}
			}
			.padding(.vertical, 2)

			Toggle("Allow override minimum resources", isOn: $allowsOverrideMinimumResources)
				.disabled(self.model.createVM)
				.padding(.vertical, 2)
		}
	}

	func optionsView() -> some View {
		Section("Options") {
			VStack(alignment: .leading) {
				Toggle("Autostart", isOn: $config.autostart).disabled(self.model.createVM)
				Toggle("Dynamic forward ports", isOn: $config.dynamicPortForwarding).disabled(self.model.createVM)
				if self.presetContainer == false {
					Toggle("Refit display", isOn: $config.displayRefit).disabled(self.model.createVM || (self.model.supportedPlatform == .windows && self.model.windowsWhqlOnly))
				}
				Toggle("Nested virtualization", isOn: $config.nestedVirtualization).disabled(self.model.createVM)
				Toggle("Use network ifnames", isOn: $config.ifname).disabled(self.model.createVM)

				if self.model.imageSource.isMacOS {
					Toggle("Suspendable", isOn: $config.suspendable).disabled(self.model.createVM)
				}

				// The cloud-init seed that installs the compositor is made when the VM is built, so this can't be changed later from here.
				if self.presetContainer == false && self.model.imageSource.isMacOS == false && self.model.imageSource != .template && self.model.supportedPlatform != .windows {
					Toggle("Seamless windows", isOn: $config.seamless).disabled(self.model.createVM)
					Text("Show the Linux guest's windows on your desktop. Needs a cakeagent with seamless windows support in the guest.")
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}
		}
	}

	func displaySizeView() -> some View {
		Section("Display size") {
			VStack(alignment: .leading) {
				HStack {
					Text("Width")
					Spacer()
					TextField(String.empty, value: $config.display.width, format: .number)
						.rounded(.center)
						.frame(width: 50)
						.disabled(self.model.createVM)
				}
				HStack {
					Text("Height")
					Spacer()
					TextField(String.empty, value: $config.display.height, format: .number)
						.rounded(.center)
						.frame(width: 50)
						.disabled(self.model.createVM)
				}
			}
		}
	}

	@ViewBuilder
	func chooseContainer() -> some View {
		let diskRange: ClosedRange<UInt64> = 5...UInt64(UInt16.max)

		Form {
			Section {
				TextField("Container name", value: $config.vmname, format: .optional)
					.rounded(.leading)
					.disabled(self.model.createVM)
					.onChange(of: config.vmname) {
						self.validateConfig(config: self.config)
					}

			} header: {
				HStack {
					Text("Container name")
					Spacer()
					Text("\((config.vmname ?? String.empty).count)/\(URL.maxVirtualMachineNameLength)")
						.font(.caption)
						.foregroundStyle((config.vmname ?? String.empty).count > URL.maxVirtualMachineNameLength ? .red : .secondary)
				}
			}

			Section {
				TextField("OCI Image", text: $config.imageName)
					.rounded(.leading)
					.disabled(self.model.createVM)
			} header: {
				Text("OCI Image")
			}

			Section("Root disk") {
				HStack {
					Text("Disk size (GiB)")
					Spacer()
					HStack {
						TextField(String.empty, value: $config.diskSizeInGiB, format: .number)
							.rounded(.center)
							.frame(width: 50)
							.disabled(self.model.createVM)
							.foregroundStyle(diskSizeValueIsInvalid ? Color.red : Color.primary)
							.onChange(of: config.diskSizeInGiB) { oldValue, newValue in
								let clamped = max(newValue, self.config.source.isMacOS ? 40 : 5)
								self.diskSizeValueIsInvalid = clamped != newValue
							}
						Stepper(value: $config.diskSizeInGiB, in: diskRange, step: 1) {

						}
						.labelsHidden()
						.disabled(self.model.createVM)
					}
				}
			}
		}.formStyle(.grouped)
	}

	@ViewBuilder
	func chooseVMName() -> some View {
		Form {
			Section {
				TextField("Virtual machine name", value: $config.vmname, format: .optional)
					.rounded(.leading)
					.disabled(self.model.createVM)
					.onChange(of: config.vmname) {
						self.validateConfig(config: self.config)
					}

			} header: {
				HStack {
					Text("Virtual machine name")
					Spacer()
					Text("\((config.vmname ?? String.empty).count)/\(URL.maxVirtualMachineNameLength)")
						.font(.caption)
						.foregroundStyle((config.vmname ?? String.empty).count > URL.maxVirtualMachineNameLength ? .red : .secondary)
				}
			}

			Section("Administrator settings") {
				LabeledContent("Administator name") {
					TextField("User name", text: $config.configuredUser)
						.rounded(.leading)
						.disabled(self.model.createVM)
				}

				LabeledContent("Administator password") {
					HStack {
						if self.model.showPassword {
							TextField("Password", value: $config.configuredPassword, format: .optional)
								.rounded(.leading)
								.disabled(self.model.createVM)
						} else {
							SecureField("Password", text: $model.password)
								.rounded(.leading)
								.disabled(self.model.createVM)
								.onChange(of: self.model.password) { _, newValue in
									if newValue.isEmpty {
										config.configuredPassword = nil
									} else {
										config.configuredPassword = newValue
									}
								}
						}
					}.overlay(alignment: .trailing) {
						Image(systemName: self.model.showPassword ? "eye.fill" : "eye.slash.fill")
							.padding()
							.onTapGesture {
								self.model.showPassword.toggle()
							}
					}
				}

				LabeledContent("SSH Public key") {
					HStack {
						TextField("SSH Public key", value: $config.sshAuthorizedKey, format: .optional)
							.rounded(.leading)
							.disabled(self.model.createVM)
						Button(action: {
							if let sshPublicKey = chooseDocument(String(localized: "Choose a public ssh key"), ofType: UTType.sshPublicKey, showsHiddenFiles: true), let sshPublicKey = try? sshPublicKey.stringContent() {
								self.config.sshAuthorizedKey = sshPublicKey
							}
						}) {
							Image(systemName: "key")
						}
						.withButtonStyle(.borderless)
						.disabled(self.model.createVM)
					}
				}

				Toggle("SSH with password", isOn: $config.clearPassword).disabled(self.model.createVM)

				if self.missingMandatoryPassword(config: self.config) {
					Text("Automatic installation logs in over SSH with this password: set a password and turn on SSH with password.")
						.font(.callout)
						.foregroundStyle(Color.red)
				}

				LabeledContent("Administator group") {
					HStack {
						Spacer()
						Picker("Main group", selection: $config.configuredGroup) {
							ForEach(groups, id: \.self) { name in
								Text(name).tag(name)
							}
						}
						.pickerStyle(.menu)
						.disabled(self.model.createVM)
						.labelsHidden()
					}.frame(width: 100)
				}
			}

		}.formStyle(.grouped)
	}

	func chooseOSImage() -> some View {
		Form {
			if self.fromPreset {
				Section("Preset image source") {
					LabeledContent("From source") {
						Text(self.model.imageSource.description)
					}
					LabeledContent("Preset image") {
						Text(presetImage)
					}
					LabeledContent("FQN") {
						Text(config.imageName)
					}
				}

				// A cached ISO/IPSW preset is an installer image, so it gets the same provisioning options as a manually chosen one.
				if self.model.imageSource.supportProvisionning {
					Section {
						VStack(alignment: .leading) {
							if self.model.imageSource == .iso {
								let platform = SupportedPlatform(rawValue: self.config.imageName)
								let hasBuiltInTemplate = PackerLiteTemplateResolver.hasBuiltInLinuxTemplate(for: platform)

								LabeledContent(hasBuiltInTemplate ? "Provisioning template (optional)" : "Provisioning template") {
									HStack {
										TextField("", text: $model.provisioningTemplate)
											.frame(width: 300)
											.rounded(.leading)
											.disabled(self.model.createVM)
										Button(action: {
											if let provisioningTemplate = chooseYAML() {
												model.provisioningTemplate = provisioningTemplate
											}
										}) {
											Image(systemName: "document.badge.gearshape")
										}
										.disabled(self.model.createVM)
										.withButtonStyle(.borderless)
									}
								}
								Text(hasBuiltInTemplate ? "Leave empty to use the built-in \(platform.rawValue) template or provide a custom one provisioning template" : "Provide a custom one provisioning template")
									.font(.caption)
									.foregroundStyle(.secondary)
								Toggle("Auto configuration with provisioning", isOn: $config.autoinstall).disabled(self.model.createVM)
							} else {
								Toggle("Configure automatically the system", isOn: $config.autoinstall).disabled(self.model.createVM)
							}

							provisionVariablesSection
						}
					}
				}
			} else {
				Section {
					switch self.model.imageSource {
					case .raw:
						if AppState.shared.connectionMode == .app {
							LabeledContent("Choose a local image disk.") {
								HStack {
									TextField("OS Image", text: $config.imageName)
										.rounded(.leading)
										.disabled(self.model.createVM)

									Button(action: {
										if let imageName = chooseDiskImage(ofType: UTType.diskImage) {
											self.config.imageName = "file://\(imageName)"
											self.model.supportedPlatform = SupportedPlatform(rawValue: self.config.imageName)
										}
									}) {
										Image(systemName: "document.badge.gearshape")
									}
									.withButtonStyle(.borderless)
									.disabled(self.model.createVM)
								}
							}
						} else {
							LabeledContent("Raw image url.") {
								TextField("URL", text: $config.imageName)
									.rounded(.leading)
									.disabled(self.model.createVM)
							}
						}
					case .iso:
						VStack(alignment: .leading, spacing: 8) {
							LabeledContent {
								if AppState.shared.connectionMode == .app {
									HStack {
										TextField("Choose an ISO image disk.", text: $config.imageName)
											.frame(width: self.model.supportedPlatform == .windows ? 500 : 300)
											.rounded(.leading)
											.disabled(self.model.createVM)

										Button(action: {
											if let imageName = chooseDiskImage(ofTypes: [UTType.iso9660, UTType.cdr]) {
												self.config.imageName = "file://\(imageName)"
												self.model.supportedPlatform = SupportedPlatform(rawValue: self.config.imageName)
											}
										}) {
											Image(systemName: "document.badge.gearshape")
										}
										.disabled(self.model.createVM)
										.withButtonStyle(.borderless)
									}
								} else {
									TextField("Bootable iso url.", text: $config.imageName)
										.frame(width: self.model.supportedPlatform == .windows ? 540 : 340)
										.rounded(.leading)
										.disabled(self.model.createVM)
								}
							} label: {
								let imageCatalog = model.isoCatalog

								Picker("Preconfigured ISO", selection: $model.isoImageRelease) {
									ForEach(imageCatalog) { os in
										Text(os.label).tag(os)
									}
								}
								.pickerStyle(.menu)
								.disabled(self.model.createVM || imageCatalog.isEmpty)
								.labelsHidden()
								.onChange(of: model.isoImageRelease) { _, newValue in
									let plateform = SupportedPlatform(rawValue: newValue.label)

									self.config.imageName = newValue.url
									self.model.supportedPlatform = plateform

									newValue.applyMinimumResources(to: &self.config)

									if plateform == .windows {
										config.diskSizeInGiB = max(config.diskSizeInGiB, 64)
									} else {
										// Admin is already used on debian
										if plateform == .debian && self.config.configuredUser == "admin" {
											self.config.configuredUser = "administrator"
										}
									}
								}
							}

							if self.model.supportedPlatform == .windows {
								if Bundle.isApplicationSandboxed {
									Text("Windows installation is not available in the App Store build").font(.callout).foregroundStyle(Color.red)
								} else {
									LabeledContent("Product key") {
										VStack(alignment: .leading, spacing: 2) {
											TextField("", text: $model.windowsProductKey)
												.focused($windowsProductKeyFocused)
												.frame(width: 522)
												.rounded(.leading)
												.disabled(self.model.createVM)
												.onChange(of: windowsProductKeyFocused) { _, focused in
													// Validate when the field is left, unless it is empty (the key is optional)
													if focused == false {
														let key = self.model.windowsProductKey
														self.windowsProductKeyInvalid = key.isEmpty == false && WindowsInstallationMedia.productKeyIsValid(key) == false
													}
												}
												.onChange(of: model.windowsProductKey) { _, key in
													if key.isEmpty {
														self.windowsProductKeyInvalid = false
													}
												}

											if windowsProductKeyInvalid {
												Text("Invalid product key: expected XXXXX-XXXXX-XXXXX-XXXXX-XXXXX")
													.font(.caption)
													.foregroundStyle(.red)
											}
										}
									}

									// The biggest display Windows accepts is this many MiB at 4 bytes a pixel: 64 holds 5120x3200
									if model.windowsWhqlOnly == false {
										LabeledContent("Display buffer size") {
											Picker("", selection: $model.windowsFrameSegmentMiB) {
												ForEach(WindowsInstallationMedia.frameSegmentChoicesMiB, id: \.self) { mib in
													Text("\(mib) MB").tag(mib)
												}
											}
											.labelsHidden()
											.pickerStyle(.menu)
											.frame(width: 120)
											.disabled(self.model.createVM || self.model.windowsWhqlOnly)
										}
									}

									// Without it Windows logs on once, to finish setup, and then waits at the lock screen: nothing that has to
									// run in the user's session at start (the display following the window size) works until someone logs on
									Toggle("Log on automatically", isOn: $model.windowsAutologon)
										.help("Windows signs the account in by itself at every start. The password is then kept in the guest's registry in clear text.")
										.disabled(self.model.createVM)

									// Caker's own drivers are test-signed (a trusted throwaway certificate and a "Test Mode" desktop); without
									// them the display can't follow the window and there is no sound
									Toggle("Use only WHQL-signed drivers (no sound, no display resizing)", isOn: $model.windowsWhqlOnly)
										.help("Installs only the drivers Microsoft signed, from virtio-win. No test-signing mode and no \"Test Mode\" watermark, but no sound, and the guest's display keeps its size: the window can't be resized.")
										.disabled(self.model.createVM)
										.onChange(of: model.windowsWhqlOnly) { _, whql in
											if whql {
												self.config.displayRefit = false
											}
										}
								}
							} else {
								// Alpine/Ubuntu/Fedora/CentOS/RHEL/openSUSE/Debian ship a built-in template (see
								// PackerLiteTemplateResolver) auto-selected from the detected platform, so the
								// picker below is only required to override it or for a platform with no default.
								let hasBuiltInTemplate = PackerLiteTemplateResolver.hasBuiltInLinuxTemplate(for: self.model.supportedPlatform)

								LabeledContent(hasBuiltInTemplate ? "Provisioning template (optional)" : "Provisioning template") {
									HStack {
										TextField("", text: $model.provisioningTemplate)
											.frame(width: 300)
											.rounded(.leading)
											.disabled(self.model.createVM)
										Button(action: {
											if let provisioningTemplate = chooseYAML() {
												model.provisioningTemplate = provisioningTemplate
											}
										}) {
											Image(systemName: "document.badge.gearshape")
										}
										.disabled(self.model.createVM)
										.withButtonStyle(.borderless)
									}
								}
								Text(hasBuiltInTemplate ? "Leave empty to use the built-in \(self.model.supportedPlatform.rawValue) template or provide a custom one provisioning template" : "Provide a custom one provisioning template")
									.font(.caption)
									.foregroundStyle(.secondary)
								Toggle("Auto configuration with provisioning", isOn: $config.autoinstall).disabled(self.model.createVM)

								provisionVariablesSection
							}
						}
					#if arch(arm64)
						case .ipsw:
							VStack(alignment: .leading) {
								LabeledContent {
									if AppState.shared.connectionMode == .app {
										HStack {
											TextField("IPSW Image", text: $config.imageName)
												.frame(width: 460)
												.rounded(.leading)
												.disabled(self.model.createVM)
											Button(action: {
												if let imageName = chooseDiskImage(ofType: UTType.ipsw) {
													self.config.imageName = "file://\(imageName)"
													self.model.supportedPlatform = .macos
												}
											}) {
												Image(systemName: "document.badge.gearshape")
											}
											.disabled(self.model.createVM)
											.withButtonStyle(.borderless)
										}
									} else {
										TextField("MacOS ipsw url.", text: $config.imageName)
											.frame(width: 460)
											.rounded(.leading)
											.disabled(self.model.createVM)
									}
								} label: {
									let imageCatalog = model.ipswCatalog

									Picker("Preconfigured IPSW", selection: $model.ipswRelease) {
										ForEach(imageCatalog) { os in
											Text(os.label).tag(os)
										}
									}
									.pickerStyle(.menu)
									.disabled(self.model.createVM || imageCatalog.isEmpty)
									.labelsHidden()
									.onChange(of: model.ipswRelease) { _, newValue in
										self.config.imageName = newValue.url
									}
								}
								Toggle("Configure automatically the system", isOn: $config.autoinstall).disabled(self.model.createVM)

								provisionVariablesSection
							}
					#endif
					case .qcow2:
						LabeledContent {
							TextField("Cloud Image", text: $config.imageName)
								.rounded(.leading)
								.frame(width: 460)
								.disabled(self.model.createVM)
						} label: {
							let imageCatalog = model.imageCatalog.cloud

							Picker("Preconfigured image", selection: $model.cloudImageRelease) {
								ForEach(imageCatalog) { os in
									Text(os.label).tag(os)
								}
							}
							.pickerStyle(.menu)
							.disabled(self.model.createVM || imageCatalog.isEmpty)
							.labelsHidden()
							.onChange(of: model.cloudImageRelease) { _, newValue in
								self.config.imageName = newValue.url
								self.model.supportedPlatform = SupportedPlatform(rawValue: self.config.imageName)
								newValue.applyMinimumResources(to: &self.config)
							}
						}

					case .oci:
						TextField("OCI Image", text: $config.imageName)
							.rounded(.leading)
							.disabled(self.model.createVM)

					case .template:
						Picker("Select a template", selection: $config.imageName) {
							ForEach(AppState.shared.templates, id: \.self) { template in
								Text(template.name).tag(template.fqn)
							}
						}
						.pickerStyle(.menu)
						.disabled(self.model.createVM)

					case .stream:
						VStack {
							Picker("Select remote sources", selection: $model.remoteImage) {
								ForEach(AppState.shared.remotes, id: \.self) { remote in
									Text(remote.name).tag(remote.name)
								}
							}
							.pickerStyle(.menu)
							.disabled(self.model.createVM)
							.task {
								self.model.remoteImages = await images(remote: self.model.remoteImage)
							}.onChange(of: self.model.remoteImage) { _, newValue in
								Task {
									self.model.remoteImages = await images(remote: newValue)
								}
							}
							ScrollView {
								VStack {
									GeometryReader { geom in
										List(self.model.remoteImages, selection: $model.selectedRemoteImage) { remoteImage in
											Text(remoteImage.description).tag(remoteImage.id)
										}.frame(height: geom.size.height)
									}
								}.frame(minHeight: 250, maxHeight: .infinity)
							}
						}.onChange(of: model.selectedRemoteImage) { _, newValue in
							self.config.imageName = "\(self.model.remoteImage)://\(newValue)"
							self.model.supportedPlatform = SupportedPlatform(rawValue: self.config.imageName)
						}
					}
				} header: {
					// A container is always built from an OCI image: there is no source to choose
					LabeledContent("Image source") {
						HStack {
							Picker("Image source", selection: $model.imageSource) {
								if model.rootDisk.isEmpty {
									ForEach(ImageSource.allCases, id: \.self) { source in
										Text(source.description).tag(source)
									}
								} else {
									#if arch(arm64)
										ForEach([ImageSource.iso, ImageSource.ipsw], id: \.self) { source in
											Text(source.description).tag(source)
										}
									#else
										ForEach([ImageSource.iso], id: \.self) { source in
											Text(source.description).tag(source)
										}
									#endif
								}
							}.onChange(of: self.model.imageSource) { _, newValue in
								self.config.source = newValue
								self.config.diskFormat = newValue.supportedDiskFormat(for: self.config.diskFormat)

								switch newValue {
								case .raw:
									self.config.imageName = String.empty
									self.model.supportedPlatform = .unknown
									self.model.showDiskFormat = false
									self.config.diskFormat = .raw
									self.config.os = .linux
									self.config.autoinstall = false
									self.model.provisioningTemplate = String.empty
								case .qcow2:
									self.config.imageName = model.cloudImageRelease.url
									self.model.cloudImageRelease.applyMinimumResources(to: &self.config)
									self.model.showDiskFormat = false
									self.config.diskFormat = .raw
									self.config.os = .linux
									self.config.autoinstall = false
									self.model.provisioningTemplate = String.empty
									self.model.supportedPlatform = SupportedPlatform(rawValue: self.config.imageName)
								case .oci:
									self.config.imageName = String.empty
									self.model.supportedPlatform = .unknown
									self.model.showDiskFormat = false
									self.config.diskFormat = .raw
									self.config.os = .linux
									self.config.autoinstall = false
									self.model.provisioningTemplate = String.empty
								case .template:
									self.config.imageName = String.empty
									self.model.supportedPlatform = .unknown
									self.model.showDiskFormat = false
									self.config.diskFormat = .raw
									self.config.autoinstall = false
									self.model.provisioningTemplate = String.empty
								case .stream:
									self.config.imageName = String.empty
									self.model.supportedPlatform = .unknown
									self.model.showDiskFormat = false
									self.model.showDiskFormat = false
									self.config.diskFormat = .raw
									self.config.os = .linux
									self.config.autoinstall = false
									self.model.provisioningTemplate = String.empty
								case .iso:
									self.config.autoinstall = false
									self.config.imageName = self.model.isoImageRelease.url
									self.model.supportedPlatform = SupportedPlatform(rawValue: self.config.imageName)
									self.model.isoImageRelease.applyMinimumResources(to: &self.config)
									self.model.showDiskFormat = true
									self.config.diskFormat = .defaultSupportedFormat
									self.config.os = .linux
									self.model.provisioningTemplate = String.empty
									self.model.provisionVars = ProvisionVariablesStore.load()
								#if arch(arm64)
									case .ipsw:
										self.config.autoinstall = true
										self.config.imageName = self.model.ipswRelease.url
										self.config.cpuCount = max(self.config.cpuCount, self.model.ipswRelease.minCPU)
										self.config.memorySizeInMoB = max(self.config.memorySizeInMoB, self.model.ipswRelease.minMemoryMiB)
										self.config.diskSizeInGiB = max(self.config.diskSizeInGiB, 40)
										self.model.showDiskFormat = true
										self.config.diskFormat = .defaultSupportedFormat
										self.config.os = .darwin
										self.config.autoinstall = false
										self.model.provisioningTemplate = String.empty
										self.model.provisionVars = ProvisionVariablesStore.load()
										self.model.supportedPlatform = .macos
								#endif
								}
							}
							.pickerStyle(.menu)
							.disabled(self.model.createVM)
							.labelsHidden()
						}.frame(width: 100)
					}
				}
			}

			let diskRange: ClosedRange<UInt64> = 5...UInt64(UInt16.max)
			let noRootDisk = (config.rootDisk ?? "").isEmpty

			Section("Root disk") {
				if self.model.rootDisk.isEmpty {
					HStack {
						Text("Disk size (GiB)")
						Spacer()
						HStack {
							TextField(String.empty, value: $config.diskSizeInGiB, format: .number)
								.rounded(.center)
								.frame(width: 50)
								.disabled(self.model.createVM && noRootDisk == false)
								.foregroundStyle(diskSizeValueIsInvalid ? Color.red : Color.primary)
								.onChange(of: config.diskSizeInGiB) { oldValue, newValue in
									let clamped = max(newValue, self.config.source.isMacOS ? 40 : 5)
									self.diskSizeValueIsInvalid = clamped != newValue
								}
							Stepper(value: $config.diskSizeInGiB, in: diskRange, step: 1) {

							}
							.labelsHidden()
							.disabled(self.model.createVM && noRootDisk == false)
						}
					}

					if self.model.showDiskFormat {
						LabeledContent("Root disk format") {
							HStack {
								Picker("Format", selection: $config.diskFormat) {
									ForEach(SupportedDiskFormat.allCases, id: \.self) { source in
										Text(source.description).tag(source)
									}
								}
								.pickerStyle(.menu)
								.disabled(self.model.createVM)
								.labelsHidden()
							}.frame(width: 100)
						}

						if Bundle.isApplicationSandboxed && self.config.diskFormat == .asif && AppState.shared.connectionMode != .app {
							Text("Warning by choosing asif format, command line tools will be unable to resize the disk. If you choose it, you must use diskutil to resize the disk.").font(.callout).foregroundStyle(Color.red)
						}
					}
				}

				if model.imageSource.supportProvisionning {
					LabeledContent("Optional existing root disk (no copy)") {
						HStack {
							TextField("path", text: $model.rootDisk)
								.rounded(.leading)
								.disabled(self.model.createVM)
							Button(action: {
								model.rootDisk = chooseDocument(String(localized: "Choose a root disk"), showsHiddenFiles: true)?.path(percentEncoded: false) ?? String.empty
							}) {
								Image(systemName: "externaldrive.badge.plus")
							}
							.disabled(self.model.createVM)
							.withButtonStyle(.borderless)
							.onChange(of: model.rootDisk) { _, newValue in
								if newValue.isEmpty {
									self.config.rootDisk = nil
								} else {
									if self.model.imageSource.supportProvisionning == false {
										self.model.imageSource = .iso
									}

									self.config.rootDisk = newValue
								}
							}
						}
					}
				}
			}

			// A container doesn't use cloud-init
			if model.imageSource.supportCloudInit {
				Section("Cloud init") {
					LabeledContent("Optional user data") {
						HStack {
							TextField("User data", value: $config.userData, format: .optional)
								.rounded(.leading)
								.disabled(self.model.createVM)
							Button(action: {
								config.userData = chooseYAML()
							}) {
								Image(systemName: "document.badge.gearshape")
							}
							.disabled(self.model.createVM)
							.withButtonStyle(.borderless)
						}
					}
					LabeledContent("Optional network configuration") {
						HStack {
							TextField("network configuration", value: $config.networkConfig, format: .optional)
								.rounded(.leading)
								.disabled(self.model.createVM)
							Button(action: {
								config.networkConfig = chooseYAML()
							}) {
								Image(systemName: "document.badge.gearshape")
							}
							.disabled(self.model.createVM)
							.withButtonStyle(.borderless)
						}
					}
				}
			}
		}
		.formStyle(.grouped)
		.disabled(self.model.createVM)
	}

	/// Shown below the ISO/IPSW image picker in the "Choose OS" step — lets the user add/edit
	/// `${var.<name>}` substitutions that get injected into the provisioning template alongside
	/// the built-in `${var.username}`/`${var.password}` (see `BuildOptions.provisionVars`/
	/// `--var key=value`). Not gated on `config.autoinstall` — matches the "Provisioning template"
	/// picker right above it, which is also editable regardless of whether autoinstall is currently on.
	/// The set is saved to and restored from `<CAKE_HOME>/ProvisionVariables.json` automatically —
	/// see `ProvisionVariablesStore` — so it doesn't need re-entering for every new VM.
	@ViewBuilder
	var provisionVariablesSection: some View {
		Divider()

		VStack(alignment: .leading) {
			Text("Provisioning variables")
				.font(.headline)
			Text("Available in the provisioning template as ${var.<name>}, alongside the built-in ${var.username}/${var.password}")
				.font(.caption)
				.foregroundStyle(.secondary)

			ProvisionVariablesView(variables: $model.provisionVars, disabled: $model.createVM)
				.frame(height: 140)
				// Saved to <CAKE_HOME>/ProvisionVariables.json on every edit (add/remove/rename), so
				// the set is restored automatically the next time the wizard is opened — see
				// ProvisionVariablesStore.
				.onChange(of: model.provisionVars) { _, newValue in
					ProvisionVariablesStore.save(newValue)
				}
		}
	}

	func createVncTunnel(_ infos: ProgressObserver.ProvisionInfo) throws -> (VNCTunnel, URL) {
		guard let client = self.connectionManager.serviceClient else {
			throw ServiceError(String(localized: "Unable to connect to the service"))
		}

		let tunnel = try client.createVNCTunnel(eventLoopGroup: Utilities.group, vmName: self.config.vmname)
		var components = URLComponents()

		components.scheme = "vnc"
		components.host = "127.0.0.1"
		components.port = tunnel.localPort

		if let password = infos.vncURL.password {
			components.password = password
		}

		return (tunnel, components.url!)
	}

	func doVNC(_ infos: ProgressObserver.ProvisionInfo) {
		var vncURL = infos.vncURL
		var tunnel: VNCTunnel? = nil

		do {
			if self.connectionManager.connectionMode != .app {
				(tunnel, vncURL) = try createVncTunnel(infos)
			}

			let vncState = try VNCConnectionAppState(
				name: self.config.vmname,
				config: infos.config,
				vncURL: vncURL,
				screenSize: infos.screenSize,
				tunnel: tunnel,
				allowClientResize: false,
				provisionning: true,
				isDebugLoggingEnabled: false
			) {
				self.provisioningRemoteVM ? .running : .stopped
			}

			self.provisioningRemoteVM = true
			self.provisionInfos = infos
			self.vncState = vncState
			self.provisioningStarted = true

			vncState.tryVNCConnect()
		} catch {
			alertError("VNC Failed", error.reason)
		}
	}

	func forwardPortsView() -> some View {
		Form {
			Section("Forwarded ports") {
				ForwardedPortView(forwardPorts: $config.forwardedPorts, disabled: $model.createVM).frame(height: listHeight)
			}
		}.formStyle(.grouped)
	}

	func networksView() -> some View {
		Form {
			Section("Network attachements") {
				NetworkAttachementView(networks: $config.networks, disabled: $model.createVM).frame(height: listHeight)
			}
		}.formStyle(.grouped)
	}

	func mountsView() -> some View {
		Form {
			Section("Directory sharing") {
				MountView(mounts: $model.mountPoints, disabled: $model.createVM).frame(height: listHeight)
					.onChange(of: model.mountPoints) { _, newValue in
						self.config.mounts = newValue.map { $0.directorySharingAttachment }
					}
			}
		}.formStyle(.grouped)
	}

	func diskAttachementView() -> some View {
		Form {
			Section("Disks attachements") {
				DiskAttachementView(attachedDisks: $config.attachedDisks, disabled: $model.createVM).frame(height: listHeight)
			}
		}.formStyle(.grouped)
	}

	func socketsView() -> some View {
		Form {
			Section("Virtual sockets") {
				SocketsView(sockets: $config.sockets, disabled: $model.createVM).frame(height: listHeight)
			}
		}.formStyle(.grouped)
	}

	func missingMandatoryPassword(config: VirtualMachineConfig) -> Bool {
		guard model.imageSource.supportProvisionning else {
			return false
		}

		return (config.configuredPassword ?? String.empty).isEmpty || config.clearPassword == false
	}

	func validateConfig(config: VirtualMachineConfig) {
		var valid = model.mountPoints.first(where: { $0.validate() == false }) == nil
		let platform = SupportedPlatform(rawValue: config.imageName)

		if valid {
			if config.os == .linux {
				valid = config.memorySizeInMoB >= 512 && config.diskSizeInGiB >= 5
			} else {
				valid = config.memorySizeInMoB >= 4096 && config.diskSizeInGiB >= 40
			}
		}

		if valid {
			// Belt-and-suspenders on top of the sliders' floor: catches a config that reached
			// this state some other way (a preset, or a config restored without going through
			// the sliders) still undercutting the selected image's minimum.
			valid = config.cpuCount >= self.minimumCPUCount && config.memorySizeInMoB >= self.minimumMemoryInMiB
		}

		if valid && model.rootDisk.isEmpty == false {
			valid = FileManager.default.fileExists(atPath: model.rootDisk)
		}

		if valid && self.missingMandatoryPassword(config: config) {
			valid = false
		}

		if valid && model.imageSource == .iso && platform != .unknown && config.autoinstall {
			// A missing provisioningTemplate is fine when the detected platform has a built-in
			// default (see PackerLiteTemplateResolver) — only genuinely require one otherwise.
			valid = self.model.provisioningTemplate.isEmpty == false || PackerLiteTemplateResolver.hasBuiltInLinuxTemplate(for: platform)
		}

		if valid && (model.imageSource.supportProvisionning || model.imageSource == .raw) {
			if let url = URL(spaced: config.imageName) {
				// A cache entry preset is identified by its FQN (`iso://…`, `ipsw://…`), which the build pipeline resolves against the cache.
				#if arch(arm64)
					// On Apple Silicon, the cache is only used for ISO/IPSW presets, so only those are considered valid.
					let cachedFQN = self.fromPreset && ["iso", "ipsw"].contains(url.scheme)
				#else
					// On Intel, the cache is used for ISO presets and raw disk images, so those are considered valid.
					let cachedFQN = self.fromPreset && ["iso"].contains(url.scheme)
				#endif

				if cachedFQN {
					valid = true
				} else if AppState.shared.connectionMode == .app {
					valid =
						(url.isFileURL && FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
						|| ["http", "https"].contains(url.scheme)
						|| (url.scheme == nil && FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
				} else {
					valid = ["http", "https"].contains(url.scheme)
				}
			} else {
				valid = false
			}

			if valid && self.model.supportedPlatform == .windows && self.model.windowsProductKey.isEmpty == false {
				valid = WindowsInstallationMedia.productKeyIsValid(self.model.windowsProductKey)
			}

			// The Windows installer drives hdiutil, diskutil and rsync, which a sandboxed app can't launch
			if valid && self.model.supportedPlatform == .windows && Bundle.isApplicationSandboxed {
				valid = false
			}
		}

		if valid {
			if (config.configuredPassword ?? String.empty).isEmpty && config.clearPassword {
				valid = false
			} else if let vmname = config.vmname, self.config.imageName.isEmpty == false, vmname.isEmpty == false {
				valid = vmname.count <= URL.maxVirtualMachineNameLength && AppState.shared.findVirtualMachineDocument(vmname) == nil
			} else {
				valid = false
			}
		}

		self.model.configValid = valid
	}

	func openVirtualMachine(_ done: @escaping () -> Void) async {
		if config.vmname == nil {
			return
		}

		self.model.createVM = true
		self.model.createVMMessage = "Creating virtual machine..."

		await self.createVirtualMachine { result in
			guard self.model.createVM else {
				return
			}

			DispatchQueue.main.async {
				switch result {
				case .progress(_, let fractionCompleted):
					self.model.fractionCompleted = max(0, min(1.0, fractionCompleted))

				case .terminated(let result, _):
					self.logger.debug("Progress - terminated \(result) \(self.provisioningStarted)")

					if case .failure(let error) = result {
						self.logger.debug("Progress - createVirtualMachine - failure \(self.provisioningStarted)")

						if cleanup() {
							func openVM(_ vmName: String) {
								if let vmURL = URL(string: "vm://\(vmName)") {
									Task {
										await MainApp.app.openVirtualMachine(vmURL)
										await self.closeWindow()
									}
								}
							}

							if self.wasCancelled == false && !(error is CancellationError) {
								alertError(String(localized: "Provisioning failed"), error.localizedDescription) { _ in
									openVM(config.vmname)
								}
							} else {
								openVM(config.vmname)
							}

							self.resetToInitialState()
						} else if self.wasCancelled == false && !(error is CancellationError) {
							alertError(error)
						}

						self.wasCancelled = false

					} else if case .success(let vmURL) = result, let vmURL = vmURL as? URL {
						self.logger.debug("Progress - createVirtualMachine - success \(vmURL)")

						cleanup()

						Task {
							await MainApp.app.openVirtualMachine(vmURL)
							self.closeWindow()
						}

						self.resetToInitialState()
					}

					done()
					self.logger.debug("Progress - createVirtualMachine - done")

				case .step(let message):
					self.model.createVMMessage = message

				case .substep(let message):
					self.model.createVMSubtitle = message

				case .provision(let infos):
					self.logger.debug("Progress - provision")

					self.provisioningStarted = true

					if let infos {
						self.doVNC(infos)
					}

				case .provisioned(let result):
					self.logger.debug("Progress - provisioned \(result)")

					if case .failure(let error) = result {
						self.logger.debug("Progress - provisioned - failure \(error)")
					} else if case .success(let result) = result {
						self.logger.debug("Progress - provisioned - success \(String(describing: result?.reason))")
					}
				}
			}
		}
	}

	func createVirtualMachine(progressHandler: @escaping ProgressObserver.BuildProgressHandler) async {
		await withTaskCancellationHandler {
			defer {
				self.model.createVirtualMachineTask = nil
			}

			do {
				var options = self.config.buildOptions(wizardID, imageSource: model.imageSource)

				// Opened from the containers, the wizard must not make a virtual machine of a Tart or Caker image
				options.containerOnly = self.presetContainer

				// model.provisioningTemplate/provisionVars are wizard-only UI state — buildOptions(_:imageSource:)
				// has no knowledge of them, so they must be applied here before the build is dispatched, same as
				// --template/--var on the CLI populate BuildOptions.provisionTemplate/provisionVars.
				if self.model.provisioningTemplate.isEmpty == false {
					options.provisionTemplate = self.model.provisioningTemplate
				}

				var provisionVars = self.model.provisionVars.asProvisionVarStrings

				if self.model.supportedPlatform == .windows && self.model.windowsProductKey.isEmpty == false {
					provisionVars.append("\(WindowsInstallationMedia.productKeyVariable)=\(self.model.windowsProductKey)")
				}

				if self.model.supportedPlatform == .windows {
					provisionVars.append("\(WindowsInstallationMedia.frameSegmentVariable)=\(self.model.windowsFrameSegmentMiB)")
					provisionVars.append("\(WindowsInstallationMedia.autologonVariable)=\(self.model.windowsAutologon ? "1" : "0")")
					provisionVars.append("\(WindowsInstallationMedia.whqlOnlyVariable)=\(self.model.windowsWhqlOnly ? "1" : "0")")
				}

				if provisionVars.isEmpty == false {
					options.provisionVars = provisionVars
				}

				let build = try await AppState.shared.buildVirtualMachine(options: options, queue: Self.wizardQueue) { result in
					progressHandler(result)
				}

				if self.wasCancelled == false && build.builded == false {
					progressHandler(.terminated(.failure(ServiceError(build.reason)), String(localized: "Create virtual machine failed")))
				}
			} catch {
				progressHandler(.terminated(.failure(error), String(localized: "Create virtual machine failed")))
			}
		} onCancel: {
			Task { @MainActor in
				self.model.createVirtualMachineTask = nil
				self.wasCancelled = true
			}
		}
	}

	func chooseDiskImage(ofTypes: [UTType]) -> String? {
		if let diskImg = FileHelpers.selectSingleInputFile(ofType: ofTypes, withTitle: String(localized: "Choose an image disk"), allowsOtherFileTypes: true) {
			return diskImg.absoluteURL.path(percentEncoded: false)
		}

		return nil
	}

	func chooseDiskImage(ofType: UTType = .diskImage) -> String? {
		return chooseDiskImage(ofTypes: [ofType])
	}

	func chooseDocument(_ title: String, ofType: UTType = .diskImage, showsHiddenFiles: Bool = false) -> URL? {
		if let diskImg = FileHelpers.selectSingleInputFile(ofType: [ofType], withTitle: title, allowsOtherFileTypes: true, showsHiddenFiles: showsHiddenFiles) {
			return diskImg.absoluteURL
		}

		return nil
	}

	func chooseYAML() -> String? {
		if let choosenFile = FileHelpers.selectSingleInputFile(ofType: [.yaml], withTitle: String(localized: "Choose a data file"), allowsOtherFileTypes: true) {
			return choosenFile.absoluteURL.path(percentEncoded: false)
		}

		return nil
	}

	func templates() -> [TemplateEntry] {
		return AppState.shared.loadTemplates()
	}

	func remotes() -> [RemoteEntry] {
		return AppState.shared.loadRemotes()
	}

	func images(remote: String) async -> [ShortImageInfo] {
		let result = await AppState.shared.loadImages(remote: remote)

		return result.compactMap {
			ShortImageInfo($0)
		}.sorted(using: [ShortImageInfoComparator(order: .forward)])
	}

	/// Position of the current step in the wizard's steps (they differ between a container and a VM).
	private var currentStepIndex: Int {
		self.currentModel.firstIndex { $0.id == self.model.currentStep } ?? 0
	}

	var hasPrevious: Bool {
		self.currentStepIndex > 0
	}

	var hasNext: Bool {
		self.currentStepIndex < self.currentModel.count - 1
	}

	func previousStep() {
		guard hasPrevious else {
			return
		}

		validateConfig(config: self.config)
		self.model.currentStep = self.currentModel[self.currentStepIndex - 1].id
	}

	func nextStep() {
		guard hasNext else {
			return
		}

		validateConfig(config: self.config)
		self.model.currentStep = self.currentModel[self.currentStepIndex + 1].id
	}

	@MainActor
	func closeWindow() {
		if self.sheet {
			self.dismissGlassedSheet()
		} else {
			self.dismiss()
		}
	}
}

#Preview {
	VirtualMachineWizard(connectionManager: ConnectionManager.appConnectionManager)
}
