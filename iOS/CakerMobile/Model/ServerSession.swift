//
//  ServerSession.swift
//  CakerMobile
//
//  The connection to one caked service and what it reports.
//
import CakerMobileKit
import Foundation
import Observation
import Synchronization
import UIKit

enum VirtualMachineAction: String, CaseIterable, Identifiable {
	case start
	case stop
	case forceStop
	case suspend
	case restart
	case delete

	var id: String { rawValue }

	var title: String {
		switch self {
		case .start:
			return String(localized: "Start")
		case .stop:
			return String(localized: "Stop")
		case .forceStop:
			return String(localized: "Force stop")
		case .suspend:
			return String(localized: "Suspend")
		case .restart:
			return String(localized: "Restart")
		case .delete:
			return String(localized: "Delete")
		}
	}

	var systemImage: String {
		switch self {
		case .start:
			return "play.fill"
		case .stop:
			return "stop.fill"
		case .forceStop:
			return "bolt.fill"
		case .suspend:
			return "pause.fill"
		case .restart:
			return "arrow.clockwise"
		case .delete:
			return "trash"
		}
	}

	var isDestructive: Bool {
		self == .delete || self == .forceStop
	}

	func isAvailable(for state: VirtualMachineState) -> Bool {
		switch self {
		case .start:
			return state.canStart
		case .stop, .forceStop:
			return state.canStop
		case .suspend:
			return state.canSuspend
		case .restart:
			return state == .running
		case .delete:
			return true
		}
	}
}

@MainActor
@Observable
final class ServerSession {
	enum ConnectionState: Equatable {
		case disconnected
		case connecting
		case connected
		case failed(String)
	}

	let profile: ServerProfile
	private let secrets: ServerSecrets
	private var connection: CakedConnection?
	private var eventsTask: Task<Void, Never>?
	private var paused = false
	private let isRefreshing: Mutex<Bool> = .init(false)

	private(set) var state: ConnectionState = .disconnected
	private(set) var virtualMachines: [VirtualMachineSummary] = []
	private(set) var screenshots: [String: UIImage] = [:]
	/// Why the last VNC snapshot of a VM gave no picture (cleared by the next picture).
	private(set) var screenshotFailures: [String: String] = [:]
	/// VMs whose screen is being fetched over VNC.
	private(set) var capturing: Set<String> = []
	@ObservationIgnored
	private var missingScreenshotsTask: Task<Void, Never>?
	private(set) var usage: [String: VirtualMachineUsage] = [:]
	/// VMs with an action in progress.
	private(set) var busy: Set<String> = []
	/// VMs whose agent is being installed or updated; they are in `busy` too.
	private(set) var updatingAgent: Set<String> = []
	/// Whether the live stream is up (screenshots and states are current).
	private(set) var isLive = false
	private(set) var hasLoaded = false
	/// The service's limits (name lengths, where it can create sockets), read once per connection; nil from a caked that predates them.
	private(set) var capabilities: ServerCapabilities?
	var lastError: String?

	init(profile: ServerProfile, secrets: ServerSecrets) {
		self.profile = profile
		self.secrets = secrets
	}

	func virtualMachine(named name: String) -> VirtualMachineSummary? {
		virtualMachines.first { $0.name == name }
	}

	// MARK: - Connection

	func connect() {
		disconnect()

		do {
			connection = try CakedConnection(profile: profile, secrets: secrets)
		} catch {
			state = .failed(error.localizedDescription)
			return
		}

		state = .connecting
		paused = false

		startEvents()
	}

	func disconnect() {
		eventsTask?.cancel()
		eventsTask = nil
		missingScreenshotsTask?.cancel()
		missingScreenshotsTask = nil
		isLive = false

		if let connection {
			Task {
				await connection.close()
			}
		}

		connection = nil
		state = .disconnected
	}

	func pause() {
		paused = true
		eventsTask?.cancel()
		eventsTask = nil
		isLive = false
	}

	func resume() {
		guard paused else {
			return
		}

		paused = false

		if connection == nil {
			connect()
		} else {
			startEvents()
		}
	}

	/// Replaces a connection gRPC gave up on (see `CakedConnection.isShutDown`); every later call would fail with it.
	private func renewConnectionIfShutDown() {
		guard let current = connection, current.isShutDown, let renewed = try? CakedConnection(profile: profile, secrets: secrets) else {
			return
		}

		connection = renewed
	}

	/// Follows the service's live stream, reconnecting after a failure (every 5 seconds) until cancelled.
	private func startEvents() {
		eventsTask?.cancel()

		guard connection != nil else {
			return
		}

		eventsTask = Task { [weak self] in
			while Task.isCancelled == false {
				self?.renewConnectionIfShutDown()

				guard let connection = self?.connection else {
					break
				}

				await self?.refresh()

				do {
					self?.isLive = true

					for try await event in connection.events() {
						self?.apply(event)
					}
				} catch is CancellationError {
					break
				} catch {
					// Dropped: tried again below.
				}

				self?.isLive = false

				if Task.isCancelled {
					break
				}

				try? await Task.sleep(for: .seconds(5))

				if Task.isCancelled {
					break
				}
			}
		}
	}

	private func apply(_ event: VirtualMachineEvent) {
		switch event {
		case .state(let name, let newState):
			if let index = virtualMachines.firstIndex(where: { $0.name == name }) {
				virtualMachines[index].state = newState

				if newState.isRunning == false {
					usage[name] = nil
				}
			} else {
				Task { await refresh() }
			}

		case .created:
			Task { await refresh() }

		case .deleted(let name):
			virtualMachines.removeAll { $0.name == name }
			screenshots[name] = nil
			usage[name] = nil

		case .screenshot(let name, let data):
			if let image = UIImage(data: data) {
				screenshots[name] = image
			}

		case .usage(let name, let value):
			usage[name] = value

		case .failure(let name, let reason):
			lastError = "\(name): \(reason)"

		case .other:
			break
		}
	}

	// MARK: - Calls

	func refresh() async {
		guard let connection else {
			return
		}

		// Prevents concurrent refreshes from racing and overwriting each other.
		guard
			isRefreshing.withLock({
				if $0 == false {
					$0 = true
					return true
				}

				return false
			})
		else {
			return
		}

		defer {
			isRefreshing.withLock {
				$0 = false
			}
		}

		print("Refreshing \(profile.name)")

		do {
			let list = try await connection.listVirtualMachines()

			virtualMachines = list
			state = .connected
			hasLoaded = true

			if capabilities == nil {
				capabilities = (try? await connection.capabilities())?.capabilities
			}

			let names = Set(list.map(\.name))

			screenshots = screenshots.filter { names.contains($0.key) }
			usage = usage.filter { names.contains($0.key) }
			fetchMissingScreenshots()
		} catch {
			state = .failed(connection.describe(error))
		}
	}

	func details(of name: String) async throws -> VirtualMachineDetails {
		guard let connection else {
			throw CakedClientError.failed(String(localized: "Not connected"))
		}

		return try await connection.details(name: name)
	}

	func networks() async throws -> [NetworkSummary] {
		guard let connection else {
			throw CakedClientError.failed(String(localized: "Not connected"))
		}

		return try await connection.networks()
	}

	func tasks() async throws -> [TaskSummary] {
		guard let connection else {
			throw CakedClientError.failed(String(localized: "Not connected"))
		}

		return try await connection.tasks()
	}

	func cancelTask(_ id: String) async throws {
		guard let connection else {
			throw CakedClientError.failed(String(localized: "Not connected"))
		}

		try await connection.cancelTask(id: id)
	}

	// MARK: - Compose, networks, image cache, catalog

	private(set) var composeProjects: [ComposeProject] = []
	private(set) var networkList: [NetworkSummary] = []
	private(set) var cachedImages: [CachedImage] = []
	private(set) var catalog: [CatalogImage] = []

	/// Runs a call on the connection; a gRPC failure becomes a readable `CakedClientError`.
	func call<T>(_ body: (CakedConnection) async throws -> T) async throws -> T {
		guard let connection else {
			throw CakedClientError.failed(String(localized: "Not connected"))
		}

		do {
			return try await body(connection)
		} catch let error as CakedClientError {
			throw error
		} catch {
			throw CakedClientError.failed(connection.describe(error))
		}
	}

	func reloadComposeProjects() async throws {
		composeProjects = try await call { try await $0.composeProjects() }
	}

	/// A `compose up` this app is running.
	struct ComposeUpState: Equatable {
		var step: String
		var detail = ""
		var fraction: Double?
		var cancelling = false
	}

	/// By project name, so that the list, the project's page and the editor all follow the same one.
	private(set) var composeUps: [String: ComposeUpState] = [:]
	@ObservationIgnored private var composeUpTasks: [String: Task<Void, Error>] = [:]
	/// The projects whose last `up` the user cancelled.
	@ObservationIgnored private(set) var cancelledComposeUps: Set<String> = []

	/// `compose up` of `name`, from `definition` or from the registered one. `cancelComposeUp` stops it.
	func startComposeProject(_ name: String, definition: String? = nil) async throws {
		guard composeUpTasks[name] == nil else {
			throw CakedClientError.failed(String(localized: "\(name) is already starting"))
		}

		// The main queue, not a `Task`: updates must stay in order
		let progress: @Sendable (ComposeUpEvent) -> Void = { event in
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					self.report(event, for: name)
				}
			}
		}

		let task = Task {
			try await self.call { connection in
				if let definition {
					try await connection.composeUp(definition: definition, progress: progress)
				} else {
					try await connection.composeUp(name: name, progress: progress)
				}
			}
		}

		cancelledComposeUps.remove(name)
		composeUps[name] = ComposeUpState(step: String(localized: "Starting \(name)…"))
		composeUpTasks[name] = task

		defer {
			composeUps[name] = nil
			composeUpTasks[name] = nil
		}

		try await task.value
	}

	/// Asks the service to stop the `up` of `name` and to undo what it did: the call then fails with what was undone.
	func cancelComposeUp(_ name: String) {
		guard var state = composeUps[name], state.cancelling == false else {
			return
		}

		state.cancelling = true
		state.step = String(localized: "Cancelling…")
		state.detail = ""
		state.fraction = nil
		composeUps[name] = state
		cancelledComposeUps.insert(name)
		composeUpTasks[name]?.cancel()
	}

	private func report(_ event: ComposeUpEvent, for name: String) {
		guard var state = composeUps[name] else {
			return
		}

		switch event {
		case .step(let step):
			state = ComposeUpState(step: step, cancelling: state.cancelling)
		case .substep(let step):
			state.detail = step
			state.fraction = nil
		case .progress(let fraction):
			state.fraction = fraction
		}

		composeUps[name] = state
	}

	func reloadNetworks() async throws {
		networkList = try await call { try await $0.networks() }
	}

	func reloadCachedImages() async throws {
		cachedImages = try await call { try await $0.cachedImages() }
	}

	/// caked's image catalog, fetched once per connection.
	func loadCatalog() async throws -> [CatalogImage] {
		if catalog.isEmpty {
			catalog = try await call { try await $0.imageCatalog() }
		}

		return catalog
	}

	func vncEndpoint(of name: String) async throws -> VNCEndpoint {
		renewConnectionIfShutDown()

		guard let connection else {
			throw CakedClientError.failed(String(localized: "Not connected"))
		}

		do {
			return try await connection.vncEndpoint(name: name)
		} catch let error as CakedClientError {
			throw error
		} catch {
			throw CakedClientError.failed(connection.describe(error))
		}
	}

	/// Takes a picture of the VM's screen over VNC and keeps it as its screenshot. caked's live stream only sends a
	/// screenshot when the screen changes (and nothing when the app connects), so without this a running VM whose
	/// screen is still has no picture.
	/// Fetches, one VM at a time, the screen of every running VM that has no picture yet, so the list rows and the VM
	/// pages have one without waiting for the page to take it.
	private func fetchMissingScreenshots() {
		guard missingScreenshotsTask == nil else {
			return
		}

		missingScreenshotsTask = Task { [weak self] in
			defer {
				self?.missingScreenshotsTask = nil
			}

			let names = self?.virtualMachines.filter { $0.state.isRunning }.map(\.name) ?? []

			for name in names where Task.isCancelled == false {
				guard let self, self.screenshots[name] == nil else {
					continue
				}

				await self.refreshScreenshot(of: name)
			}
		}
	}

	func refreshScreenshot(of name: String) async {
		guard connection != nil, capturing.contains(name) == false else {
			return
		}

		capturing.insert(name)

		defer {
			capturing.remove(name)
		}

		switch await VNCSession.snapshot(of: name, with: self) {
		case .success(let image):
			screenshots[name] = UIImage(cgImage: image)
			screenshotFailures[name] = nil
		case .failure(let error):
			screenshotFailures[name] = error.localizedDescription
		}
	}

	func vncRelay(for name: String) -> VNCRelay? {
		connection?.vncRelay(name: name)
	}

	func openShell(name: String, rows: Int, cols: Int, startIfStopped: Bool) -> ShellSession? {
		renewConnectionIfShutDown()

		return connection?.openShell(name: name, rows: rows, cols: cols, startIfStopped: startIfStopped)
	}

	/// Asks the service now whether a VM that lost its shell or screen can be reached again.
	func availability(of name: String) async -> ShellAvailability {
		renewConnectionIfShutDown()

		guard let connection else {
			return .unreachable(String(localized: "Not connected"))
		}

		do {
			let list = try await connection.listVirtualMachines()

			return list.contains { $0.name == name && $0.state == .running } ? .ready : .notRunning
		} catch {
			return .unreachable(connection.describe(error))
		}
	}

	/// A message for an error of a call or stream on the current connection.
	func describe(_ error: Error) -> String {
		connection?.describe(error) ?? ErrorText.describe(error)
	}

	/// Installs or updates the agent of a running VM; `true` when it worked.
	func updateAgent(of name: String) async -> Bool {
		guard let connection, busy.contains(name) == false else {
			return false
		}

		busy.insert(name)
		updatingAgent.insert(name)

		defer {
			busy.remove(name)
			updatingAgent.remove(name)
		}

		do {
			try await connection.installAgent(name: name)
		} catch {
			lastError = String(localized: "Updating the agent of \(name): \(connection.describe(error))")
			return false
		}

		return true
	}

	func perform(_ action: VirtualMachineAction, on name: String) async {
		guard let connection, busy.contains(name) == false else {
			return
		}

		busy.insert(name)

		defer {
			busy.remove(name)
		}

		do {
			switch action {
			case .start:
				try await connection.start(name: name)
			case .stop:
				try await connection.stop(name: name)
			case .forceStop:
				try await connection.stop(name: name, force: true)
			case .suspend:
				try await connection.suspend(name: name)
			case .restart:
				try await connection.restart(name: name)
			case .delete:
				try await connection.delete(name: name)
			}
		} catch {
			lastError = "\(action.title) \(name): \(connection.describe(error))"
		}

		// The live stream reports most changes; a list refresh catches the rest (and works without it).
		await refresh()
	}
}
