//
//  LogTerminalView.swift
//  Caker
//

import AppKit
import SwiftTerm

/// A read-only terminal that follows a log file.
public final class LogTerminalView: TerminalView, TerminalViewDelegate {
	private static let pollInterval: TimeInterval = 0.5
	private static let scrollbackLines = 10_000

	private let tail: LogFileTail
	private var formatter = LogTerminalFormatter()
	private var timer: Timer?

	public init(logURL: URL, font: NSFont, frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 500)) {
		self.tail = LogFileTail(url: logURL)

		super.init(frame: frame, font: font)

		self.terminalDelegate = self
		self.changeScrollback(Self.scrollbackLines)
		self.applyColors()
		// No cursor: nothing is typed here
		self.feed(text: "\u{1B}[?25l")
	}

	public required init?(coder: NSCoder) {
		fatalError("Unimplemented")
	}

	/// Shows what was written to the file since the previous call.
	public func readLog() {
		let text = formatter.append(tail.read())

		if text.isEmpty == false {
			feed(text: text)
		}
	}

	/// Changes the font of the view, and the number of columns with it.
	public func changeLogFont(_ font: NSFont) {
		self.font = font
		// Changing the font alone counts the columns under the scroller: resize to leave it its room
		self.setFrameSize(frame.size)
	}

	/// Empties the view, the file is left as it is.
	public func clear() {
		feed(text: "\u{1B}[3J\u{1B}[H\u{1B}[2J")
	}

	public func showFindBar() {
		let item = NSMenuItem()

		item.tag = NSTextFinder.Action.showFindInterface.rawValue

		performTextFinderAction(item)
	}

	public override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()

		timer?.invalidate()
		timer = nil

		guard window != nil else {
			return
		}

		applyColors()
		readLog()

		let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] timer in
			MainActor.assumeIsolated {
				guard let self else {
					timer.invalidate()
					return
				}

				// A closed window keeps its views: don't read for nobody, the next read catches up.
				if self.window?.isVisible == true {
					self.readLog()
				}
			}
		}

		// .common: keep following while a menu is open or the window is resized
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
	}

	public override func viewDidChangeEffectiveAppearance() {
		super.viewDidChangeEffectiveAppearance()
		applyColors()
	}

	private func applyColors() {
		effectiveAppearance.performAsCurrentDrawingAppearance {
			let background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .black

			self.nativeBackgroundColor = background
			self.nativeForegroundColor = NSColor.textColor.usingColorSpace(.sRGB) ?? .white
			self.layer?.backgroundColor = background.cgColor
		}

		getTerminal().updateFullScreen()
		needsDisplay = true
	}

	// MARK: - Read-only

	public override func paste(_ sender: Any) {
	}

	// SwiftTerm prints the items it doesn't know, which would add a line to the log at every menu validation.
	public override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
		switch item.action {
		case #selector(copy(_:)), #selector(selectAll(_:)), #selector(performFindPanelAction(_:)), #selector(performTextFinderAction(_:)):
			return super.validateUserInterfaceItem(item)
		default:
			return false
		}
	}

	public func send(source: TerminalView, data: ArraySlice<UInt8>) {
	}

	public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
	}

	public func setTerminalTitle(source: TerminalView, title: String) {
	}

	public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
	}

	public func scrolled(source: TerminalView, position: Double) {
	}

	public func clipboardCopy(source: TerminalView, content: Data) {
		if let string = String(bytes: content, encoding: .utf8) {
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(string, forType: .string)
		}
	}

	public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
	}
}
