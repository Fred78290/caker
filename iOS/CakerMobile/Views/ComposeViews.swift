//
//  ComposeViews.swift
//  CakerMobile
//
//  Compose projects: list, start/stop/delete, a YAML editor, and the template library (Caker.app's "Compose").
//
import CakerMobileKit
import SwiftUI

// MARK: - List

struct ComposeListView: View {
	private enum Sheet: Identifiable {
		case library
		case editor(String)

		var id: String {
			switch self {
			case .library:
				return "library"
			case .editor(let text):
				return "editor-\(text.hashValue)"
			}
		}
	}

	let session: ServerSession
	@Binding var selection: String?

	@State private var loading = true
	@State private var error: String?
	@State private var sheet: Sheet?
	@State private var pendingDelete: ComposeProject?
	@State private var busy: Set<String> = []

	var body: some View {
		List(selection: $selection) {
			if let error {
				Text(error)
					.foregroundStyle(.secondary)
			}

			ForEach(session.composeProjects) { project in
				ComposeRow(session: session, project: project, isBusy: busy.contains(project.name))
					.listRow(selecting: project.name, in: $selection)
					.rowSwipeActions(edge: .leading) {
						if session.composeUps[project.name] != nil {
							Button("Cancel Start", systemImage: "xmark") {
								session.cancelComposeUp(project.name)
							}
							.tint(.red)
						} else if project.runningCount > 0 {
							Button("Stop", systemImage: "stop.fill") {
								ComposeActions.run(session, project.name, busy: $busy) { try await $0.composeDown(name: project.name) }
							}
							.tint(.orange)
						} else {
							Button("Start", systemImage: "play.fill") {
								ComposeActions.start(session, project.name)
							}
							.tint(.green)
						}
					}
					.rowSwipeActions(edge: .trailing) {
						Button("Delete", systemImage: "trash", role: .destructive) {
							pendingDelete = project
						}
					}
					.contextMenu {
						if session.composeUps[project.name] != nil {
							Button("Cancel Start", systemImage: "xmark", role: .destructive) {
								session.cancelComposeUp(project.name)
							}
						} else {
							Button("Start", systemImage: "play.fill") {
								ComposeActions.start(session, project.name)
							}
						}

						Button("Stop", systemImage: "stop.fill") {
							ComposeActions.run(session, project.name, busy: $busy) { try await $0.composeDown(name: project.name) }
						}

						if project.definition.isEmpty == false {
							Button("Edit", systemImage: "pencil") {
								sheet = .editor(project.definition)
							}
						}

						Button("Delete", systemImage: "trash", role: .destructive) {
							pendingDelete = project
						}
					}
			}
		}
		.spacedLabels()
		.overlay {
			if loading && session.composeProjects.isEmpty {
				ProgressView()
			} else if session.composeProjects.isEmpty && error == nil {
				ContentUnavailableView {
					Label("No Compose Projects", systemImage: "square.stack.3d.up")
				} description: {
					Text("A compose project is a group of VMs defined by one compose.yml.")
				} actions: {
					Button("Browse the Library") {
						sheet = .library
					}
					.buttonStyle(.borderedProminent)
				}
			}
		}
		.navigationTitle("Compose")
		.toolbar {
			ToolbarItem(placement: .primaryAction) {
				Menu {
					Button("From the Library…", systemImage: "books.vertical") {
						sheet = .library
					}

					Button("New Project…", systemImage: "doc.badge.plus") {
						sheet = .editor(ComposeEditorView.blankProject)
					}
				} label: {
					Label("New Project", systemImage: "plus")
				}
			}
		}
		.refreshable { await load() }
		.task {
			// No push for compose state: poll while visible, like the Mac app.
			while Task.isCancelled == false {
				await load()
				try? await Task.sleep(for: .seconds(5))
			}
		}
		.formSheet(item: $sheet) { sheet in
			Group {
				switch sheet {
				case .library:
					ComposeLibraryView(session: session) { name in
						selection = name
						Task { await load() }
					}
				case .editor(let text):
					ComposeEditorView(session: session, text: text) { name in
						selection = name
						Task { await load() }
					}
				}
			}
			.presentationSizing(.page)
		}
		.confirmationDialog(
			"Delete \(pendingDelete?.name ?? "")?",
			isPresented: Binding(get: { pendingDelete != nil }, set: { if $0 == false { pendingDelete = nil } }),
			titleVisibility: .visible
		) {
			if let project = pendingDelete {
				Button("Delete Project and VMs", role: .destructive) {
					if selection == project.name {
						selection = nil
					}

					ComposeActions.run(session, project.name, busy: $busy) { try await $0.composeDelete(name: project.name) }
				}
			}
		} message: {
			Text("Its VMs are stopped and deleted with their disks. This can't be undone.")
		}
	}

	private func load() async {
		do {
			try await session.reloadComposeProjects()
			error = nil
		} catch {
			// SwiftUI cancels a load when the view goes away or reloads: not a failure to show.
			guard Task.isCancelled == false else {
				return
			}

			self.error = error.localizedDescription
		}

		loading = false
	}
}

private struct ComposeRow: View {
	let session: ServerSession
	let project: ComposeProject
	let isBusy: Bool

	var body: some View {
		HStack(spacing: 10) {
			Circle()
				.fill(project.runningCount > 0 ? Color.green : Color.gray)
				.frame(width: 9, height: 9)

			VStack(alignment: .leading, spacing: 2) {
				Text(project.name)
					.font(.headline)

				Text("\(project.runningCount)/\(project.services.count) running")
					.font(.caption)
					.foregroundStyle(.secondary)

				if let up = session.composeUps[project.name] {
					#if os(tvOS)
					// The row is the button on Apple TV: Cancel is in its menu and on the project's page.
					ComposeUpProgressView(state: up)
					#else
					ComposeUpProgressView(state: up) {
						session.cancelComposeUp(project.name)
					}
					#endif
				}
			}

			Spacer()

			if isBusy {
				ProgressView()
			}
		}
	}
}

/// The current step of a `compose up`, with its progress bar, and Cancel.
private struct ComposeUpProgressView: View {
	let state: ServerSession.ComposeUpState
	var cancel: (() -> Void)?

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack {
				Text(state.step)
					.font(.caption)
					.lineLimit(2)

				if let fraction = state.fraction {
					Text(min(max(fraction, 0), 1), format: .percent.precision(.fractionLength(0)))
						.font(.caption.monospacedDigit())
						.foregroundStyle(.secondary)
				}

				Spacer()

				if let cancel {
					Button("Cancel", role: .destructive, action: cancel)
						.buttonStyle(.bordered)
						.disabled(state.cancelling)
				}
			}

			if let fraction = state.fraction {
				ProgressView(value: min(max(fraction, 0), 1))
			} else {
				IndeterminateProgressBar()
			}

			if state.detail.isEmpty == false {
				Text(state.detail)
					.font(.caption2)
					.foregroundStyle(.secondary)
					.lineLimit(1)
					.truncationMode(.middle)
			}
		}
	}
}

/// A bar with no value, sliding like the Mac's: iOS draws a linear `ProgressView` without a value as an empty, still track.
private struct IndeterminateProgressBar: View {
	private static let period: TimeInterval = 1.4
	/// Share of the track taken by the sliding part.
	private static let segment = 0.35

	var body: some View {
		// Positioned from the date, so a redraw of the row (a new step or detail) doesn't restart the slide
		TimelineView(.animation) { context in
			GeometryReader { geometry in
				let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period

				Capsule()
					.fill(.tint)
					.frame(width: geometry.size.width * Self.segment)
					.offset(x: geometry.size.width * ((1 + Self.segment) * phase - Self.segment))
			}
		}
		.frame(height: 4)
		.background(.quaternary)
		.clipShape(Capsule())
		.accessibilityRepresentation {
			ProgressView()
		}
	}
}

/// Runs a compose call, marking the project busy, then reloads the list. Failures go to the session's alert.
enum ComposeActions {
	/// `up` of a registered project: followed by the session, which can cancel it.
	@MainActor
	static func start(_ session: ServerSession, _ name: String) {
		Task {
			do {
				try await session.startComposeProject(name)
			} catch CakedClientError.cancelled(let reason) {
				// The cancel the user asked for is only worth an alert when it says what it undid, on further lines.
				if reason.contains("\n") {
					session.lastError = "\(name): \(reason)"
				}
			} catch {
				session.lastError = "\(name): \(error.localizedDescription)"
			}

			try? await session.reloadComposeProjects()
		}
	}

	@MainActor
	static func run(_ session: ServerSession, _ name: String, busy: Binding<Set<String>>, _ action: @escaping (CakedConnection) async throws -> Void) {
		busy.wrappedValue.insert(name)

		Task {
			do {
				try await session.call(action)
			} catch {
				session.lastError = "\(name): \(error.localizedDescription)"
			}

			busy.wrappedValue.remove(name)
			try? await session.reloadComposeProjects()
		}
	}
}

// MARK: - Detail

struct ComposeDetailView: View {
	let session: ServerSession
	let name: String

	@State private var busy: Set<String> = []
	@State private var editing: String?
	@State private var confirmDelete = false

	private var project: ComposeProject? {
		session.composeProjects.first { $0.name == name }
	}

	var body: some View {
		if let project {
			List {
				Section {
					HStack {
						Text("\(project.runningCount)/\(project.services.count) running")

						Spacer()

						if busy.contains(name) {
							ProgressView()
						}
					}

					if let up = session.composeUps[name] {
						ComposeUpProgressView(state: up)

						Button("Cancel Start", systemImage: "xmark", role: .destructive) {
							session.cancelComposeUp(name)
						}
						.disabled(up.cancelling)
					}

					HStack(spacing: 10) {
						Button("Start", systemImage: "play.fill") {
							ComposeActions.start(session, name)
						}

						Button("Stop", systemImage: "stop.fill") {
							ComposeActions.run(session, name, busy: $busy) { try await $0.composeDown(name: name) }
						}

						Button("Edit", systemImage: "pencil") {
							editing = project.definition
						}
						.disabled(project.definition.isEmpty)

						Button("Delete", systemImage: "trash", role: .destructive) {
							confirmDelete = true
						}
					}
					.buttonStyle(.bordered)
					.labelStyle(.iconOnly)
					.disabled(busy.contains(name) || session.composeUps[name] != nil)
				} footer: {
					Text("Start builds the services that have no VM yet and starts the others.")
				}

				Section("Services") {
					ForEach(project.services) { service in
						HStack {
							Circle()
								.fill(service.running ? Color.green : Color.gray)
								.frame(width: 8, height: 8)

							VStack(alignment: .leading, spacing: 2) {
								Text(service.name)
								Text(service.image)
									.font(.caption)
									.foregroundStyle(.secondary)
							}

							Spacer()

							Text(service.status)
								.font(.caption)
								.foregroundStyle(.secondary)
						}
						.readableRow()
					}
				}

				if project.definition.isEmpty == false {
					Section("Definition") {
						#if os(tvOS)
						DefinitionLines(text: project.definition)
						#else
						Text(project.definition)
							.font(.caption.monospaced())
							.selectableText()
						#endif
					}
				}
			}
			.spacedLabels()
			.navigationTitle(name)
			.inlineNavigationTitle()
			.refreshable { try? await session.reloadComposeProjects() }
			.formSheet(item: Binding(get: { editing.map { EditorText(text: $0) } }, set: { editing = $0?.text })) { item in
				ComposeEditorView(session: session, text: item.text) { _ in }
					.presentationSizing(.page)
			}
			.confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
				Button("Delete Project and VMs", role: .destructive) {
					ComposeActions.run(session, name, busy: $busy) { try await $0.composeDelete(name: name) }
				}
			} message: {
				Text("Its VMs are stopped and deleted with their disks. This can't be undone.")
			}
		} else {
			ContentUnavailableView("\(name) is gone", systemImage: "square.stack.3d.up.slash")
		}
	}
}

private struct EditorText: Identifiable {
	var id: String { text }
	let text: String
}

// MARK: - Editor

/// The compose file as YAML, started with `compose up` (its definition replaces the registered one).
struct ComposeEditorView: View {
	static let blankProject = """
		name: my-project
		services:
		  app:
		    image: ubuntu:26.04
		    user: ubuntu
		    password: ubuntu
		    disk: 10          # GiB
		    deploy:
		      resources:
		        limits:
		          cpus: 2
		          memory: 2048M
		    packages:
		      - curl

		"""

	let session: ServerSession
	let onStarted: (String) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var text: String
	@State private var running = false
	@State private var startingName = ""
	@State private var failure: String?

	init(session: ServerSession, text: String, onStarted: @escaping (String) -> Void) {
		self.session = session
		self.onStarted = onStarted
		self._text = State(initialValue: text)
	}

	/// Typographic quotes and dashes the keyboard may substitute break YAML.
	static func normalized(_ text: String) -> String {
		text
			.replacingOccurrences(of: "\u{201C}", with: "\"")
			.replacingOccurrences(of: "\u{201D}", with: "\"")
			.replacingOccurrences(of: "\u{2018}", with: "'")
			.replacingOccurrences(of: "\u{2019}", with: "'")
			.replacingOccurrences(of: "\u{2013}", with: "-")
			.replacingOccurrences(of: "\u{2014}", with: "-")
	}

	private var projectName: String? {
		ComposeTemplate.projectName(in: Self.normalized(text))
	}

	private var problem: String? {
		guard let projectName else {
			return String(localized: "The file needs a top-level 'name:'")
		}

		if ComposeTemplate.isValidProjectName(projectName) == false {
			return String(localized: "'\(projectName)' is not a valid project name: use lowercase letters, digits and hyphens")
		}

		if Self.normalized(text).range(of: #"(?m)^services:"#, options: .regularExpression) == nil {
			return String(localized: "The file needs a top-level 'services:'")
		}

		return nil
	}

	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				#if os(tvOS)
				// Apple TV has no text editor: the file is shown as it will be started. One focusable row per line lets the
				// remote scroll it.
				List {
					DefinitionLines(text: text)
				}
				.spacedLabels()
				#else
				TextEditor(text: $text)
					.font(.system(.footnote, design: .monospaced))
					.autocorrectionDisabled()
					.textInputAutocapitalization(.never)
					.padding(.horizontal, 8)
				#endif

				VStack(alignment: .leading, spacing: 6) {
					if running, let up = session.composeUps[startingName] {
						ComposeUpProgressView(state: up)
					} else if running {
						ProgressView()
					} else if let failure {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
					} else if let problem {
						Label(problem, systemImage: "exclamationmark.triangle")
							.foregroundStyle(.orange)
					} else {
						Label("Project \(projectName ?? "")", systemImage: "checkmark.circle")
							.foregroundStyle(.secondary)
					}
				}
				.font(.callout)
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding()
				.pinnedBarBackground()
			}
			.navigationTitle("Compose File")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					// While starting it cancels `up`, and the editor stays until that is done.
					Button("Cancel") {
						if running {
							session.cancelComposeUp(startingName)
						} else {
							dismiss()
						}
					}
					.disabled(running && session.composeUps[startingName]?.cancelling == true)
				}

				ToolbarItem(placement: .confirmationAction) {
					Button("Save & Start") {
						start()
					}
					.disabled(running || problem != nil)
				}
			}
		}
		.interactiveDismissDisabled(running)
	}

	private func start() {
		let definition = Self.normalized(text)
		let name = projectName ?? ""

		running = true
		startingName = name
		failure = nil

		Task {
			do {
				try await session.startComposeProject(name, definition: definition)
				try? await session.reloadComposeProjects()
				onStarted(name)
				dismiss()
			} catch {
				failure = error.localizedDescription
			}

			running = false
		}
	}
}

// MARK: - Library

/// The compose templates bundled with the app: the Mac's `compose-library` folder.
struct ComposeLibraryView: View {
	let session: ServerSession
	let onStarted: (String) -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var search = ""

	private static let templates: [ComposeTemplate] = {
		guard let url = Bundle.main.url(forResource: "compose-library", withExtension: nil) else {
			return []
		}

		return ComposeLibrary.load(from: url)
	}()

	private var groups: [(category: String, templates: [ComposeTemplate])] {
		let filtered = Self.templates.filter {
			search.isEmpty
				|| $0.name.localizedCaseInsensitiveContains(search)
				|| $0.summary.localizedCaseInsensitiveContains(search)
				|| $0.tags.contains { $0.localizedCaseInsensitiveContains(search) }
		}

		return Dictionary(grouping: filtered, by: \.category)
			.map { ($0.key, $0.value) }
			.sorted { $0.category < $1.category }
	}

	var body: some View {
		NavigationStack {
			List {
				ForEach(groups, id: \.category) { group in
					Section(group.category) {
						ForEach(group.templates) { template in
							NavigationLink {
								ComposeTemplateView(session: session, template: template) { name in
									onStarted(name)
									dismiss()
								}
							} label: {
								VStack(alignment: .leading, spacing: 3) {
									Text(template.name)
									Text(template.summary)
										.font(.caption)
										.foregroundStyle(.secondary)
										.lineLimit(2)
								}
							}
						}
					}
				}
			}
			.spacedLabels()
			.overlay {
				if Self.templates.isEmpty {
					ContentUnavailableView("No Templates", systemImage: "books.vertical")
				}
			}
			.listSearch(text: $search, prompt: "Name, summary or tag")
			.navigationTitle("Compose Library")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Close") { dismiss() }
				}
			}
		}
	}
}

/// One template: its summary and file, a project name, and Start (or Edit first).
private struct ComposeTemplateView: View {
	let session: ServerSession
	let template: ComposeTemplate
	let onStarted: (String) -> Void

	@State private var projectName: String
	@State private var editing: String?
	@State private var running = false
	@State private var failure: String?

	init(session: ServerSession, template: ComposeTemplate, onStarted: @escaping (String) -> Void) {
		self.session = session
		self.template = template
		self.onStarted = onStarted
		self._projectName = State(initialValue: template.projectName)
	}

	private var text: String? {
		try? template.composeText(projectName: projectName)
	}

	var body: some View {
		Form {
			Section {
				Text(template.summary)

				if template.tags.isEmpty == false {
					Text(template.tags.joined(separator: " · "))
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}

			Section {
				TextField("Project name", text: $projectName)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.disabled(running)
			} header: {
				Text("Project")
			} footer: {
				if text == nil {
					Text("Use lowercase letters, digits and hyphens.")
						.foregroundStyle(.red)
				} else {
					Text("Its VMs are named compose-\(projectName)-<service>.")
				}
			}

			Section {
				if running, let up = session.composeUps[projectName] {
					ComposeUpProgressView(state: up)

					Button("Cancel Start", systemImage: "xmark", role: .destructive) {
						session.cancelComposeUp(projectName)
					}
					.disabled(up.cancelling)
				} else {
					Button("Start", systemImage: "play.fill") {
						start()
					}
					.disabled(text == nil || running)
				}

				Button("Edit Before Starting", systemImage: "pencil") {
					editing = text
				}
				.disabled(text == nil || running)

				if let failure {
					Label(failure, systemImage: "xmark.octagon.fill")
						.foregroundStyle(.red)
				}
			}

			Section("compose.yml") {
				Text(text ?? template.compose)
					.font(.caption.monospaced())
					.selectableText()
			}
		}
		.spacedLabels()
		.navigationTitle(template.name)
		.inlineNavigationTitle()
		.interactiveDismissDisabled(running)
		.formSheet(item: Binding(get: { editing.map { EditorText(text: $0) } }, set: { editing = $0?.text })) { item in
			ComposeEditorView(session: session, text: item.text) { name in
				onStarted(name)
			}
			.presentationSizing(.page)
		}
	}

	private func start() {
		guard let text else {
			return
		}

		let name = projectName

		running = true
		failure = nil

		Task {
			do {
				try await session.startComposeProject(name, definition: text)
				try? await session.reloadComposeProjects()
				onStarted(name)
			} catch {
				failure = error.localizedDescription
			}

			running = false
		}
	}
}

#if os(tvOS)
/// A compose file on Apple TV: one focusable row per line lets the remote scroll it.
private struct DefinitionLines: View {
	let text: String

	var body: some View {
		ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { line in
			Text(line.element.isEmpty ? " " : String(line.element))
				.font(.system(.caption, design: .monospaced))
				.focusable()
		}
	}
}
#endif
