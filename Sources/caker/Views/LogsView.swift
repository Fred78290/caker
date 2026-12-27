//
//  LogsView.swift
//  Caker
//

import CakedLib
import SwiftUI

/// The content of the "Caker Logs" window: follows `AppLog.url`.
struct LogsView: View {
	@State private var controller = LogViewController()

	var body: some View {
		LogTerminal(controller: controller)
			// A margin in the terminal's color, outlined, inside the window
			.padding(6)
			.background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
			.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
			.padding(8)
			.frame(minWidth: 600, minHeight: 300)
			.toolbar {
				ToolbarItemGroup(placement: .primaryAction) {
					Button("Find", systemImage: "magnifyingglass") {
						controller.view?.showFindBar()
					}
					.keyboardShortcut("f")
					.help("Find")

					Button("Font", systemImage: "character.circle") {
						controller.showFontPanel()
					}
					.keyboardShortcut("t")
					.help("Change font")

					Button("Clear", systemImage: "eraser") {
						controller.view?.clear()
					}
					.keyboardShortcut("k")
					.help("Clear")

					Button("Show in Finder", systemImage: "folder") {
						NSWorkspace.shared.activateFileViewerSelecting([AppLog.url])
					}
					.help("Show in Finder")
				}
			}
	}
}

/// Lets the toolbar reach the terminal made by `LogTerminal`, and receives the choices of the font panel.
@MainActor
private final class LogViewController: NSObject {
	weak var view: LogTerminalView?

	func showFontPanel() {
		guard let view else {
			return
		}

		let fontManager = NSFontManager.shared

		// The panel is shared with the shell windows: take it over each time
		fontManager.target = self
		fontManager.action = #selector(selectFont(_:))
		fontManager.setSelectedFont(view.font, isMultiple: false)
		fontManager.orderFrontFontPanel(self)
	}

	@objc private func selectFont(_ fontManager: NSFontManager) {
		guard let view else {
			return
		}

		let font = fontManager.convert(view.font)

		view.changeLogFont(font)
		fontManager.setSelectedFont(font, isMultiple: false)
		Defaults.saveLogFont(font)
	}
}

private struct LogTerminal: NSViewRepresentable {
	let controller: LogViewController

	func makeNSView(context: Context) -> LogTerminalView {
		let view = LogTerminalView(logURL: AppLog.url, font: Defaults.currentLogFont())

		controller.view = view

		return view
	}

	func updateNSView(_ nsView: LogTerminalView, context: Context) {
	}
}
