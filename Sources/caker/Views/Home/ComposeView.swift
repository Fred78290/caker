//
//  ComposeView.swift
//  Caker
//
//  Created by Frederic BOLTZ on 27/09/2026.
//

import CakedLib
import GRPCLib
import SwiftUI

/// What the `compose up` running for each project is doing. Shared, so that a project started from the menu bar
/// or the detail pane also shows it in the list.
@MainActor
@Observable
final class ComposeUpProgressStore {
	static let shared = ComposeUpProgressStore()

	/// A project of one service: another one can have a project of the same name.
	struct Key: Hashable {
		let service: String
		let project: String
	}

	/// `project` on the service the app is connected to now. An `up` keeps the key it started with.
	func key(_ project: String) -> Key {
		let connection = AppState.shared.connectionManager

		return Key(service: "\(connection.connectionMode) \(connection.serviceURL?.absoluteString ?? "")", project: project)
	}

	struct State: Equatable {
		var step = String(localized: "Starting compose project…")
		var detail = ""
		var fraction: Double? = nil
		var cancelling = false
	}

	private(set) var states: [Key: State] = [:]
	@ObservationIgnored private var ups: [Key: Task<ComposeReplyUp, Error>] = [:]

	/// Runs the `up` of `name` in a task that `cancel` can stop.
	func run(_ name: Key, _ up: @escaping () async throws -> ComposeReplyUp) async throws -> ComposeReplyUp {
		let task = Task { try await up() }

		self.ups[name] = task

		defer {
			self.ups[name] = nil
		}

		return try await task.value
	}

	/// Asks the running `up` of `name` to stop and undo what it did: it then ends with its own reply.
	func cancel(_ name: Key) {
		guard var state = self.states[name], state.cancelling == false, let task = self.ups[name] else {
			return
		}

		state.cancelling = true
		state.step = String(localized: "Cancelling compose up…")
		state.detail = ""
		state.fraction = nil
		self.states[name] = state

		task.cancel()
	}

	/// Marks `name` as coming up. Returns what to give `ComposeHandler.up`, nil when an `up` of the project
	/// is already followed.
	func begin(_ name: Key) -> ComposeHandler.ProgressCallback? {
		guard self.states[name] == nil else {
			return nil
		}

		self.states[name] = State()

		// The main queue, not a `Task`: updates must stay in order, and before `end`.
		return { progress in
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					self.report(progress, for: name)
				}
			}
		}
	}

	func end(_ name: Key) {
		self.states[name] = nil
	}

	private func report(_ progress: ComposeProgress, for name: Key) {
		guard var state = self.states[name] else {
			return
		}

		switch progress {
		case .step(let message):
			state = State(step: message, cancelling: state.cancelling)
		case .substep(let message):
			state.detail = message
			state.fraction = nil
		case .fraction(let fraction):
			state.fraction = fraction
		}

		self.states[name] = state
	}
}

/// The current step of a `compose up`, with its progress bar.
struct ComposeProgressView: View {
	let state: ComposeUpProgressStore.State
	/// Shows a Cancel button. Nil where the view already has one.
	var cancel: (() -> Void)? = nil

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 6) {
				Text(self.state.step)
					.font(.system(size: 11, weight: .medium))

				if let fraction = self.state.fraction {
					Text(fraction, format: .percent.precision(.fractionLength(0)))
						.font(.system(size: 11, design: .monospaced))
						.foregroundStyle(.secondary)
				}

				if let cancel {
					Spacer()

					Button("Cancel", action: cancel)
						.withButtonStyle(.bordered)
						.controlSize(.small)
						.disabled(self.state.cancelling)
						.help(String(localized: "Stop this compose up and delete the VMs it created"))
				}
			}
			.lineLimit(1)

			if let fraction = self.state.fraction {
				ProgressView(value: fraction)
			} else {
				ProgressView()
					.progressViewStyle(.linear)
			}

			if self.state.detail.isEmpty == false {
				Text(self.state.detail)
					.font(.system(size: 10))
					.foregroundStyle(.secondary)
					.lineLimit(1)
					.truncationMode(.middle)
			}
		}
	}
}

/// Lists registered compose projects and lets the user add/start/stop/delete them — the `HomeView`
/// sidebar category for `caker`'s Compose subsystem (`Sources/cakedlib/ComposeFile.swift`/
/// `Sources/cakedlib/Handlers/ComposeHandler.swift`).
///
/// Modeled on `TasksView.swift` (there's no push-notification mechanism for compose state changes
/// any more than there is for tasks, so this polls on its own while visible) and PR #123's
/// `ImageCacheView.swift` (selection-driven inline row actions, `NSGlassEffectAlert` confirmation
/// for destructive actions, a `static confirmAndDelete` the toolbar's Delete button reuses).
struct ComposeView: View {
	private static let pollInterval: Duration = .seconds(3)

	@Bindable var navigationModel: NavigationModel

	@State private var projects: [ComposeReplyList.ComposeInfo] = []
	@State private var loadError: String? = nil
	@State private var editorTarget: EditorTarget? = nil
	@State private var libraryPresented: Bool = false
	/// Projects with a start/stop/delete in flight: their row buttons are disabled until it is done and the
	/// list has been reloaded, so a second action can't be started on top of the first.
	@State private var busyProjects: [String: ComposeAction] = [:]

	enum ComposeAction: Identifiable, Equatable {
		case start
		case stop
		case delete
		case none

		init(_ from: ComposeReplyList.ComposeInfo.PrimaryAction) {
			switch from {
			case .start: self = .start
			case .stop: self = .stop
			}
		}

		var id: String {
			switch self {
			case .start: return "start"
			case .stop: return "stop"
			case .delete: return "delete"
			case .none: return "none"
			}
		}
	}

	enum EditorTarget: Identifiable {
		case new
		case edit(ComposeReplyList.ComposeInfo)
		case template(ComposeLibraryTemplate)

		var id: String {
			switch self {
			case .new: return "new"
			case .edit(let project): return project.name
			case .template(let template): return "template-\(template.id)"
			}
		}
	}

	var body: some View {
		GeometryReader { geom in
			if self.projects.isEmpty {
				VStack(alignment: .center) {
					if let loadError {
						ContentUnavailableView("Unable to load compose projects", systemImage: "exclamationmark.triangle", description: Text(loadError))
					} else {
						ContentUnavailableView {
							Label("List empty", systemImage: "tray")
						} actions: {
							Button("Browse the template library") {
								self.libraryPresented = true
							}
						}
					}
				}.frame(width: geom.size.width)
			} else {
				List(self.projects, id: \.self, selection: self.$navigationModel.selectedComposeProject) { project in
					self.row(project)
				}
				.listStyle(.inset(alternatesRowBackgrounds: true))
				.frame(size: geom.size)
			}
		}
		.task {
			await self.pollLoop()
		}
		.onChange(of: self.navigationModel.composeReloadToken) {
			self.refresh()
		}
		.onChange(of: self.navigationModel.composeLibraryToken) {
			self.libraryPresented = true
		}
		.glassedSheet(isPresented: self.$libraryPresented) {
			ComposeLibraryView { template in
				// The library sheet is dismissed first: two sheets can't be swapped in the same pass.
				DispatchQueue.main.async {
					self.editorTarget = .template(template)
				}
			}
			.colorSchemeForColor()
		}
		.glassedSheet(item: self.$editorTarget) { target in
			let existingProject: ComposeReplyList.ComposeInfo? = {
				switch target {
				case .new, .template: return nil
				case .edit(let project): return project
				}
			}()
			let template: ComposeLibraryTemplate? = {
				if case .template(let template) = target {
					return template
				}

				return nil
			}()

			ComposeEditorView(
				client: AppState.shared.connectionManager.serviceClient,
				runMode: AppState.shared.connectionManager.connectionMode.runMode,
				existingProject: existingProject,
				initialText: template?.compose,
				templateName: template?.name
			) {
				self.navigationModel.composeReloadToken += 1
			}
			.colorSchemeForColor()
		}
	}

	func newProject() {
		self.editorTarget = .new
	}

	@ViewBuilder
	private func row(_ project: ComposeReplyList.ComposeInfo) -> some View {
		let action = self.busyProjects[project.name] ?? .none
		let upKey = ComposeUpProgressStore.shared.key(project.name)
		let progress = ComposeUpProgressStore.shared.states[upKey]
		let busy = action != .none || progress != nil

		HStack(spacing: 12) {
			ZStack {
				RoundedRectangle(cornerRadius: 9)
					.fill(Color.pink.gradient)
					.frame(width: 38, height: 38)
				Image(systemName: "square.stack.3d.up")
					.resizable()
					.aspectRatio(contentMode: .fit)
					.foregroundStyle(.white)
					.frame(width: 20, height: 20)
			}

			VStack(alignment: .leading, spacing: 2) {
				Text(project.name)
					.font(.system(size: 13, weight: .semibold))

				HStack(spacing: 6) {
					GlossyCircle(color: project.runningServiceCount > 0 ? .green : .gray)
						.frame(width: 8, height: 8)
					Text(project.statusSummary)
				}
				.font(.system(size: 11))
				.foregroundStyle(.secondary)

				if let progress {
					ComposeProgressView(state: progress) {
						ComposeUpProgressStore.shared.cancel(upKey)
					}
				}
			}

			Spacer()

			if project == self.navigationModel.selectedComposeProject {
				Button {
					self.editorTarget = .edit(project)
				} label: {
					self.actionIcon("pencil", color: .gray)
				}
				.withButtonStyle(.borderless)
				.controlSize(.small)
				.disabled(busy)
				.help(String(localized: "Edit this compose project"))

				Button {
					self.togglePrimaryAction(project)
				} label: {
					self.actionIcon(
						project.primaryAction == .start ? "play.fill" : "stop.fill",
						color: project.primaryAction == .start ? .green : .orange,
						running: action == .start || action == .stop || progress != nil
					)
				}
				.withButtonStyle(.borderless)
				.controlSize(.small)
				.disabled(busy)
				.help(
					project.primaryAction == .start
						? String(localized: "Start this project's services")
						: String(localized: "Stop this project's services"))

				Button {
					self.delete(project)
				} label: {
					self.actionIcon("trash", color: .red, running: action == .delete)
				}
				.withButtonStyle(.borderless)
				.controlSize(.small)
				.disabled(busy)
				.help(String(localized: "Delete this compose project"))
			}
		}
		.padding(.vertical, 4)
		.contentShape(Rectangle())
		// The row is keyed by name only (`ComposeInfo` is `Hashable` on `name`), so without this SwiftUI
		// keeps the old row when a poll or an action changes the services' state, and the counter stays stale.
		.id("\(project.name)#\(project.runningServiceCount)/\(project.totalServiceCount)#\(busy)")
		.contextMenu {
			Button("Edit…") {
				self.editorTarget = .edit(project)
			}
			.disabled(busy)

			Button(project.primaryAction == .start ? "Start" : "Stop") {
				self.togglePrimaryAction(project)
			}
			.disabled(busy)

			Divider()

			Button("Delete…") {
				self.delete(project)
			}
			.disabled(busy)
		}
	}

	private func actionIcon(_ systemImage: String, color: Color, running: Bool = false) -> some View {
		ZStack {
			RoundedRectangle(cornerRadius: 9)
				.fill(color.gradient)
				.frame(width: 30, height: 30)
			if running {
				ProgressView().frame(height: 10).scaleEffect(0.5)
			} else {
				Image(systemName: systemImage)
					.resizable()
					.aspectRatio(contentMode: .fit)
					.foregroundStyle(.white)
					.frame(width: 14, height: 14)
			}
		}
	}

	/// Marks `project` busy (or not). The `DispatchQueue.main.async` hop keeps it safe to call from any thread.
	private func setBusy(_ project: ComposeReplyList.ComposeInfo, action: ComposeAction) {
		let name = project.name

		DispatchQueue.main.async {
			if action != .none {
				self.busyProjects[name] = action
			} else {
				self.busyProjects.removeValue(forKey: name)
			}
		}
	}

	private func togglePrimaryAction(_ project: ComposeReplyList.ComposeInfo) {
		self.setBusy(project, action: .init(project.primaryAction))

		switch project.primaryAction {
		case .start:
			Self.start(project) {
				self.refresh {
					self.setBusy(project, action: .none)
				}
			} onCancel: {
				self.setBusy(project, action: .none)
			}
		case .stop:
			Self.confirmAndStop(project) {
				self.refresh {
					self.setBusy(project, action: .none)
				}
			} onCancel: {
				self.setBusy(project, action: .none)
			}
		}
	}

	private func delete(_ project: ComposeReplyList.ComposeInfo) {
		self.setBusy(project, action: .delete)

		Self.confirmAndDelete(project) {
			if self.navigationModel.selectedComposeProject?.name == project.name {
				self.navigationModel.selectedComposeProject = nil
			}

			self.refresh {
				self.setBusy(project, action: .none)
			}
		} onCancel: {
			self.setBusy(project, action: .none)
		}
	}

	/// Reconstructs a startable `ComposeFile` from what the registry knows (see
	/// `ComposeReplyList.ComposeInfo.reconstructedComposeFile()`) and calls `compose up` — not
	/// destructive, so no confirmation, unlike stop/delete. The reconstruction is names and images
	/// only, so it must never replace the project's stored definition (`replaceDefinition: false`).
	static func start(_ project: ComposeReplyList.ComposeInfo, onDone: @escaping () -> Void, onCancel: (() -> Void)? = nil) {
		let client = AppState.shared.connectionManager.serviceClient
		let runMode = AppState.shared.connectionManager.connectionMode.runMode
		let upKey = ComposeUpProgressStore.shared.key(project.name)

		Task { @MainActor in
			// Already coming up: a second `up` would race the first one.
			guard let progress = ComposeUpProgressStore.shared.begin(upKey) else {
				onCancel?()
				return
			}

			defer {
				ComposeUpProgressStore.shared.end(upKey)
			}

			do {
				let reply = try await ComposeUpProgressStore.shared.run(upKey) {
					try await ComposeHandler.up(client: client, name: project.name, runMode: runMode, progress: progress)
				}
				let cancelled = ComposeUpProgressStore.shared.states[upKey]?.cancelling == true

				await MainActor.run {
					if reply.success {
						onDone()
					} else {
						onCancel?()
						alertError(cancelled ? String(localized: "Compose up cancelled") : String(localized: "Failed to start compose project"), reply.reason)
					}
				}
			} catch {
				await MainActor.run {
					onCancel?()
					alertError(error)
				}
			}
		}
	}

	/// Asks for confirmation, then stops every service in `project`. `onDone` runs on the main
	/// thread after a successful stop.
	static func confirmAndStop(_ project: ComposeReplyList.ComposeInfo, onDone: @escaping () -> Void, onCancel: (() -> Void)? = nil) {
		DispatchQueue.main.async {
			let alert = NSGlassEffectAlert()

			alert.messageText = String(localized: "Stop compose project")
			alert.informativeText = String(format: String(localized: "Are you sure you want to stop every running service in \"%@\"?"), project.name)
			alert.alertStyle = .warning
			alert.addButton(withTitle: String(localized: "Stop"))
			alert.addButton(withTitle: String(localized: "Cancel"))

			guard alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn else {
				onCancel?()
				return
			}

			let client = AppState.shared.connectionManager.serviceClient
			let runMode = AppState.shared.connectionManager.connectionMode.runMode

			DispatchQueue.global(qos: .utility).async {
				do {
					let reply = try ComposeHandler.down(client: client, name: project.name, runMode: runMode)

					DispatchQueue.main.async {
						if reply.success {
							onDone()
						} else {
							onCancel?()
							alertError(String(localized: "Failed to stop compose project"), reply.reason)
						}
					}
				} catch {
					DispatchQueue.main.async {
						onCancel?()
						alertError(error)
					}
				}
			}
		}
	}

	/// Asks for confirmation (naming how many services will be stopped first, if any), then removes
	/// `project` — used by both this view's inline row action and `HomeView`'s toolbar Delete button
	/// for the `.compose` category, matching `ImageCacheView.confirmAndDelete`'s shape.
	static func confirmAndDelete(_ project: ComposeReplyList.ComposeInfo, onDeleted: @escaping () -> Void, onCancel: (() -> Void)? = nil) {
		DispatchQueue.main.async {
			let alert = NSGlassEffectAlert()
			let runningNote =
				project.runningServiceCount > 0
				? String(format: String(localized: " %d of its services are still running and will be stopped first."), project.runningServiceCount)
				: ""

			alert.messageText = String(localized: "Delete compose project")
			alert.informativeText = String(format: String(localized: "Are you sure you want to delete \"%@\"? This action cannot be undone.%@"), project.name, runningNote)
			alert.alertStyle = .critical
			alert.addButton(withTitle: String(localized: "Delete"))
			alert.addButton(withTitle: String(localized: "Cancel"))

			guard alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn else {
				onCancel?()
				return
			}

			let client = AppState.shared.connectionManager.serviceClient
			let runMode = AppState.shared.connectionManager.connectionMode.runMode
			let stopFirst = project.runningServiceCount > 0

			DispatchQueue.global(qos: .utility).async {
				do {
					let reply = try ComposeHandler.rm(client: client, name: project.name, stop: stopFirst, runMode: runMode)

					DispatchQueue.main.async {
						// Deleted or not, some of the project's VMs may be gone: drop their documents.
						Self.forgetDeletedVirtualMachines(of: project)

						if reply.success {
							onDeleted()
						} else {
							onCancel?()
							alertError(String(localized: "Delete failed"), reply.reason)
						}
					}
				} catch {
					DispatchQueue.main.async {
						// `caked` can end without a reply after it deleted VMs
						Self.forgetDeletedVirtualMachines(of: project)
						onCancel?()
						alertError(error)
					}
				}
			}
		}
	}

	/// In `.app` mode the VMs live in this process: `AppState` keeps a `VirtualMachineDocument` per VM and only
	/// learns of a deletion through the directory watcher, which can miss it when `compose rm` removes the
	/// directory right after stopping the VM. Dismiss and forget the documents of the project's VMs whose
	/// directory no longer exists, the way `AppState.deleteVirtualMachine` does for a single VM.
	static func forgetDeletedVirtualMachines(of project: ComposeReplyList.ComposeInfo) {
		guard AppState.shared.connectionManager.connectionMode == .app else {
			return
		}

		for url in Self.deletedVirtualMachines(of: project) {
			guard let document = AppState.shared.findVirtualMachineDocument(url) else {
				continue
			}

			document.setState(.deleted)
			AppState.shared.removeVirtualMachineDocument(document.url)
		}
	}

	/// The project's VMs whose directory no longer exists: a delete can be refused, or fail halfway.
	static func deletedVirtualMachines(of project: ComposeReplyList.ComposeInfo) -> [URL] {
		let storage = StorageLocation(runMode: .app)

		return project.services
			.map { storage.location("compose-\(project.name)-\($0.name)").rootURL }
			.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) == false }
	}

	private func pollLoop() async {
		while !Task.isCancelled {
			self.refresh()

			try? await Task.sleep(for: Self.pollInterval)
		}
	}

	/// Reloads the projects; `completion` runs on the main thread once the list has been updated (or the reload failed).
	private func refresh(completion: (() -> Void)? = nil) {
		let client = AppState.shared.connectionManager.serviceClient
		let runMode = AppState.shared.connectionManager.connectionMode.runMode

		DispatchQueue.global(qos: .utility).async {
			do {
				let reply = try ComposeHandler.list(client: client, runMode: runMode)

				DispatchQueue.main.async {
					guard reply.success else {
						self.loadError = reply.reason
						completion?()
						return
					}

					self.projects = reply.composeFiles.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
					self.loadError = nil

					if let pendingName = self.navigationModel.pendingComposeProjectName {
						// A menu-bar "Open" action requested this project — apply it now that the
						// freshly (re)loaded list actually contains it, then clear the request.
						if let match = self.projects.first(where: { $0.name == pendingName }) {
							self.navigationModel.selectedComposeProject = match
							self.navigationModel.pendingComposeProjectName = nil
						}
					} else if let selected = self.navigationModel.selectedComposeProject {
						self.navigationModel.selectedComposeProject = self.projects.first { $0.name == selected.name }
					}

					completion?()
				}
			} catch {
				DispatchQueue.main.async {
					self.loadError = error.localizedDescription
					completion?()
				}
			}
		}
	}
}

#Preview {
	ComposeView(navigationModel: .init(selectedCategory: .compose))
}
