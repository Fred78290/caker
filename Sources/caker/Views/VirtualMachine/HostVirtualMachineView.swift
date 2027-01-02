//
//  HostVirtualMachineView.swift
//  Caker
//
//  Created by Frederic BOLTZ on 30/05/2025.
//

import CakedLib
import GRPCLib
import SwiftUI
import CakeAgentLib
import UniformTypeIdentifiers

func viewLog(_ text: String) -> some View {
	#if DEBUG
		Logger("View").debug(text)
	#endif

	return EmptyView()
}

extension Scene {
	func log(_ label: String = "View", text: String) -> some Scene {
		#if DEBUG
			Logger(label).debug(text)
		#endif

		return self
	}
}

extension View {
	func log(_ label: String = "View", text: String) -> some View {
		#if DEBUG
			Logger(label).debug(text)
		#endif

		return self
	}

	func frame(_ label: String = "View", minSize: CGSize, idealSize: CGSize) -> some View {
		#if DEBUG
			Logger(label).trace("frame(minSize: \(minSize), idealSize: \(idealSize))")
		#endif

		return frame(minWidth: minSize.width, idealWidth: idealSize.width, maxWidth: .infinity, minHeight: minSize.height, idealHeight: idealSize.height, maxHeight: .infinity)
	}

	/// `fixed`: the content can't change size (min, ideal and max are `minSize`), which makes the window non-resizable
	/// under `windowResizability(.contentSize)`
	@ViewBuilder
	func frame(_ label: String = "View", minSize: CGSize, idealSize: CGSize, fixed: Bool) -> some View {
		if fixed {
			frame(minWidth: minSize.width, idealWidth: minSize.width, maxWidth: minSize.width, minHeight: minSize.height, idealHeight: minSize.height, maxHeight: minSize.height)
		} else {
			frame(label, minSize: minSize, idealSize: idealSize)
		}
	}

	func frame(_ label: String = "View", minSize: CGSize) -> some View {
		#if DEBUG
			Logger(label).trace("frame(minSize: \(minSize)")
		#endif

		return frame(minWidth: minSize.width, maxWidth: .infinity, minHeight: minSize.height, maxHeight: .infinity)
	}
}

class CustomWindowDelegate: NSObject, NSWindowDelegate {
	override init() {
		super.init()
	}

	func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
		return [.autoHideToolbar, .autoHideMenuBar, .fullScreen]
	}
}

struct HostVirtualMachineView: View {
	enum ExternalModeView: Int, Hashable {
		case none
		case terminal
		case vnc
	}

	enum InternalModeView: Int, Hashable {
		case terminal
		case vz
	}

	@AppStorage("VMLaunchMode") var launchVMExternally = false
	@AppStorage("NoShutdownVMOnClose") var isNoShutdownVMOnClose = false

	@Environment(\.appearsActive) var appearsActive
	@Environment(\.scenePhase) var scenePhase
	@Environment(\.openWindow) private var openWindow
	@Environment(\.dismiss) var dismiss

	@State var document: VirtualMachineDocument

	@State var window: NSWindow? = nil
	@State var displaySettings: Bool = false
	@State var showApplications: Bool = false
	@State var createTemplate: Bool = false
	@State var virtualMachineConfig: VirtualMachineConfig = VirtualMachineConfig()
	@State var displayFontPanel: Bool = false
	@State var terminalColor: Color = .blue
	@State var externalModeView: ExternalModeView
	@State var internalModeView: InternalModeView = .vz
	@State var documentSize: ViewSize
	@State var liveResizeWindow: Bool = false
	@State var needsResize: Bool = false
	@State var launchExternally: Bool = false
	@State var monitoringTask: CPUUsageMonitor
	@State var showsHostCursor: Bool = false

	private let logger = Logger("HostVirtualMachineView")
	private let delegate: CustomWindowDelegate = CustomWindowDelegate()
	private let minSize: CGSize
	private let id: String = UUID().uuidString

	init(document: VirtualMachineDocument) {
		self.document = document
		self.minSize = CGSize(width: 800, height: 600)
		self.launchExternally = document.isLaunchVMExternally
		self.externalModeView = document.externalRunning ? (document.vncURL != nil ? .vnc : .terminal) : .none
		self.documentSize = ViewSize(document.documentSize.cgSize)
		self.monitoringTask = CPUUsageMonitor(document: document)
	}

	var body: some View {
		GeometryReader { geom in
			let view = vmView(geom.size)
				.windowAccessor($window) {
					#if DEBUG
						self.logger.trace("\(self.id) Attaching window accessor: \(String(describing: $0))")
					#endif

					if let window = $0 {
						if self.needsResize {
							let size = self.document.documentSize.cgSize

							DispatchQueue.main.async {
								self.setContentSize(size, animated: true)
							}

						}

						if #unavailable(macOS 15.0) {
							window.delegate = self.delegate
						}
					}
				}
				.frame(size: geom.size)
				.presentedWindowToolbarStyle(.unifiedCompact)
				.onAppear {
					handleAppear()
				}.onDisappear {
					handleDisappear()
				}.onReceive(ConnectionManager.GrandCentralDidTerminateNotification) { notification in
					handleGrandCentralDidTerminateNotification(notification)
				}.onReceive(ConnectionManager.GrandCentralDidStartNotification) { notification in
					handleGrandCentralDidStartNotification(notification)
				}.onReceive(NSWindow.willStartLiveResizeNotification) { notification in
					handleStartLiveResizeNotification(notification)
				}.onReceive(NSWindow.didEndLiveResizeNotification) { notification in
					handleDidResizeNotification(notification)
				}.onReceive(NSWindow.willCloseNotification) { notification in
					handleWillCloseNotification(notification)
				}.onReceive(VirtualMachineDocument.VNCFramebufferSizeChanged) { notification in
					handleVNCFramebufferSizeChangedNotification(notification)
				}.onReceive(VirtualMachineDocument.StartVirtualMachine) { notification in
					handleStartVirtualMachineNotification(notification)
				}.onReceive(VirtualMachineDocument.DeleteVirtualMachine) { notification in
					handleDeleteVirtualMachineNotification(notification)
				}.onChange(of: appearsActive) { _, newValue in
					handleAppStateChangedNotification(newValue)
				}.onChange(of: self.document.externalRunning) { _, newValue in
					handleDocumentExternalRunningChangedNotification(newValue)
				}.onChange(of: self.document.status) { _, newValue in
					handleDocumentStatusChangedNotification(newValue)
				}.onChange(of: self.document.vncStatus) { _, newValue in
					handleVncStatusChangedNotification(newValue)
				}.onChange(of: self.externalModeView) { _, newValue in
					handleExternalModeChangedNotification(newValue)
				}.onChange(of: self.launchVMExternally) { _, newValue in
					self.launchExternally = self.document.isLaunchVMExternally
				}
				.toolbar {
					ToolbarItemGroup(placement: .navigation) {
						GlossyCircle(color: Self.vmStatusColor(document.status))
							.frame(width: 11, height: 11)
							.padding(6)
						powerButton

						Button("Pause", systemImage: "pause") {
							document.suspendFromUI()
						}
						.help("Suspend virtual machine")
						.disabled(document.suspendable == false || document.status == .provisioning || document.agent == .installing)

						Button("Restart", systemImage: "arrow.trianglehead.clockwise") {
							document.restartFromUI()
						}
						.help("Restart virtual machine")
						.disabled(document.status != .running || document.agent == .installing)

						Button("Create template", systemImage: "archivebox") {
							createTemplate = true
						}
						.help("Create template from virtual machine")
						.disabled(document.status.isRunning)

						if document.externalRunning == false && document.hasScreen {
							Spacer()
							Button("Show cursor", systemImage: showsHostCursor ? "pointer.arrow.slash" : "pointer.arrow") {
								showsHostCursor.toggle()
							}
							.keyboardShortcut("c", modifiers: [.control, .option])
							.help("Show/Hide host cursor in VM view (⌃⌥C)")
							.disabled(document.status.isRunning == false)
						}
					}

					if document.status == .running && document.agentReady {
						ToolbarItemGroup(placement: .status) {
							cpuUsageView
						}
						.backgroundVisibility(false)
					}

					ToolbarItemGroup(placement: .primaryAction) {
						if document.virtualMachineConfig.os == .darwin {
							Button("Recovery mode", systemImage: document.recoveryMode ? "cross.case.fill" : "cross.case") {
								document.recoveryMode.toggle()
							}
							.disabled(document.status != .stopped)
							.help("Start the macOS VM in recovery mode")
						}

						if document.url.isFileURL && document.status == .stopped && document.externalRunning == false {
							if launchExternally {
								Button("Run hosted", systemImage: "arrow.down.backward.square") {
									launchExternally.toggle()
									document.launchVMExternally = false
								}
								.help("Run virtual machine inside app")
							} else {
								Button("Run detached", systemImage: "arrow.up.forward.square") {
									launchExternally.toggle()
									document.launchVMExternally = true
								}
								.help("Run virtual machine in a detached process")
							}
						}

						// A container's agent comes with its disk: it can't be installed or updated from here
						if document.virtualMachineConfig.isDirectBoot == false {
							agentButton
						}

						if canLaunchApplications {
							applicationsButton
						}

						if canRecord {
							recordButton

							if document.isRecording {
								recordingControls
							}
						}

						Button("Delete", systemImage: "trash") {
							DispatchQueue.main.async {
								AppState.shared.deleteVirtualMachine(document: self.document)
							}
						}
						.help("Delete virtual machine")
						.tint(.red)
						.disabled(document.status.isRunning || document.status == .paused)

						Button("Settings", systemImage: "gear") {
							displaySettings = true
						}
						.help("Configure virtual machine")
						.disabled(document.status.isStopped == false)
					}
				}.glassedSheet(isPresented: $displaySettings) {
					VirtualMachineSettingsView(document: document).frame(width: 700)
				}.alert("Create template", isPresented: $createTemplate) {
					CreateTemplateView()
				}.onGeometryChange(for: CGRect.self) { proxy in
					proxy.frame(in: .global)
				} action: { newValue in
					if needsResize == false && window != nil {
						self.setDocumentSize(newValue.size)
					}
				}

			if #available(macOS 15.0, *) {
				view.windowToolbarFullScreenVisibility(.onHover)
			}
		}
	}

	static func vmStatusColor(_ status: VirtualMachineDocument.Status) -> Color {
		switch status {
		case .starting, .resuming, .restoring, .restarting: return .orange
		case .running: return .green
		case .stopping: return .yellow
		case .stopped: return .red
		case .paused, .saving, .pausing: return .yellow
		case .error: return .systemGray
		case .provisioning: return Color.blue
		default: return .systemGray3
		}
	}

	/// The icon for the quick power-toggle button (`VirtualMachineDocumentState.toggleAction()`) —
	/// shared by the mosaic tile and the list-mode detail pane.
	static func vmActionIcon(_ status: VirtualMachineDocument.Status) -> String {
		switch status {
		case .starting:
			return "memories"
		case .running:
			return "stop.fill"
		case .stopping:
			return "play.fill"
		case .stopped:
			return "play.fill"
		case .pausing:
			return "arrow.down.circle.badge.pause"
		case .paused:
			return "pause.fill"
		case .error:
			return "exclamationmark.triangle"
		case .resuming, .restoring:
			return "square.and.arrow.up"
		case .saving:
			return "square.and.arrow.down"
		case .provisioning:
			return "wrench.and.screwdriver"
		case .restarting:
			return "arrow.trianglehead.clockwise"
		default:
			return "questionmark.circle.fill"
		}
	}

	@ViewBuilder
	private var powerButton: some View {
		if document.status == .stopping || document.haveRequestStop {
			Button("Force stop", systemImage: "power.circle.fill") {
				document.stopFromUI(force: true)
			}
			.help("Force stop virtual machine")
		} else if document.status == .running || document.status == .starting {
			let option = NSEvent.modifierFlags.contains(.option)

			Button("Stop", systemImage: option ? "power.circle.fill" : "square.fill") {
				document.stopFromUI(force: option)
			}
			.help("Stop virtual machine (hold Option to force stop)")
		} else if document.status == .paused {
			Button("Resume", systemImage: "play.circle") {
				document.resumeFromUI()
			}
			.help("Resume virtual machine")
		} else {
			Button("Start", systemImage: "play.fill") {
				document.startFromUI()
			}
			.help("Start virtual machine")
			.disabled([VirtualMachineDocument.Status.starting, VirtualMachineDocument.Status.stopping, VirtualMachineDocument.Status.provisioning, VirtualMachineDocument.Status.restarting].contains(document.status))
		}
	}

	/// A Linux VM whose windows come to this desktop, once its agent answers: that is what starts the applications.
	private var canLaunchApplications: Bool {
		document.virtualMachineConfig.os == .linux && document.virtualMachineConfig.seamless && document.status == .running && document.agent == .installed
	}

	@ViewBuilder
	private var applicationsButton: some View {
		Button("Applications", systemImage: "square.grid.2x2") {
			showApplications.toggle()
		}
		.help("Start an application of this VM")
		.popover(isPresented: $showApplications, arrowEdge: .bottom) {
			GuestApplicationsView(document: document) {
				showApplications = false
			}
		}
	}

	@ViewBuilder
	private var agentButton: some View {
		let agentCondition = self.document.agentCondition

		Button(action: {
			AppState.shared.isAgentInstalling = true
			self.document.installAgent(updateAgent: agentCondition.needUpdate) { _ in
				AppState.shared.isAgentInstalling = false
			}
		}) {
			if AppState.shared.isAgentInstalling || (self.document.agentMonitoring != nil) {
				ProgressView()
					.scaleEffect(0.7)
					.frame(width: 16, height: 16)
			} else {
				Image(systemName: agentCondition.needUpdate ? "person.2.badge.plus" : "person.badge.plus")
			}
		}
		.help(agentCondition.title)
		.disabled(agentCondition.disabled || self.document.agent == .installing)
	}

	/// Only offer recording when there's an actual live local `VNCVirtualMachineView` to tap — the
	/// same condition `vmView(_:)`'s `document.virtualMachine != nil` branch below is reachable
	/// under, plus `document.status == .running` since (unlike `caked record`, which boots the VM
	/// itself) recording here is layered on top of a VM the user is already driving interactively.
	private var canRecord: Bool {
		document.canRecord && document.status == .running
	}

	@ViewBuilder
	private var recordButton: some View {
		if document.isRecording {
			Button {
				document.stopRecording()
			} label: {
				HStack(spacing: 4) {
					Circle()
						.fill(.red)
						.frame(width: 8, height: 8)
					Image(systemName: "stop.circle")
				}
			}
			.help("Stop recording and save the boot_command template")
		} else {
			Button("Record", systemImage: "record.circle") {
				promptRecordingOutputAndStart()
			}
			.help("Record your actions in this VM as a boot_command template")
		}
	}

	/// The locate-mode/reset/VoiceOver controls, mirroring `caked record`'s own `RecordingControls`
	/// (`Sources/caked/MainApp.swift`) — same icons, help text, and click/Option-click conventions —
	/// shown alongside `recordButton` for the duration of an active recording session.
	@ViewBuilder
	private var recordingControls: some View {
		Button {
			document.toggleRecordingLocateMode()
		} label: {
			Image(systemName: document.isLocateModeActive ? "text.viewfinder" : "viewfinder")
				.foregroundStyle(document.isLocateModeActive ? .blue : .primary)
		}
		.help(
			document.isLocateModeActive
				? "Locate mode is on — clicking recognized text records <locate>/<clickText> instead of a raw coordinate; click to turn off"
				: "Turn on locate mode to highlight recognized text and click it for a resilient <locate>/<clickText> step, instead of a raw coordinate")

		Button {
			document.resetRecording()
		} label: {
			HStack(spacing: 4) {
				Image(systemName: "arrow.counterclockwise")
					.foregroundStyle(.orange)
				Text("Reset")
			}
		}
		.help("Discard recorded steps and start over")
		.disabled(document.hasRecordedActions == false)

		if document.virtualMachineConfig.os == .darwin {
			Button {
				document.toggleRecordingVoiceOver(confirm: NSEvent.modifierFlags.contains(.option))
			} label: {
				Image(systemName: "voiceover")
					.foregroundStyle(document.isVoiceOverActived ? .blue : .primary)
			}
			.help(
				document.isVoiceOverActived
					? "VoiceOver is active"
					: "Turn on VoiceOver (Option-click to confirm)")
		}
	}

	private func promptRecordingOutputAndStart() {
		let panel = NSSavePanel()

		panel.message = String(localized: "Save recorded template")
		panel.prompt = String(localized: "Save")
		panel.nameFieldStringValue = "\(document.name).packerlite.yaml"
		panel.canCreateDirectories = true
		panel.allowsOtherFileTypes = true

		if let yamlType = UTType(filenameExtension: "yaml") {
			panel.allowedContentTypes = [yamlType]
		}

		if let directory = document.location?.rootURL {
			panel.directoryURL = directory
		}

		guard panel.runModal() == .OK, let url = panel.url else {
			return
		}

		document.startRecording(output: url)
	}

	var cpuUsageView: some View {
		CPUUsageView(firstIP: self.document.ipaddresses.first, cpuInfos: $document.cpuInfos, memoryInfos: $document.memoryInfos, cancel: {
			if self.document.url.isFileURL {
				self.monitoringTask.cancel()
			}
		}, start: {
			if self.document.url.isFileURL {
				await monitoringTask.monitorCurrentUsage()
			}
		})
	}

	func setContentSize(_ size: CGSize, animated: Bool) {
		if let window = self.window {
			#if DEBUG
				self.logger.trace("\(self.id) Resize window: \(size)")
			#endif

			self.needsResize = false

			// With a VNC view, the window is sized so that the view is exactly the framebuffer: the same size is then
			// asked back to the server, and nothing changes any more. Not animated, an animation is a series of sizes.
			if let vncView = self.document.vncView, vncView.window === window {
				window.fitContent(of: vncView, to: size, animated: false)

				return
			}

			let titleBarHeight: CGFloat = window.frame.height - window.contentLayoutRect.height
			var frame = window.frame

			frame = window.frameRect(forContentRect: NSMakeRect(frame.origin.x, frame.origin.y, size.width, size.height + titleBarHeight))
			frame.origin.y += window.frame.size.height
			frame.origin.y -= frame.size.height

			if frame != window.frame {
				window.setFrame(frame, display: true, animate: animated)
			}
		}
	}

	func setDocumentSize(_ size: CGSize) {
		self.documentSize.cgSize = size

		if self.liveResizeWindow == false {
			Logger(self).info("onGeometryChange: \(size), window: \(String(describing: window))")

			self.document.setDocumentSize(self.documentSize)
		}
	}

	func isMyWindowKey(_ notification: Notification) -> Bool {
		if let window = notification.object as? NSWindow, window.windowNumber == self.window?.windowNumber {
			return true
		}

		return false
	}

	func handleAppear() {
		NSWindow.allowsAutomaticWindowTabbing = false
		AppState.shared.currentDocument = self.document
		document.enterView()

		if let window = self.window {
			self.document.setScreenSize(.init(window.contentLayoutRect.size))
		} else {
			self.needsResize = true
		}
	}

	func handleDisappear() {
		self.monitoringTask.cancel()

		if AppState.shared.currentDocument == self.document {
			AppState.shared.currentDocument = nil
		}
	}

	func handleGrandCentralDidStartNotification(_ notification: Notification) {
		guard let connectionManager = notification.object as? ConnectionManager, connectionManager == self.document.connectionManager else {
			return
		}

		self.document.grandCentralDidStart()
	}

	func handleGrandCentralDidTerminateNotification(_ notification: Notification) {
		guard let connectionManager = notification.object as? ConnectionManager, connectionManager == self.document.connectionManager else {
			return
		}

		Task { @MainActor in
			self.document.grandCentralDidStop()
			self.dismiss()
		}
	}

	func handleStartLiveResizeNotification(_ notification: Notification) {
		if isMyWindowKey(notification) {
			#if TRACE
				self.logger.debug("handleStartLiveResizeNotification: \(notification)")
			#endif

			self.liveResizeWindow = true
		}
	}

	func handleDidResizeNotification(_ notification: Notification) {
		if isMyWindowKey(notification) {
			#if TRACE
				self.logger.debug("handleDidResizeNotification: \(notification)")
			#endif

			if self.liveResizeWindow {
				self.liveResizeWindow = false

				self.document.setScreenSize(self.documentSize)
			}
		}
	}

	func handleWillCloseNotification(_ notification: Notification) {
		if isMyWindowKey(notification) {
			document.leaveView()

			guard self.document.externalRunning == false else {
				self.document.disconnect()
				return
			}

			if self.isNoShutdownVMOnClose == false {
				if document.status == .running {
					document.stopFromUI(force: false) { _ in
						DispatchQueue.main.async {
							self.document.close()
						}
					}
				} else {
					DispatchQueue.main.async {
						self.document.close()
					}
				}
			}
		}
	}

	func isNotificationConcerned(_ notification: Notification) -> Bool {
		guard let userInfos = notification.userInfo else {
			return false
		}

		guard let document = userInfos["document"] as? URL else {
			return false
		}

		guard document == self.document.url else {
			return false
		}

		return true
	}

	func handleVNCFramebufferSizeChangedNotification(_ notification: Notification) {
		guard self.isNotificationConcerned(notification) else {
			return
		}

		if let size = notification.object as? CGSize {
			#if DEBUG
				self.logger.debug("\(self.id) VNCFramebufferSizeChanged: \(size) \(String(describing: window))")
			#endif

			if let window = self.window {
				if window.styleMask.contains(NSWindow.StyleMask.fullScreen) == false {
					DispatchQueue.main.async {
						self.setContentSize(size, animated: true)
					}
				}
			}
		}
	}

	func handleStartVirtualMachineNotification(_ notification: Notification) {
		guard self.isNotificationConcerned(notification) else {
			return
		}

		if document.status != .running {
			document.startFromUI()
		}
	}

	func handleDeleteVirtualMachineNotification(_ notification: Notification) {
		guard self.isNotificationConcerned(notification) else {
			return
		}

		if AppState.shared.currentDocument == self.document {
			AppState.shared.currentDocument = nil
		}

		if document.status == .running {
			document.stopFromUI(force: false)
		}

		dismiss()
	}

	func handleAppStateChangedNotification(_ newValue: Bool) {
		if newValue {
			AppState.shared.currentDocument = self.document
		} else if AppState.shared.currentDocument == self.document {
			AppState.shared.currentDocument = nil
		}
	}

	func handleDocumentExternalRunningChangedNotification(_ newValue: Bool) {
		if newValue {
			self.externalModeView = document.vncURL != nil ? .vnc : .terminal
		} else {
			self.externalModeView = .none
		}
	}

	func handleDocumentStatusChangedNotification(_ newValue: VirtualMachineDocument.Status) {
		if newValue == .deleted {
			self.dismiss()
		} else if newValue.isStopped {
			self.internalModeView = .vz
			self.externalModeView = document.externalRunning ? (document.vncURL != nil ? .vnc : .terminal) : .none
		}
	}

	func handleVncStatusChangedNotification(_ newValue: VirtualMachineDocument.VncStatus) {
		if newValue == .ready && document.agentReady == false {
			self.externalModeView = .vnc
		}

		#if DEBUG
			if let connection = self.document.connection, let framebuffer = connection.framebuffer {
				self.logger.debug("VNC status changed: \(newValue), framebuffer size: \(framebuffer.size)")
			}
		#endif
	}

	func handleExternalModeChangedNotification(_ newValue: ExternalModeView) {
		if newValue == .vnc && self.document.externalRunning {
			self.document.tryVNCConnect()
		}
	}

	@ViewBuilder public func tryIt(
		@ViewBuilder try success: () throws -> some View,
		@ViewBuilder catch failure: (any Error) -> some View
	) -> some View {
		switch Result(catching: success) {
		case .success(let success): success
		case .failure(let error): failure(error)
		}
	}

	@ViewBuilder
	func terminalView(_ size: CGSize) -> some View {
		if let interactiveShell = document.interactiveShell, document.agentReady {
			ExternalVirtualMachineView(interactiveShell: interactiveShell, size: size)
				.addModifiers(placement: .secondaryAction)
				.frame(size: size)
				// A replacement shell has its own terminal view, which must replace the one on screen
				.id(ObjectIdentifier(interactiveShell))
		} else if self.document.agent == .installed {
			LabelView("Waiting for agent to be ready...", size: size)
		} else if self.document.agent == .installing {
			LabelView("Installing agent...", size: size)
		} else {
			LabelView("Agent not installed. Please install the agent first.", size: size)
		}
	}

	@ViewBuilder
	func vncView(_ size: CGSize) -> some View {
		switch self.document.vncStatus {
		case .connecting:
			LabelView("Connecting to VNC", size: size, progress: true)
		case .disconnected:
			LabelView("VNC not connected", size: size)
		case .connected:
			LabelView("VNC connected", size: size)
		case .disconnecting:
			LabelView("VNC disconnecting", size: size)
		case .ready:
			VNCView(document: self.document)
				.frame(size: size)
				.disabled(self.document.status == .provisioning)
		}
	}

	@ViewBuilder
	func externalView(_ size: CGSize) -> some View {
		if self.document.vncURL == nil || self.externalModeView == .terminal {
			self.terminalView(size)
		} else {
			self.vncView(size)
		}
	}

	@ViewBuilder
	func internalView(_ size: CGSize) -> some View {
		if self.internalModeView == .terminal {
			self.terminalView(size)
		} else {
			InternalVirtualMachineView(document: document, showsHostCursor: self.showsHostCursor)
				.frame(size: size)
		}
	}

	@ViewBuilder
	func vmView(_ size: CGSize) -> some View {
		if self.document.hasScreen == false {
			// A container: the agent's shell is all there is to see
			if self.document.status == .running {
				terminalView(size)
					.frame(size: size)
			} else {
				LabelView(self.vmStatus(), progress: self.document.status == .starting || self.document.status == .restarting)
			}
		} else if self.document.status != .running {
			if (self.document.status == .starting || self.document.status == .provisioning || self.document.status == .restarting) && self.document.externalRunning && self.document.vncURL != nil {
				vncView(size)
					.frame(size: size)
			} else if self.document.status == .restarting && self.document.externalRunning == false && self.document.virtualMachine != nil {
				// An embedded VM keeps its own view while it restarts
				InternalVirtualMachineView(document: document, showsHostCursor: self.showsHostCursor)
					.frame(size: size)
			} else {
				LabelView(self.vmStatus(), progress: self.document.status == .starting || self.document.status == .restarting)
			}
		} else if self.document.externalRunning {
			if self.document.vncURL != nil {
				externalView(size)
					.frame(size: size)
					.toolbar {
						ToolbarItem(placement: .secondaryAction) {
							Picker("Mode", selection: $externalModeView) {
								if self.document.agentReady {
									Image(systemName: "apple.terminal").tag(ExternalModeView.terminal)
								}
								Image(systemName: "play.display").tag(ExternalModeView.vnc)
							}.pickerStyle(.segmented).labelsHidden()
						}
					}
			} else {
				externalView(size)
					.frame(size: size)
			}
		} else if self.document.isLaunchVMExternally {
			LabelView(self.vmStatus(), progress: self.document.status == .starting)
		} else if document.virtualMachine != nil {
			if self.document.agentReady {
				internalView(size)
					.frame(size: size)
					.toolbar {
						ToolbarItem(placement: .secondaryAction) {
							Picker("Mode", selection: $internalModeView) {
								Image(systemName: "apple.terminal").tag(InternalModeView.terminal)
								Image(systemName: "play.display").tag(InternalModeView.vz)
							}.pickerStyle(.segmented).labelsHidden()
						}
					}
			} else {
				InternalVirtualMachineView(document: document, showsHostCursor: self.showsHostCursor)
					.frame(size: size)
			}
		} else {
			LabelView("Virtual machine not loaded", size: size)
		}
	}

	func vmStatus() -> LocalizedStringKey {
		switch self.document.status {
		case .running:
			return "VM is running"
		case .paused:
			return "VM is paused"
		case .stopped:
			return "VM is stopped"
		case .saving:
			return "VM is saving"
		case .none:
			return "VM is undefined"
		case .error:
			return "VM on error"
		case .starting:
			return "VM is starting"
		case .pausing:
			return "VM is pausing"
		case .resuming:
			return "VM is resuming"
		case .stopping:
			return "VM is stopping"
		case .restoring:
			return "VM is restoring"
		case .provisioning:
			return "VM is provisioning"
		case .deleted:
			return "VM is deleted"
		case .restarting:
			return "VM is restarting"
		}
	}

	func promptToSave() {

	}
}

#Preview {
	HostVirtualMachineView(document: try! VirtualMachineDocument.anyVirtualMachineDocument())
}

