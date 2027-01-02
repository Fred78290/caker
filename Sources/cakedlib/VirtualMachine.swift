import AppKit
import ArgumentParser
import CakeAgentLib
import Dynamic
import Foundation
import GRPCLib
import NIO
import NIOPortForwarding
import Semaphore
import Shout
import Socket
import SwiftUI
import Virtualization

let kScreenshotProvisioningPeriodSeconds = 1.0
let kScreenshotPeriodSeconds = 5.0
let kAgentInstallRetryPeriodSeconds: UInt64 = 30

public protocol VirtualMachineDelegate: AnyObject {
	func didChangedState(_ vm: VirtualMachine)
	func didScreenshot(_ vm: VirtualMachine, screenshot: NSImage)
}

#if arch(arm64)
	extension VZMacOSVirtualMachineStartOptions {
		convenience init(recoveryMode: Bool) {
			self.init()
			self.startUpFromMacOSRecovery = recoveryMode
		}
	}
#endif

extension VZVirtualMachine.State {
	public var description: String {
		switch self {
		case .stopped:
			return "stopped"
		case .running:
			return "running"
		case .paused:
			return "paused"
		case .error:
			return "error"
		case .starting:
			return "starting"
		case .pausing:
			return "pausing"
		case .resuming:
			return "resuming"
		case .stopping:
			return "stopping"
		case .saving:
			return "saving"
		case .restoring:
			return "restoring"
		@unknown default:
			return "unknown"
		}
	}
}
extension SSHError.Kind {
	var description: String {
		switch self {
		case .authenticationFailed:
			return String(localized: "Authentication failed")
		case .channelFailure:
			return String(localized: "Channel failure")
		case .channelClosed:
			return String(localized: "Channel closed")
		case .channelRequestDenied:
			return String(localized: "Channel request denied")
		case .genericError:
			return String(localized: "Unknow error")
		case .bannerRecv:
			return String(localized: "Banner recv")
		case .bannerSend:
			return String(localized: "Banner send")
		case .invalidMac:
			return String(localized: "Invalic mac address")
		case .kexFailure:
			return String(localized: "kext failure")
		case .alloc:
			return String(localized: "allocation failure")
		case .socketSend:
			return String(localized: "error socket")
		case .keyExchangeFailure:
			return String(localized: "key exchange failure")
		case .errorTimeout:
			return String(localized: "connection timeout")
		case .hostkeyInit, .hostkeySign, .decrypt:
			return String(localized: "SSH key problem")
		case .socketDisconnect:
			return String(localized: "socket disconnect")
		case .proto:
			return String(localized: "wrong protocol")
		case .passwordExpired:
			return String(localized: "password expired")
		case .file:
			return String(localized: "file error")
		case .methodNone:
			return String(localized: "wrong method")
		case .publicKeyUnverified:
			return String(localized: "public key can't be verified")
		case .channelOutOfOrder, .channelUnknown, .channelWindowExceeded, .channelPacketExceeded, .channelEofSent, .channelWindowFull:
			return String(localized: "channel error")
		case .scpProtocol, .sftpProtocol:
			return String(localized: "exchange protocol error")
		case .zlib:
			return String(localized: "zlib error")
		case .socketTimeout:
			return String(localized: "some socket timeout")
		case .requestDenied:
			return String(localized: "request denied")
		case .methodNotSupported:
			return String(localized: "method not supported")
		case .inval:
			return String(localized: "invalid value")
		case .invalidPollType:
			return String(localized: "invalid poll type")
		case .publicKeyProtocol:
			return String(localized: "wrong public key protocol")
		case .eagain:
			return String(localized: "some socket error")
		case .bufferTooSmall:
			return String(localized: "buffer too small")
		case .badUse:
			return String(localized: "bad use")
		case .compress:
			return String(localized: "compress error")
		case .outOfBoundary:
			return String(localized: "out of boundary")
		case .agentProtocol:
			return String(localized: "agent protocol error")
		case .socketRecv:
			return String(localized: "socket recv error")
		case .encrypt:
			return String(localized: "encrypt error")
		case .badSocket:
			return String(localized: "bad socket")
		case .knownHosts:
			return String(localized: "wrong known hosts")
		case .keyfileAuthFailed:
			return String(localized: "key authentication failed")
		}
	}
}

extension VZVirtualMachineConfiguration {
	#if UNSIGNED_CAKER
		public var testIgnoreEntitlementChecks: Bool {
			get {
				return Dynamic(self)._testIgnoreEntitlementChecks as Bool? ?? false
			}
			set {
				Dynamic(self)._setTestIgnoreEntitlementChecks(newValue)
			}
		}
	#endif
}

extension VZVirtualMachine {
	public func requestStop(completionHandler: ((Error?) -> Void)? = nil) throws {
		if let completionHandler {
			final class RequestStopDelegate: NSObject, VZVirtualMachineDelegate {
				let subDelegate: VZVirtualMachineDelegate?
				let virtualMachine: VZVirtualMachine
				let completionHandler: (Error?) -> Void
				var selfRetain: RequestStopDelegate?

				deinit {
					self.virtualMachine.delegate = self.subDelegate
				}

				init(virtualMachine: VZVirtualMachine, completionHandler: @escaping (Error?) -> Void) {
					self.virtualMachine = virtualMachine
					self.subDelegate = virtualMachine.delegate
					self.completionHandler = completionHandler

					super.init()

					virtualMachine.delegate = self
					self.selfRetain = self
				}

				private func finish(error: Error?) {
					selfRetain = nil
					completionHandler(error)
				}

				func guestDidStop(_ virtualMachine: VZVirtualMachine) {
					if let subDelegate {
						subDelegate.guestDidStop?(virtualMachine)
					}
					finish(error: nil)
				}

				func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) {
					if let subDelegate {
						subDelegate.virtualMachine?(virtualMachine, didStopWithError: error)
					}
					finish(error: error)
				}

				func virtualMachine(_ virtualMachine: VZVirtualMachine, networkDevice: VZNetworkDevice, attachmentWasDisconnectedWithError error: any Error) {
					if let subDelegate {
						subDelegate.virtualMachine?(virtualMachine, networkDevice: networkDevice, attachmentWasDisconnectedWithError: error)
					}
				}
			}

			_ = RequestStopDelegate(virtualMachine: self, completionHandler: completionHandler)
		}

		try self.requestStop()
	}
}

extension VirtualMachineEnvironment {
	static func linuxBootLoader(location: VMLocation, config: CakeConfig) -> VZLinuxBootLoader {
		let bootLoader = VZLinuxBootLoader(kernelURL: location.rootURL.appendingPathComponent(config.kernel ?? ContainerVM.kernelFileName))

		// What the init reads from the command line is given anew at each start
		bootLoader.commandLine = ContainerInit.commandLine(
			hostName: ContainerInit.hostName(from: location.name), agentFlags: config.agentServiceFlags, time: Date(), extra: config.kernelCommandLine)

		if let initrd = config.initrd, initrd.isEmpty == false {
			bootLoader.initialRamdiskURL = location.rootURL.appendingPathComponent(initrd)
		}

		return bootLoader
	}
}

class VirtualMachineEnvironment: VirtioSocketDeviceDelegate {
	let location: VMLocation
	let config: CakeConfig
	let communicationDevices: CommunicationDevices?
	let configuration: VZVirtualMachineConfiguration
	let networks: [NetworkAttachement]
	let sigcaught: [Int32: DispatchSourceSignal]
	/// The socket devices this environment's virtual machine was configured with (empty unless `mode == .normal`).
	let socketDevices: [SocketDevice]
	/// The agent flags the machine was made with: a direct boot kernel gets them on its command line.
	let agentFlags: String
	let screenSize: CGSize
	var semaphore = AsyncSemaphore(value: 0)
	var vmrunService: VMRunServiceServerProtocol! = nil
	var requestStopFromUIPending = false
	let runMode: Utils.RunMode
	let display: VMRunHandler.DisplayMode
	var vncServer: VZVNCServer! = nil
	var vzMachineView: VMView.NSViewType! = nil
	var vzMachineWindow: NSWindow? = nil
	var timer: Timer? = nil
	var provisioningVideoRecorder: ProvisioningVideoRecorder? = nil
	/// Shows the guest's windows on the host while the VM runs (see `SeamlessWindowManager`).
	var seamlessWindows: SeamlessWindowManager? = nil
	/// Counts the start and stop requests, taken in the order they are made: the work runs later on the main actor,
	/// and only the latest request may act, so a stale start or cleanup can't undo a newer one (a restart).
	private let seamlessRequests = NSLock()
	private var seamlessRequestCount = 0

	func nextSeamlessRequest() -> Int {
		self.seamlessRequests.lock()
		defer { self.seamlessRequests.unlock() }

		self.seamlessRequestCount += 1

		return self.seamlessRequestCount
	}

	var latestSeamlessRequest: Int {
		self.seamlessRequests.lock()
		defer { self.seamlessRequests.unlock() }

		return self.seamlessRequestCount
	}
	var symlinks: [URL] = []
	var portForwardingStarted = false
	var mode: VirtualMachine.Mode
	let logger = Logger("VirtualMachineEnvironment")

	var runningIP: String = String.empty {
		didSet {
			if self.runningIP.isEmpty == false {
				startPortForwarding()
			}
		}
	}

	#if TRACE_DEINIT
		deinit {
			print("VirtualMachineEnvironment deallocated")
		}
	#endif

	@MainActor
	init(
		location: VMLocation,
		config: CakeConfig,
		display: VMRunHandler.DisplayMode,
		screenSize: CGSize,
		mode: VirtualMachine.Mode,
		runMode: Utils.RunMode,
		sigcaught inheritedSignals: [Int32: DispatchSourceSignal]? = nil
	) throws {
		let suspendable = config.suspendable && config.os == .darwin
		let networks: [any NetworkAttachement] = try config.collectNetworks(runMode: runMode)
		let additionalDiskAttachments = try config.additionalDiskAttachments()
		let directorySharingAttachments = try config.directorySharingAttachments()
		var communicationDevices: CommunicationDevices? = nil
		let configuration = VZVirtualMachineConfiguration()
		let plateform = try config.platform(nvramURL: location.nvramURL, needsNestedVirtualization: config.nested)
		let soundDeviceConfiguration = VZVirtioSoundDeviceConfiguration()
		let memoryBallons = VZVirtioTraditionalMemoryBalloonDeviceConfiguration()

		var sigcaught: [Int32: DispatchSourceSignal] = [:]
		var socketDevices: [SocketDevice] = []
		var devices: [VZStorageDeviceConfiguration] = [
			try config.rootDiskAttachment(rootDiskURL: location.diskURL)
		]

		let networkDevices = try networks.map {
			let vio = VZVirtioNetworkDeviceConfiguration()

			(vio.macAddress, vio.attachment) = try $0.attachment(location: location, runMode: runMode)

			return vio
		}

		devices.append(contentsOf: additionalDiskAttachments)

		// Without a sink the guest's playback is accepted by the device and then discarded.
		let soundOutput = VZVirtioSoundDeviceOutputStreamConfiguration()

		soundOutput.sink = VZHostAudioOutputStreamSink()
		soundDeviceConfiguration.streams = [soundOutput]

		// A container VM has no boot loader on its disk: its kernel is booted directly
		configuration.bootLoader = config.isDirectBoot ? Self.linuxBootLoader(location: location, config: config) : try plateform.bootLoader()
		configuration.cpuCount = Int(config.cpuCount)
		configuration.memorySize = config.memorySize
		configuration.platform = try plateform.platform()
		configuration.graphicsDevices = [plateform.graphicsDevice(screenSize: screenSize)]
		configuration.audioDevices = [soundDeviceConfiguration]
		configuration.keyboards = plateform.keyboards(suspendable)
		configuration.pointingDevices = plateform.pointingDevices(suspendable)
		configuration.networkDevices = networkDevices
		configuration.storageDevices = devices
		configuration.directorySharingDevices = directorySharingAttachments
		configuration.serialPorts = []
		configuration.memoryBalloonDevices = [memoryBallons]

		if config.isDirectBoot {
			// `hvc0`: what the kernel and the init print, the only way to see a guest that doesn't come up
			let serialPort = VZVirtioConsoleDeviceSerialPortConfiguration()

			serialPort.attachment = try VZFileSerialPortAttachment(url: location.consoleLogURL, append: false)

			configuration.serialPorts = [serialPort]
			configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
		}

		let spiceAgentConsoleDevice = VZVirtioConsoleDeviceConfiguration()
		let spiceAgentPort = VZVirtioConsolePortConfiguration()
		let spiceAgentPortAttachment = VZSpiceAgentPortAttachment()

		spiceAgentPortAttachment.sharesClipboard = true

		spiceAgentPort.name = VZSpiceAgentPortAttachment.spiceAgentPortName
		spiceAgentPort.attachment = spiceAgentPortAttachment
		spiceAgentPort.isConsole = false
		spiceAgentConsoleDevice.ports[0] = spiceAgentPort
		configuration.consoleDevices.append(spiceAgentConsoleDevice)

		if config.os == .linux {
			let cdromURL = URL(fileURLWithPath: cloudInitIso, relativeTo: location.configURL).absoluteURL

			if FileManager.default.fileExists(atPath: cdromURL.path(percentEncoded: false)) {
				devices.append(try Self.createCloudInitDrive(cdromURL: cdromURL))
			}
		}

		if mode == .normal {
			let socketDeviceAttachments = try config.socketDeviceAttachments(agentURL: location.agentURL, seamlessSocketURL: location.seamlessSocketURL)
			let consoleURL = try config.consoleAttachment()

			socketDevices = socketDeviceAttachments
			communicationDevices = try CommunicationDevices.setup(group: Utilities.group, configuration: configuration, consoleURL: consoleURL, sockets: socketDeviceAttachments)
		} else if config.isWindowsGuest {
			// Windows binds its virtio-vsock driver (installed with the other virtio drivers) when the device is
			// there, and the first boot should see the same hardware as every later one.
			configuration.socketDevices.append(VZVirtioSocketDeviceConfiguration())
		}

		if let inheritedSignals {
			// A recreated environment keeps the signal sources the running process already set up: a source that is
			// created and never activated crashes libdispatch when it is released.
			sigcaught = inheritedSignals
		} else if mode != .provisioning && location.template == false && runMode != .app {
			sigcaught = [SIGINT, SIGHUP, SIGUSR1, SIGUSR2].reduce(into: sigcaught) { partialResult, sig in
				partialResult[sig] = DispatchSource.makeSignalSource(signal: sig)
			}
		}

		#if UNSIGNED_CAKER
			configuration.testIgnoreEntitlementChecks = true
		#endif

		try configuration.validate()

		self.location = location
		self.config = config
		self.runMode = runMode
		self.configuration = configuration
		self.communicationDevices = communicationDevices
		self.networks = networks
		self.sigcaught = sigcaught
		self.socketDevices = socketDevices
		self.agentFlags = config.agentServiceFlags
		self.screenSize = screenSize
		self.display = display
		self.mode = mode

		if let communicationDevices = communicationDevices, location.template == false && (config.forwardedPorts.isEmpty == false || config.dynamicPortForwarding) {
			communicationDevices.delegate = self
		}
	}

	/// Takes over the state of the environment a recreated one replaces: what the running process still refers to
	/// (the run service and its semaphore, the machine view, the VNC server, the seamless windows manager).
	func adoptState(from old: VirtualMachineEnvironment) {
		self.semaphore = old.semaphore
		self.vmrunService = old.vmrunService
		self.vncServer = old.vncServer
		self.vzMachineView = old.vzMachineView
		self.vzMachineWindow = old.vzMachineWindow
		self.timer = old.timer
		self.provisioningVideoRecorder = old.provisioningVideoRecorder
		self.seamlessWindows = old.seamlessWindows
		self.requestStopFromUIPending = old.requestStopFromUIPending
		self.seamlessRequests.lock()
		self.seamlessRequestCount = old.latestSeamlessRequest
		self.seamlessRequests.unlock()
	}

	func closedByRemote(socket: SocketDevice) {
	}

	func connectionInitiatedByGuest(socket: SocketDevice) {
	}

	func connectionInitiatedByHost(socket: SocketDevice) {
		if socket.bind == self.location.agentURL.path(percentEncoded: false) && self.runningIP.isEmpty == false {
			startPortForwarding()
		}
	}

	func startPortForwarding() {
		guard self.mode == .normal && portForwardingStarted == false else {
			return
		}

		do {
			let group = Utilities.group.next()
			var forwardedPorts: [TunnelAttachement] = self.config.forwardedPorts
			var symlinks: [URL: URL] = [:]

			// If the app is sandboxed, we can't create unix socket outside sandbox but symlink works
			if Bundle.isApplicationSandboxed {
				let realHome = FileManager.realHomeDirectoryForCurrentUser.path(percentEncoded: false)

				forwardedPorts = try forwardedPorts.map { tunnel in
					guard let unixDomain = tunnel.unixDomain else {
						return tunnel
					}

					var host = unixDomain.host

					if host.starts(with: realHome) {
						host = "~/" + host.dropFirst(realHome.count)
					}

					guard host.starts(with: "~/") else {
						return tunnel
					}

					let sandboxedTarget = URL(fileURLWithPath: (host as NSString).expandingTildeInPath)
					let symlinkTarget = URL(fileURLWithPath: host.expandingTildeInPath)

					// Must create all directories because the user map the real home not the sandbox
					try FileManager.default.createDirectory(at: sandboxedTarget.deletingLastPathComponent(), withIntermediateDirectories: true)

					// Remember it
					symlinks[sandboxedTarget] = symlinkTarget

					return TunnelAttachement(host: sandboxedTarget.path(percentEncoded: false), guest: unixDomain.guest)
				}
			} else {
				// The forwarder binds a unix socket without creating its directory (e.g. `~/.docker/run`): make sure it exists.
				for tunnel in forwardedPorts {
					if let unixDomain = tunnel.unixDomain {
						try? FileManager.default.createDirectory(at: URL(fileURLWithPath: unixDomain.host.expandingTildeInPath).deletingLastPathComponent(), withIntermediateDirectories: true)
					}
				}
			}

			try CakeAgentPortForwardingServer.createPortForwardingServer(
				group: group,
				cakeAgentClient: try CakeAgentConnection.createCakeAgentClient(on: group.next(), location: self.location, timeout: 5, runMode: runMode),
				name: self.location.name,
				remoteAddress: self.runningIP,
				forwardedPorts: forwardedPorts,
				dynamicPortForwarding: config.dynamicPortForwarding)

			// Now create symlinks from sandboxed socket to real target
			self.symlinks = symlinks.compactMap { (target, link) in
				// Cleanup before
				try? FileManager.default.removeItem(at: link)

				do {
					try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

					return link
				} catch {
					self.logger.error("The socket \(link.path(percentEncoded: false)) can't be created as a symlink, original still available here \(target.path(percentEncoded: false))")
				}

				return nil
			}
		} catch is ValidationError {
			// Silent
		} catch {
			self.logger.error(error)
		}

		portForwardingStarted = true
	}

	func startCommunicationDevices(_ virtualMachine: VZVirtualMachine) {
		if let communicationDevices = self.communicationDevices {
			communicationDevices.connect(virtualMachine: virtualMachine)
			self.logger.info("Communication devices \(self.location.name) connected")
		}
	}

	func stopCommunicationDevices() {
		if let communicationDevices = self.communicationDevices {
			self.logger.info("Close communication devices for VM \(self.location.name)")
			communicationDevices.close()
		}
	}

	func stopPortForwarding() {
		guard portForwardingStarted else {
			return
		}

		portForwardingStarted = false

		try? CakeAgentPortForwardingServer.closeForwardedPort()

		self.symlinks.forEach {
			try? FileManager.default.removeItem(at: $0)
		}

		self.symlinks.removeAll()
	}

	func stopVMRunService() {
		if let service = self.vmrunService {
			self.logger.info("Stopping infos service for VM \(self.location.name)...")
			service.stop()
			self.vmrunService = nil
		}
	}

	func stopVncServer() {
		if let vncServer {
			vncServer.stop()
			self.vncServer = nil
		}
	}

	func startVMRunService(_ mode: VMRunServiceMode, vm: VirtualMachine) throws {
		self.vmrunService = mode.serve(group: Utilities.group.next(), runMode: self.runMode, vm: vm, certLocation: try CertificatesLocation.createAgentCertificats(runMode: self.runMode))
	}

	func serveVMRunService() async throws {
		defer {
			self.stopVMRunService()
			self.stopNetworkDevices()
		}

		do {
			self.vmrunService.serve()
			try await self.semaphore.waitUnlessCancelled()
		} catch is CancellationError {
			self.logger.debug("VMRunService cancelled for VM \(self.location.name)")
		}
	}

	func stopNetworkDevices() {
		self.networks.forEach { $0.stop(runMode: runMode) }
	}

	func stopServices() {
		self.logger.info("Stop services for VM \(self.location.name)...")
		stopCommunicationDevices()
		stopPortForwarding()
	}

	func signalStop() {
		self.logger.info("Signal VM \(self.location.name) stopped...")
		stopServices()

		if self.requestStopFromUIPending == false {
			self.semaphore.signal()
		}

		self.requestStopFromUIPending = true

		if self.runMode == .app {
			try? self.location.deletePID()
		}
	}

	static func createCloudInitDrive(cdromURL: URL) throws -> VZStorageDeviceConfiguration {
		let attachment: VZDiskImageStorageDeviceAttachment = try VZDiskImageStorageDeviceAttachment(
			url: cdromURL,
			readOnly: true,
			cachingMode: .cached,
			synchronizationMode: VZDiskImageSynchronizationMode.none)

		let cdrom = VZVirtioBlockDeviceConfiguration(attachment: attachment)

		cdrom.blockDeviceIdentifier = "CIDATA"

		return cdrom
	}
}

public final class VirtualMachine: NSObject, @unchecked Sendable, ObservableObject {
	public enum Mode: Int, Sendable {
		case normal
		case provisioning
		case recording
		case recovery
	}

	static func == (lhs: VirtualMachine, rhs: VirtualMachine) -> Bool {
		lhs.location.rootURL == rhs.location.rootURL
	}

	public typealias StartCompletionHandler = (Result<VirtualMachine, any Error>) -> Void
	public typealias StopCompletionHandler = ((any Error)?) -> Void

	public var virtualMachine: VZVirtualMachine
	public let config: CakeConfig
	public let location: VMLocation
	public weak var delegate: VirtualMachineDelegate? = nil

	internal var env: VirtualMachineEnvironment
	internal var vmQueue: DispatchQueue
	private let logger = Logger("VirtualMachine")
	private var gcd: GrandCentralUpdater? = nil
	private var installAgentRetryTask: Task<Void, Never>? = nil
	private var cachedScreenshotSaveEnabled: Bool?
	private var vmTask: Task<Int32, Never>? = nil
	private var finalPromise: EventLoopPromise<Void>? = nil
	private var isRebooting: Bool = false

	public var suspendable: Bool {
		return self.config.suspendable && self.config.os == .darwin
	}

	public var recoveryMode: Bool {
		get {
			self.env.mode == .recovery
		}
		set {
			self.env.mode = newValue ? .recovery : .normal
		}
	}

	public var mode: Mode {
		self.env.mode
	}

	public var status: VMLocation.Status {
		switch self.virtualMachine.state {
		case .running, .starting, .resuming:
			if self.mode == .provisioning {
				return .running(.provision)
			}

			return .running(.init(ProcessInfo.processInfo.processName))
		case .paused, .pausing:
			return .paused
		default:
			return .stopped
		}
	}

	public var vncURL: [URL]? {
		guard let vncServer = self.env.vncServer else {
			return nil
		}

		return vncServer.urls
	}

	public var vzMachineView: VMView.NSViewType? {
		get {
			self.env.vzMachineView
		}

		set {
			self.env.vzMachineView = newValue
		}
	}

	private var startOptions: VZVirtualMachineStartOptions {
		switch self.config.os {
		case .darwin:
			#if arch(arm64)
				return VZMacOSVirtualMachineStartOptions(recoveryMode: self.recoveryMode)
			#else
				return VZVirtualMachineStartOptions()
			#endif
		case .linux, .windows:
			return VZVirtualMachineStartOptions()
		}
	}

	#if TRACE_DEINIT
		deinit {
			print("Deinit virtual machine")
		}
	#endif

	@MainActor
	public init(
		location: VMLocation,
		config: CakeConfig,
		display: VMRunHandler.DisplayMode,
		screenSize: CGSize,
		mode: VirtualMachine.Mode,
		runMode: Utils.RunMode,
		queue: dispatch_queue_t? = nil
	) throws {

		if config.arch != Architecture.current() {
			throw ServiceError(String(localized: "Unsupported architecture"))
		}

		// Before anything makes or looks for one of the VM's sockets
		try location.assignShortName()

		self.config = config
		self.location = location
		self.env = try VirtualMachineEnvironment(
			location: location,
			config: config,
			display: display,
			screenSize: screenSize,
			mode: mode,
			runMode: runMode)

		if let queue = queue {
			self.vmQueue = queue
			self.virtualMachine = VZVirtualMachine(configuration: self.env.configuration, queue: queue)
		} else {
			self.vmQueue = DispatchQueue.main
			self.virtualMachine = VZVirtualMachine(configuration: self.env.configuration)
		}

		super.init()

		virtualMachine.delegate = self
	}

	public func getVM() -> VZVirtualMachine {
		return self.virtualMachine
	}

	@discardableResult
	public func createVirtualMachineView() -> VMView.NSViewType {
		if let vzMachineView = self.env.vzMachineView {
			return vzMachineView
		}

		let vzMachineView = VMView.createView(vm: self, frame: NSMakeRect(0, 0, self.env.screenSize.width, self.env.screenSize.height))

		self.env.vzMachineView = vzMachineView

		return vzMachineView
	}

	public func takeScreenshotDebug() {
		guard let vzMachineView = self.env.vzMachineView else {
			return
		}

		if let surface = vzMachineView.surface() {
			try? surface.contents.write(to: self.location.rootURL.appendingPathComponent("surface.data"))

			if let cgImage = surface.cgImage {
				let image = NSImage(cgImage: cgImage, size: .init(width: cgImage.width, height: cgImage.height))

				if let data = image.pngData {
					try? data.write(to: self.location.rootURL.appendingPathComponent("surface.png"))
				}
			}

			if let bitmapRep = surface.bitmapRepresentation {
				try? bitmapRep.tiffRepresentation?.write(to: self.location.rootURL.appendingPathComponent("surface.tiff"))
			}
		}

		if let image = vzMachineView.image() {
			// Persist the image to disk if PNG data is available
			if let data = image.pngData {
				try? data.write(to: self.location.rootURL.appendingPathComponent("screen.png"))
			}
		}
	}
}

// MARK: - VM Control
extension VirtualMachine {
	public func rebootVM(requestStop: Bool) async throws {
		defer {
			self.isRebooting = false
		}

		self.isRebooting = true

		if self.virtualMachine.state == .running {
			if requestStop {
				try await self.requestStopVM()
			} else {
				try await self.stopVM()
			}
		}

		try await self.startVM()
	}

	public func startVM() async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.vmQueue.async {
				if self.virtualMachine.canStart {
					self.virtualMachine.start(options: self.startOptions) { error in
						if let error {
							continuation.resume(throwing: error)
						} else {
							continuation.resume()
						}
					}
				} else {
					continuation.resume(throwing: ServiceError(String(localized: "VM can not be started")))
				}
			}
		}
	}

	public func startVM(completionHandler: StartCompletionHandler? = nil) {
		self.vmQueue.sync {
			if self.virtualMachine.canStart {
				self.virtualMachine.start(options: self.startOptions) { error in
					let result: Result<Void, Error> = error.map(Result.failure) ?? .success(())

					self.startCompletionHandler(result: result, completionHandler: completionHandler)
				}
			}
		}
	}

	private func _pauseVM(completionHandler: StopCompletionHandler? = nil) {
		if self.virtualMachine.canPause {
			try? self.saveScreenshot()

			let pauseVM = {
				self.virtualMachine.pause { result in
					if case .failure(let err) = result {
						self.logger.error("Failed to pause VM \(self.location.name) \(err)")
					} else {
						self.logger.info("VM \(self.location.name) paused")

						self.env.stopServices()

						self.env.timer?.invalidate()
						self.env.timer = nil
					}

					if let completionHandler {
						switch result {
						case .success:
							completionHandler(nil)
						case .failure(let error):
							completionHandler(error)
						}
					}

					self.didChangedState(true)
				}
			}

			#if arch(arm64)
				if #available(macOS 14, *) {
					do {
						try self.env.configuration.validateSaveRestoreSupport()

						self.virtualMachine.pause { result in
							if self.env.runMode == .app {
								self.location.removePID()
							}

							if case .failure(let err) = result {
								self.logger.error("Failed to pause VM \(self.location.name) \(err)")
								if let completionHandler {
									completionHandler(err)
								}
							} else {
								self.logger.info("VM \(self.location.name) paused")

								self.env.stopServices()

								self.env.timer?.invalidate()
								self.env.timer = nil

								self.virtualMachine.saveMachineStateTo(url: self.location.stateURL) { result in
									if let error = result {
										if let completionHandler = completionHandler {
											completionHandler(error)
										}
									} else {
										self.logger.info("Snap created successfully...")

										if let completionHandler = completionHandler {
											completionHandler(nil)
										}
									}
								}
							}

							self.didChangedState(true)
						}
					} catch {
						self.logger.warn("Snapshot is only supported on macOS 14 or newer")

						if let completionHandler = completionHandler {
							completionHandler(error)
						}
					}
				} else {
					pauseVM()
				}
			#else
				pauseVM()
			#endif
		} else {
			self.logger.warn("Can't pause VM: \(self.location.name)")
		}
	}

	public func pauseVM(completionHandler: StopCompletionHandler? = nil) {
		self.vmQueue.sync {
			self._pauseVM(completionHandler: completionHandler)
		}
	}

	public func resumeVM(completionHandler: StartCompletionHandler? = nil) {
		self.vmQueue.sync {
			if self.virtualMachine.canResume {
				self.logger.info("VM \(self.location.name) can resume")

				self.virtualMachine.resume { result in
					self.startCompletionHandler(result: result, completionHandler: completionHandler)
				}
			}
		}
	}

	private func _stopVM(completionHandler: StopCompletionHandler? = nil) {
		self.cancelAgentInstallRetry()

		try? self.saveScreenshot()

		self.virtualMachine.stop { error in
			if let error = error {
				self.logger.error("VM \(self.location.name) failed to stop, \(error)")

				// The framework doesn't promise the VM is down when `stop` fails (e.g. it was not in a stoppable
				// state): only tear down when it has really ended (`.stopped`, or `.error` which is a stop with
				// an error). Otherwise it is still live, so keep its services, timer, PID file and UI state and
				// only report the failure, so the caller can retry.
				switch self.virtualMachine.state {
				case .stopped, .error:
					break
				default:
					self.logger.warn("VM \(self.location.name) is still \(self.virtualMachine.state.description) after the failed stop, keeping it")
					completionHandler?(error)
					return
				}
			} else {
				self.logger.info("VM \(self.location.name) stopped")

				self.location.removePID()
			}

			self.env.stopServices()

			self.env.timer?.invalidate()
			self.env.timer = nil

			if let completionHandler = completionHandler {
				completionHandler(error)
			}

			self.didChangedState(true)
		}
	}

	public func stopVM() async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.vmQueue.async {
				self._stopVM { error in
					if let error {
						continuation.resume(throwing: error)
					} else {
						continuation.resume()
					}
				}
			}
		}
	}

	public func stopVM(completionHandler: StopCompletionHandler? = nil) {
		self.vmQueue.sync {
			self._stopVM(completionHandler: completionHandler)
		}
	}

	private func _requestStopVM(completionHandler: StopCompletionHandler? = nil) throws {
		self.env.requestStopFromUIPending = true

		try? self.saveScreenshot()

		if self.env.config.isWindowsGuest || self.env.config.isDirectBoot, self.virtualMachine.canStop {
			self.shutdownThroughAgent(completionHandler: completionHandler)
			self.didChangedState(false)
		} else if self.env.config.os != .darwin && self.virtualMachine.canRequestStop {
			self.logger.info("Requesting stop VM \(self.location.name)...")

			try self.virtualMachine.requestStop(completionHandler: completionHandler)
			self.didChangedState(false)
		} else if self.virtualMachine.canStop {
			self.cancelAgentInstallRetry()

			self.virtualMachine.stop { result in
				self.logger.info("VM \(self.location.name) stopped")

				self.env.stopServices()
				self.didChangedState(true)

				if self.env.runMode == .app {
					try? self.location.deletePID()
				}

				completionHandler?(result)
			}
		} else if self.virtualMachine.state == VZVirtualMachine.State.starting {
			self.logger.error("VM \(self.location.name) can't be stopped")

			completionHandler?(ExitCode(EXIT_FAILURE))

			if self.env.runMode != .app {
				throw ExitCode(EXIT_FAILURE)
			}
		}
	}

	/// Stops a guest the way a Linux one with a boot loader stops on `requestStop()`, for those that don't hear it.
	///
	/// `requestStop()` only presses the virtual power button, and Windows never sees it: Virtualization.framework gives
	/// a generic-platform guest no ACPI tables, so there is no power button for Windows to bind. A container VM has no
	/// one listening either (its kernel has no power button driver, and no `logind` runs). The request is accepted and
	/// nothing happens, which leaves the VM (and its `vmrun` process) running forever. The guest is shut down through
	/// the agent instead; without an agent, or if it doesn't power off in time, the VM is stopped.
	private func shutdownThroughAgent(timeout: TimeInterval = 60, completionHandler: StopCompletionHandler? = nil) {
		// The agent call and the wait block, and `vmQueue` is the queue `stopVM` needs
		DispatchQueue.global().async {
			if self.config.agent, (try? self.location.agentURL.exists()) == true {
				do {
					self.logger.info("Shutting down \(self.location.name) through its agent...")

					let client = try CakeAgentConnection.createCakeAgentConnection(on: Utilities.group.next(), location: self.location, timeout: 5, runMode: self.env.runMode)

					try client.shutdown().log()

					let deadline = Date().addingTimeInterval(timeout)

					while self.virtualMachine.state == .running && Date() < deadline {
						Thread.sleep(forTimeInterval: 0.1)
					}
				} catch {
					self.logger.warn("Can't shut down \(self.location.name) through its agent: \(error)")
				}
			} else {
				self.logger.warn("\(self.location.name) has no agent to shut it down, stopping it")
			}

			switch self.virtualMachine.state {
			case .stopped, .stopping:
				completionHandler?(nil)
			default:
				self.stopVM(completionHandler: completionHandler)
			}
		}
	}

	public func requestStopVM(completionHandler: StopCompletionHandler? = nil) throws {
		try self.vmQueue.sync {
			try self._requestStopVM(completionHandler: completionHandler)
		}
	}

	public func requestStopVM() async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.vmQueue.async {
				if self.virtualMachine.canRequestStop {
					do {
						try self.virtualMachine.requestStop { error in
							if let error {
								continuation.resume(throwing: error)
							} else {
								continuation.resume()
							}
						}
					} catch {
						continuation.resume(throwing: error)
					}
				} else {
					continuation.resume(throwing: ServiceError(String(localized: "VM can not be started")))
				}
			}
		}
	}
}

// MARK: - Run VM
extension VirtualMachine {
	private func shouldRetryAgentInstall(for config: CakeConfig) -> Bool {
		// A Windows guest gets its agent from the installer's first boot, a container VM from its disk: neither over SSH
		return config.source.supportProvisionning && config.isWindowsGuest == false && config.isDirectBoot == false
	}

	private func cancelAgentInstallRetry() {
		self.installAgentRetryTask?.cancel()
		self.installAgentRetryTask = nil
	}

	private func scheduleAgentInstallRetry(config: CakeConfig, runningIP: String, runMode: Utils.RunMode) {
		guard self.shouldRetryAgentInstall(for: config), config.agent == false else {
			return
		}

		if self.installAgentRetryTask != nil {
			return
		}

		self.logger.info("VM \(self.location.name) will retry agent installation every \(kAgentInstallRetryPeriodSeconds) seconds")

		self.installAgentRetryTask = Task { [weak self] in
			guard let self else {
				return
			}

			while Task.isCancelled == false {
				if config.agent {
					break
				}

				if case .running = self.status {
					do {
						let installed = try await self.location.installAgent(updateAgent: false, config: config, runningIP: runningIP, runMode: runMode)

						if installed {
							config.agent = true
							try? config.save()
							self.logger.info("VM \(self.location.name) agent installation retry succeeded")
							break
						}
					} catch {
						self.logger.warn("VM \(self.location.name) agent installation retry failed: \(error)")
					}
				} else {
					break
				}

				try? await Task.sleep(nanoseconds: kAgentInstallRetryPeriodSeconds * 1_000_000_000)
			}

			self.vmQueue.async {
				self.installAgentRetryTask = nil
			}
		}
	}

	private func startedVM(on: EventLoop, runMode: Utils.RunMode) throws -> EventLoopFuture<String?> {
		if self.env.runMode == .app {
			if self.mode == .provisioning {
				try self.location.writeProvisionning()
			} else {
				try self.location.writePID()
			}
		}

		let config = self.config
		let response = try self.location.waitIP(on: on, config: config, wait: 120, runMode: runMode).flatMapWithEventLoop { runningIP, eventLoop in
			return eventLoop.makeFutureWithTask {
				// A Windows guest gets its agent from the installer's first boot: the SSH install is for Linux and macOS
				if let runningIP = runningIP, config.agent == false, config.isWindowsGuest == false, config.isDirectBoot == false {
					if config.installAgent {
						do {
							config.agent = try await self.location.installAgent(updateAgent: false, config: config, runningIP: runningIP, runMode: runMode)

							if config.agent {
								self.cancelAgentInstallRetry()
							}
						} catch {
							self.logger.error("VM \(self.location.name) failed to install agent: \(error)")

							if self.shouldRetryAgentInstall(for: config) {
								self.scheduleAgentInstallRetry(config: config, runningIP: runningIP, runMode: runMode)
							}
						}
					} else if self.env.mode == .normal {
						self.logger.error("VM \(self.location.name) disabled to install agent on ip: \(runningIP)")
					}
				} else if self.env.mode == .normal, config.agent, config.agentServiceNeedsUpdate {
					// The agent is installed but its service was registered with other flags (seamless windows turned on
					// or off, mounts changed since): the flags are part of the guest's service unit, so register it again.
					// This goes through the agent over vsock, not SSH, so it doesn't need the guest's IP (the SSH install
					// above still does).
					self.logger.info("VM \(self.location.name) agent service flags changed, updating the agent")

					do {
						try self.location.updateAgentService(config: config, runMode: runMode)
					} catch {
						self.logger.warn("VM \(self.location.name) failed to update the agent service: \(error)")
					}
				}

				return runningIP
			}
		}

		response.whenSuccess { runningIP in
			if let runningIP {
				self.env.runningIP = runningIP
			}

			config.runningIP = runningIP
			config.firstLaunch = false

			if config.agent {
				self.location.vmInfos(retries: .upTo(5), runMode: runMode) { result in
					switch result {
					case .failure(let error):
						self.logger.error("VM \(self.location.name) failed to get vm infos: \(error)")
					case .success(let infos):
						config.osName = infos.osname
						config.osRelease = infos.release
						break
					}

					try? config.save()
					self.didChangedState(false)
				}
			} else {
				try? config.save()
				self.didChangedState(false)
			}
		}

		response.whenFailure { error in
			self.didChangedState(false)

			self.logger.error("VM \(self.location.name) failed to get primary IP: \(error)")
		}

		return response
	}

	private func start(_ mode: VMRunServiceMode, promise: EventLoopPromise<Void>? = nil, completionHandler: StartCompletionHandler? = nil) async throws {

		let finalPromise = Utilities.group.next().makePromise(of: Void.self)

		if let promise = promise {
			finalPromise.futureResult.cascade(to: promise)
		}

		self.finalPromise = finalPromise
		try self.env.startVMRunService(mode, vm: self)

		#if arch(arm64)
			var resumeVM: Bool = false

			if #available(macOS 14, *) {
				if FileManager.default.fileExists(atPath: location.stateURL.path(percentEncoded: false)) {
					self.logger.info("Restore VM \(self.location.name) snapshot...")

					let url = self.location.stateURL
					let location = self.location
					let vmName = location.name
					let logger = self.logger
					let virtualMachine = self.virtualMachine

					self.logger.debug("Restore VM \(vmName) from \(url) snapshot...")

					try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
						self.vmQueue.sync {
							do {
								try self.env.configuration.validateSaveRestoreSupport()

								virtualMachine.restoreMachineStateFrom(url: url) { error in
									if let error {
										logger.error("Failed to restore VM \(vmName) snapshot: \(error)")
										continuation.resume(throwing: error)
									} else {
										try? FileManager.default.removeItem(at: location.stateURL)
										continuation.resume()
									}
								}
							} catch {
								logger.error("Can't validate restore configuration, \(error)")
								continuation.resume(throwing: error)
							}
						}
					}

					resumeVM = true
				}
			}

			if resumeVM {
				self.logger.info("Resume VM \(self.location.name)...")
				self.resumeVM(completionHandler: completionHandler)
			} else {
				self.logger.info("Start VM \(self.location.name)...")
				self.startVM(completionHandler: completionHandler)
			}
		#else
			self.logger.info("Start VM \(self.location.name)...")
			self.startVM(completionHandler: completionHandler)
		#endif

		try await self.env.serveVMRunService()

		if Task.isCancelled {
			if virtualMachine.state == VZVirtualMachine.State.running {
				self.logger.info("Stopping VM \(self.location.name)...")

				await withCheckedContinuation { continuation in
					if self.env.mode != .normal {
						self.stopVM { _ in
							continuation.resume()
						}
					} else if self.config.os == .darwin {
						if self.config.agent {
							do {
								if try self.location.agentURL.exists() {
									let client = try CakeAgentConnection.createCakeAgentConnection(
										on: Utilities.group.next(),
										location: self.location,
										timeout: 5,
										runMode: self.env.runMode)

									try client.shutdown().log()

									// Wait real stop
									while virtualMachine.state == .running {
										Thread.sleep(forTimeInterval: 0.100)
									}

									continuation.resume()
								}
							} catch {
								self.stopVM { _ in
									continuation.resume()
								}
							}
						} else {
							// Suspend VM to avoid hard stop
							self.suspendFromUI { _ in
								continuation.resume()
							}
						}
					} else if self.config.isWindowsGuest || self.config.isDirectBoot {
						self.shutdownThroughAgent { _ in
							continuation.resume()
						}
					} else {
						do {
							// Try clean stop
							try self.requestStopVM { _ in
								continuation.resume()
							}
						} catch {
							// Hardware stop
							self.stopVM { _ in
								continuation.resume()
							}
						}
					}
				}
			}
		}

		finalPromise.succeed()

		self.logger.info("VM \(self.location.name) exited")
	}

	private func startCompletionHandler(result: Result<Void, any Error>, completionHandler: VirtualMachine.StartCompletionHandler? = nil) {
		self.env.requestStopFromUIPending = false

		self.didChangedState(false)

		switch result {
		case .success:
			self.logger.info("VM \(self.location.name) started")
			self.env.timer = self.startScreenshotTimer(timeInterval: self.env.mode == .provisioning ? kScreenshotProvisioningPeriodSeconds : kScreenshotPeriodSeconds)
			self.env.startCommunicationDevices(self.virtualMachine)
			self.startSeamlessWindows()

			// Not started by StartHandler (record, provisioning, embedded in the app): nobody else tells the imds network.
			VMLifecycleHooks.publish(.started(location: self.location, runMode: self.env.runMode))
			break
		case .failure(let error):
			self.logger.error("VM \(self.location.name) failed to start: \(error)")
		}

		if let completionHandler {
			switch result {
			case .success:
				completionHandler(.success(self))
			case .failure(let error):
				completionHandler(.failure(error))
			}
		}
	}

	private func catchUserSignals(_ task: Task<Int32, Never>) {
		guard self.env.sigcaught.isEmpty == false else { return }

		self.env.sigcaught[SIGINT]?.setEventHandler {
			task.cancel()
		}

		// `stop --force`: power off, whatever is pending. Nothing is asked of the guest.
		self.env.sigcaught[SIGHUP]?.setEventHandler {
			self.stopVM { _ in
				task.cancel()

				// A clean stop already pending waits for a guest that this power off never reports as stopped
				DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
					Foundation.exit(0)
				}
			}
		}

		self.env.sigcaught[SIGUSR1]?.setEventHandler {
			self.pauseVM { result in
				task.cancel()
			}
		}

		self.env.sigcaught[SIGUSR2]?.setEventHandler {
			if self.env.requestStopFromUIPending == false {
				try? self.requestStopVM()
			}
		}

		self.env.sigcaught.forEach { (key: Int32, value: any DispatchSourceSignal) in
			signal(key, SIG_IGN)
			value.activate()
		}
	}

	public func runInBackground(
		_ mode: VMRunServiceMode,
		on: EventLoop,
		promise: EventLoopPromise<Void>? = nil,
		completionHandler: StartCompletionHandler? = nil
	) throws -> EventLoopFuture<String?> {

		let task = Task {
			var status: Int32 = 0

			defer {
				self.vmTask = nil
			}

			do {
				try await self.start(mode, promise: promise, completionHandler: completionHandler)
			} catch {
				status = 1

				self.logger.error("VM \(self.location.name) failed to run: \(error)")

				// `start` only completes `finalPromise` on a clean exit: fail it here so whoever waits
				// on it (e.g. headless `caked vmrun`) is woken up instead of hanging forever.
				self.finalPromise?.fail(error)
			}

			self.location.removePID()

			guard self.env.mode == .provisioning else {
				await MainActor.run {
					NSApplication.shared.terminate(self)
				}

				return status
			}

			return status
		}

		self.vmTask = task

		if self.location.template == false && self.env.sigcaught.isEmpty == false && self.env.runMode != .app {
			self.catchUserSignals(task)
		}

		return try self.startedVM(on: on, runMode: self.env.runMode)
	}
}

// MARK: - VNCServer service
extension VirtualMachine {
	public func stopVncServer() {
		self.env.stopVncServer()
	}

	public func startVncServer(_ vzMachineView: VMView.NSViewType, vncPassword: String, port: Int) throws -> [URL] {
		// A container has no screen to serve
		guard self.config.isDirectBoot == false else {
			return []
		}

		if self.env.vncServer == nil {
			self.env.vncServer = try VNCServer.createVNCServer(self.virtualMachine, name: self.location.name, view: vzMachineView, password: vncPassword, port: port, allInet: VMRunHandler.launchedFromService, queue: DispatchQueue.global())
			self.env.vzMachineView = vzMachineView
			self.env.vncServer.delegate = self

			do {
				try self.env.vncServer.start()
			} catch {
				// A server that did not start must not stay: the next call would return its URLs without starting it.
				// Stop it first (not just drop it): `start()` already ran `willStart`, which created the offscreen
				// window, and only `stop()` reaches `didStop` to dispose of it. `stopVncServer()` clears the reference.
				self.env.stopVncServer()
				throw error
			}
		}

		return self.env.vncServer.urls
	}

	public func startVncServer(vncPassword: String, port: Int) throws -> [URL] {
		if self.env.vncServer == nil && self.config.isDirectBoot == false {
			return try self.startVncServer(VMView.createView(vm: self, frame: NSMakeRect(0, 0, self.env.screenSize.width, self.env.screenSize.height)), vncPassword: vncPassword, port: port)
		}

		return self.env.vncServer?.urls ?? []
	}

	/// Arms (non-nil) or disarms (nil) a `caked record` recording tap on this VM's VNC server, if
	/// one has been started (`startVncServer` above) — a no-op otherwise. See
	/// `ActionRecorder.swift` and `VNCInputHandler.actionRecorder` for the rest of the pipeline.
	public func setActionRecorder(_ handler: RecordedActionHandler?) {
		self.env.vncServer?.actionRecorder = handler
	}

}

// MARK: - VZVirtualMachineDelegate
extension VirtualMachine: VZVirtualMachineDelegate {
	public func guestDidStop(_ virtualMachine: VZVirtualMachine) {
		self.logger.info("VM \(self.location.name) stopped")
		self.didChangedStateOnStop()
	}

	public func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) {
		self.logger.error(error)
		self.didChangedStateOnStop()
	}

	public func virtualMachine(_ virtualMachine: VZVirtualMachine, networkDevice: VZNetworkDevice, attachmentWasDisconnectedWithError error: any Error) {
		self.logger.error(error)
	}

	/// Starts the server the guest compositor connects to. Any process that runs the VM can show the windows: Caker.app
	/// and `vmrun --ui` have an application already, a `vmrun --vnc` makes an accessory one (`SeamlessWindowManager`,
	/// `VMRun` runs its event loop). Only a VM run by the caked service doesn't: a client shows its windows through the tunnel.
	func startSeamlessWindows() {
		guard self.env.mode == .normal, self.config.supportsSeamlessWindows else { return }

		// A VM run by the caked service has its windows shown by a client through the service's SeamlessTunnel
		// (cakectl seamless), which listens on the socket itself: listening here would take it from the tunnel.
		guard VMRunHandler.launchedFromService == false else {
			self.logger.info("VM \(self.location.name): seamless windows are relayed by the service, see \"cakectl seamless\"")
			return
		}

		let socketPath = self.location.seamlessSocketURL.path(percentEncoded: false)
		let name = self.location.name
		let request = self.env.nextSeamlessRequest()

		Task { @MainActor in
			// The decision is made here, on the main actor, where the previous manager's cleanup also runs: a start
			// that is not the latest request any more (the VM stopped meanwhile) must not create a listener.
			guard request == self.env.latestSeamlessRequest else { return }

			// A manager of the previous run that is still there goes first (a restart: its stop has not run yet).
			self.env.seamlessWindows?.stop()
			self.env.seamlessWindows = nil

			do {
				let manager = SeamlessWindowManager(vmName: name, displayMode: self.env.display, socketPath: socketPath)

				try manager.start()
				self.env.seamlessWindows = manager
				self.logger.info("VM \(name): seamless windows listening on \(socketPath)")
			} catch {
				self.logger.error("VM \(name): cannot start seamless windows: \(error)")
			}
		}
	}

	func stopSeamlessWindows() {
		let request = self.env.nextSeamlessRequest()

		Task { @MainActor in
			// A start requested after this stop owns the manager now.
			guard request == self.env.latestSeamlessRequest else { return }

			self.env.seamlessWindows?.stop()
			self.env.seamlessWindows = nil
		}
	}

	func didChangedStateOnStop() {
		if self.isRebooting == false {
			self.stopSeamlessWindows()
			self.cancelAgentInstallRetry()
			self.env.signalStop()
			self.didChangedState(true)
		}
	}

	func didChangedState(_ stopGCD: Bool) {
		// stopGrandCentralUpdate() must run whenever stopGCD is true, independent of whether a
		// delegate happens to be set — it used to be nested inside the `delegate != nil` check below,
		// so a nil delegate at VM-stop time (a weak reference, e.g. ProvisionTask having already
		// restored its chained delegate) silently skipped it, leaking the VirtualMachine <-> gcd
		// retain cycle (VirtualMachine.gcd -> GrandCentralUpdater.vm -> back to the same VirtualMachine).
		self.vmQueue.async {
			self.delegate?.didChangedState(self)

			if stopGCD {
				self.stopGrandCentralUpdate()
			}
		}

		if stopGCD {
			// Covers every way the VM ends in this process, a guest-initiated shutdown included. The process often
			// exits right after, so this waits (briefly) for the network to answer rather than firing and forgetting.
			VMLifecycleHooks.publish(.stopped(location: self.location, runMode: self.env.runMode), waitingUpTo: 2)
		}
	}
}

// MARK: - Screen sizing
extension VirtualMachine {
	func setScreenSize(
		width: Int, height: Int
			//, file: String = #file, line: Int = #line
	) {
		guard width != 0 && height != 0 else {
			self.logger.info("Try resizing screen to zero size, but nothing to do.")
			return
		}

		self.vmQueue.async {
			let logger = Logger(self)
			let newSize = CGSize(width: width, height: height)

			guard let vzMachineView = self.env.vzMachineView else {
				#if TRACE
					logger.debug("Will resize all displays to \(width)x\(height). \(file):\(line)")
				#endif

				if #available(macOS 14.0, *) {
					self.virtualMachine.graphicsDevices.forEach { device in
						device.displays.forEach { display in
							if newSize != display.sizeInPixels {
								#if TRACE
									logger.debug("Resizing display from: \(display.sizeInPixels.width)x\(display.sizeInPixels.height) to: \(width)x\(height)")
								#endif
								try? display.reconfigure(sizeInPixels: newSize)
							}
						}
					}
				}

				return
			}

			if newSize == vzMachineView.bounds.size {
				return
			}

			#if TRACE
				logger.debug("Will resize screen to \(width)x\(height). \(file):\(line)")
			#endif

			if let window = vzMachineView.window {
				// Never animated: the intermediate sizes of an animation each reconfigure the guest display
				// and are each announced to the VNC clients.
				#if TRACE
					logger.debug("Resize vm window so that the view is \(width)x\(height). \(file):\(line)")
				#endif
				window.fitContent(of: vzMachineView, to: newSize, animated: false)
			} else {
				let bounds = vzMachineView.bounds

				#if TRACE
					logger.debug("Resizing vzMachineView from: \(bounds.width)x\(bounds.height) to: \(width)x\(height)")
				#endif

				vzMachineView.frame = CGRect(origin: .zero, size: newSize)
			}
		}
	}

	func getScreenSize() -> (width: Int, height: Int) {
		return self.vmQueue.sync {
			if #available(macOS 14.0, *) {
				if let vzMachineView = self.env.vzMachineView {
					return (Int(vzMachineView.bounds.width), Int(vzMachineView.bounds.height))
				}

				if let display = self.virtualMachine.graphicsDevices.first?.displays.first {
					let size = display.sizeInPixels

					return (Int(size.width), Int(size.height))
				}

				return (0, 0)
			} else {
				if let vzMachineView = self.env.vzMachineView {
					return (Int(vzMachineView.bounds.width), Int(vzMachineView.bounds.height))
				}

				return (0, 0)
			}
		}
	}
}

// MARK: - UI actions
extension VirtualMachine {

	/// Runs `body` on the main actor, which owns `VirtualMachineEnvironment.init` and the machine view.
	private static func onMainActor<T>(_ body: @MainActor () throws -> T) rethrows -> T {
		if Thread.isMainThread {
			return try MainActor.assumeIsolated(body)
		}

		return try DispatchQueue.main.sync {
			try MainActor.assumeIsolated(body)
		}
	}

	/// The socket devices (agent, user sockets, seamless windows) are fixed when the `VZVirtualMachine` is created, so
	/// a restart that follows a configuration change (seamless turned on, a socket added) has to build a new virtual
	/// machine and its communication devices. When nothing changed the existing ones are reused.
	private func recreateIfConfigurationChanged() throws {
		let env = self.env

		guard env.mode == .normal, self.virtualMachine.state == .stopped else {
			return
		}

		let current = try self.config.socketDeviceAttachments(agentURL: self.location.agentURL, seamlessSocketURL: self.location.seamlessSocketURL)

		// The shared folders a container mounts are on its kernel command line, fixed when the machine is made
		let flagsChanged = self.config.isDirectBoot && self.config.agentServiceFlags != env.agentFlags

		guard current != env.socketDevices || flagsChanged else {
			return
		}

		self.logger.info("VM \(self.location.name) configuration changed, recreating the virtual machine")

		let (newEnv, newMachine) = try Self.onMainActor {
			let newEnv = try VirtualMachineEnvironment(
				location: self.location,
				config: self.config,
				display: env.display,
				screenSize: env.screenSize,
				mode: env.mode,
				runMode: env.runMode,
				sigcaught: env.sigcaught)
			let newMachine = VZVirtualMachine(configuration: newEnv.configuration, queue: self.vmQueue)

			newMachine.delegate = self
			newEnv.adoptState(from: env)

			// The machine view (and the VNC server, which renders it) shows whichever machine it is given.
			newEnv.vzMachineView?.virtualMachine = newMachine

			return (newEnv, newMachine)
		}

		self.env = newEnv
		self.virtualMachine = newMachine
	}

	public func startFromUI(completionHandler: StartCompletionHandler? = nil) {
		self.vmQueue.async {
			do {
				try self.recreateIfConfigurationChanged()
			} catch {
				self.logger.error("VM \(self.location.name) failed to apply its configuration: \(error)")
				completionHandler?(.failure(error))
				return
			}

			self.virtualMachine.start(options: self.startOptions) { error in
				let result: Result<Void, Error> = error.map(Result.failure) ?? .success(())

				self.startCompletionHandler(result: result) { result in
					completionHandler?(result)

					if case .success = result {
						guard (try? self.startedVM(on: Utilities.group.next(), runMode: self.env.runMode)) != nil else {
							self.logger.error("VM \(self.location.name) failed to get primary IP")
							return
						}
					}
				}
			}
		}
	}

	public func restartFromUI(completionHandler: StartCompletionHandler? = nil) {
		self.vmQueue.async {
			self._stopVM { error in
				if let error {
					completionHandler?(.failure(error))
				} else {
					self.startFromUI(completionHandler: completionHandler)
				}
			}
		}
	}

	public func terminateVM(completionHandler: StopCompletionHandler? = nil) {
		if let vmTask = self.vmTask {
			if let completionHandler {
				let promise: EventLoopPromise<Void> = Utilities.group.next().makePromise()

				promise.futureResult.whenComplete { _ in
					completionHandler(nil)
				}

				self.finalPromise?.futureResult.cascade(to: promise)
			}

			self.vmTask = nil
			vmTask.cancel()
		} else if let completionHandler {
			if self.virtualMachine.state == .running {
				completionHandler(nil)
			} else {
				completionHandler(ServiceError("VM \(self.location.name) is not running"))
			}

			self.finalPromise?.succeed()
		}
	}

	public func stopFromUI(completionHandler: StopCompletionHandler? = nil) {
		self.vmQueue.async {
			self._stopVM(completionHandler: completionHandler)
		}
	}

	public func requestStopFromUI(completionHandler: StopCompletionHandler? = nil) {
		self.vmQueue.async {
			try? self._requestStopVM(completionHandler: completionHandler)
		}
	}

	public func suspendFromUI(completionHandler: StopCompletionHandler? = nil) {
		self.vmQueue.async {
			self._pauseVM(completionHandler: completionHandler)
		}
	}

	public func resumeVMFromUI(completionHandler: StartCompletionHandler? = nil) {
		self.vmQueue.async {
			if self.virtualMachine.canResume {
				self.logger.info("VM \(self.location.name) can resume")

				self.virtualMachine.resume { result in
					if case .success = result {
						if self.env.runMode == .app {
							if self.mode == .provisioning {
								try? self.location.writeProvisionning()
							} else {
								try? self.location.writePID()
							}
						}
					}

					self.startCompletionHandler(result: result) { result in
						defer {
							if let completionHandler = completionHandler {
								completionHandler(result)
							}
						}

						if case .success = result {
							guard (try? self.startedVM(on: Utilities.group.next(), runMode: self.env.runMode)) != nil else {
								self.logger.error("VM \(self.location.name) failed to get primary IP")
								return
							}
						}
					}
				}
			} else {
				if let completionHandler = completionHandler {
					completionHandler(.failure(ServiceError(String(localized: "Virtual machine is not resumable"))))
				}
			}
		}
	}

	public func restoreStateVMFromUI(completionHandler: StartCompletionHandler? = nil) {
		self.vmQueue.async {
			var resumeVM = false

			#if arch(arm64)
				let location = self.location
				let stateURL = location.stateURL
				let vmName = location.name
				let logger = self.logger
				let virtualMachine = self.virtualMachine

				if #available(macOS 14, *) {
					if FileManager.default.fileExists(atPath: stateURL.path(percentEncoded: false)) {
						self.logger.debug("Restore VM \(vmName) from \(stateURL) snapshot...")

						do {
							try self.env.configuration.validateSaveRestoreSupport()

							virtualMachine.restoreMachineStateFrom(url: stateURL) { error in
								if let error {
									logger.error("Failed to restore VM \(vmName) snapshot: \(error)")

									if let completionHandler = completionHandler {
										completionHandler(.failure(error))
									}
								} else {
									try? FileManager.default.removeItem(at: stateURL)

									self.virtualMachine.resume { result in
										self.startCompletionHandler(result: result) { result in
											defer {
												if let completionHandler = completionHandler {
													completionHandler(result)
												}
											}

											if case .success = result {
												guard (try? self.startedVM(on: Utilities.group.next(), runMode: self.env.runMode)) != nil else {
													self.logger.error("VM \(self.location.name) failed to get primary IP")
													return
												}
											}
										}
									}
								}
							}
						} catch {
							logger.error("Can't validate restore configuration, \(error)")

							if let completionHandler = completionHandler {
								completionHandler(.failure(error))
							}
						}

						resumeVM = true
					}
				}
			#endif

			if resumeVM == false {
				self.logger.info("Start VM \(self.location.name)...")
				self.startFromUI(completionHandler: completionHandler)
			}
		}
	}
}

// MARK: - Screenshoot
extension VirtualMachine {
	private func refreshScreenshotSettingsCache() -> (enabled: Bool, save: Bool) {
		let enabled = !UserDefaults.standard.bool(forKey: "NoScreenshot")
		let save = enabled && !UserDefaults.standard.bool(forKey: "NoSaveScreenshot")

		self.cachedScreenshotSaveEnabled = save

		return (enabled, save)
	}

	func startScreenshotTimer(timeInterval: TimeInterval /* = kScreenshotPeriodSeconds */) -> Timer {
		let screenshotSettings = self.refreshScreenshotSettingsCache()
		let screenshotEnabled = screenshotSettings.enabled
		let screenshotSaveEnabled = screenshotSettings.save

		if !screenshotSaveEnabled {
			try? deleteScreenshot()
		}

		// Debug recording of provisioning is purely a PackerLite aid, not a general VM-run
		// feature — only started when this VM is actually being provisioned, and only when
		// screenshots aren't disabled entirely (there'd be no frame source otherwise).
		if self.env.mode == .provisioning && screenshotEnabled {
			self.startProvisioningVideoRecorder()
		}

		let timer = Timer(timeInterval: timeInterval, repeats: true) { [weak self] timer in
			guard let self = self else {
				timer.invalidate()
				return
			}

			guard screenshotEnabled else {
				return
			}

			if case .running = self.status {
				self.takeScreenshot()
			}
		}

		RunLoop.main.add(timer, forMode: .default)

		return timer
	}

	private func saveScreenshot() throws {
		if self.cachedScreenshotSaveEnabled == nil {
			_ = self.refreshScreenshotSettingsCache()
		}

		guard self.cachedScreenshotSaveEnabled == true else {
			return
		}

		let screenshot: NSImage?

		if Thread.isMainThread {
			screenshot = vzMachineView?.image()
		} else {
			screenshot = DispatchQueue.main.sync {
				return self.env.vzMachineView?.image()
			}
		}

		if let screenshot {
			try screenshot.pngData?.write(to: self.location.screenshotURL)
		}
	}

	func deleteScreenshot() throws {
		try self.location.screenshotURL.delete()
	}

	func takeScreenshot() {
		if let image = self.env.vzMachineView?.image() {
			self.env.provisioningVideoRecorder?.append(image)

			if let delegate = self.delegate {
				delegate.didScreenshot(self, screenshot: image)
			} else {
				try? image.pngData?.write(to: self.location.screenshotURL)
			}
		}
	}

	private func startProvisioningVideoRecorder() {
		do {
			self.env.provisioningVideoRecorder = try ProvisioningVideoRecorder(outputURL: self.location.provisioningVideoURL, frameSize: self.env.screenSize)
		} catch {
			self.logger.error("Failed to start provisioning video recorder for VM \(self.location.name): \(error)")
		}
	}

	/// Finalizes the provisioning debug recording once the overall provisioning outcome
	/// (success/failure) is known — this can't be inferred purely from VM teardown, since
	/// teardown happens the same way in both cases. Every provisioning completion path
	/// (`PackerLiteEngine.provision(id:location:config:template:runMode:progressHandler:)`'s
	/// `destroyVM`, `ProvisionHandler.provision(...)`'s `destroyVM`) calls this right around
	/// where it already decides the outcome. No-op if no recording was ever started (e.g.
	/// this VM wasn't being provisioned, or screenshots are disabled).
	public func finishProvisioningVideo(success: Bool) async {
		guard let recorder = self.env.provisioningVideoRecorder else {
			return
		}

		self.env.provisioningVideoRecorder = nil

		await recorder.finish(delete: success)
	}
}

// MARK: - mountShares
extension VirtualMachine {
	func mountShares(config: CakeConfig) throws -> Bool {
		guard let sharedDevices: VZVirtioFileSystemDevice = self.virtualMachine.directorySharingDevices.first as? VZVirtioFileSystemDevice else {
			return false
		}

		self.vmQueue.async {
			sharedDevices.share = config.mounts.multipleDirectoryShares
		}

		return true
	}
}

// MARK: - VNCServerDelegate
extension VirtualMachine: VNCServerDelegate {
	public func disposeWindow() {
		guard let vmWindow = self.env.vzMachineWindow else {
			return
		}

		self.env.vzMachineWindow = nil

		DispatchQueue.main.async {
			vmWindow.contentView = nil
			vmWindow.close()
		}
	}

	public func setupWindow(canHide: Bool) {
		guard let vmView = self.env.vzMachineView else {
			return
		}

		if vmView.window == nil {
			if let framebufferView = vmView.framebufferView {
				vmView.autoresizesSubviews = true
				framebufferView.autoresizingMask = [.width, .height]
				framebufferView.frame = NSRect(origin: .zero, size: vmView.bounds.size)
			}

			let bounds = NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: vmView.bounds.size)
			let window = OffscreenWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)

			window.isReleasedWhenClosed = false
			window.hidesOnDeactivate = canHide
			window.backgroundColor = .clear
			window.canHide = canHide
			window.contentView = vmView
			window.hasShadow = false
			window.isExcludedFromWindowsMenu = true
			window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
			window.level = .normal
			#if DEBUG
				window.delegate = self
			#endif
			window.orderFrontRegardless()
			self.env.vzMachineWindow = window
		}
	}

	public func willStart(_ server: VNCServer) {
		if self.env.display == .vnc || self.env.display == .none {
			self.setupWindow(canHide: true)
		}
	}

	public func didStart(_ server: VNCServer) {
		if self.env.display == .vnc {
		}
	}

	public func willStop(_ server: VNCServer) {
	}

	public func didStop(_ server: VNCServer) {
		self.disposeWindow()
	}

	public func vncServer(_ server: VNCServer, clientDidResizeDesktop screens: [VNCScreenDesktop]) {
		if let screen = screens.first {
			setScreenSize(width: Int(screen.width), height: Int(screen.height))
		}
	}

	public func vncServer(_ server: VNCServer, didReceiveError error: any Error) {
	}

	public func vncServer(_ server: VNCServer, clientDidConnect clientAddress: String) {
	}

	public func vncServer(_ server: VNCServer, clientDidDisconnect clientAddress: String) {

	}

	public func vncServer(_ server: VNCServer, didReceiveKeyEvent key: UInt32, isDown: Bool) {
	}

	public func vncServer(_ server: VNCServer, didReceiveMouseEvent x: Int, y: Int, buttonMask: UInt8) {
	}
}

// MARK: - Grand Central Dispatch
extension VirtualMachine {
	public func installAgent(updateAgent: Bool, timeout: UInt, runMode: Utils.RunMode) async throws -> Bool {
		return try await withCheckedThrowingContinuation { continuation in
				// The agent may be the very thing being repaired: look the IP up in the DHCP/ARP tables first and only ask the agent if that fails.
				let location = self.location
				let config = self.config
				// waitIPWithLease blocks (polling), so it runs on the blocking thread pool, never on an event loop; the result is delivered back on one.
				let loop = Utilities.group.next()
				let ipFuture: EventLoopFuture<String?> = NIOThreadPool.singleton.runIfActive(eventLoop: loop) {
					try? location.waitIPWithLease(config: config, wait: 10, runMode: runMode)
				}.flatMapWithEventLoop { leaseIP, eventLoop in
					if let leaseIP {
						return eventLoop.makeSucceededFuture(leaseIP)
					}

					do {
						return try location.waitIP(on: eventLoop, config: config, wait: 120, runMode: runMode)
					} catch {
						return eventLoop.makeFailedFuture(error)
					}
				}

				ipFuture.flatMapWithEventLoop { runningIP, eventLoop in
					eventLoop.makeFutureWithTask {
						let config = self.config

						guard let runningIP = runningIP else {
							self.logger.error("VM \(self.location.name) failed to get primary IP")
							return false
						}

						config.agent = try await self.location.installAgent(updateAgent: updateAgent, config: config, runningIP: runningIP, timeout: timeout, runMode: runMode)
						config.runningIP = runningIP
						config.firstLaunch = false

						try config.save()
						return true
					}
				}.whenComplete { result in
					if case .success(let success) = result {
						continuation.resume(with: .success(success))
					} else if case .failure(let error) = result {
						if let err = error as? SSHError {
							continuation.resume(with: .failure(ServiceError(err.kind.description)))
						} else if let err = error as? Socket.Error {
							if err.errorCode == Socket.SOCKET_ERR_GETADDRINFO_FAILED {
								continuation.resume(with: .failure(ServiceError(String(localized: "SSH server not responding"))))
							} else {
								continuation.resume(with: .failure(ServiceError(String(localized: "Socket error: \(err.errorCode)"))))
							}
						} else {
							continuation.resume(with: .failure(error))
						}
					}
				}
		}
	}

	public func startGrandCentralUpdate(frequency: Int32, runMode: Utils.RunMode) async throws {
		guard gcd == nil && (self.env.mode == .normal || self.env.mode == .provisioning) else {
			return
		}
		let gdc = try GrandCentralUpdater(vm: self, runMode: runMode)

		// Registered before it starts: an updater whose call ends at once calls onclose, which can run before
		// start returns. Assigning it afterwards kept a dead updater, and every later start was then a no-op.
		self.gcd = gdc

		do {
			try await gdc.start(frequency: frequency) { [weak self, weak gdc] in
				// Only forget this updater: a newer one may already have replaced it.
				guard let self, let gdc, self.gcd === gdc else {
					return
				}

				self.gcd = nil
			}
		} catch {
			if self.gcd === gdc {
				self.gcd = nil
			}

			throw error
		}
	}

	public func stopGrandCentralUpdate() {
		guard let gcd else {
			return
		}

		self.gcd = nil

		gcd.stop()
	}
}

#if DEBUG
	extension VirtualMachine: NSWindowDelegate {
		public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
			self.logger.info("Window will resize to \(frameSize.width)x\(frameSize.height)")
			return frameSize
		}

		public func windowWillStartLiveResize(_ notification: Notification) {
			guard let vzMachineView = self.env.vzMachineView, let window = vzMachineView.window else {
				self.logger.info("Window will start live resize")
				return
			}

			self.logger.info("Window will start live resize: \(window.frame.size.width)x\(window.frame.size.height)")
		}

		public func windowDidEndLiveResize(_ notification: Notification) {
			guard let vzMachineView = self.env.vzMachineView, let window = vzMachineView.window else {
				self.logger.info("Window did end live resize")
				return
			}

			self.logger.info("Window did end live resize: \(window.frame.size.width)x\(window.frame.size.height)")
		}
	}
#endif
