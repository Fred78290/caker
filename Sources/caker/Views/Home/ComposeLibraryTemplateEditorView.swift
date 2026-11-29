//
//  ComposeLibraryTemplateEditorView.swift
//  Caker
//

import CakedLib
import SwiftUI

/// Adds a template to a custom compose library (`ComposeUserLibrary`) or edits one: its metadata
/// (id, name, category, summary, tags) and its compose text, checked live the way `library add`
/// checks it. `original` is the template being edited (nil: a new one, possibly prefilled from
/// `prefill`, a template copied from another library).
struct ComposeLibraryTemplateEditorView: View {
	@Environment(\.dismissGlassedSheet) private var dismiss

	let library: ComposeUserLibrary
	let original: ComposeLibraryTemplate?
	let onSaved: (ComposeLibraryTemplate) -> Void

	@State private var id: String
	@State private var name: String
	@State private var category: String
	@State private var summary: String
	@State private var tags: String
	@State private var compose: String
	@State private var validationError: String? = nil
	@State private var validationTask: Task<Void, Never>? = nil

	init(library: ComposeUserLibrary, original: ComposeLibraryTemplate? = nil, prefill: ComposeLibraryTemplate? = nil, onSaved: @escaping (ComposeLibraryTemplate) -> Void) {
		let seed = original ?? prefill

		self.library = library
		self.original = original
		self.onSaved = onSaved
		self._id = State(initialValue: seed?.id ?? "")
		self._name = State(initialValue: seed?.name ?? "")
		self._category = State(initialValue: seed?.category ?? ComposeUserLibrary.defaultCategory)
		self._summary = State(initialValue: seed?.summary ?? "")
		self._tags = State(initialValue: seed?.tags.joined(separator: ", ") ?? "")
		self._compose = State(initialValue: seed?.compose ?? ComposeFile.template)
	}

	private var template: ComposeLibraryTemplate {
		ComposeLibraryTemplate(id: "", name: "", category: "", summary: "", compose: "").with(
			id: self.id,
			name: self.name,
			category: self.category,
			summary: self.summary,
			tags: self.tags.split(separator: ",").map(String.init),
			// Saved as typed: `PlainTextEditor` never substitutes characters, so an em dash or curly quote
			// in a YAML value is the user's own and is kept.
			compose: self.compose
		)
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			VStack(alignment: .leading, spacing: 2) {
				Text(self.original == nil ? "New template" : "Edit template")
					.font(.system(size: 15, weight: .semibold))

				Text(String(format: String(localized: "Library: %@"), self.library.name))
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
			}
			.padding(16)

			Divider()

			Form {
				TextField("Id", text: self.$id, prompt: Text("lowercase-letters-digits-hyphens"))
				TextField("Name", text: self.$name)
				TextField("Category", text: self.$category)
				TextField("Summary", text: self.$summary)
				TextField("Tags", text: self.$tags, prompt: Text("Comma-separated"))
			}
			.formStyle(.grouped)
			.frame(height: 250)

			VStack(alignment: .leading, spacing: 8) {
				PlainTextEditor(text: self.$compose)
					.padding(6)
					.background(RoundedRectangle(cornerRadius: 6).fill(Color(NSColor.textBackgroundColor)))
					.overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

				HStack(spacing: 6) {
					if let validationError {
						Image(systemName: "exclamationmark.triangle.fill")
							.foregroundStyle(.red)
						Text(validationError)
							.font(.system(size: 11))
							.foregroundStyle(.red)
							.lineLimit(2)
					} else {
						Image(systemName: "checkmark.circle.fill")
							.foregroundStyle(.green)
						Text("Valid template")
							.font(.system(size: 11))
							.foregroundStyle(.secondary)
					}
				}
			}
			.padding(16)
			.frame(maxHeight: .infinity)

			Divider()

			HStack {
				Spacer()

				Button("Cancel") {
					self.dismiss()
				}
				.withButtonStyle(.bordered)

				Button("Save") {
					self.save()
				}
				.withButtonStyle(.borderedProminent)
				.disabled(self.validationError != nil)
			}
			.padding(16)
		}
		.frame(minWidth: 640, idealWidth: 760, minHeight: 680, idealHeight: 780)
		.onAppear {
			self.validate()
		}
		.onChange(of: [self.id, self.name, self.category, self.summary, self.tags, self.compose]) {
			self.scheduleValidation()
		}
	}

	private func scheduleValidation() {
		self.validationTask?.cancel()
		self.validationTask = Task {
			try? await Task.sleep(for: .milliseconds(300))

			guard Task.isCancelled == false else {
				return
			}

			await MainActor.run {
				self.validate()
			}
		}
	}

	private func validate() {
		do {
			try self.template.validate()
			self.validationError = nil
		} catch {
			self.validationError = error.reason
		}
	}

	private func save() {
		let template = self.template

		do {
			try self.library.save(template, replacing: self.original?.id)
			self.dismiss()
			self.onSaved(template)
		} catch {
			self.validationError = error.reason
		}
	}
}

/// Asks for the name of a new custom compose library and creates it.
struct ComposeNewLibraryView: View {
	@Environment(\.dismissGlassedSheet) private var dismiss

	let onCreated: (ComposeUserLibrary) -> Void

	@State private var name: String = ""
	@State private var error: String? = nil

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("New compose library")
				.font(.system(size: 15, weight: .semibold))

			TextField("Name", text: self.$name, prompt: Text("lowercase-letters-digits-hyphens"))
				.withTextFieldStyle(.roundedBorder)
				.onSubmit {
					self.create()
				}

			if let error {
				Text(error)
					.font(.system(size: 11))
					.foregroundStyle(.red)
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack {
				Spacer()

				Button("Cancel") {
					self.dismiss()
				}
				.withButtonStyle(.bordered)

				Button("Create") {
					self.create()
				}
				.withButtonStyle(.borderedProminent)
				.disabled(self.name.trimmingCharacters(in: .whitespaces).isEmpty)
			}
		}
		.padding(16)
		.frame(width: 380)
	}

	private func create() {
		do {
			let library = try ComposeUserLibrary.create(named: self.name.trimmingCharacters(in: .whitespaces))

			self.dismiss()
			self.onCreated(library)
		} catch {
			self.error = error.reason
		}
	}
}

/// A monospaced text editor that types exactly what is pressed. SwiftUI's `TextEditor` applies the
/// system's smart quotes, smart dashes and text replacements, which break YAML syntax, and offers no
/// way to turn them off on macOS; the `NSTextView` here has them off, so nothing needs to be
/// "un-substituted" afterwards (which would also rewrite characters the user meant).
struct PlainTextEditor: NSViewRepresentable {
	@Binding var text: String

	func makeCoordinator() -> Coordinator {
		Coordinator(text: self.$text)
	}

	func makeNSView(context: Context) -> NSScrollView {
		let scrollView = NSTextView.scrollableTextView()
		let textView = scrollView.documentView as! NSTextView

		scrollView.drawsBackground = false
		textView.drawsBackground = false
		textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
		textView.isRichText = false
		textView.allowsUndo = true
		textView.isAutomaticQuoteSubstitutionEnabled = false
		textView.isAutomaticDashSubstitutionEnabled = false
		textView.isAutomaticTextReplacementEnabled = false
		textView.isAutomaticSpellingCorrectionEnabled = false
		textView.isContinuousSpellCheckingEnabled = false
		textView.isAutomaticLinkDetectionEnabled = false
		textView.isAutomaticDataDetectionEnabled = false
		textView.smartInsertDeleteEnabled = false
		textView.string = self.text
		textView.delegate = context.coordinator

		return scrollView
	}

	func updateNSView(_ scrollView: NSScrollView, context: Context) {
		context.coordinator.text = self.$text

		if let textView = scrollView.documentView as? NSTextView, textView.string != self.text {
			textView.string = self.text
		}
	}

	final class Coordinator: NSObject, NSTextViewDelegate {
		var text: Binding<String>

		init(text: Binding<String>) {
			self.text = text
		}

		func textDidChange(_ notification: Notification) {
			if let textView = notification.object as? NSTextView {
				self.text.wrappedValue = textView.string
			}
		}
	}
}
