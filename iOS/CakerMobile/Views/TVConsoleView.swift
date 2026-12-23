//
//  TVConsoleView.swift
//  CakerMobile
//
//  The VM's screen, live, over VNC, on Apple TV. The remote moves a pointer (swipe), clicks (click) and sends arrows; a
//  hardware keyboard types; Play/Pause opens the rest, including a text field for the on-screen keyboard.
//
#if os(tvOS)
import CakerMobileKit
import RoyalVNCKit
import SwiftUI
import UIKit

struct ConsoleView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	@State private var vnc: VNCSession
	@State private var viewSize: CGSize = .zero
	@State private var showActions = false
	@State private var showText = false
	@State private var text = ""
	@State private var showHint = true
	/// Like Caker.app's window: the VM's display follows the screen, so the picture fills it.
	@AppStorage("ConsoleFitsVMDisplay") private var fitsVMDisplay = true
	@State private var requestedDisplaySize: CGSize?
	/// Commands of the dialog for the screen view, which knows where the pointer is.
	@State private var command: TVScreenCommand?

	private struct FitRequest: Equatable {
		var viewSize: CGSize
		var connected: Bool
		var enabled: Bool
	}

	init(session: ServerSession, name: String) {
		self.session = session
		self.name = name
		self._vnc = State(initialValue: VNCSession(name: name))
	}

	var body: some View {
		ZStack {
			Color.black.ignoresSafeArea()

			TVScreen(vnc: vnc, command: command, onMenu: { showActions = true })
				// Measured before it is extended: the VM's display follows the whole screen, not the safe area.
				.onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
				.ignoresSafeArea()

			overlay

			if showHint, vnc.state == .connected {
				Text("Swipe to move the pointer, click to click, press Play/Pause for the keyboard and more.")
					.font(.callout)
					.padding()
					.background(.ultraThinMaterial, in: Capsule())
					.frame(maxHeight: .infinity, alignment: .bottom)
					.task {
						try? await Task.sleep(for: .seconds(5))
						showHint = false
					}
			}
		}
		.confirmationDialog(name, isPresented: $showActions, titleVisibility: .visible) {
			// First, so that leaving doesn't need a scroll through the menu.
			Button("Close Console") { dismiss() }

			Button("Type Text…") {
				text = ""
				showText = true
			}

			Button("Right Click") { send(.rightClick) }
			Button("Double Click") { send(.doubleClick) }
			Button("Return") { vnc.press(.return) }
			Button("Escape") { vnc.press(.escape) }
			Button("Tab") { vnc.press(.tab) }
			Button("Delete") { vnc.press(.delete) }
			Button("Control-C") { vnc.type("c", modifiers: [.control]) }
			Button("Scroll Up") { send(.scrollUp) }
			Button("Scroll Down") { send(.scrollDown) }
			Button("Send Ctrl-Alt-Delete") { vnc.press(.forwardDelete, modifiers: [.control, .option]) }

			Button(fitsVMDisplay ? "Keep the VM's Display Size" : "Fit VM Display to the Screen") {
				fitsVMDisplay.toggle()
				requestedDisplaySize = nil
			}

			Button("Reconnect") {
				vnc.stop()

				Task {
					await vnc.start(with: session)
				}
			}
		}
		.alert("Type Text", isPresented: $showText) {
			TextField("Text", text: $text)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()

			Button("Send") { vnc.type(text) }

			Button("Send and Return") {
				vnc.type(text)
				vnc.press(.return)
			}

			Button("Cancel", role: .cancel) {}
		}
		.task {
			await vnc.start(with: session)
			await reconnectWhenLost()
		}
		.task(id: FitRequest(viewSize: viewSize, connected: vnc.state == .connected, enabled: fitsVMDisplay)) {
			await fitVMDisplay()
		}
		.onDisappear {
			vnc.stop()
		}
	}

	private func send(_ action: TVScreenCommand.Action) {
		command = TVScreenCommand(action: action)
	}

	/// Shows the screen again after the link to it was lost, once the VM can be reached.
	private func reconnectWhenLost() async {
		while Task.isCancelled == false {
			try? await Task.sleep(for: .seconds(3))

			guard Task.isCancelled == false, vnc.isLost, await session.availability(of: name) == .ready, Task.isCancelled == false else {
				continue
			}

			requestedDisplaySize = nil
			await vnc.start(with: session)
		}
	}

	private func fitVMDisplay() async {
		guard fitsVMDisplay, vnc.state == .connected, let target = ConsoleDisplayFit.size(for: viewSize, screenScale: UIScreen.main.scale) else {
			return
		}

		try? await Task.sleep(for: .milliseconds(500))

		guard Task.isCancelled == false, target != vnc.framebufferSize, target != requestedDisplaySize else {
			return
		}

		requestedDisplaySize = target
		vnc.resizeDisplay(to: target)
	}

	@ViewBuilder
	private var overlay: some View {
		switch vnc.state {
		case .idle, .connecting:
			ProgressView("Connecting to \(name)…")
				.padding()
				.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
		case .failed(let reason):
			disconnected(String(localized: "Unable to show the screen of \(name)"), reason)
		case .closed:
			disconnected(String(localized: "Disconnected"), nil)
		case .connected:
			EmptyView()
		}
	}

	private func disconnected(_ title: String, _ reason: String?) -> some View {
		VStack(spacing: 24) {
			Image(systemName: "display.trianglebadge.exclamationmark")
				.font(.largeTitle)

			Text(title)
				.font(.headline)

			if let reason {
				Text(reason)
					.font(.callout)
					.multilineTextAlignment(.center)
					.foregroundStyle(.secondary)
			}

			Button("Reconnect") {
				Task {
					await vnc.start(with: session)
				}
			}
		}
		.padding(48)
		.frame(maxWidth: 900)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
	}
}

/// One action asked from the dialog; a new value is a new request.
private struct TVScreenCommand: Equatable {
	enum Action {
		case rightClick, doubleClick, scrollUp, scrollDown
	}

	let id = UUID()
	let action: Action
}

private struct TVScreen: UIViewRepresentable {
	let vnc: VNCSession
	let command: TVScreenCommand?
	let onMenu: () -> Void

	func makeUIView(context: Context) -> TVScreenView {
		TVScreenView(vnc: vnc)
	}

	func updateUIView(_ view: TVScreenView, context: Context) {
		view.onMenu = onMenu
		view.framebufferSize = vnc.framebufferSize

		if let command {
			view.perform(command)
		}
	}
}

/// Draws the VM's screen (aspect fit) and the pointer the remote moves.
private final class TVScreenView: RemoteInputView {
	private let vnc: VNCSession
	private let imageHost = UIView()
	private let pointer = CAShapeLayer()
	/// In framebuffer pixels.
	private var position: CGPoint = .zero
	private var performed: UUID?
	/// The arrow of the remote that is held on the VM.
	private var heldArrow: VNCKeyCode?
	private var heldKeys: [UIKeyboardHIDUsage: [VNCKeyCode]] = [:]

	var onMenu: (() -> Void)?

	var framebufferSize: CGSize = .zero {
		didSet {
			if framebufferSize != oldValue {
				position = CGPoint(x: framebufferSize.width / 2, y: framebufferSize.height / 2)
				setNeedsLayout()
			}
		}
	}

	init(vnc: VNCSession) {
		self.vnc = vnc
		super.init(frame: .zero)

		backgroundColor = .black
		imageHost.isUserInteractionEnabled = false
		imageHost.layer.contentsGravity = .resize
		addSubview(imageHost)

		pointer.path = UIBezierPath(ovalIn: CGRect(x: -9, y: -9, width: 18, height: 18)).cgPath
		pointer.fillColor = UIColor.systemYellow.withAlphaComponent(0.8).cgColor
		pointer.strokeColor = UIColor.black.cgColor
		pointer.lineWidth = 2
		layer.addSublayer(pointer)

		vnc.onFrame = { [weak self] image in
			self?.imageHost.layer.contents = image
		}

		let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

		pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
		addGestureRecognizer(pan)

		onPress = { [weak self] type in
			self?.press(type) ?? false
		}

		onKey = { [weak self] key, down in
			self?.key(key, down: down)
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	private var imageFrame: CGRect {
		guard framebufferSize.width > 0, framebufferSize.height > 0, bounds.width > 0, bounds.height > 0 else {
			return bounds
		}

		let fit = min(bounds.width / framebufferSize.width, bounds.height / framebufferSize.height)
		let size = CGSize(width: framebufferSize.width * fit, height: framebufferSize.height * fit)

		return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		imageHost.frame = imageFrame
		placePointer()
	}

	private func placePointer() {
		let frame = imageFrame

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		pointer.isHidden = framebufferSize == .zero

		if framebufferSize.width > 0, framebufferSize.height > 0 {
			pointer.position = CGPoint(
				x: frame.minX + position.x / framebufferSize.width * frame.width,
				y: frame.minY + position.y / framebufferSize.height * frame.height)
		}

		CATransaction.commit()
	}

	@objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
		guard framebufferSize.width > 0, bounds.width > 0 else {
			return
		}

		let translation = recognizer.translation(in: self)
		let velocity = recognizer.velocity(in: self)
		// Slow swipes are precise, fast ones cross the screen.
		let speed = min(hypot(velocity.x, velocity.y) / 3000, 1)
		let factor = framebufferSize.width / bounds.width * (0.25 + 0.75 * speed)

		recognizer.setTranslation(.zero, in: self)
		position.x = min(max(position.x + translation.x * factor, 0), framebufferSize.width - 1)
		position.y = min(max(position.y + translation.y * factor, 0), framebufferSize.height - 1)
		placePointer()
		vnc.mouseMove(to: position)
	}

	private func press(_ type: UIPress.PressType) -> Bool {
		// Without a screen the buttons belong to the views over this one.
		guard vnc.state == .connected else {
			return false
		}

		switch type {
		case .select:
			vnc.mouseMove(to: position)
			vnc.click(.left, at: position)
		case .playPause:
			onMenu?()
		case .upArrow:
			vnc.press(.upArrow)
		case .downArrow:
			vnc.press(.downArrow)
		case .leftArrow:
			vnc.press(.leftArrow)
		case .rightArrow:
			vnc.press(.rightArrow)
		default:
			return false
		}

		return true
	}

	private func key(_ key: UIKey, down: Bool) {
		guard down else {
			heldKeys.removeValue(forKey: key.keyCode)?.reversed().forEach { vnc.keyUp($0) }
			return
		}

		let codes = VNCKeyCode.hardwareCodes(for: key) ?? VNCKeyCode.keyCodesFrom(characters: key.characters)

		codes.forEach { vnc.keyDown($0) }
		heldKeys[key.keyCode] = codes
	}

	func perform(_ command: TVScreenCommand) {
		guard performed != command.id else {
			return
		}

		performed = command.id
		vnc.mouseMove(to: position)

		switch command.action {
		case .rightClick:
			vnc.click(.right, at: position)
		case .doubleClick:
			vnc.click(.left, at: position)
			vnc.click(.left, at: position)
		case .scrollUp:
			vnc.scroll(.up, at: position, steps: 5)
		case .scrollDown:
			vnc.scroll(.down, at: position, steps: 5)
		}
	}
}
#endif
