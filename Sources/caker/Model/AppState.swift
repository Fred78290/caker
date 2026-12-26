import CakeAgentLib
import CakedLib
import Foundation
import GRPC
import GRPCLib
import NIO
import SwiftUI
import System

struct MultipassVMInfo: Identifiable {
	var id: String { name }
	let name: String
	let state: String
	let release: String
	let ipv4: [String]
}

typealias VirtualMachineDocumentByURL = [URL: VirtualMachineDocument]

extension VirtualMachineDocumentByURL {
	var documents: [VirtualMachineDocument] {
		self.map(\.value).sorted(using: VirtualMachineDocumentComparator())
	}

	var vms: [PairedVirtualMachineDocument] {
		self.compactMap {
			PairedVirtualMachineDocument(id: $0.key, name: $0.value.name, document: $0.value)
		}.sorted(using: PairedVirtualMachineDocumentComparator())
	}
}

struct VirtualMachineDocumentComparator: SortComparator {
	var order: SortOrder = .forward

	func compare(_ lhs: VirtualMachineDocument, _ rhs: VirtualMachineDocument) -> ComparisonResult {
		if lhs.name == rhs.name {
			return .orderedSame
		}

		if order == .forward {
			return lhs.name < rhs.name ? .orderedAscending : .orderedDescending
		}

		return lhs.name > rhs.name ? .orderedAscending : .orderedDescending
	}
}

struct RemoteHandlerComparator: SortComparator {
	var order: SortOrder = .forward

	func compare(_ lhs: RemoteEntry, _ rhs: RemoteEntry) -> ComparisonResult {
		if lhs.name == rhs.name {
			return .orderedSame
		}

		if order == .forward {
			return lhs.name < rhs.name ? .orderedAscending : .orderedDescending
		}

		return lhs.name > rhs.name ? .orderedAscending : .orderedDescending
	}
}

struct BridgedNetworkComparator: SortComparator {
	var order: SortOrder = .forward

	func compare(_ lhs: BridgedNetwork, _ rhs: BridgedNetwork) -> ComparisonResult {
		if lhs.name == rhs.name {
			return .orderedSame
		}

		if order == .forward {
			return lhs.name < rhs.name ? .orderedAscending : .orderedDescending
		}

		return lhs.name > rhs.name ? .orderedAscending : .orderedDescending
	}
}

struct TemplateEntryComparator: SortComparator {
	var order: SortOrder = .forward

	func compare(_ lhs: TemplateEntry, _ rhs: TemplateEntry) -> ComparisonResult {
		if lhs.name == rhs.name {
			return .orderedSame
		}

		if order == .forward {
			return lhs.name < rhs.name ? .orderedAscending : .orderedDescending
		}

		return lhs.name > rhs.name ? .orderedAscending : .orderedDescending
	}
}

extension RemoteEntry {
	var remoteData: RemoteData {
		RemoteData(remote: self.name)
	}
}

struct PairedVirtualMachineDocument: Identifiable {
	let id: URL
	let name: String
	let document: VirtualMachineDocument
}

struct PairedVirtualMachineDocumentComparator: SortComparator {
	var order: SortOrder = .forward

	func compare(_ lhs: PairedVirtualMachineDocument, _ rhs: PairedVirtualMachineDocument) -> ComparisonResult {
		if lhs.name == rhs.name {
			return .orderedSame
		}

		if order == .forward {
			return lhs.name < rhs.name ? .orderedAscending : .orderedDescending
		}

		return lhs.name > rhs.name ? .orderedAscending : .orderedDescending
	}
}

@Observable class AppState {
	static let AppStateChanged = Notification.Name("AppStateChanged")

	private struct ServiceReply {
		let remotes: [RemoteEntry]
		let templates: [TemplateEntry]
		let networks: [BridgedNetwork]
		let virtualMachines: [URL: VirtualMachineDocument]
	}

	private let logger = Logger("AppState")
	private var agentStatusTimer: RepeatedTask? = nil
	private static var _shared: AppState! = nil

	static func loadSharedAppState() async {
		Self._shared = AppState()
	}

	static var sharedLoaded: Bool {
		return Self._shared != nil
	}

	static var shared: AppState {
		guard let shared = _shared else {
			_shared = AppState()
			return _shared
		}

		return shared
	}

	@ObservationIgnored @AppStorage("VMLaunchMode") var launchVMExternally = false
	@ObservationIgnored @AppStorage("AppearancePreference") var appearancePreference: AppearancePreference = .system
	@ObservationIgnored @AppStorage("ClipboardRedirectionEnabled") var isClipboardRedirectionEnabled = false
	@ObservationIgnored @AppStorage("DebugVNCMessageEnabled") var debugVNCMessageEnabled: Bool = false
	@ObservationIgnored @AppStorage("HideDockIcon") var isDockIconHidden = false
	@ObservationIgnored @AppStorage("ShowMenuIcon") var isMenuIconShown = true
	@ObservationIgnored @AppStorage("VirtualMachinesViewMode") var virtualMachinesViewMode: VirtualMachinesViewMode = .mosaic

	@ObservationIgnored @AppStorage(CakedKeyConfig.imdsEnabled.rawValue, store: .shared) var awsEC2MetadataEnabled: Bool = CakedKeyConfig.defaultImdsEnabled
	@ObservationIgnored @AppStorage(CakedKeyConfig.useInternalDHCPServer.rawValue, store: .shared) var useInternalDHCPServer: Bool = CakedKeyConfig.defaultUseInternalDHCPServer

	private(set) var cakedServiceInstalled: Bool = false
	private(set) var cakedServiceRunning: Bool = false
	private(set) var connectionMode: ConnectionManager.ConnectionMode = .app

	private(set) var isStopped: Bool = true
	private(set) var isSuspendable: Bool = false
	private(set) var isProvisioning: Bool = false
	private(set) var isRunning: Bool = false
	private(set) var isPaused: Bool = false
	private(set) var remotes: [RemoteEntry] = []
	private(set) var templates: [TemplateEntry] = []
	private(set) var networks: [BridgedNetwork] = []
	private(set) var virtualMachines: [URL: VirtualMachineDocument] = [:]
	private(set) var connectionManager: ConnectionManager {
		didSet {
			Utils.RunMode.current = self.connectionMode.runMode
		}
	}

	var isAgentInstalling: Bool = false
	var documents: [VirtualMachineDocument] {
		var documents = Array(virtualMachines.values)

		// Could be same...
		self.openedVirtualMachines.values.forEach { opened in
			if documents.contains(opened) == false {
				documents.append(opened)
			}
		}

		return documents
	}

	var currentDocument: VirtualMachineDocument! {
		didSet {
			self.updateState()
		}
	}

	private var openedVirtualMachines: [URL: VirtualMachineDocument] = [:]

	deinit {
		agentStatusTimer?.cancel()
		connectionManager.stopGrandCentral()
	}

	private func setRemotes(_ newValues: [RemoteEntry]) {
		self.remotes = newValues
	}

	private func setTemplates(_ newValues: [TemplateEntry]) {
		self.templates = newValues
	}

	private func setNetworks(_ newValues: [BridgedNetwork]) {
		self.networks = newValues
	}

	private func setVirtualMachines(_ newValues: [URL: VirtualMachineDocument]) {
		self.virtualMachines = newValues
		MainApp.app?.syncAppState()
	}

	private func updateFromReply(serviceReply: ServiceReply) {
		self.setVirtualMachines(serviceReply.virtualMachines)
		self.setNetworks(serviceReply.networks)
		self.setRemotes(serviceReply.remotes)
		self.setTemplates(serviceReply.templates)
	}

	@MainActor
	func updateNetworkStatus(_ name: String, running: Bool) {
		guard let idx = self.networks.firstIndex(where: { $0.name == name }) else {
			return
		}

		self.networks[idx].running = running
	}

	@MainActor
	func updateNetworks(_ networks: [Caked_NetworksReply.NetworkInfo]) {
		var newItems: [BridgedNetwork] = []
		let incomingNames = Set(networks.map(\.name))
		let deleted: [String] = self.networks.compactMap { incomingNames.contains($0.name) ? nil : $0.name }

		for network in networks {
			if let idx = self.networks.firstIndex(where: { $0.name == network.name }) {
				self.networks[idx] = BridgedNetwork(network)
			} else {
				newItems.append(BridgedNetwork(network))
			}
		}

		self.networks.removeAll(where: {
			deleted.contains($0.name)
		})

		self.networks.append(contentsOf: newItems)
		self.networks.sort(using: BridgedNetworkComparator())
	}

	func updateState() {
		if let currentDocument {
			self.isAgentInstalling = currentDocument.agent == .installing && currentDocument.status == .running
			self.isStopped = currentDocument.status == .stopped || currentDocument.status == .stopping
			self.isRunning = currentDocument.status == .running || currentDocument.status == .starting || currentDocument.status == .restarting
			self.isPaused = currentDocument.status == .paused || currentDocument.status == .pausing
			self.isSuspendable = currentDocument.status == .running && currentDocument.suspendable
			self.isProvisioning = currentDocument.status == .provisioning
		} else {
			self.isAgentInstalling = false
			self.isStopped = true
			self.isRunning = false
			self.isPaused = false
			self.isSuspendable = false
			self.isProvisioning = false
		}
	}

	private static func loadService(connectionManager: ConnectionManager) throws -> ServiceReply {
		Logger("AppState").debug("Loading data for mode: connectionMode=\(connectionManager.connectionMode.runMode)")

		return try ServiceReply(
			remotes: connectionManager.loadRemotes(),
			templates: connectionManager.loadTemplates(),
			networks: connectionManager.loadNetworks(),
			virtualMachines: connectionManager.loadVirtualMachines()
		)
	}

	private func switchMode(_ installed: Bool, connectionManager: ConnectionManager) {
		self.logger.debug("Switching mode: installed=\(installed), connectionMode=\(connectionMode)")

		if self.openedVirtualMachines.values.first(where: { document in
			self.connectionManager == document.connectionManager
		}) == nil {
			self.connectionManager.stopGrandCentral()
		}

		Utilities.group.next().makeFutureWithTask {
			try Self.loadService(connectionManager: connectionManager)
		}.whenComplete { [weak self] result in
			guard let self else { return }
			let connectionMode = connectionManager.connectionMode

			self.logger.debug("Data loaded for new mode: installed=\(installed), runMode=\(connectionMode)")

			DispatchQueue.main.async { [weak self] in
				guard let self else { return }
				self.cakedServiceInstalled = installed
				self.cakedServiceRunning = connectionMode != .app
				self.connectionMode = connectionMode
				self.connectionManager = connectionManager

				switch result {
				case .failure(let error):
					alertError(error)
				case .success(let serviceReply):
					self.setVirtualMachines(serviceReply.virtualMachines)
					self.setNetworks(serviceReply.networks)
					self.setRemotes(serviceReply.remotes)
					self.setTemplates(serviceReply.templates)

					connectionManager.startGrandCentral()

					NotificationCenter.default.post(name: Self.AppStateChanged, object: connectionManager)
				}

				// Restart timer
				self.logger.debug("Restart timer for new mode: installed=\(installed), runMode=\(connectionMode)")
				self.agentStatusTimer = Utilities.group.next().scheduleRepeatedTask(initialDelay: .seconds(1), delay: .seconds(1)) { [weak self] task in
					self?.agentStatusWatch(task)
				}
			}
		}
	}

	func agentStatusWatch(_ task: RepeatedTask) {
		guard self.connectionMode != .remote else { return }

		let runMode = ServiceHandler.runningMode
		let connectionMode = ConnectionManager.ConnectionMode(runMode)
		let installed = MainApp.isAgentInstalled()
		if self.cakedServiceInstalled != installed || self.connectionMode != connectionMode {
			// Suspend timer
			self.logger.debug("Suspend timer for new mode: installed=\(installed), connectionMode=\(connectionMode)")
			self.agentStatusTimer = nil
			task.cancel()

			DispatchQueue.main.async {
				self.switchMode(installed, connectionManager: ConnectionManager.connectionManager(runMode))
			}
		}
	}

	private init() {
		let runMode = ServiceHandler.runningMode
		let connectionManager = ConnectionManager.connectionManager(runMode)
		let cakedServiceInstalled = MainApp.isAgentInstalled()
		let cakedServiceRunning = connectionManager.connectionMode != .app

		// Start polling agent running status every second
		self.connectionMode = connectionManager.connectionMode
		self.cakedServiceInstalled = cakedServiceInstalled
		self.cakedServiceRunning = cakedServiceRunning
		self.connectionManager = connectionManager
		self.agentStatusTimer = nil

		if connectionManager.connectionMode == .app {
			self.agentStatusTimer = Utilities.group.next().scheduleRepeatedTask(initialDelay: .seconds(1), delay: .seconds(1)) { [weak self] task in
				self?.agentStatusWatch(task)
			}

			if let serviceReply = try? Self.loadService(connectionManager: connectionManager) {
				self.updateFromReply(serviceReply: serviceReply)
				connectionManager.startGrandCentral()
			}
		} else {
			self.switchMode(cakedServiceInstalled, connectionManager: connectionManager)
		}
	}

	func connectToRemote(_ serviceURL: URL) {
		self.switchMode(self.cakedServiceInstalled, connectionManager: ConnectionManager(serviceURL: serviceURL))
	}

	func connectToLocal() {
		self.switchMode(self.cakedServiceInstalled, connectionManager: ConnectionManager.appConnectionManager)
	}

	func loadNetworks() -> [BridgedNetwork] {
		self.connectionManager.loadNetworks()
	}

	func reloadNetworks() {
		self.setNetworks(self.loadNetworks())
	}

	func loadRemotes() -> [RemoteEntry] {
		if let result = try? self.connectionManager.loadRemotes() {
			return result
		}

		return []
	}

	func reloadRemotes() {
		self.setRemotes(self.loadRemotes())
	}

	func addRemote(name: String, url: URL) async throws {
		let result = try await self.connectionManager.addRemote(name: name, url: url)

		guard result.created else {
			throw ServiceError(result.reason)
		}

		self.reloadRemotes()
	}

	func remoteExists(name: String) -> Bool {
		self.remotes.first {
			$0.name == name
		} != nil
	}

	@MainActor
	func updateRemote(_ remotes: [RemoteEntry]) {
		self.setRemotes(remotes.sorted(using: RemoteHandlerComparator()))
	}

	func loadTemplates() -> [TemplateEntry] {
		if let result = try? self.connectionManager.loadTemplates() {
			return result
		}

		return []
	}

	@MainActor
	func reloadTemplates() {
		self.setTemplates(self.loadTemplates())
	}

	@MainActor
	func updateTemplates(_ templates: [TemplateEntry]) {
		self.setTemplates(templates.sorted(using: TemplateEntryComparator()))
	}

	func loadImages(remote: String) async -> [ImageInfo] {
		if let result = try? await self.connectionManager.loadImages(remote: remote) {
			return result.sorted(by: {
				if let first = $0.aliases.first, let second = $1.aliases.first {
					return first.lowercased() < second.lowercased()
				} else if let first = $0.uploaded, let second = $1.uploaded {
					return first < second
				}

				return $0.fingerprint < $1.fingerprint
			})
		}

		return []
	}

	func createNetwork(network: BridgedNetwork) throws {
		try self.connectionManager.createNetwork(network: network)
		self.reloadNetworks()
	}

	func configureNetwork(network: BridgedNetwork) -> ConfiguredNetworkReply {
		self.connectionManager.configureNetwork(network: network)
	}

	func statusNetwork(network: BridgedNetwork) -> NetworkInfoReply {
		self.connectionManager.statusNetwork(network: network)
	}

	func startNetwork(networkName: String) -> StartedNetworkReply {
		self.connectionManager.startNetwork(networkName: networkName)
	}

	func stopNetwork(networkName: String) -> StoppedNetworkReply {
		self.connectionManager.stopNetwork(networkName: networkName)
	}

	func networkExists(name: String) -> Bool {
		self.networks.first {
			$0.name == name
		} != nil
	}

	/// Creates a template from the current VM, see `createTemplate(from:templateName:)`.
	@MainActor
	func createTemplate(templateName: String) async {
		guard let currentDocument = self.currentDocument else {
			alertError(ServiceError(String(localized: "No VM found")))
			return
		}

		guard currentDocument.status.isStopped else {
			alertError(ServiceError(String(localized: "VM is running")))
			return
		}

		await self.createTemplate(from: currentDocument, templateName: templateName)
	}

	/// Creates a template from `vm` behind a cancellable wait window, then reloads the templates or
	/// reports the failure. Cancel kills and deletes the temporary VM and a template being written.
	@MainActor
	func createTemplate(from vm: VirtualMachineDocument, templateName: String) async {
		let vmURL = vm.url
		// The VM's own connection: a document opened through another one stays open after the app switches.
		let connectionManager = vm.connectionManager

		do {
			let (result, cancelled) = try await WaitWindow.run(
				title: String(localized: "Creating template"),
				message: String(format: String(localized: "Creating template “%@” from “%@”…"), templateName, vm.name),
				cancellable: true
			) {
				try await connectionManager.createTemplate(vmURL: vmURL, templateName: templateName)
			}

			if result.created {
				// The template list is the current connection's: only reload it when the template landed there.
				if connectionManager == self.connectionManager {
					self.reloadTemplates()
				}
			} else if cancelled == false {
				alertError(String(localized: "Failed to create template"), result.reason ?? String(localized: "Internal error"))
			}
		} catch is CancellationError {
			// Cancelled by the user: nothing to report.
		} catch {
			alertError(error)
		}
	}

	func templateExists(name: String) -> Bool {
		self.templates.first {
			$0.name == name
		} != nil
	}

	func templateInfos(name: String) async -> InfoTemplateReply {
		if let result = try? await self.connectionManager.templateInfos(templateName: name) {
			return result
		}

		return InfoTemplateReply(success: false, reason: String(localized: "Failed to load template info"), infos: nil)
	}

	func buildVirtualMachine(options: BuildOptions, queue: DispatchQueue? = nil, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> BuildedReply {
		try await self.connectionManager.buildVirtualMachine(options: options, queue: queue, progressHandler: progressHandler)
	}

	func findVirtualMachineDocument(_ url: URL?) -> VirtualMachineDocument? {
		guard let url = self.fullQualifiedVMUrl(url) else {
			return nil
		}

		guard let vm = self.openedVirtualMachines[url] else {
			return self.virtualMachines[url]
		}

		return vm
	}

	func findVirtualMachineDocument(_ name: String) -> VirtualMachineDocument? {
		findVirtualMachineDocument(self.connectionManager.vmURL(name))
	}

	func fullQualifiedVMUrl(_ vmURL: URL?) -> URL? {
		guard let vmURL = vmURL else {
			return nil
		}

		let storage = StorageLocation(runMode: self.connectionMode.runMode)

		// Try to convert local file URL to "vm://name"
		if vmURL.isFileURL {
			if self.connectionMode == .user || self.connectionMode == .system {
				// Look same place
				if vmURL.absoluteString.hasPrefix(storage.rootURL.absoluteString) {
					// Find it by its folder, which doesn't carry its name
					if let location = try? storage.location(folder: vmURL.lastPathComponent.deletingPathExtension).validate(), location.rootURL == vmURL {
						return URL(spaced: "\(VMLocation.scheme)://\(location.name)")!
					}
				}
			}
		} else if self.connectionMode == .app && VMLocation.supportedSchemes.contains(vmURL.scheme) {
			// We run standalone convert to file url
			if let location = try? StorageLocation(runMode: self.connectionMode.runMode).find(vmURL.vmName) {
				return location.rootURL
			}
		}

		return vmURL
	}

	func tryVirtualMachineDocument(_ vmURL: URL) -> VirtualMachineDocument? {
		guard let vmURL = self.fullQualifiedVMUrl(vmURL) else {
			return nil
		}

		guard let vm = self.findVirtualMachineDocument(vmURL) else {
			guard let vm = try? VirtualMachineDocument.openVirtualMachineDocument(vmURL, connectionManager: self.connectionManager) else {
				return nil
			}

			self.virtualMachines[vmURL] = vm

			return vm
		}

		return vm
	}

	@discardableResult
	func addVirtualMachineDocument(_ vmURL: URL) -> VirtualMachineDocument? {
		guard let vm = self.findVirtualMachineDocument(vmURL) else {
			guard let vm = try? VirtualMachineDocument.openVirtualMachineDocument(vmURL, connectionManager: self.connectionManager) else {
				return nil
			}

			self.virtualMachines[vmURL] = vm
			return vm
		}

		return vm
	}

	func removeVirtualMachineDocument(_ vmURL: URL) {
		if self.virtualMachines[vmURL] != nil {
			self.virtualMachines.removeValue(forKey: vmURL)

			MainApp.app?.removeStateVirtualMachineDocument(with: vmURL)
		}

		if self.openedVirtualMachines[vmURL] != nil {
			self.openedVirtualMachines.removeValue(forKey: vmURL)
		}
	}

	func haveVirtualMachinesRunning() -> Bool {
		guard self.openedVirtualMachines.values.first(where: { $0.status == .running && $0.url.isFileURL && $0.externalRunning == false }) == nil else {
			return true
		}

		return virtualMachines.values.first { vm in
			guard vm.status == .running && vm.url.isFileURL else {
				return false
			}

			return vm.externalRunning == false
		} != nil
	}

	func stopAllRunningVirtualMachines() {
		documents
			.filter { $0.internalRunning }
			.forEach { $0.stopFromUI(force: true) }
	}

	func stopOrSuspendAllRunningVirtualMachines(_ completionHandler: @MainActor @escaping () -> Void) async {
		let documents = self.documents.filter { $0.internalRunning }
		let eventLoop = Utilities.group.next()
		let futures = documents.map { document in
			return eventLoop.makeFutureWithTask {
				await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
					DispatchQueue.main.async {
						if document.suspendable {
							document.suspendFromUI { _ in
								continuation.resume()
							}
						} else {
							document.stopFromUI(force: false) { _ in
								continuation.resume()
							}
						}
					}
				}
			}
		}

		EventLoopFuture.andAllComplete(futures, on: eventLoop).whenComplete { _ in
			DispatchQueue.main.async {
				completionHandler()
			}
		}
	}

	func replaceVirtualMachineDocument(_ url: URL, with document: VirtualMachineDocument) {
		DispatchQueue.main.async { [weak self] in
			self?.virtualMachines[url] = document
		}
	}

	func createTemplate(document vm: VirtualMachineDocument) {
		let alert = NSGlassEffectAlert()
		let txt = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

		alert.messageText = String(localized: "Create template")
		alert.informativeText = String(localized: "Name of the new template")
		alert.alertStyle = .informational
		alert.addButton(withTitle: String(localized: "Create"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		alert.accessoryView = txt

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			let templateName = txt.stringValue

			Task { @MainActor in
				await self.createTemplate(from: vm, templateName: templateName)
			}
		}
	}

	func duplicateVirtualMachine(document vm: VirtualMachineDocument) {
		let alert = NSGlassEffectAlert()
		let txt = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

		alert.messageText = String(localized: "Duplicate virtual machine")
		alert.informativeText = String(localized: "Name of the new vm")
		alert.alertStyle = .informational
		alert.addButton(withTitle: String(localized: "Duplicate"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		alert.accessoryView = txt

		guard alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn else {
			return
		}

		let newName = txt.stringValue
		let vmURL = vm.url
		// The VM's own connection: a document opened through another one stays open after the app switches.
		let connectionManager = vm.connectionManager
		let runMode = connectionManager.connectionMode.runMode
		let isAppMode = connectionManager.connectionMode == .app

		Task { @MainActor in
			do {
				let (result, cancelled) = try await WaitWindow.run(
					title: String(localized: "Duplicating virtual machine"),
					message: String(format: String(localized: "Duplicating “%@” to “%@”…"), vm.name, newName),
					cancellable: true
				) {
					// Cancel kills and deletes the temporary VM; a duplicate already moved into place still succeeds.
					try await connectionManager.duplicateVirtualMachine(vmURL: vmURL, to: newName, resetMacAddress: true)
				}

				if result.duplicated {
					// The window doesn't block switching connections: the VM list is the current connection's, so
					// the copy is only added there when it was made through it (a new connection loads its own list).
					guard connectionManager == self.connectionManager else {
						return
					}

					if isAppMode {
						let location = try StorageLocation(runMode: runMode).find(newName)
						self.addVirtualMachineDocument(location.rootURL)
					} else if let newURL = URL(spaced: "\(VMLocation.scheme)://\(newName)") {
						self.addVirtualMachineDocument(newURL)
					} else {
						alertError(String(localized: "Failed to duplicate virtual machine"), String(localized: "Internal error: invalid VM location URL"))
					}
				} else if cancelled == false {
					alertError(String(localized: "Failed to duplicate virtual machine"), result.reason)
				}
			} catch is CancellationError {
				// Cancelled by the user: nothing to report.
			} catch {
				alertError(error)
			}
		}
	}

	func renameVirtualMachine(document vm: VirtualMachineDocument) {
		let alert = NSAlert()
		let txt = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

		alert.messageText = String(localized: "Rename virtual machine")
		alert.informativeText = String(localized: "New name for \(vm.name)")
		alert.alertStyle = .informational
		alert.addButton(withTitle: String(localized: "Rename"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		txt.stringValue = vm.name
		alert.accessoryView = txt

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			let newName = txt.stringValue

			do {
				let result = try vm.renameVirtualMachine(to: newName)

				if result.renamed {
					let oldURL = vm.url

					if self.connectionMode == .app {
						let location = try StorageLocation(runMode: self.connectionMode.runMode).find(newName)
						self.removeVirtualMachineDocument(oldURL)
						self.addVirtualMachineDocument(location.rootURL)
					} else if let vmURL = URL(spaced: "\(VMLocation.scheme)://\(newName)") {
						self.removeVirtualMachineDocument(oldURL)
						self.addVirtualMachineDocument(vmURL)
					} else {
						DispatchQueue.main.async {
							alertError(String(localized: "Failed to rename virtual machine"), String(localized: "Internal error: invalid VM location URL"))
						}
					}
				} else {
					DispatchQueue.main.async {
						alertError(String(localized: "Failed to rename virtual machine"), result.reason)
					}
				}
			} catch {
				DispatchQueue.main.async {
					alertError(error)
				}
			}
		}
	}

	func deleteVirtualMachine(document vm: VirtualMachineDocument) {
		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Delete virtual machine")
		alert.informativeText = String(localized: "Are you sure you want to delete \(vm.name)? This action cannot be undone.")
		alert.alertStyle = .critical
		alert.addButton(withTitle: String(localized: "Delete"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			do {
				NotificationCenter.default.post(name: VirtualMachineDocument.DeleteVirtualMachine, object: vm, userInfo: ["document": vm.url])

				let result = try vm.deleteVirtualMachine()

				if result.success {
					vm.setState(.deleted)
					self.removeVirtualMachineDocument(vm.url)
				} else {
					DispatchQueue.main.async {
						alertError(String(localized: "Delete failed"), result.reason)
					}
				}
			} catch {
				DispatchQueue.main.async {
					alertError(error)
				}
			}
		}
	}

	func deleteNetwork(name: String) {
		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Delete network")
		alert.informativeText = String(localized: "Are you sure you want to delete network \(name)? This action cannot be undone.")
		alert.alertStyle = .critical
		alert.addButton(withTitle: String(localized: "Delete"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			let result = self.connectionManager.deleteNetwork(networkName: name)

			if result.deleted {
				self.reloadNetworks()
			} else {
				DispatchQueue.main.async {
					alertError(String(localized: "Delete failed"), result.reason)
				}
			}
		}
	}

	func duplicateTemplate(name: String) {
		let alert = NSGlassEffectAlert()
		let txt = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

		alert.messageText = String(localized: "Clone template")
		alert.informativeText = String(localized: "Name of the new template")
		alert.alertStyle = .informational
		alert.addButton(withTitle: String(localized: "Clone"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		alert.accessoryView = txt

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			let templateName = txt.stringValue
			Task {
				do {
					let result = try await self.connectionManager.duplicateTemplate(sourceName: name, templateName: templateName)

					if result.duplicated {
						await self.reloadTemplates()
					} else {
						await alertError(String(localized: "Failed to clone template"), result.reason)
					}
				} catch {
					await alertError(error)
				}
			}
		}
	}

	func deleteTemplate(name: String) {
		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Delete template")
		alert.informativeText = String(localized: "Are you sure you want to delete template \(name)? This action cannot be undone.")
		alert.alertStyle = .critical
		alert.addButton(withTitle: String(localized: "Delete"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			Task {
				do {
					let result = try await self.connectionManager.deleteTemplate(templateName: name)

					if result.deleted {
						await self.reloadTemplates()
					} else {
						await alertError(String(localized: "Delete failed"), result.reason)
					}
				} catch {
					await alertError(error)
				}
			}
		}
	}

	func deleteRemote(name: String) {
		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Delete remote")
		alert.informativeText = String(localized: "Are you sure you want to delete remote \(name)? This action cannot be undone.")
		alert.alertStyle = .critical
		alert.addButton(withTitle: String(localized: "Delete"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
			do {
				let result = try self.connectionManager.deleteRemote(name: name)

				if result.deleted {
					self.reloadRemotes()
				} else {
					DispatchQueue.main.async {
						alertError(String(localized: "Delete failed"), result.reason)
					}
				}
			} catch {
				DispatchQueue.main.async {
					alertError(error)
				}
			}
		}
	}

	func openVirtualMachineDocument(_ document: VirtualMachineDocument) {
		self.openedVirtualMachines[document.url] = document
	}

	func closeVirtualMachineDocument(_ document: VirtualMachineDocument) {
		if self.currentDocument == document {
			self.currentDocument = nil
		}

		self.openedVirtualMachines.removeValue(forKey: document.url)
	}

	func reloadVirtualMachines() {
		if let vms = try? self.connectionManager.loadVirtualMachines() {
			self.setVirtualMachines(vms)
		}
	}

	func listMultipassVMs() throws -> (driver: String, vms: [MultipassVMInfo]) {
		struct ListEntry: Decodable {
			let name: String
			let state: String
			let release: String
			let ipv4: [String]?
		}
		struct ListResponse: Decodable {
			let list: [ListEntry]
		}

		let driver = try Bundle.execSandboxed("multipass", with: ["get", "local.driver"]) { (exitCode, stdout, stderr) in
			guard exitCode == 0 else {
				throw ServiceError(String(localized: "Multipass: failed to get driver: \(stderr)"))
			}

			return stdout.trimmingCharacters(in: .whitespacesAndNewlines)
		}

		let output = try Bundle.execSandboxed("multipass", with: ["list", "--format", "json"]) { (exitCode, stdout, stderr) in
			guard exitCode == 0 else {
				throw ServiceError(String(localized: "Multipass: failed to list VMs: \(stderr)"))
			}

			return stdout
		}

		guard let data = output.data(using: .utf8) else {
			return (driver, [])
		}

		let response = try JSONDecoder().decode(ListResponse.self, from: data)

		return (
			driver,
			response.list.map { entry in
				MultipassVMInfo(name: entry.name, state: entry.state, release: entry.release, ipv4: entry.ipv4 ?? [])
			}
		)
	}

	func authenticateMultipass(_ passphrase: String) throws {
		try Bundle.execSandboxed("multipass", with: ["authenticate", passphrase]) { (exitCode, stdout, stderr) in
			guard exitCode == 0 else {
				throw ServiceError(String(localized: "Multipass: failed to authenticate: \(stderr)"))
			}

			return stdout
		}
	}

	func importFromMultipass(source: String, name: String, userName: String, password: String, clearPassword: Bool, sshKey: String?, sshPassphrase: String?, driver: String) -> ImportedReply {
		ImportHandler.importVM(
			importer: ImportHandler.ImportSource.multipass.importer,
			source: source,
			name: name,
			userName: userName,
			password: password,
			clearPassword: clearPassword,
			sshPrivateKey: sshKey.flatMap { $0.isEmpty ? nil : $0 },
			passphrase: sshPassphrase.flatMap { $0.isEmpty ? nil : $0 },
			copyDisk: true,
			customArguments: ["driver": driver],
			uid: geteuid(),
			gid: getegid(),
			runMode: connectionMode.runMode
		)
	}

	func importFromVMware(source: String, name: String, userName: String, password: String, clearPassword: Bool, sshKey: String?, sshPassphrase: String?) -> ImportedReply {
		ImportHandler.importVM(
			importer: ImportHandler.ImportSource.vmdk.importer,
			source: source,
			name: name,
			userName: userName,
			password: password,
			clearPassword: clearPassword,
			sshPrivateKey: sshKey.flatMap { $0.isEmpty ? nil : $0 },
			passphrase: sshPassphrase.flatMap { $0.isEmpty ? nil : $0 },
			copyDisk: true,
			uid: geteuid(),
			gid: getegid(),
			runMode: connectionMode.runMode
		)
	}

	private func importFrom(_ importSource: ImportHandler.ImportSource, source: String, name: String, userName: String, password: String, clearPassword: Bool, sshKey: String?, sshPassphrase: String?, copyDisk: Bool) -> ImportedReply {
		ImportHandler.importVM(
			importer: importSource.importer,
			source: source,
			name: name,
			userName: userName,
			password: password,
			clearPassword: clearPassword,
			sshPrivateKey: sshKey.flatMap { $0.isEmpty ? nil : $0 },
			passphrase: sshPassphrase.flatMap { $0.isEmpty ? nil : $0 },
			copyDisk: copyDisk,
			uid: geteuid(),
			gid: getegid(),
			runMode: connectionMode.runMode
		)
	}

	func importFromTart(source: String, name: String, userName: String, password: String, clearPassword: Bool, sshKey: String?, sshPassphrase: String?, copyDisk: Bool) -> ImportedReply {
		importFrom(.tart, source: source, name: name, userName: userName, password: password, clearPassword: clearPassword, sshKey: sshKey, sshPassphrase: sshPassphrase, copyDisk: copyDisk)
	}

	func importFromUTM(source: String, name: String, userName: String, password: String, clearPassword: Bool, sshKey: String?, sshPassphrase: String?, copyDisk: Bool) -> ImportedReply {
		importFrom(.utm, source: source, name: name, userName: userName, password: password, clearPassword: clearPassword, sshKey: sshKey, sshPassphrase: sshPassphrase, copyDisk: copyDisk)
	}

	func importFromVirtualBuddy(source: String, name: String, userName: String, password: String, clearPassword: Bool, sshKey: String?, sshPassphrase: String?, copyDisk: Bool) -> ImportedReply {
		importFrom(.virtualbuddy, source: source, name: name, userName: userName, password: password, clearPassword: clearPassword, sshKey: sshKey, sshPassphrase: sshPassphrase, copyDisk: copyDisk)
	}
}
