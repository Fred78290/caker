//
//  ComposeLibraryView.swift
//  Caker
//

import CakedLib
import SwiftUI

/// The compose template library (`CakedLib.ComposeLibrary`): browse ready-to-use `compose.yml`
/// templates, read one, then either open it in the Compose Editor (`onUse`) or save it as a file.
/// "Sync" updates the library from the GitHub repository; until the templates are published there
/// the copy bundled with the app is used and the sync says so.
///
/// The picker in the header switches to one of the user's own libraries (`ComposeUserLibrary`),
/// where templates can be added, edited and deleted; any template can be copied into one.
struct ComposeLibraryView: View {
	/// A template being added to or edited in a custom library.
	enum TemplateEditorTarget: Identifiable {
		case add(ComposeUserLibrary, prefill: ComposeLibraryTemplate?)
		case edit(ComposeUserLibrary, ComposeLibraryTemplate)

		var id: String {
			switch self {
			case .add(let library, let prefill): return "add-\(library.name)-\(prefill?.id ?? "")"
			case .edit(let library, let template): return "edit-\(library.name)-\(template.id)"
			}
		}
	}

	@Environment(\.dismissGlassedSheet) private var dismiss

	/// Called, after the sheet is dismissed, with the template the user wants to edit and start.
	let onUse: (ComposeLibraryTemplate) -> Void

	@State private var library: ComposeLibrary = ComposeLibrary.reloadIfChanged()
	@State private var search: String = ""
	@State private var category: String = ""
	@State private var selection: ComposeLibraryTemplate.ID? = nil
	@State private var isSyncing: Bool = false
	@State private var syncMessage: String? = nil
	@State private var syncFailed: Bool = false
	/// The custom library shown, nil for the bundled one.
	@State private var source: String? = nil
	@State private var userLibraries: [ComposeUserLibrary] = ComposeUserLibrary.all()
	@State private var templateEditor: TemplateEditorTarget? = nil
	@State private var newLibraryPresented: Bool = false
	/// The template "Copy to Library > New library…" copies into the library about to be created.
	@State private var templateToCopy: ComposeLibraryTemplate? = nil
	@State private var loadWarning: String? = nil

	private var userLibrary: ComposeUserLibrary? {
		guard let source else {
			return nil
		}

		return self.userLibraries.first { $0.name == source }
	}

	private var templates: [ComposeLibraryTemplate] {
		self.library.search(self.search, category: self.category)
	}

	private var selectedTemplate: ComposeLibraryTemplate? {
		guard let selection else {
			return nil
		}

		return self.templates.first { $0.id == selection }
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			self.header

			Divider()

			HStack(spacing: 0) {
				self.list
					.frame(width: 300)

				Divider()

				self.preview
			}

			Divider()

			self.footer
		}
		.frame(minWidth: 820, idealWidth: 900, minHeight: 520, idealHeight: 620)
		.onChange(of: self.search) {
			self.keepSelectionVisible()
		}
		.onChange(of: self.category) {
			self.keepSelectionVisible()
		}
		.onAppear {
			self.selection = self.selection ?? self.templates.first?.id
		}
		.onChange(of: self.source) {
			// Another library has other categories. `reload` keeps the selection when it is in the new
			// library (the template just saved there by `didSave`), else selects the first template.
			self.category = ""
			self.reload()
		}
		.glassedSheet(item: self.$templateEditor) { target in
			switch target {
			case .add(let library, let prefill):
				ComposeLibraryTemplateEditorView(library: library, prefill: prefill) { template in
					self.didSave(template, in: library)
				}
				.colorSchemeForColor()
			case .edit(let library, let template):
				ComposeLibraryTemplateEditorView(library: library, original: template) { template in
					self.didSave(template, in: library)
				}
				.colorSchemeForColor()
			}
		}
		.glassedSheet(isPresented: self.$newLibraryPresented) {
			ComposeNewLibraryView { library in
				self.userLibraries = ComposeUserLibrary.all()

				if let template = self.templateToCopy {
					self.templateToCopy = nil

					// The new-library sheet is dismissed first: two sheets can't be swapped in the same pass.
					// `didSave` shows the library once the copy is saved.
					DispatchQueue.main.async {
						self.templateEditor = .add(library, prefill: template)
					}
				} else {
					self.source = library.name
				}
			}
			.colorSchemeForColor()
		}
	}

	// MARK: Header

	private var header: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(alignment: .top) {
				VStack(alignment: .leading, spacing: 2) {
					Text("Compose template library")
						.font(.system(size: 15, weight: .semibold))

					Text(self.sourceDescription)
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
				}

				Spacer()

				Picker("Library", selection: self.$source) {
					Text("Bundled with Caker").tag(String?.none)

					if self.userLibraries.isEmpty == false {
						Divider()

						ForEach(self.userLibraries) { library in
							Text(library.name).tag(String?.some(library.name))
						}
					}
				}
				.labelsHidden()
				.frame(width: 200)

				Menu {
					Button("New library…") {
						self.templateToCopy = nil
						self.newLibraryPresented = true
					}

					if let library = self.userLibrary {
						Button("Add template…") {
							self.templateEditor = .add(library, prefill: nil)
						}

						Button("Show in Finder") {
							NSWorkspace.shared.activateFileViewerSelecting([library.directory])
						}

						Divider()

						Button("Delete library…", role: .destructive) {
							self.confirmDelete(library)
						}
					}
				} label: {
					Image(systemName: "ellipsis.circle")
				}
				.menuStyle(.borderlessButton)
				.fixedSize()
				.help("Manage your compose libraries")

				if self.userLibrary == nil {
					self.syncButton
				}
			}

			HStack {
				TextField("Search", text: self.$search)
					.withTextFieldStyle(.roundedBorder)

				Picker("Category", selection: self.$category) {
					Text("All categories").tag("")

					ForEach(self.library.categories, id: \.self) { category in
						Text(category).tag(category)
					}
				}
				.labelsHidden()
				.frame(width: 180)
			}

			if let loadWarning {
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill")
						.foregroundStyle(Color.orange)

					Text(loadWarning)
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
			}

			if let syncMessage, self.userLibrary == nil {
				HStack(spacing: 6) {
					Image(systemName: self.syncFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
						.foregroundStyle(self.syncFailed ? Color.orange : Color.green)

					Text(syncMessage)
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
			}
		}
		.padding(16)
	}

	private var syncButton: some View {
		Button {
			self.sync()
		} label: {
			if self.isSyncing {
				ProgressView()
					.controlSize(.small)
			} else {
				Label("Sync", systemImage: "arrow.triangle.2.circlepath")
			}
		}
		.withButtonStyle(.bordered)
		.disabled(self.isSyncing)
		.help("Update the library from the GitHub repository")
	}

	private var sourceDescription: String {
		if let library = self.userLibrary {
			return String(format: String(localized: "Your library, in %@"), library.directory.path(percentEncoded: false))
		}

		if let date = ComposeLibrary.syncedDate {
			return String(format: String(localized: "Synced from GitHub on %@"), date.formatted(date: .abbreviated, time: .shortened))
		}

		return String(localized: "Bundled with Caker")
	}

	// MARK: List

	@ViewBuilder
	private var list: some View {
		if let library = self.userLibrary, self.library.templates.isEmpty {
			ContentUnavailableView {
				Label("This library is empty", systemImage: "tray")
			} description: {
				Text("Add a template, or copy one from the bundled library.")
			} actions: {
				Button("Add template…") {
					self.templateEditor = .add(library, prefill: nil)
				}
			}
		} else if self.templates.isEmpty {
			ContentUnavailableView("No template matches", systemImage: "magnifyingglass")
		} else {
			List(self.templates, selection: self.$selection) { template in
				VStack(alignment: .leading, spacing: 3) {
					HStack {
						Text(template.name)
							.font(.system(size: 13, weight: .medium))

						Spacer()

						Text(template.category)
							.font(.system(size: 10))
							.padding(.horizontal, 6)
							.padding(.vertical, 1)
							.background(Capsule().fill(Color.secondary.opacity(0.15)))
					}

					Text(template.summary)
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
				.padding(.vertical, 3)
				.tag(template.id)
				.contextMenu {
					self.templateActions(template)
				}
			}
			.listStyle(.inset(alternatesRowBackgrounds: true))
		}
	}

	// MARK: Preview

	@ViewBuilder
	private var preview: some View {
		if let template = self.selectedTemplate {
			VStack(alignment: .leading, spacing: 8) {
				VStack(alignment: .leading, spacing: 2) {
					Text(template.name)
						.font(.system(size: 14, weight: .semibold))

					Text(String(format: String(localized: "Services: %@"), template.serviceNames.joined(separator: ", ")))
						.font(.system(size: 11, design: .monospaced))
						.foregroundStyle(.secondary)
				}

				ScrollView([.vertical, .horizontal]) {
					Text((try? template.composeText(projectName: nil)) ?? template.compose)
						.font(.system(size: 11, design: .monospaced))
						.textSelection(.enabled)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(8)
				}
				.background(RoundedRectangle(cornerRadius: 6).fill(Color(NSColor.textBackgroundColor)))
				.overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
			}
			.padding(16)
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		} else {
			ContentUnavailableView("Select a template", systemImage: "square.stack.3d.up")
				.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
	}

	// MARK: Footer

	private var footer: some View {
		HStack {
			Text("Read a template before starting it: it installs packages and runs commands in the new VMs.")
				.font(.system(size: 10))
				.foregroundStyle(.secondary)
				.lineLimit(2)
				.fixedSize(horizontal: false, vertical: true)

			Spacer()

			if let template = self.selectedTemplate {
				Menu("Actions") {
					self.templateActions(template)
				}
				.menuStyle(.button)
				.fixedSize()
			}

			Button("Close") {
				self.dismiss()
			}
			.withButtonStyle(.bordered)

			Button("Save as…") {
				if let template = self.selectedTemplate {
					self.save(template)
				}
			}
			.withButtonStyle(.bordered)
			.disabled(self.selectedTemplate == nil)

			Button("Use template") {
				if let template = self.selectedTemplate {
					self.dismiss()
					DispatchQueue.main.async {
						self.onUse(template)
					}
				}
			}
			.withButtonStyle(.borderedProminent)
			.disabled(self.selectedTemplate == nil)
		}
		.padding(16)
	}

	// MARK: Actions

	/// Edit and delete in a custom library, copy into one from anywhere.
	@ViewBuilder
	private func templateActions(_ template: ComposeLibraryTemplate) -> some View {
		if let library = self.userLibrary {
			Button("Edit…") {
				self.templateEditor = .edit(library, template)
			}

			Button("Delete…", role: .destructive) {
				self.confirmDelete(template, in: library)
			}

			Divider()
		}

		Menu("Copy to Library") {
			ForEach(self.userLibraries.filter { $0.name != self.source }) { library in
				Button(library.name) {
					self.templateEditor = .add(library, prefill: template)
				}
			}

			if self.userLibraries.contains(where: { $0.name != self.source }) {
				Divider()
			}

			Button("New library…") {
				self.templateToCopy = template
				self.newLibraryPresented = true
			}
		}
	}

	private func reload() {
		self.userLibraries = ComposeUserLibrary.all()

		if let library = self.userLibrary {
			let loaded = library.load()

			self.library = loaded.library
			self.loadWarning = loaded.errors.isEmpty ? nil : String(format: String(localized: "Some files of this library can't be read and are ignored: %@"), loaded.errors.keys.sorted().joined(separator: ", "))
		} else {
			// The selected library was deleted behind our back.
			if self.source != nil {
				self.source = nil
			}

			self.library = ComposeLibrary.reloadIfChanged()
			self.loadWarning = nil
		}

		self.keepSelectionVisible()
	}

	private func didSave(_ template: ComposeLibraryTemplate, in library: ComposeUserLibrary) {
		if self.source != library.name {
			self.source = library.name
		}

		self.reload()
		self.selection = template.id
	}

	private func confirmDelete(_ template: ComposeLibraryTemplate, in library: ComposeUserLibrary) {
		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Delete template")
		alert.informativeText = String(format: String(localized: "Are you sure you want to delete the template %@ from the library %@? This action cannot be undone."), template.name, library.name)
		alert.alertStyle = .critical
		alert.addButton(withTitle: String(localized: "Delete"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		guard alert.runModal() == .alertFirstButtonReturn else {
			return
		}

		do {
			try library.remove(id: template.id)
		} catch {
			alertError(error)
		}

		self.reload()
	}

	private func confirmDelete(_ library: ComposeUserLibrary) {
		let count = library.load().library.templates.count
		let alert = NSGlassEffectAlert()

		alert.messageText = String(localized: "Delete library")
		alert.informativeText = count == 0
			? String(format: String(localized: "Are you sure you want to delete the library %@?"), library.name)
			: String(format: String(localized: "Are you sure you want to delete the library %@ and its %d templates? This action cannot be undone."), library.name, count)
		alert.alertStyle = .critical
		alert.addButton(withTitle: String(localized: "Delete"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		guard alert.runModal() == .alertFirstButtonReturn else {
			return
		}

		do {
			try ComposeUserLibrary.delete(named: library.name, force: true)
		} catch {
			alertError(error)
		}

		self.source = nil
		self.reload()
	}

	private func keepSelectionVisible() {
		if let selection, self.templates.contains(where: { $0.id == selection }) {
			return
		}

		self.selection = self.templates.first?.id
	}

	private func sync() {
		self.isSyncing = true
		self.syncMessage = nil

		Task {
			do {
				let result = try await ComposeLibrary.refreshFromGitHub()
				
				await MainActor.run {
					self.library = ComposeLibrary.reloadIfChanged()
					self.syncFailed = false
					self.syncMessage = result.changed ? String(format: String(localized: "Library updated: %d templates (%d added, %d updated, %d removed)"), result.templates, result.added.count, result.updated.count, result.removed.count) : String(localized: "The library is up to date")
					self.keepSelectionVisible()
					self.isSyncing = false
				}
			} catch {
				await MainActor.run {
					self.syncFailed = true
					self.syncMessage = error.reason
					self.isSyncing = false
				}
			}
		}
	}

	private func save(_ template: ComposeLibraryTemplate) {
		let panel = NSSavePanel()

		panel.nameFieldStringValue = ComposeFile.filename
		panel.canCreateDirectories = true
		panel.title = String(format: String(localized: "Save %@ as a compose file"), template.name)

		guard panel.runModal() == .OK, let url = panel.url else {
			return
		}

		do {
			// The panel already asked before replacing an existing file.
			try ComposeLibrary.clone(template, to: url, force: true)
		} catch {
			alertError(error)
		}
	}
}
