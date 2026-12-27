import ArgumentParser
import CakeAgentLib
import CakedLib
import GRPC
import GRPCLib
import Logging
import Security
import ServiceManagement
import SwiftTerm
import SwiftUI
import SwifterSwiftUI

#if SPARKLE
	import Sparkle
#endif

@MainActor
func alertError(_ messageText: String, _ informativeText: String, completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
	let alert = NSGlassEffectAlert()

	alert.messageText = messageText
	alert.informativeText = informativeText

	let result = alert.runModal()

	if let completion {
		completion(result)
	}
}

@MainActor
func alertError(_ error: Error, completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
	let informativeText: String

	switch error {
	case let error as ServiceError:
		informativeText = error.description
	case let error as ValidationError:
		informativeText = error.description
	case let error as GRPCStatus:
		informativeText = error.description
	default:
		informativeText = error.localizedDescription
	}

	alertError(String(localized: "An error occurred"), informativeText, completion: completion)
}

@MainActor
func showDiskResizeAlert(informativeText: String, command: String) {
	let alert = NSGlassEffectAlert()
	alert.messageText = String(localized: "Resize Disk Unavailable")
	alert.informativeText = informativeText

	let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 60))
	textView.string = command
	textView.isEditable = false
	textView.isSelectable = true
	textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
	textView.backgroundColor = NSColor.windowBackgroundColor

	let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 60))
	scrollView.documentView = textView
	scrollView.hasVerticalScroller = false
	scrollView.hasHorizontalScroller = false
	scrollView.borderType = .bezelBorder

	alert.accessoryView = scrollView
	alert.addButton(withTitle: String(localized: "Copy Command"))
	alert.addButton(withTitle: String(localized: "OK"))

	let response = alert.runModal()
	if response == .alertFirstButtonReturn {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(command, forType: .string)
	}
}

struct Defaults {
	static func currentTerminalFont(defaultValue: NSFont = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)) -> NSFont {
		guard let name = UserDefaults.standard.object(forKey: "TerminalFontName") as? String else {
			return defaultValue
		}

		let size = CGFloat(UserDefaults.standard.float(forKey: "TerminalFontSize"))
		guard let font = NSFont(name: name, size: size) else {
			return defaultValue
		}

		return font
	}

	static func saveTerminalFont(name: String, size: Float) {
		UserDefaults.standard.set(name, forKey: "TerminalFontName")
		UserDefaults.standard.set(size, forKey: "TerminalFontSize")
	}

	static func saveTerminalFont(_ font: NSFont) {
		saveTerminalFont(name: font.fontName, size: Float(font.pointSize))
	}

	/// The font of the log window: the terminal font until another one is chosen there.
	static func currentLogFont() -> NSFont {
		guard let name = UserDefaults.standard.string(forKey: "LogFontName"), let font = NSFont(name: name, size: CGFloat(UserDefaults.standard.float(forKey: "LogFontSize"))) else {
			return currentTerminalFont()
		}

		return font
	}

	static func saveLogFont(_ font: NSFont) {
		UserDefaults.standard.set(font.fontName, forKey: "LogFontName")
		UserDefaults.standard.set(Float(font.pointSize), forKey: "LogFontSize")
	}

	static func saveTerminalFontColor(color: SwiftTerm.Color) {
		let value = String(format: "%04x.%04x.%04x", color.red, color.green, color.blue)

		UserDefaults.standard.set(value, forKey: "TerminalFontColor")
	}

	static func currentTerminalFontColor(defaultValue: SwiftTerm.Color = SwiftTerm.Color(red: 35389, green: 35389, blue: 35389)) -> SwiftTerm.Color {
		guard let color = UserDefaults.standard.object(forKey: "TerminalFontColor") as? String else {
			return defaultValue
		}

		let rgbValues = color.split(separator: ".")

		if rgbValues.count == 3 {
			if let red = UInt16(rgbValues[0], radix: 16), let green = UInt16(rgbValues[1], radix: 16), let blue = UInt16(rgbValues[2], radix: 16) {
				return .init(red: red, green: green, blue: blue)
			}
		}

		return defaultValue
	}
}

struct MainAppParseArgument: ParsableCommand {
	@Option(name: [.customLong("log-level")], help: ArgumentHelp(String(localized: "Log level")))
	var logLevel: CakeAgentLib.Logger.LogLevel = .info

	func validate() throws {
		// Set up logging to stderr
		Logging.LoggingSystem.bootstrap { label in
			StreamLogHandler.standardError(label: label)
		}

		CakeAgentLib.Logger.setLevel(self.logLevel)
	}
}

//@main
struct MainApp: App {
	static var app: MainApp! = nil

	@Environment(\.openWindow) var openWindow
	@Environment(\.openDocument) private var openDocument
	@State var createTemplate: Bool
	@State var navigationModel: NavigationModel

	@NSApplicationDelegateAdaptor(MainUIAppDelegate.self) var appDelegate

	var appState: AppState

	// Sparkle updater
	#if SPARKLE
		private let updaterController: SPUStandardUpdaterController
	#endif

	init() {
		// First, so that everything the app prints is in its log
		AppLog.start()

		_ = try? MainAppParseArgument.parse(CommandLine.arguments)
		self.createTemplate = false
		self.navigationModel = NavigationModel()
		self.appState = AppState.shared

		#if SPARKLE
			// Initialize Sparkle updater
			self.updaterController = SPUStandardUpdaterController(
				startingUpdater: true,
				updaterDelegate: nil,
				userDriverDelegate: nil
			)
		#endif

		self.navigationModel.sync(with: self.appState)

		Self.app = self

		Task(priority: .background) {
			_ = try? await VMImageCatalog.refreshFromGitHub()
			await VMImageCatalog.refreshLatestImages()
			// Not latestVersion: this task runs on the main actor
			_ = CakeAgentRelease.knownVersion(runMode: .app)
		}
	}

	var agentCondition: (title: LocalizedStringKey, needUpdate: Bool, disabled: Bool) {
		guard let document = AppState.shared.currentDocument else {
			return ("Install agent", false, true)
		}

		return document.agentCondition
	}

	var body: some Scene {
		CakerMenuBarExtraScene(model: self.navigationModel)

		DocumentGroup(viewing: BridgeVirtualDocument.self) { file in
			let document = file.document.attachedVirtualDocument
			let initialSize = document.virtualMachineConfig.display.cgSize
			// A Windows guest with the stock display driver keeps the size it booted with: its window can't be resized
			let fixed = document.virtualMachineConfig.hasFixedWindowsDisplay

			if document.location != nil || document.url.isFileURL == false {
				HostVirtualMachineView(document: document)
					.colorSchemeForColor()
					.windowMinimizeBehavior(.enabled)
					.windowResizeBehavior(fixed ? .disabled : .enabled)
					.windowFullScreenBehavior(fixed ? .disabled : .enabled)
					.windowToolbarFullScreenVisibility(.onHover)
					.restorationState(.disabled)
					.frame("MainApp", minSize: initialSize, idealSize: document.documentSize.cgSize, fixed: fixed)
			} else {
				self.failedLoadVirtualMachine(document.name)
			}
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.commandsReplaced {
			self.menus
		}

		WindowGroup(id: "VM", for: URL.self) { $vmURL in
			if let vmURL, let document = AppState.shared.findVirtualMachineDocument(vmURL) {
				let initialSize = document.virtualMachineConfig.display.cgSize
				let fixed = document.virtualMachineConfig.hasFixedWindowsDisplay

				HostVirtualMachineView(document: document)
					.colorSchemeForColor()
					.windowMinimizeBehavior(.enabled)
					.windowResizeBehavior(fixed ? .disabled : .enabled)
					.windowFullScreenBehavior(fixed ? .disabled : .enabled)
					.windowToolbarFullScreenVisibility(.onHover)
					.restorationState(.disabled)
					.frame("MainApp", minSize: initialSize, idealSize: document.documentSize.cgSize, fixed: fixed)
					.navigationTitle(document.name)
			} else {
				self.failedLoadVirtualMachine("Service is not runing or stopped")
					.colorSchemeForColor()
			}
		}
		.handlesExternalEvents(matching: [])
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)

		Window("Home", id: "home") {
			HomeView(navigationModel: navigationModel)
				.colorSchemeForColor()
				.frame(size: CGSize(width: 1200, height: 800))
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)

		Window("Browser of services", id: "remote") {
			CakedServerView()
				.colorSchemeForColor()
				.frame(size: CGSize(width: 600, height: 400))
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)

		Window("Create a new virtual machine", id: "wizard") {
			newDocWizard()
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.expanded)
		.restorationState(.disabled)
		.commands {
			CommandGroup(replacing: .saveItem, addition: {})
		}

		#if DEBUG_PAKERLITE
			WindowGroup(id: "Debug PackerLite", for: UUID.self) { $id in
				if let id, let vm = PackerLiteEngine.provisioned[id] {
					let cgSize = vm.config.display.cgSize
					let params = VMRunHandler(
						mode: .none,
						storageLocation: StorageLocation(runMode: .app),
						location: vm.location,
						name: vm.location.name,
						display: .ui,
						config: vm.config,
						screenSize: cgSize,
						vncPassword: "",
						vncPort: 0,
						recoveryMode: false,
						runMode: .app
					)

					DismissableVMContainer(vm: vm) {
						VMView(vm, params: params)
					}
					.frame(size: vm.config.display.cgSize)
				} else {
					Text("Something goes wrong")
				}
			}
			.windowResizability(.contentSize)
			.windowToolbarStyle(.expanded)
			.restorationState(.disabled)
			.commands {
				CommandGroup(replacing: .saveItem, addition: {})
			}
		#endif

		Settings {
			SettingsView()
				.colorSchemeForColor()
		}.restorationState(.disabled)

		Window("Caker Logs", id: "logs") {
			LogsView()
				.colorSchemeForColor()
		}
		.windowResizability(.contentMinSize)
		.defaultSize(width: 900, height: 600)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("About Caker", id: "about") {
			AboutCakerView()
				.colorSchemeForColor()
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("Sandbox Limitations", id: "sandbox-splash") {
			SandboxLimitationsView()
				.colorSchemeForColor()
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("Import from Multipass", id: "import-multipass") {
			ImportMultipassView()
				.colorSchemeForColor()
				.containerBackground(.windowBackground, for: .window)
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("Import from VMware", id: "import-vmware") {
			ImportVirtualMachineView("Select a VMware .vmx configuration file to import into Caker.", appName: "VMware", mustCopyImageDisk: true, delegate: VMWareImporter())
				.colorSchemeForColor()
				.containerBackground(.windowBackground, for: .window)
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("Import from Tart", id: "import-tart") {
			ImportVirtualMachineView("Enter a Tart virtual machine name (from ~/.tart/vms) or choose its directory.", appName: "Tart", mustCopyImageDisk: Bundle.isApplicationSandboxed, delegate: TartImporter())
				.colorSchemeForColor()
				.containerBackground(.windowBackground, for: .window)
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("Import from UTM", id: "import-utm") {
			ImportVirtualMachineView("Select a .utm bundle using UTM's Apple Virtualization backend. QEMU-backed VMs aren't supported.", appName: "UTM", mustCopyImageDisk: Bundle.isApplicationSandboxed, delegate: UTMImporter())
				.colorSchemeForColor()
				.containerBackground(.windowBackground, for: .window)
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)

		Window("Import from VirtualBuddy", id: "import-virtualbuddy") {
			ImportVirtualMachineView("Select a .vbvm bundle. Only raw and ASIF boot disk images can be imported.", appName: "VirtualBuddy", mustCopyImageDisk: Bundle.isApplicationSandboxed, delegate: VirtualBuddyImporter())
				.colorSchemeForColor()
				.containerBackground(.windowBackground, for: .window)
		}
		.windowResizability(.contentSize)
		.windowToolbarStyle(.unifiedCompact)
		.restorationState(.disabled)
		.defaultPosition(.center)
	}

	@CommandsBuilder private var menus: some Commands {
		CommandGroup(before: .newItem) {
			Button("New virtual machine") {
				openWindow(id: "wizard")
			}.keyboardShortcut(KeyboardShortcut("N"))
			Button("Open virtual machine") {
				open()
			}
			.keyboardShortcut(KeyboardShortcut("o"))
			.disabled(self.appState.connectionMode == .remote)
		}

		CommandMenu("Import") {
			Button("From Multipass…") {
				openWindow(id: "import-multipass")
			}
			.disabled(self.appState.connectionMode == .remote)
			Button("From VMware…") {
				openWindow(id: "import-vmware")
			}
			.disabled(self.appState.connectionMode == .remote)
			Button("From Tart…") {
				openWindow(id: "import-tart")
			}
			.disabled(self.appState.connectionMode == .remote)
			Button("From UTM…") {
				openWindow(id: "import-utm")
			}
			.disabled(self.appState.connectionMode == .remote)
			Button("From VirtualBuddy…") {
				openWindow(id: "import-virtualbuddy")
			}
			.disabled(self.appState.connectionMode == .remote)
		}
		CommandMenu("Control") {
			Button("Start") {
				appState.currentDocument.startFromUI()
			}.disabled(self.appState.isRunning || self.appState.isProvisioning || self.appState.currentDocument == nil)

			Button("Stop") {
				appState.currentDocument.stopFromUI(force: true)
			}.disabled(self.appState.isStopped || self.appState.isAgentInstalling || self.appState.isProvisioning || self.appState.currentDocument == nil)

			Button("Request stop") {
				appState.currentDocument.stopFromUI(force: false)
			}.disabled(self.appState.isStopped || self.appState.isAgentInstalling || self.appState.isProvisioning || self.appState.currentDocument == nil)

			if #available(macOS 14, *) {
				Button("Suspend") {
					self.appState.currentDocument.suspendFromUI()
				}.disabled(!self.appState.isSuspendable || self.appState.isAgentInstalling || self.appState.isProvisioning || self.appState.currentDocument == nil)
			}

			Button("Create template") {
				createTemplate = true
			}
			.disabled(self.appState.isRunning || self.appState.isProvisioning || self.appState.currentDocument == nil)
			.alert("Create template", isPresented: $createTemplate) {
				CreateTemplateView()
			}

			Divider()

			let agentCondition = self.agentCondition

			Button(agentCondition.title) {
				self.appState.isAgentInstalling = true

				self.appState.currentDocument.installAgent(updateAgent: agentCondition.needUpdate) { _ in
					self.appState.isAgentInstalling = false
				}
			}
			.disabled(agentCondition.disabled)
			.alert("Create template", isPresented: $createTemplate) {
				CreateTemplateView()
			}
		}

		CommandGroup(replacing: .appInfo) {
			Button("About Caker") {
				openWindow(id: "about")
			}

			Button("Show Logs") {
				openWindow(id: "logs")
			}
			.keyboardShortcut("l", modifiers: [.command, .shift])

			if Bundle.isApplicationSandboxed {
				Button("Sandbox Limitations…") {
					openWindow(id: "sandbox-splash")
				}
			}
		}

		#if SPARKLE
			CommandGroup(after: .appInfo) {
				CheckForUpdatesView(updater: updaterController.updater)
			}
		#endif

		CommandMenu("Service") {
			Button("Connect to remote") {
				self.openWindow(id: "remote")
			}
			Divider()

			#if USE_SMAPPSERVICE
				if self.appState.cakedServiceInstalled {
					Button("Remove service") {
						Self.removeCakedService()
					}
				} else {
					Button("Install service") {
						Self.installCakedService()
					}
					.disabled(self.appState.cakedServiceRunning)
				}

				if self.appState.cakedServiceInstalled == false {
					if self.appState.cakedServiceRunning {
						Button("Stop caked daemon") {
							Self.stopCakedDaemon()
						}
					} else {
						Button("Start caked daemon") {
							Self.startCakedDaemon()
						}
					}
				}
			#else
				if self.appState.cakedServiceInstalled {
					Button("Remove service") {
						Self.removeCakedService()
					}.disabled(self.appState.cakedServiceRunning)
				} else {
					Button("Install service") {
						Self.installCakedService()
					}
					#if USE_SMAPPSERVICE
						.disabled(self.appState.cakedServiceRunning)
					#endif
				}
				if self.appState.cakedServiceInstalled {
					if self.appState.cakedServiceRunning {
						Button("Stop service") {
							Self.stopCakedService()
						}.disabled(self.appState.cakedServiceInstalled == false)
					} else {
						Button("Start service") {
							Self.startCakedService()
						}.disabled(self.appState.cakedServiceInstalled == false)
					}
				} else {
					if self.appState.cakedServiceRunning {
						Button("Stop caked daemon") {
							Self.stopCakedDaemon()
						}
					} else {
						Button("Start caked daemon") {
							Self.startCakedDaemon()
						}
					}
				}
			#endif
		}
	}

	private func failedLoadVirtualMachine(_ title: String) -> some View {
		LabelView("Unable to load virtual machine\n\(title)")
			.colorSchemeForColor()
			.restorationState(.disabled)
			.frame(size: CGSize(width: 800, height: 600))
	}

	private func open() {
		let home = StorageLocation(runMode: .app).rootURL

		if let documentURL = FileHelpers.selectSingleInputFile(ofType: [.virtualMachine], withTitle: String(localized: "Open virtual machine"), directoryURL: home) {
			Task {
				try? await openDocument(at: documentURL)
			}
		}
	}

	func newDocWizard() -> some View {
		VirtualMachineWizard(connectionManager: self.appState.connectionManager)
			.colorSchemeForColor()
			.restorationState(.disabled)
			.frame(size: CGSize(width: 730, height: 750))
	}

	func syncAppState() {
		self.navigationModel.sync(with: self.appState)
	}

	func addStateVirtualMachineDocument(with document: VirtualMachineDocument) {
		DispatchQueue.main.async {
			self.navigationModel.addStateVirtualMachineDocument(with: document)
		}
	}

	func removeStateVirtualMachineDocument(with url: URL) {
		self.navigationModel.removeStateVirtualMachineDocument(with: url)
	}

	func updateStateVirtualMachineDocument(with document: VirtualMachineDocument) {
		DispatchQueue.main.async {
			self.navigationModel.updateStateVirtualMachineDocument(with: document)
		}
	}

	@MainActor func openVirtualMachine(_ vmURL: URL) async {
		if let document = self.appState.tryVirtualMachineDocument(vmURL) {
			if let vmURL = document.loadVirtualMachine() {
				if vmURL.isFileURL {
					try? await EnvironmentValues().openDocument(at: vmURL)
				} else {
					EnvironmentValues().openWindow(id: "VM", value: vmURL)
				}
			}
		}
	}

	static func installCakedService() {
		// Try Keychain first
		if let savedPassword = CakedKeyConfig.passphrase.string(), savedPassword.isEmpty == false {
			do {
				try installLaunchAgent(savedPassword)
				return
			} catch {
				// If saved password fails, fall back to prompting
				Logger("MainApp").warn("Failed to install launch agent with saved passphrase: \(error)")
			}
		}

		// Prompt for password using a secure text field
		let alert = NSGlassEffectAlert()
		alert.messageText = String(localized: "Pass-Phrase Required")
		alert.informativeText = String(localized: "To install the service, please enter your pass-phrase.")
		alert.alertStyle = .warning
		alert.addButton(withTitle: String(localized: "Install"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		let secureField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
		secureField.placeholderString = String(localized: "Password")
		alert.accessoryView = secureField

		let response = alert.runModal()
		guard response == .alertFirstButtonReturn else {
			return
		}

		let password = secureField.stringValue
		guard password.isEmpty == false else {
			DispatchQueue.main.async {
				alertError(String(localized: "Password"), String(localized: "Password cannot be empty."))
			}
			return
		}

		do {
			try installLaunchAgent(password)
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}
	}

	static func isAgentInstalled() -> Bool {
		return ServiceHandler.isAgentInstalled
	}

	static func installLaunchAgent(_ password: String?) throws {
		#if USE_SMAPPSERVICE
			try Bundle.runCaked(with: ["service", "install"], runMode: .app)
		#else
			try ServiceHandler.installAgent(password: password, runMode: .user)
		#endif
	}

	static func uninstallLaunchAgent() throws {
		#if USE_SMAPPSERVICE
			try Bundle.runCaked(with: ["service", "uninstall"], runMode: .app)
		#else
			try ServiceHandler.uninstallAgent(runMode: .user)
		#endif
	}

	static func removeCakedService() {
		do {
			try uninstallLaunchAgent()
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}
	}

	static func stopCakedService() {
		do {
			try ServiceHandler.stopAgent(runMode: .user)
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}
	}

	static func startCakedService() {
		do {
			try ServiceHandler.launchAgent(runMode: .user)
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}
	}

	static func stopCakedDaemon() {
		do {
			try ServiceHandler.stopAgentRunning(runMode: .user)
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}
	}

	static func startCakedDaemon() {
		do {
			try self.runAgent(runMode: .user)
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}
	}

	static func runAgent(runMode: Utils.RunMode) throws {
		do {
			try Bundle.runCaked(
				with: [
					"fork",
					"service",
					"listen",
					"--tcp",
					"--rest",
					"--log-level=\(CakeAgentLib.Logger.Level().description)",
				],
				standardOutput: AppLog.originalOutput,
				standardError: AppLog.originalError,
				runMode: runMode
			) { error in
				if let error {
					// The handler runs off the main thread, where an NSAlert can't be opened
					DispatchQueue.main.async {
						alertError(error)
					}
				}
			}
		} catch {
			alertError(error)
		}
	}
}

/// Helper view to wrap VMView with dismiss action on PackerLiteEngine termination notification
private struct DismissableVMContainer<Content: View>: View {
	@Environment(\.dismiss) private var dismiss
	let vm: VirtualMachine
	@ViewBuilder var content: () -> Content

	var body: some View {
		content()
			.onReceive(PackerLiteEngine.provisionedTerminatedNotification, object: vm) { _ in
				dismiss()
			}
	}
}

class MainUIAppDelegate: NSObject, NSApplicationDelegate {
	static private(set) var instance: MainUIAppDelegate!

	@Setting("HideDockIcon") private var isDockIconHidden: Bool = false
	@Setting("HasSeenSandboxSplash") private var hasSeenSandboxSplash: Bool = false

	override init() {
		super.init()
		MainUIAppDelegate.instance = self
		Bundle.runInCaker = true
	}

	func applicationDidFinishLaunching(_ notification: Notification) {
		Self.ensureCertificates()

		#if USE_AUTHORIZATION_HELPER
			// The user can turn the helper off in Settings: then `sudo` is used and nothing is registered here.
			if Bundle.isApplicationSandboxed == false && UserDefaults.standard.bool(forKey: DirectAuthorizationHelperConnector.disabledByUserKey) {
				Self.ensurePrivilegedBootstrapFiles()
				Self.askUserToInstallCakedAgent()
			} else if Bundle.isApplicationSandboxed == false {
				while DirectAuthorizationHelperConnector.install() == false {
					// The helper isn't approved yet: tell the user to approve it in System Settings, then quit.
					NSApplication.shared.setActivationPolicy(.regular)

					let alert = NSGlassEffectAlert()

					alert.messageText = String(localized: "Helper approval required")
					alert.informativeText = String(localized: "Caker's privileged helper must be approved in System Settings > General > Login Items & Extensions. Approve it, then continue Caker.")
					alert.alertStyle = .warning
					alert.addButton(withTitle: String(localized: "Continue"))
					alert.addButton(withTitle: String(localized: "Quit"))

					if alert.runModal() == .alertSecondButtonReturn {
						NSApplication.shared.terminate(nil)
					}
				}

				Task {
					// The rule pins caked by digest: after an update (the package rewrites it, but a Sparkle update does not) it has to be written again.
					// Checking it runs sudo, so not on the main thread.
					var needsInstall = Self.isPrivilegedBootstrapFilesInstalled == false

					if needsInstall == false {
						needsInstall = await Task.detached { Self.isSudoersRuleStale }.value
					}

					if needsInstall {
						// The helper installs the files once it is approved; the administrator prompt is the fallback.
						await Self.installPrivilegedBootstrapFilesWithHelper()
					}

					await MainActor.run {
						if needsInstall {
							Self.ensurePrivilegedBootstrapFiles()
						}

						Self.askUserToInstallCakedAgent()
					}
				}
			} else {
				Self.ensurePrivilegedBootstrapFiles()
				Self.askUserToInstallCakedAgent()
			}
		#else
			Self.ensurePrivilegedBootstrapFiles()
			Self.askUserToInstallCakedAgent()
		#endif

		if isDockIconHidden {
			NSApplication.shared.setActivationPolicy(.accessory)
		} else {
			NSApplication.shared.setActivationPolicy(.regular)
			EnvironmentValues().openWindow(id: "home")
			NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
		}

		if Bundle.isApplicationSandboxed && hasSeenSandboxSplash == false {
			EnvironmentValues().openWindow(id: "sandbox-splash")
		}
	}

	static func ensureCertificates() {
		do {
			_ = try CertificatesLocation.createCertificats(runMode: .app)
			_ = try CertificatesLocation.createAgentCertificats(runMode: .app)
		} catch {
			CakeAgentLib.Logger("MainUIAppDelegate").warn("Failed to ensure certificates: \(error.localizedDescription)")

			MainActor.assumeIsolated {
				alertError(String(localized: "Certificates"), String(localized: "Failed to install certificates. Please check the logs for more information."))
			}

			NSApplication.shared.terminate(self)
		}
	}

	static var isPrivilegedBootstrapFilesInstalled: Bool {
		#if APPSTORE
			FileManager.default.fileExists(atPath: "/etc/paths.d/com.aldunelabs.caker")
		#else
			FileManager.default.fileExists(atPath: "/etc/paths.d/com.aldunelabs.caker") && FileManager.default.fileExists(atPath: SudoCaked.sudoersRulePath(uid: getuid()))
				&& SudoCaked.legacySudoersRulePaths.allSatisfy { FileManager.default.fileExists(atPath: $0) == false }
		#endif
	}

	#if !APPSTORE && USE_AUTHORIZATION_HELPER
		/// The passwordless sudo rule pins `caked` by its digest, so it stops working when the app is updated. True when the rule exists,
		/// no longer accepts the bundled `caked`, and could be written again (a bundle that isn't root-owned never gets a rule).
		static var isSudoersRuleStale: Bool {
			guard let path = Bundle.main.cakerBuildPlugInsPath.first, FileManager.default.fileExists(atPath: SudoCaked.sudoersRulePath(uid: getuid())) else {
				return false
			}

			let caked = URL(fileURLWithPath: path).appendingPathComponent("caked")

			#if BECOME_PARANOID
				return SudoCaked.isProtectedBundledBinary(caked) && SudoCaked.isCurrent(for: caked) == false
			#else
				return SudoCaked.isCurrent(for: caked) == false
			#endif
		}

		/// Installs /etc/paths.d/com.aldunelabs.caker and the current user's /etc/sudoers.d/caked-pinned-<uid> through the privileged helper once it is
		/// registered and approved (waits up to two minutes for the approval in Login Items). Does nothing, and logs why, when
		/// the helper can't do it: `ensurePrivilegedBootstrapFiles()` is the fallback.
		static func installPrivilegedBootstrapFilesWithHelper() async {
			let log = CakeAgentLib.Logger("MainUIAppDelegate")
			let deadline = Date().addingTimeInterval(120)

			if DirectAuthorizationHelperConnector.daemonStatus == .requiresApproval {
				// The user must approve the daemon in System Settings > General > Login Items.
				SMAppService.openSystemSettingsLoginItems()
			}

			while DirectAuthorizationHelperConnector.daemonStatus == .requiresApproval && Date() < deadline {
				try? await Task.sleep(for: .seconds(2))
			}

			guard DirectAuthorizationHelperConnector.daemonStatus == .enabled else {
				log.info("The privileged helper is not enabled, cannot install the privileged files with it")
				return
			}

			do {
				let appPath = Bundle.main.bundlePath

				if let reason = try await DirectAuthorizationHelperConnector.viaHelper(runMode: .user, { try await $0.installPriviligedFiles(cakerPath: appPath) }) {
					log.info(reason)
				}
			} catch {
				log.warn("The privileged helper failed to install the privileged files: \(error)")
			}
		}
	#endif

	static func ensurePrivilegedBootstrapFiles() {
		let pluginPaths = Bundle.main.cakerBuildPlugInsPath

		guard pluginPaths.isEmpty == false else {
			return
		}

		do {
			let pathsFile = URL(fileURLWithPath: "/etc/paths.d/com.aldunelabs.caker")
			let needsPathsFile = FileManager.default.fileExists(atPath: pathsFile.path(percentEncoded: false)) == false

			#if !APPSTORE
				let sudoersFile = URL(fileURLWithPath: SudoCaked.sudoersRulePath(uid: getuid()))
				let cakedURL = URL(fileURLWithPath: pluginPaths[0]).appendingPathComponent("caked")
				// The rule pins `caked` by digest, so an updated app needs it written again.
				let needsSudoersFile = FileManager.default.fileExists(atPath: sudoersFile.path(percentEncoded: false)) == false || SudoCaked.isCurrent(for: cakedURL) == false

				// The `%everyone` rule of earlier versions is removed whatever happens to the new one.
				let legacySudoersFiles = SudoCaked.legacySudoersRulePaths.filter { FileManager.default.fileExists(atPath: $0) }
				let hasLegacySudoersFile = legacySudoersFiles.isEmpty == false

				guard needsPathsFile || needsSudoersFile || hasLegacySudoersFile else { return }
			#else
				guard needsPathsFile else { return }
			#endif

			var contents: [String] = ["#!/bin/sh\n"]
			var pathsContent: String = ""

			if needsPathsFile {
				pathsContent = pluginPaths.map { $0.hasSuffix("\n") ? $0 : "\($0)\n" }.joined()
				try contents.append(contentsOf: installRootOwnedFile(content: pathsContent, to: pathsFile, mode: "0644"))
			}

			#if !APPSTORE
				if needsSudoersFile {
					do {
						// Only a root-owned bundle (a package install) gets a passwordless rule, and only for the current user.
						let sudoersContent = try SudoCaked.sudoersRule(uid: getuid(), caked: cakedURL)

						try contents.append(contentsOf: installRootOwnedFile(content: sudoersContent, to: sudoersFile, mode: "0440"))
					} catch {
						CakeAgentLib.Logger("MainUIAppDelegate").warn("No passwordless sudo rule installed for caked: \(error.localizedDescription)")
					}
				}

				if hasLegacySudoersFile {
					contents.append("rm -f \(legacySudoersFiles.joined(separator: " "))")
				}
			#endif

			if geteuid() != 0 && contents.count > 1 {
				let shouldContinue = MainActor.assumeIsolated {
					showPrivilegedInstallationConfirmation()
				}
				guard shouldContinue else {
					NSApplication.shared.terminate(self)
					return
				}

				if Bundle.isApplicationSandboxed {
					do {
						try print(runPrivilegedWithBundledScript(pathsContent: pathsContent))
					} catch {
						#if DEBUG
							Logger(self).debug("Failed to run privileged with bundled script: \(error)")
						#endif
						MainActor.assumeIsolated {
							showCommandToPasteAlert(contents)
						}
					}
				} else {
					do {
						try print(runPrivileged(contents))
					} catch {
						MainActor.assumeIsolated {
							showRunInTerminalAlert(contents)
						}
					}
				}

				AppState.shared.reloadNetworks()
			}
		} catch {
			CakeAgentLib.Logger("MainUIAppDelegate").warn("Failed to ensure privileged bootstrap files: \(error.localizedDescription)")

			MainActor.assumeIsolated {
				alertError(String(localized: "Admin rights"), String(localized: "Failed to ensure privileged bootstrap files"))
			}

			NSApplication.shared.terminate(self)
		}
	}

	@MainActor
	private static func showRunInTerminalAlert(_ contents: [String]) {
		NSApplication.shared.setActivationPolicy(.regular)

		let scriptBody = contents.dropFirst().joined(separator: "\n")
		let sudoScript = "sudo sh << 'SUDOEOF'\n\(scriptBody)\nSUDOEOF"

		let alert = NSGlassEffectAlert()
		alert.messageText = String(localized: "Admin rights required")
		alert.informativeText = String(localized: "Could not obtain admin privileges. Please run the following command in Terminal, then relaunch Caker:")

		let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
		textView.string = sudoScript
		textView.isEditable = false
		textView.isSelectable = true
		textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
		textView.backgroundColor = NSColor.windowBackgroundColor

		let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
		scrollView.documentView = textView
		scrollView.hasVerticalScroller = true
		scrollView.hasHorizontalScroller = true
		scrollView.borderType = .bezelBorder

		alert.accessoryView = scrollView
		alert.addButton(withTitle: String(localized: "Copy & Quit"))
		alert.addButton(withTitle: String(localized: "Quit"))

		if alert.runModal() == .alertFirstButtonReturn {
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(sudoScript, forType: .string)
		}

		NSApplication.shared.terminate(self)
	}

	@MainActor
	private static func showPrivilegedInstallationConfirmation() -> Bool {
		NSApplication.shared.setActivationPolicy(.regular)

		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Administrator Access Required")
		alert.informativeText = String(
			localized:
				"Caker needs to install privileged files to allow caked and cakectl to function. macOS will prompt for your administrator password via a system dialog. Click Continue to proceed, or Quit to exit.")
		alert.alertStyle = .informational
		alert.addButton(withTitle: String(localized: "Continue"))
		alert.addButton(withTitle: String(localized: "Quit"))

		return alert.runModal() == .alertFirstButtonReturn
	}

	@MainActor
	private static func showCommandToPasteAlert(_ contents: [String]) {
		NSApplication.shared.setActivationPolicy(.regular)

		let scriptBody = contents.dropFirst().joined(separator: "\n")
		let sudoScript = "sudo sh << 'SUDOEOF'\n\(scriptBody)\nSUDOEOF"

		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Manual configuration required")
		alert.informativeText = String(
			localized:
				"To allow use command caked and cakectl in terminal, path must be added to /etc/paths.d/com.aldunelabs.caker. Please run the following command in Terminal or do it later in settings.")

		let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
		textView.string = sudoScript
		textView.isEditable = false
		textView.isSelectable = true
		textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
		textView.backgroundColor = NSColor.windowBackgroundColor

		let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
		scrollView.documentView = textView
		scrollView.hasVerticalScroller = true
		scrollView.hasHorizontalScroller = true
		scrollView.borderType = .bezelBorder

		alert.accessoryView = scrollView
		alert.addButton(withTitle: String(localized: "Copy & Quit"))
		alert.addButton(withTitle: String(localized: "Quit"))

		if alert.runModal() == .alertFirstButtonReturn {
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(sudoScript, forType: .string)
		}

		NSApplication.shared.terminate(self)
	}

	static func askUserToInstallCakedAgent() {
		#if USE_SMAPPSERVICE
			if MainApp.isAgentInstalled() == false {
				MainActor.assumeIsolated {
					showInstallAgentAlert()
				}
			}
		#endif
	}

	#if USE_SMAPPSERVICE
		@MainActor
		private static func showInstallAgentAlert() {
			NSApplication.shared.setActivationPolicy(.regular)

			let alert = NSGlassEffectAlert()

			alert.messageText = String(localized: "caked Agent Not Installed")
			alert.informativeText = String(localized: "The caked background agent is not installed. Would you like to install it now to enable full functionality?")
			alert.alertStyle = .warning
			alert.addButton(withTitle: String(localized: "Install"))
			alert.addButton(withTitle: String(localized: "Later"))

			if alert.runModal() == .alertFirstButtonReturn {
				MainApp.installCakedService()
			}
		}
	#endif

	private static func installRootOwnedFile(content: String, to destination: URL, mode: String) throws -> [String] {
		var result: [String] = []

		let temporaryFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(destination.lastPathComponent)
		let parent = destination.deletingLastPathComponent()
		let logger = CakeAgentLib.Logger("MainUIAppDelegate")

		try? temporaryFile.delete()

		try content.write(to: temporaryFile, atomically: true, encoding: .utf8)

		if geteuid() == 0 {
			defer {
				try? FileManager.default.removeItem(at: temporaryFile)
			}

			try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

			logger.debug(try Shell.command("/usr/bin/install", arguments: ["-o", "root", "-g", "wheel", "-m", mode, temporaryFile.path(percentEncoded: false), destination.path(percentEncoded: false)]))
		} else {
			result.append(contentsOf: [
				"/usr/bin/install -d -m 755 \(parent.path(percentEncoded: false))",
				"/usr/bin/install -o root -g wheel -m \(mode) \(temporaryFile.path(percentEncoded: false)) \(destination.path(percentEncoded: false))",
				"rm -f \(temporaryFile.path(percentEncoded: false))",
			])
		}

		return result
	}

	func applicationWillTerminate(_ notification: Notification) {
		AppLog.stop()
	}

	func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
		guard AppState.shared.haveVirtualMachinesRunning() else {
			return .terminateNow
		}

		let alert = NSGlassEffectAlert()
		alert.messageText = String(localized: "Virtual Machines Running")
		alert.informativeText = String(localized: "Some virtual machines are currently running. Do you want to terminate them and quit?")
		alert.alertStyle = .warning
		alert.addButton(withTitle: String(localized: "Terminate All & Quit"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		if alert.runModal() == .alertFirstButtonReturn {
			Task {
				await AppState.shared.stopOrSuspendAllRunningVirtualMachines {
					sender.reply(toApplicationShouldTerminate: true)
				}
			}

			return .terminateLater
		}

		return .terminateCancel
	}

	func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
		return false
	}

	func application(_ application: NSApplication, open urls: [URL]) {
		Task {
			for vmURL in urls {
				if let document = AppState.shared.tryVirtualMachineDocument(vmURL) {
					if let vmURL = document.loadVirtualMachine() {
						if vmURL.isFileURL {
							try? await EnvironmentValues().openDocument(at: vmURL)
						} else {
							EnvironmentValues().openWindow(id: "VM", value: vmURL)
						}
					}
				}
			}

		}
	}

	private static func runPrivileged(_ commands: [String]) throws -> String {
		let temporaryFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("caker-bootstrap-\(UUID().uuidString).sh")

		try commands.joined(separator: "\n").write(to: temporaryFile, atomically: true, encoding: .utf8)

		defer {
			try? FileManager.default.removeItem(at: temporaryFile)
		}

		try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryFile.path(percentEncoded: false))

		let authorization = try Authorization.requestAdminAuthorizationIfNeeded()

		defer {
			if let authorization {
				AuthorizationFree(authorization, [.destroyRights])
			}
		}

		return try Authorization.runPrivilegedScript(temporaryFile, authorization: authorization)
	}

	private static func runPrivilegedWithBundledScript(pathsContent: String) throws -> String {
		guard let bundledURL = Bundle.main.url(forResource: "PrivilegedBootstrap", withExtension: "applescript") else {
			throw NSError(domain: NSOSStatusErrorDomain, code: -1, userInfo: [NSLocalizedDescriptionKey: "PrivilegedBootstrap.applescript not found in bundle"])
		}

		let scriptsDir = try FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
		let scriptURL = scriptsDir.appendingPathComponent("PrivilegedBootstrap.applescript")

		if FileManager.default.fileExists(atPath: scriptURL.path(percentEncoded: false)) {
			try FileManager.default.removeItem(at: scriptURL)
		}
		try FileManager.default.copyItem(at: bundledURL, to: scriptURL)

		defer {
			try? FileManager.default.removeItem(at: scriptURL)
		}

		// 'aevt'/'oapp' with argv list as keyDirectObject ('----')
		let event = NSAppleEventDescriptor.appleEvent(
			withEventClass: 0x6165_7674,
			eventID: 0x6F61_7070,
			targetDescriptor: .null(),
			returnID: -1,
			transactionID: 0
		)
		let argList = NSAppleEventDescriptor.list()
		argList.insert(NSAppleEventDescriptor(string: pathsContent), at: 0)
		event.setParam(argList, forKeyword: 0x2D2D_2D2D)  // keyDirectObject

		let task = try NSUserAppleScriptTask(url: scriptURL)
		var taskResult: Result<String, Error> = .success("")
		let semaphore = DispatchSemaphore(value: 0)

		task.execute(withAppleEvent: event) { descriptor, error in
			if let error {
				taskResult = .failure(error)
			} else {
				taskResult = .success(descriptor?.stringValue ?? "")
			}
			semaphore.signal()
		}
		semaphore.wait()

		return try taskResult.get()
	}

	private static func shellQuote(_ value: String) -> String {
		let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
		return "'\(escaped)'"
	}

}
