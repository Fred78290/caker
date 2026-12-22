//
//  ShellView.swift
//  CakerMobile
//
//  A terminal (SwiftTerm) on the VM's shell, through caked's Execute stream.
//
import CakerMobileKit
import Foundation

extension ShellState {
	var needsReconnect: Bool {
		switch self {
		case .connecting, .connected:
			false
		case .reconnecting, .failed, .exited:
			true
		}
	}

	var statusText: String? {
		switch self {
		case .connecting:
			String(localized: "Connecting…")
		case .connected:
			nil
		case .reconnecting(.notRunning):
			String(localized: "Waiting for the VM to run…")
		case .reconnecting:
			String(localized: "Reconnecting…")
		case .failed(let reason):
			reason ?? String(localized: "Disconnected")
		case .exited(let code):
			String(localized: "Exited (\(code))")
		}
	}

	/// What to print before a new shell. The lost one may have left a full screen program's modes behind: back to the normal
	/// screen, a soft reset, no mouse or focus reporting, no bracketed paste, and the enhanced keyboard off. What was printed stays.
	static var terminalReset: String {
		// The keyboard flags belong to a screen, and a soft reset keeps them: popped on the other screen, then on this one.
		let keyboard = "\u{1b}[?1047h\u{1b}[<99u\u{1b}[?1047l\u{1b}[<99u"
		let mouse = "\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l"

		return keyboard + "\u{1b}[!p" + mouse + "\u{1b}[?1004l\u{1b}[?2004l"
	}
}

#if !os(tvOS)
import CakerMobileKit
import SwiftTerm
import SwiftUI
import UIKit

struct ShellView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	@State private var state: ShellState = .connecting
	@State private var reconnectToken = 0

	var body: some View {
		NavigationStack {
			TerminalContainer(session: session, name: name, state: $state, reconnectToken: reconnectToken)
				.ignoresSafeArea(.container, edges: .bottom)
				.navigationTitle(name)
				.inlineNavigationTitle()
				.toolbar {
					ToolbarItem(placement: .confirmationAction) {
						Button("Close") {
							dismiss()
						}
					}

					if state.needsReconnect {
						ToolbarItem(placement: .topBarLeading) {
							Button("Reconnect", systemImage: "arrow.triangle.2.circlepath") {
								reconnectToken += 1
							}
						}
					}

					if let status = state.statusText {
						ToolbarItem(placement: .status) {
							Text(status)
								.font(.caption)
								.foregroundStyle(.secondary)
						}
					}
				}
		}
		.interactiveDismissDisabled()
	}
}

private struct TerminalContainer: UIViewRepresentable {
	let session: ServerSession
	let name: String
	@Binding var state: ShellState
	/// Changes when the user asks to reconnect.
	let reconnectToken: Int

	func makeCoordinator() -> Coordinator {
		Coordinator(state: $state)
	}

	func makeUIView(context: Context) -> TerminalView {
		let terminal = TerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))

		terminal.terminalDelegate = context.coordinator
		terminal.nativeBackgroundColor = .black
		terminal.nativeForegroundColor = .white

		context.coordinator.attach(terminal, session: session, name: name)

		DispatchQueue.main.async {
			_ = terminal.becomeFirstResponder()
		}

		return terminal
	}

	func updateUIView(_ uiView: TerminalView, context: Context) {
		context.coordinator.reconnect(token: reconnectToken)
	}

	static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
		coordinator.close()
	}

	@MainActor
	final class Coordinator: NSObject, TerminalViewDelegate {
		private var shell: ReconnectingShell?
		private weak var terminal: TerminalView?
		private let state: Binding<ShellState>
		private var reconnectToken = 0
		/// A shell was open and the terminal still shows it.
		private var wasConnected = false

		init(state: Binding<ShellState>) {
			self.state = state
		}

		func attach(_ terminal: TerminalView, session: ServerSession, name: String) {
			self.terminal = terminal

			let size = terminal.getTerminal()
			let shell = ReconnectingShell(
				rows: size.rows, cols: size.cols,
				open: { session.openShell(name: name, rows: $0, cols: $1, startIfStopped: $2 == false) },
				availability: { await session.availability(of: name) },
				describe: { session.describe($0) },
				onUpdate: { [weak self] update in
					switch update {
					case .state(let state):
						self?.changed(state)
					case .data(let data):
						self?.terminal?.feed(byteArray: ArraySlice(data))
					}
				}
			)

			self.shell = shell
			shell.start()
		}

		private func changed(_ new: ShellState) {
			state.wrappedValue = new

			switch new {
			case .connecting:
				break
			case .connected:
				wasConnected = true
			case .reconnecting:
				if wasConnected {
					wasConnected = false
					terminal?.feed(text: ShellState.terminalReset)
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
			terminal?.feed(text: "\r\n[\(message)]\r\n")
		}

		func reconnect(token: Int) {
			guard token != reconnectToken else {
				return
			}

			reconnectToken = token

			// Not during SwiftUI's view update: reconnecting changes the state it shows.
			DispatchQueue.main.async { [weak self] in
				self?.shell?.reconnect()
			}
		}

		func close() {
			shell?.close()
			shell = nil
		}

		// MARK: TerminalViewDelegate

		nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
			MainActor.assumeIsolated {
				shell?.resize(rows: newRows, cols: newCols)
			}
		}

		nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
			MainActor.assumeIsolated {
				shell?.send(Data(data))
			}
		}

		nonisolated func setTerminalTitle(source: TerminalView, title: String) {}

		nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

		nonisolated func scrolled(source: TerminalView, position: Double) {}

		nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
			guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else {
				return
			}

			MainActor.assumeIsolated {
				UIApplication.shared.open(url)
			}
		}

		nonisolated func bell(source: TerminalView) {}

		nonisolated func clipboardCopy(source: TerminalView, content: Data) {
			if let text = String(data: content, encoding: .utf8) {
				MainActor.assumeIsolated {
					UIPasteboard.general.string = text
				}
			}
		}

		nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

		nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
	}
}
#endif
