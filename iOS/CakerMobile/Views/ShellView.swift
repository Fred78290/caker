//
//  ShellView.swift
//  CakerMobile
//
//  A terminal (SwiftTerm) on the VM's shell, through caked's Execute stream.
//
import CakerMobileKit
import SwiftTerm
import SwiftUI
import UIKit

struct ShellView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	@State private var status: String?

	var body: some View {
		NavigationStack {
			TerminalContainer(session: session, name: name, status: $status)
				.ignoresSafeArea(.container, edges: .bottom)
				.navigationTitle(name)
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .confirmationAction) {
						Button("Close") {
							dismiss()
						}
					}

					if let status {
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
	@Binding var status: String?

	func makeCoordinator() -> Coordinator {
		Coordinator(status: $status)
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

	func updateUIView(_ uiView: TerminalView, context: Context) {}

	static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
		coordinator.close()
	}

	@MainActor
	final class Coordinator: NSObject, TerminalViewDelegate {
		private var shell: ShellSession?
		private var reader: Task<Void, Never>?
		private weak var terminal: TerminalView?
		private let status: Binding<String?>

		init(status: Binding<String?>) {
			self.status = status
		}

		func attach(_ terminal: TerminalView, session: ServerSession, name: String) {
			self.terminal = terminal

			let size = terminal.getTerminal()

			guard let shell = session.openShell(name: name, rows: size.rows, cols: size.cols) else {
				terminal.feed(text: String(localized: "Not connected to the server.\r\n"))
				return
			}

			self.shell = shell
			status.wrappedValue = String(localized: "Connecting…")

			reader = Task { [weak self] in
				do {
					for try await output in shell.output {
						self?.handle(output)
					}

					self?.ended(nil)
				} catch is CancellationError {
					// Closed by the user.
				} catch {
					self?.ended(ErrorText.describe(error))
				}
			}
		}

		private func handle(_ output: ShellOutput) {
			switch output {
			case .established(let success, let reason):
				status.wrappedValue = success ? nil : reason

				if success == false {
					terminal?.feed(text: "\r\n\(reason)\r\n")
				}
			case .data(let data):
				status.wrappedValue = nil
				terminal?.feed(byteArray: ArraySlice(data))
			case .exit(let code):
				status.wrappedValue = String(localized: "Exited (\(code))")
				terminal?.feed(text: String(localized: "\r\n[Process exited with code \(code)]\r\n"))
			}
		}

		private func ended(_ reason: String?) {
			if let reason {
				status.wrappedValue = reason
				terminal?.feed(text: "\r\n[\(reason)]\r\n")
			} else if status.wrappedValue == nil {
				status.wrappedValue = String(localized: "Disconnected")
			}

			shell = nil
		}

		func close() {
			reader?.cancel()
			reader = nil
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
