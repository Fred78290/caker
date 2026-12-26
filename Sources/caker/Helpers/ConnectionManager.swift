//
//  ConnectionManager.swift
//  Caker
//
//  Created by Frederic BOLTZ on 24/04/2026.
//
import Foundation
import CakeAgentLib
import CakedLib
import GRPC
import GRPCLib

final class ConnectionManager: Equatable {
	typealias AsyncThrowingStreamCurrentStatus = (stream: AsyncThrowingStream<[Caked_CurrentStatus], Error>, continuation: AsyncThrowingStream<[Caked_CurrentStatus], Error>.Continuation)

	static func == (lhs: ConnectionManager, rhs: ConnectionManager) -> Bool {
		return lhs.connectionMode == rhs.connectionMode
			&& lhs.serviceURL == rhs.serviceURL
	}

	static let appConnectionManager = ConnectionManager(connectionMode: .app)
	static let userConnectionManager = ConnectionManager(connectionMode: .user)
	static let systemConnectionManager = ConnectionManager(connectionMode: .system)

	enum ConnectionMode: Sendable, Codable {
		case system
		case user
		case app
		case remote

		var runMode: Utils.RunMode {
			switch self {
			case .system:
				return .system
			case .user:
				return .user
			case .app:
				return .app
			case .remote:
				return .user
			}
		}

		init(_ from: Utils.RunMode) {
			switch from {
			case .system:
				self = .system
			case .user:
				self = .user
			case .app:
				self = .app
			}
		}
	}

	let connectionMode: ConnectionMode
	let serviceURL: URL?

	private var gcdStarted = false
	private var gcd: ServerStreamingCall<Caked_Empty, Caked_Caked.Reply>? = nil
	private var currentStatus: AsyncThrowingStreamCurrentStatus? = nil
	private var vmsWatcher: DirWatcher? = nil
	private var vmsWatcherTask: Task<Void, Never>? = nil
	private var networksWatcher: DirWatcher? = nil
	private let logger = Logger("ConnectionManager")

	deinit {
		if let serviceURL = self.serviceURL {
			self.logger.debug("Release remote ConnectionManager: \(serviceURL.hiddenPasswordURL)")
		} else {
			self.logger.debug("Release local ConnectionManager: \(self.connectionMode)")
		}
		self.stopGrandCentral()
	}

	static func connectionManager(_ runMode: Utils.RunMode) -> ConnectionManager {
		switch runMode {
		case .system:
			return systemConnectionManager
		case .user:
			return userConnectionManager
		case .app:
			return appConnectionManager
		}
	}

	static func connectionManager(_ vmURL: URL, connectionMode: ConnectionMode) -> ConnectionManager {
		if vmURL.isFileURL || vmURL.scheme == nil {
			return self.appConnectionManager
		}

		guard vmURL.path(percentEncoded: false).isEmpty else {
			return ConnectionManager(vmURL)
		}

		if connectionMode == .system {
			return systemConnectionManager
		} else if connectionMode == .user {
			return userConnectionManager
		} else {
			return appConnectionManager
		}
	}

	init(serviceURL: URL) {
		self.connectionMode = .remote
		self.serviceURL = serviceURL
	}

	private init(connectionMode: ConnectionMode) {
		self.connectionMode = connectionMode
		self.serviceURL = nil
	}

	private init(_ vmURL: URL) {
		var components = URLComponents(url: vmURL, resolvingAgainstBaseURL: false)!

		if components.path.isEmpty {
			self.serviceURL = nil
			self.connectionMode = .user
		} else {
			components.scheme = vmURL.scheme == VMLocation.scheme ? "tcp" : "tcps"
			components.path = ""
			self.serviceURL = components.url!
			self.connectionMode = .remote
		}
	}

	var serviceClient: CakedServiceClient? {
		if self.connectionMode == .app {
			return nil
		}

		if self.connectionMode != .remote {
			return try? ServiceHandler.createCakedServiceClient(tls: true, runMode: self.connectionMode.runMode)
		}

		return try? ServiceHandler.createCakedServiceClient(serviceURL: self.serviceURL!, runMode: connectionMode.runMode)
	}

	func vmURL(_ name: String) -> URL {
		var components = URLComponents()

		if self.connectionMode == .remote {
			components.scheme = ["tcps", "https"].contains(self.serviceURL!.scheme) ? "\(VMLocation.scheme)s" : VMLocation.scheme
			components.host = self.serviceURL!.host!
			components.port = self.serviceURL!.port
			components.password = self.serviceURL!.password(percentEncoded: false)
			components.path = "/\(name)"
		} else {
			components.scheme = VMLocation.scheme
			components.host = name
		}

		return components.url!
	}

	func loadNetworks() -> [BridgedNetwork] {
		guard let result = try? NetworksHandler.networks(client: self.serviceClient, runMode: self.connectionMode.runMode) else {
			return []
		}

		return result.networks.sorted(using: BridgedNetworkComparator())
	}

	func loadRemotes() throws -> [RemoteEntry] {
		return try RemoteHandler.listRemote(client: self.serviceClient, runMode: self.connectionMode.runMode).remotes.sorted(using: RemoteHandlerComparator())
	}

	func addRemote(name: String, url: URL) async throws -> CreateRemoteReply {
		return try await RemoteHandler.addRemote(client: self.serviceClient, name: name, url: url, runMode: self.connectionMode.runMode)
	}

	func loadTemplates() throws -> [TemplateEntry] {
		try TemplateHandler.listTemplate(client: self.serviceClient, runMode: self.connectionMode.runMode).templates.sorted(using: TemplateEntryComparator())
	}

	func loadImages(remote: String) async throws -> [ImageInfo] {
		try await ImageHandler.listImage(client: self.serviceClient, remote: remote, runMode: self.connectionMode.runMode).infos
	}

	/// The connected caked's image catalog (`Aliases` RPC), for the VM wizard's pickers, so they offer
	/// what that caked's host can build. Nil without a caked (`.app` mode) or when it sends nothing
	/// usable (one that predates the catalog fields): the caller then keeps this app's own catalog.
	func loadImageCatalog() async throws -> VMImageArchCatalog? {
		guard let client = self.serviceClient else {
			return nil
		}

		return try await VMImageArchCatalog(client.aliases(Caked_Empty()).response.get().aliases)
	}

	func loadVirtualMachines() throws -> ([URL: VirtualMachineDocument]) {
		return try VirtualMachineDocument.loadVirtualMachineDocuments(connectionManager: self)
	}

	func createNetwork(network: BridgedNetwork) throws {
		let vzNetwork = VZSharedNetwork(
			mode: network.mode == .shared ? .shared : .host,
			netmask: network.netmask,
			dhcpStart: network.dhcpStart,
			dhcpEnd: network.dhcpEnd,
			dhcpLease: Int32(network.dhcpLease),
			interfaceID: network.interfaceID,
			nat66Prefix: nil
		)

		_ = try NetworksHandler.create(client: self.serviceClient, networkName: network.name, network: vzNetwork, runMode: self.connectionMode.runMode)
	}

	func statusNetwork(network: BridgedNetwork) -> NetworkInfoReply {
		let client = self.serviceClient

		// Same rule as `configureNetwork`: a failed connection must not answer with a same-named local network.
		if client == nil && self.connectionMode != .app {
			return NetworkInfoReply(info: network, success: false, reason: String(localized: "Unable to connect to the service"))
		}

		return NetworksHandler.status(client: client, network: network, runMode: self.connectionMode.runMode)
	}

	func configureNetwork(network: BridgedNetwork) -> ConfiguredNetworkReply {
		let client = self.serviceClient

		// Without a client only `.app` mode may configure locally; otherwise a failed connection would silently
		// reconfigure a same-named local network instead of the one that was edited.
		if client == nil && self.connectionMode != .app {
			return ConfiguredNetworkReply(name: network.name, configured: false, reason: String(localized: "Unable to connect to the service"))
		}

		return NetworksHandler.configure(client: client, network: network, runMode: self.connectionMode.runMode)
	}

	func startNetwork(networkName: String) -> StartedNetworkReply {
		NetworksHandler.start(client: self.serviceClient, networkName: networkName, runMode: self.connectionMode.runMode)
	}

	func stopNetwork(networkName: String) -> StoppedNetworkReply {
		NetworksHandler.stop(client: self.serviceClient, networkName: networkName, runMode: self.connectionMode.runMode)
	}

	func deleteNetwork(networkName: String) -> DeleteNetworkReply {
		NetworksHandler.delete(client: self.serviceClient, networkName: networkName, runMode: self.connectionMode.runMode)
	}

	func createTemplate(vmURL: URL, templateName: String) async throws -> CreateTemplateReply {
		return try await TemplateHandler.createTemplate(client: self.serviceClient, vmURL: vmURL, templateName: templateName, runMode: self.connectionMode.runMode)
	}

	func deleteTemplate(templateName: String) async throws -> DeleteTemplateReply {
		return try await TemplateHandler.deleteTemplate(client: self.serviceClient, templateName: templateName, runMode: self.connectionMode.runMode)
	}

	func duplicateTemplate(sourceName: String, templateName: String) async throws -> DuplicateTemplateReply {
		return try await TemplateHandler.duplicateTemplate(client: self.serviceClient, sourceName: sourceName, templateName: templateName, runMode: self.connectionMode.runMode)
	}

	func templateInfos(templateName: String) async throws -> InfoTemplateReply {
		return try await TemplateHandler.infos(client: self.serviceClient, templateName: templateName, runMode: self.connectionMode.runMode)
	}

	@discardableResult
	func startVirtualMachine(vmURL: URL, screenSize: GRPCLib.ViewSize?, vncPassword: String?, vncPort: Int?, waitIPTimeout: Int, startMode: StartHandler.StartMode, recoveryMode: Bool) throws -> StartedReply {
		let result = try StartHandler.startVM(
			client: self.serviceClient, vmURL: vmURL, screenSize: screenSize, vncPassword: vncPassword, vncPort: vncPort, waitIPTimeout: waitIPTimeout, startMode: startMode, recoveryMode: recoveryMode, runMode: self.connectionMode.runMode)

		if result.started == false {
			throw ServiceError(String(localized: "Failed to start VM"))
		}

		return result
	}

	@discardableResult
	func restartVirtualMachine(vmURL: URL, force: Bool = false, waitIPTimeout: Int = 30) throws -> RestartReply {
		let result = try RestartHandler.restart(client: self.serviceClient, vmURL: vmURL, force: force, waitIPTimeout: waitIPTimeout, runMode: self.connectionMode.runMode)

		// `success` only says the request was handled: the VM's own result tells whether it restarted
		if result.success == false || result.objects.contains(where: { $0.restarted == false }) {
			throw ServiceError(String(localized: "Failed to restart VM"))
		}

		return result
	}

	@discardableResult
	func stopVirtualMachine(vmURL: URL, force: Bool = false) throws -> StopReply {
		let result = try StopHandler.stopVM(client: self.serviceClient, vmURL: vmURL, force: force, runMode: self.connectionMode.runMode)

		if result.success == false {
			throw ServiceError(String(localized: "Failed to stop VM"))
		}

		return result
	}

	@discardableResult
	func suspendVirtualMachine(vmURL: URL) throws -> SuspendReply {
		return try SuspendHandler.suspendVM(client: self.serviceClient, vmURL: vmURL, runMode: self.connectionMode.runMode)
	}

	func deleteVirtualMachine(vmURL: URL) throws -> DeleteReply {
		return try DeleteHandler.delete(client: self.serviceClient, vmURL: vmURL, runMode: self.connectionMode.runMode)
	}

	func duplicateVirtualMachine(vmURL: URL, to: String, resetMacAddress: Bool) async throws -> DuplicatedReply {
		return try await DuplicateHandler.duplicate(client: self.serviceClient, vmURL: vmURL, to: to, resetMacAddress: resetMacAddress, runMode: self.connectionMode.runMode)
	}

	func renameVirtualMachine(vmURL: URL, to: String) throws -> RenameReply {
		return try RenameHandler.rename(client: self.serviceClient, vmURL: vmURL, newname: to, runMode: self.connectionMode.runMode)
	}

	func setVncScreenSize(vmURL: URL, screenSize: ViewSize) async {
		do {
			let result = try ScreenSizeHandler.setScreenSize(client: self.serviceClient, vmURL: vmURL, width: Int(screenSize.width), height: Int(screenSize.height), runMode: self.connectionMode.runMode)

			if result.success == false {
				await alertError(String(localized: "Failed to set VM screen size"), result.reason)
			}
		} catch {
			await alertError(error)
		}
	}

	func getVncScreenSize(vmURL: URL, _ defaultSize: ViewSize = .zero) -> ViewSize {
		do {
			let result = try ScreenSizeHandler.getScreenSize(client: self.serviceClient, vmURL: vmURL, runMode: self.connectionMode.runMode)

			if result.success == false {
				DispatchQueue.main.async {
					alertError(String(localized: "Failed to get VM screen size"), result.reason)
				}
			} else {
				return .init(width: CGFloat(result.width), height: CGFloat(result.height))
			}
		} catch {
			DispatchQueue.main.async {
				alertError(error)
			}
		}

		return defaultSize
	}

	func vncInfos(vmURL: URL) throws -> VNCInfos {
		try VNCInfosHandler.vncInfos(client: self.serviceClient, vmURL: vmURL, runMode: self.connectionMode.runMode)
	}

	func virtualMachineInfos(vmURL: URL, callOptions: CallOptions? = nil) throws -> (infos: VMInformations, config: any VirtualMachineConfiguration) {
		try InfosHandler.infos(client: self.serviceClient, vmURL: vmURL, runMode: self.connectionMode.runMode, callOptions: callOptions)
	}

	func buildVirtualMachine(options: BuildOptions, queue: DispatchQueue? = nil, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> BuildedReply {
		try await BuildHandler.build(client: self.serviceClient, options: options, runMode: self.connectionMode.runMode, queue: queue, progressHandler: progressHandler)
	}

	func installAgent(_ url: URL) throws -> Bool {
		let reply = try InstallAgentHandler.installAgent(client: self.serviceClient, vmURL: url, timeout: 2, runMode: self.connectionMode.runMode)

		return reply.installed
	}

	func deleteRemote(name: String) throws -> DeleteRemoteReply {
		try RemoteHandler.deleteRemote(client: self.serviceClient, name: name, runMode: self.connectionMode.runMode)
	}
}

// MARK: - Grand central
extension ConnectionManager {
	public static let GrandCentralDidTerminateNotification = NSNotification.Name(rawValue: "GrandCentralDidTerminateNotification")
	public static let GrandCentralDidStartNotification = NSNotification.Name(rawValue: "GrandCentralDidStartNotification")

	func stopGrandCentral() {
		guard self.gcdStarted else {
			return
		}

		self.gcdStarted = false

		if let gcd = self.gcd {
			self.currentStatus?.continuation.finish(throwing: CancellationError())
			self.currentStatus = nil

			gcd.cancel(promise: nil)
		}

		if let watcher = self.vmsWatcher {
			watcher.stop()
		}

		if let watcher = self.vmsWatcherTask {
			watcher.cancel()
		}

		self.gcd = nil
		self.vmsWatcher = nil
		self.vmsWatcherTask = nil

		NotificationCenter.default.post(name: Self.GrandCentralDidTerminateNotification, object: self)
	}

	func startGrandCentral() {
		guard self.gcdStarted == false else {
			return
		}

		if connectionMode == .app {
			self.gcdStarted = true

			startAppModeMonitor()

			NotificationCenter.default.post(name: Self.GrandCentralDidStartNotification, object: self)
		} else if let serviceClient = self.serviceClient {
			self.gcdStarted = true

			let gcdFuture = Utilities.group.next().makeFutureWithTask {
				await self.gdc(client: serviceClient)
			}

			gcdFuture.whenFailure { error in
				self.logger.error("GCD failed: \(error)")
			}

			gcdFuture.whenComplete { _ in
				self.logger.debug("GCD stopped")
				self.gcd = nil
			}

			NotificationCenter.default.post(name: Self.GrandCentralDidStartNotification, object: self)
		}
	}

	@MainActor
	private func reloadRemotes() {
		AppState.shared.reloadRemotes()
	}

	@MainActor
	private func reloadNetworks() {
		AppState.shared.reloadNetworks()
	}

	@MainActor
	private func reloadTemplates() {
		AppState.shared.reloadTemplates()
	}

	private func handleFileEvent(_ stream: AsyncStream<DirWatcherEvent>, home: Home) async {
		let storage = StorageLocation(runMode: .app)
		let templateStorage = StorageLocation(runMode: .app, template: true)
		let root = storage.rootURL.lastPathComponent
		let templatesRoot = templateStorage.rootURL.lastPathComponent
		let networks = home.networkDirectory.lastPathComponent
		let logger = self.logger

		for try await event in stream {
			let fileURL = URL(filePath: event.path).resolvingSymlinksInPath()
			let fileName = fileURL.lastPathComponent

			// Lease tables live in <networks>/<name>/dhcpd_leases*; only those are noise.
			// A VM directory whose name merely starts with "dhcpd_leases" must still be processed.
			let isNetworkLeaseFile = fileName.starts(with: "dhcpd_leases") && fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == networks

			if fileName != "screenshot.png" && fileName != ".DS_Store" && isNetworkLeaseFile == false {
				#if DEBUG
				logger.debug("VM directory change: \(event.path) flags: 0x\(String(format: "%X", event.flags)), fileChange: \(event.fileChange), dirChange: \(event.dirChange)")
				#endif

				let rootChanged = fileURL.deletingLastPathComponent().lastPathComponent

				if event.fileChange {
					if fileURL.lastPathComponent == Home.remoteFilename {
						await self.reloadRemotes()
					} else if fileURL.lastPathComponent == Home.networksFilename && rootChanged == networks {
						await reloadNetworks()
					//} else if fileURL.lastPathComponent == "pid" && fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == networks {
					//	await reloadNetworks()
					} else if fileURL.lastPathComponent == "pid" && fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == networks {
						await AppState.shared.updateNetworkStatus(rootChanged, running: fileURL.isPIDRunning().running)
					} else if fileURL.deletingLastPathComponent().pathExtension == Home.vmExtension {
						// Handle VM events for screenshots and usage
						let name = fileURL.deletingLastPathComponent().lastPathComponent.deletingPathExtension

						// Handle event when VM is complete
						if let location = try? storage.location(folder: name).validate() {
							if AppState.shared.findVirtualMachineDocument(location.rootURL) == nil {
								logger.debug("VM created: \(name)")
								await self.receiveStatus(location.rootURL, value: .new)
							}
							// Other event are handled by the document itself
						}
					}
				} else if event.dirChange && fileURL.pathExtension == Home.vmExtension {
					// Handle directory changes for templates
					if rootChanged == templatesRoot {
						logger.debug("Templates directory change: \(fileURL.deletingPathExtension().lastPathComponent)")

						await reloadTemplates()
					} else if rootChanged == root {
						logger.debug("VMS directory change: \(fileURL.deletingPathExtension().lastPathComponent)")

						let name = fileURL.deletingPathExtension().lastPathComponent
						let location = storage.location(folder: name)

						if event.dirCreated {
							if let location = try? location.validate() {
								logger.debug("VM directory added: \(name)")
								await self.receiveStatus(location.rootURL, value: .new)
							}
						} else if event.dirRemoved {
							logger.debug("VM directory deleted: \(name)")
							await self.receiveStatus(location.rootURL, value: .deleted)
						} else if event.dirRenamed {
							// FSEvents emits .renamed for both the old and new path of a move.
							// Existence check distinguishes which side this event is for.
							if FileManager.default.fileExists(atPath: event.path) {
								// Don't send new status if the VM already referenced by a document, because the document will handle the status change itself.
								if AppState.shared.findVirtualMachineDocument(location.rootURL) == nil {
									logger.debug("VM directory renamed in: \(name)")
									await self.receiveStatus(location.rootURL, value: .new)
								}
							} else {
								logger.debug("VM directory renamed out: \(name)")
								await self.receiveStatus(location.rootURL, value: .deleted)
							}
						}
					} else {
						logger.debug("Ignore directory event: \(rootChanged)")
					}
				}
			}
		}
	}

	private func startAppModeMonitor() {
		guard self.vmsWatcher == nil else {
			return
		}

		guard let home = try? Home(runMode: .app) else {
			return
		}

		let eventStream = AsyncStream.makeStream(of: DirWatcherEvent.self)
		let storage = StorageLocation(runMode: .app)
		let templateStorage = StorageLocation(runMode: .app, template: true)
		let watcher = DirWatcher([
			storage.rootURL.path(percentEncoded: false),
			templateStorage.rootURL.path(percentEncoded: false),
			home.networkDirectory.path(percentEncoded: false),
			home.remoteDb.path(percentEncoded: false),
		])

		self.vmsWatcher = watcher
		self.vmsWatcherTask = Task {
			await withTaskCancellationHandler(
				operation: {
					await handleFileEvent(eventStream.stream, home: home)
				},
				onCancel: {
					eventStream.continuation.finish()
				})
		}

		watcher.queue = DispatchQueue.global(qos: .utility)
		watcher.callback = { event in
			eventStream.continuation.yield(event)
		}

		watcher.start()

		self.logger.debug("VM directory monitor started: \(storage.rootURL)")
	}

	private func receiveScreenshot(_ vmURL: URL, value: Data) async {
		if let document = AppState.shared.findVirtualMachineDocument(vmURL) {
			await document.setScreenshot(value)
		} else if AppState.shared.connectionManager == self {
			self.logger.debug("VM : \(vmURL.hiddenPasswordURL) not found for screenshot")
		}
	}

	private func receiveUsage(_ vmURL: URL, value: Caked_CurrentUsageReply) async {
		if let document = AppState.shared.findVirtualMachineDocument(vmURL) {
			await document.setUsage(value)
		} else if AppState.shared.connectionManager == self {
			self.logger.debug("VM : \(vmURL.hiddenPasswordURL) not found for usage")
		}
	}

	private func receiveStatus(_ vmURL: URL, value: Caked_VirtualMachineStatus) async {
		self.logger.debug("Handle new status \(value) for vm: \(vmURL.hiddenPasswordURL)")

		if let document = AppState.shared.findVirtualMachineDocument(vmURL) {
			await MainActor.run {
				document.setState(value)

				if value == .deleted {
					AppState.shared.removeVirtualMachineDocument(vmURL)
				}
			}
		} else if value != .deleted {
			AppState.shared.addVirtualMachineDocument(vmURL)
		} else if AppState.shared.connectionManager == self {
			self.logger.debug("VM : \(vmURL.hiddenPasswordURL) not found for status")
		}
	}

	private func gdc(client: CakedServiceClient) async {
		let asyncStream: AsyncThrowingStreamCurrentStatus = AsyncThrowingStream.makeStream(of: [Caked_CurrentStatus].self)

		let stream = client.grandCentralDispatcher(.init(), callOptions: .init(timeLimit: .none)) { reply in
			_ = asyncStream.continuation.yield(reply.status.statuses)
			// Consider calling asyncStream.continuation.finish() when the stream should end
		}

		self.currentStatus = asyncStream
		self.gcd = stream

		defer {
			if let serviceURL = self.serviceURL {
				self.logger.debug("GCD stopped: \(serviceURL.hiddenPasswordURL)")
			} else {
				self.logger.debug("GCD stopped: \(self.connectionMode)")
			}

			stream.cancel(promise: nil)
			self.gcd = nil

			Task { @MainActor in
				if self.gcdStarted {
					alertError(String(localized: "Remote service"), String(localized: "Remote service did shut down. Will close all concerned virtual machines window.")) { _ in
						NotificationCenter.default.post(name: Self.GrandCentralDidTerminateNotification, object: self)
					}
				} else {
					NotificationCenter.default.post(name: Self.GrandCentralDidTerminateNotification, object: self)
				}
			}
		}

		do {
			let channel = try await stream.subchannel.get()
			let logger = self.logger

			channel.closeFuture.whenComplete { result in
				switch result {
				case .success:
					asyncStream.continuation.finish()
					logger.debug("GCD closed normally")
				case .failure(let error):
					asyncStream.continuation.finish(throwing: error)
					logger.error("GCD closed with error: \(error)")
				}
			}

			for try await statuses in asyncStream.stream {
				for status in statuses {
					let vmURL = self.vmURL(status.name)

					switch status.message {
					case .status(let value):
						await self.receiveStatus(vmURL, value: value)
					case .screenshot(let value):
						await self.receiveScreenshot(vmURL, value: value)
					case .usage(let value):
						await self.receiveUsage(vmURL, value: value)
					case .network(let status):
						await AppState.shared.updateNetworkStatus(status.name, running: status.running)
					case .networkInfos(let status):
						await AppState.shared.updateNetworks(status.networks)
					case .templateInfos(let status):
						await AppState.shared.updateTemplates(
							status.templates.map {
								TemplateEntry($0)
							})
					case .remotesInfos(let status):
						await AppState.shared.updateRemote(
							status.remotes.map {
								RemoteEntry($0)
							})
					default:
						break
					}
				}
			}

			self.logger.debug("End gcd")
		} catch is CancellationError {
			// Silent
		} catch {
			self.logger.error("Error in gdc: \(error)")
		}
	}
}
