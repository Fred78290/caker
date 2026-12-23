//
//  TVShellView.swift
//  CakerMobile
//
//  A terminal on the VM's shell, on Apple TV. SwiftTerm has no view for tvOS, only its engine: this draws the engine's
//  screen. A hardware keyboard types into it; with the remote, the buttons under it send text and the usual keys.
//
#if os(tvOS)
import CakerMobileKit
import Observation
import SwiftTerm
import SwiftUI
import UIKit

struct ShellView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	@State private var terminal = TVTerminal()
	@State private var showText = false
	@State private var text = ""
	@State private var showHistory = false

	private static let font = UIFont.monospacedSystemFont(ofSize: 23, weight: .regular)
	private static let cell = CGSize(width: ("M" as NSString).size(withAttributes: [.font: font]).width, height: ceil(font.lineHeight))

	var body: some View {
		VStack(spacing: 16) {
			HStack {
				Text(name)
					.font(.headline)

				Spacer()

				if let status = terminal.state.statusText {
					Text(status)
						.font(.callout)
						.foregroundStyle(.secondary)
				}
			}

			GeometryReader { geometry in
				ZStack(alignment: .topLeading) {
					TVTerminalInput(terminal: terminal)

					VStack(alignment: .leading, spacing: 0) {
						ForEach(Array(terminal.lines.enumerated()), id: \.offset) { line in
							Text(line.element)
								.font(Font(Self.font))
								.lineLimit(1)
								.fixedSize()
								.frame(height: Self.cell.height, alignment: .leading)
						}
					}
					.allowsHitTesting(false)
				}
				.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
				.clipped()
				.onChange(of: geometry.size, initial: true) { _, size in
					let cols = Int(size.width / Self.cell.width)
					let rows = Int(size.height / Self.cell.height)

					if cols > 10, rows > 3 {
						terminal.show(session: session, name: name, rows: rows, cols: cols)
					}
				}
			}

			ScrollView(.horizontal) {
				HStack(spacing: 20) {
					Button("Type…", systemImage: "keyboard") {
						text = ""
						showText = true
					}

					Button("Return") { terminal.send("\r") }
					Button("Tab") { terminal.send("\t") }
					Button("⌃C") { terminal.send("\u{3}") }
					Button("⌃D") { terminal.send("\u{4}") }
					Button("Esc") { terminal.send("\u{1b}") }
					Button("Up", systemImage: "arrow.up") { terminal.send(arrow: "A") }
					Button("Down", systemImage: "arrow.down") { terminal.send(arrow: "B") }
					Button("Left", systemImage: "arrow.left") { terminal.send(arrow: "D") }
					Button("Right", systemImage: "arrow.right") { terminal.send(arrow: "C") }
					Button("History", systemImage: "clock.arrow.circlepath") { showHistory = true }

					if terminal.state.needsReconnect {
						Button("Reconnect", systemImage: "arrow.triangle.2.circlepath") {
							terminal.reconnect()
						}
					}

					Button("Close", systemImage: "xmark") { dismiss() }
				}
				.labelStyle(.iconOnly)
				.padding(.vertical, 8)
			}
			.scrollClipDisabled()
			.focusSection()
		}
		.padding(.horizontal, 48)
		.padding(.vertical, 24)
		.background(Color.black.ignoresSafeArea())
		.environment(\.colorScheme, .dark)
		.alert("Type Text", isPresented: $showText) {
			TextField("Command", text: $text)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()

			Button("Send and Return") { terminal.send(text + "\r") }
			Button("Send") { terminal.send(text) }
			Button("Cancel", role: .cancel) {}
		}
		.formSheet(isPresented: $showHistory) {
			TerminalHistoryView(lines: terminal.history())
		}
		.onDisappear {
			// The history sheet covers the terminal without closing it.
			if showHistory == false {
				terminal.close()
			}
		}
	}
}

/// What the terminal printed, as plain text, to read back with the remote.
private struct TerminalHistoryView: View {
	let lines: [String]

	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			ScrollViewReader { proxy in
				List {
					ForEach(Array(lines.enumerated()), id: \.offset) { line in
						Text(line.element.isEmpty ? " " : line.element)
							.font(.system(.caption, design: .monospaced))
							.focusable()
							.id(line.offset)
					}
				}
				.spacedLabels()
				.onAppear {
					proxy.scrollTo(lines.count - 1, anchor: .bottom)
				}
			}
			.navigationTitle("History")
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button("Done") { dismiss() }
				}
			}
		}
	}
}

/// SwiftTerm's engine and the shell that feeds it.
@MainActor
@Observable
private final class TVTerminal: TerminalDelegate {
	private(set) var lines: [AttributedString] = []
	private(set) var state: ShellState = .connecting

	@ObservationIgnored
	private lazy var terminal = Terminal(delegate: self, options: TerminalOptions(cols: 80, rows: 25, scrollback: 1000))
	@ObservationIgnored
	private var shell: ReconnectingShell?
	@ObservationIgnored
	private var wasConnected = false
	/// A redraw is already on its way: output arriving meanwhile is in it.
	@ObservationIgnored
	private var redrawScheduled = false

	/// Opens the shell the first time, then only follows the size.
	func show(session: ServerSession, name: String, rows: Int, cols: Int) {
		if rows != terminal.rows || cols != terminal.cols {
			terminal.resize(cols: cols, rows: rows)
			shell?.resize(rows: rows, cols: cols)
			setNeedsRedraw()
		}

		guard shell == nil else {
			return
		}

		let shell = ReconnectingShell(
			rows: rows, cols: cols,
			open: { session.openShell(name: name, rows: $0, cols: $1, startIfStopped: $2 == false) },
			availability: { await session.availability(of: name) },
			describe: { session.describe($0) },
			onUpdate: { [weak self] update in
				switch update {
				case .state(let state):
					self?.changed(state)
				case .data(let data):
					self?.terminal.feed(byteArray: [UInt8](data))
					self?.setNeedsRedraw()
				}
			}
		)

		self.shell = shell
		shell.start()
	}

	func send(_ text: String) {
		shell?.send(Data(text.utf8))
	}

	/// `letter` is A (up), B (down), C (right) or D (left).
	func send(arrow letter: String) {
		send((terminal.applicationCursor ? "\u{1b}O" : "\u{1b}[") + letter)
	}

	func reconnect() {
		shell?.reconnect()
	}

	func close() {
		shell?.close()
		shell = nil
	}

	func history() -> [String] {
		var lines = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
			.split(separator: "\n", omittingEmptySubsequences: false)
			.map { $0.replacingOccurrences(of: "\0", with: " ") }

		while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
			lines.removeLast()
		}

		return lines
	}

	/// A key of a hardware keyboard.
	func type(_ key: UIKey) {
		let escape = "\u{1b}"

		switch key.keyCode {
		case .keyboardReturnOrEnter: send("\r")
		case .keyboardDeleteOrBackspace: send("\u{7f}")
		case .keyboardTab: send(key.modifierFlags.contains(.shift) ? escape + "[Z" : "\t")
		case .keyboardEscape: send(escape)
		case .keyboardUpArrow: send(arrow: "A")
		case .keyboardDownArrow: send(arrow: "B")
		case .keyboardRightArrow: send(arrow: "C")
		case .keyboardLeftArrow: send(arrow: "D")
		case .keyboardHome: send(escape + "[H")
		case .keyboardEnd: send(escape + "[F")
		case .keyboardPageUp: send(escape + "[5~")
		case .keyboardPageDown: send(escape + "[6~")
		case .keyboardDeleteForward: send(escape + "[3~")
		default:
			if key.modifierFlags.contains(.command) {
				return
			} else if key.modifierFlags.contains(.control) {
				if let ascii = key.charactersIgnoringModifiers.uppercased().first?.asciiValue, (0x40...0x5f).contains(ascii) {
					send(String(UnicodeScalar(ascii & 0x1f)))
				} else if key.charactersIgnoringModifiers == " " {
					send("\0")
				}
			} else if key.modifierFlags.contains(.alternate), key.charactersIgnoringModifiers.isEmpty == false {
				send(escape + key.charactersIgnoringModifiers)
			} else {
				send(key.characters)
			}
		}
	}

	private func changed(_ new: ShellState) {
		state = new

		switch new {
		case .connecting:
			break
		case .connected:
			wasConnected = true
		case .reconnecting:
			if wasConnected {
				wasConnected = false
				terminal.feed(text: ShellState.terminalReset)
				say(String(localized: "Connection lost. A new shell opens when the VM can be reached again."))
			}
		case .failed(let reason):
			if let reason {
				say(reason)
			}
		case .exited(let code):
			wasConnected = false
			say(String(localized: "Process exited with code \(code)"))
		}
	}

	private func say(_ message: String) {
		terminal.feed(text: "\r\n[\(message)]\r\n")
		setNeedsRedraw()
	}

	// MARK: - Drawing

	private func setNeedsRedraw() {
		guard redrawScheduled == false else {
			return
		}

		redrawScheduled = true

		Task { [weak self] in
			try? await Task.sleep(for: .milliseconds(40))
			self?.redraw()
		}
	}

	private func redraw() {
		redrawScheduled = false

		let cursor = terminal.getCursorLocation()

		lines = (0..<terminal.rows).map { row in
			line(row, cursorColumn: row == cursor.y ? cursor.x : nil)
		}
	}

	/// One row as text, in runs of the same look.
	private func line(_ row: Int, cursorColumn: Int?) -> AttributedString {
		var result = AttributedString()
		var run = ""
		var look = Attribute.empty
		var isCursor = false

		func flush() {
			guard run.isEmpty == false else {
				return
			}

			result += attributed(run, look: look, isCursor: isCursor)
			run = ""
		}

		guard let line = terminal.getLine(row: row) else {
			return AttributedString(" ")
		}

		for column in 0..<terminal.cols {
			let cell = line[column]

			// The second half of a wide character.
			guard cell.width > 0 else {
				continue
			}

			if cell.attribute != look || (column == cursorColumn) != isCursor {
				flush()
				look = cell.attribute
				isCursor = column == cursorColumn
			}

			let character = terminal.getCharacter(for: cell)

			run.append(character == "\0" ? " " : character)
		}

		flush()

		return result
	}

	private func attributed(_ text: String, look: Attribute, isCursor: Bool) -> AttributedString {
		var text = AttributedString(text)
		var foreground = color(look.fg, default: .white)
		var background = color(look.bg, default: .black)

		if look.style.contains(.inverse) != isCursor {
			swap(&foreground, &background)
		}

		if look.style.contains(.invisible) {
			foreground = background
		}

		text.foregroundColor = look.style.contains(.dim) ? foreground.opacity(0.6) : foreground

		if background != .black {
			text.backgroundColor = background
		}

		if look.style.contains(.bold) {
			text.font = Font(UIFont.monospacedSystemFont(ofSize: 23, weight: .bold))
		}

		if look.style.contains(.underline) {
			text.underlineStyle = .single
		}

		return text
	}

	private func color(_ value: Attribute.Color, default fallback: SwiftUI.Color) -> SwiftUI.Color {
		switch value {
		case .defaultColor:
			return fallback
		case .defaultInvertedColor:
			return .black
		case .trueColor(let red, let green, let blue):
			return rgb(Int(red), Int(green), Int(blue))
		case .ansi256(let code):
			return ansi(Int(code))
		}
	}

	/// The xterm palette: 16 colors, a 6x6x6 cube, then grays.
	private func ansi(_ code: Int) -> SwiftUI.Color {
		let base = [
			(0, 0, 0), (205, 49, 49), (13, 188, 121), (229, 229, 16), (36, 114, 200), (188, 63, 188), (17, 168, 205), (204, 204, 204),
			(118, 118, 118), (241, 76, 76), (35, 209, 139), (245, 245, 67), (59, 142, 234), (214, 112, 214), (41, 184, 219), (255, 255, 255),
		]

		if code < 16 {
			return rgb(base[code].0, base[code].1, base[code].2)
		}

		if code < 232 {
			let index = code - 16
			let level = { (value: Int) in value == 0 ? 0 : 55 + value * 40 }

			return rgb(level(index / 36), level(index / 6 % 6), level(index % 6))
		}

		let gray = 8 + (code - 232) * 10

		return rgb(gray, gray, gray)
	}

	private func rgb(_ red: Int, _ green: Int, _ blue: Int) -> SwiftUI.Color {
		SwiftUI.Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
	}

	// MARK: - TerminalDelegate (called while the terminal is fed, on the main actor)

	nonisolated func send(source: Terminal, data: ArraySlice<UInt8>) {
		// Answers to the program's questions (cursor position, terminal type).
		let data = Data(data)

		MainActor.assumeIsolated {
			shell?.send(data)
		}
	}

	nonisolated func showCursor(source: Terminal) {}

	nonisolated func hideCursor(source: Terminal) {}
}

/// Takes the keys of a hardware keyboard while the terminal has the focus.
private struct TVTerminalInput: UIViewRepresentable {
	let terminal: TVTerminal

	func makeUIView(context: Context) -> RemoteInputView {
		let view = RemoteInputView()

		view.onKey = { [weak terminal] key, down in
			if down {
				terminal?.type(key)
			}
		}

		return view
	}

	func updateUIView(_ view: RemoteInputView, context: Context) {}
}
#endif
