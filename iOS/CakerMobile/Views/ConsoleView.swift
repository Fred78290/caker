//
//  ConsoleView.swift
//  CakerMobile
//
//  The VM's screen, live, over VNC, with touch, pointer and keyboard input.
//
import CakerMobileKit
import RoyalVNCKit
import SwiftUI
import UIKit

/// What the software keyboard does to the screen: the console itself never shrinks (that would also resize the VM's display).
enum ConsoleKeyboardMode: String, CaseIterable, Identifiable {
	/// The keyboard covers the bottom of the screen.
	case overlap
	/// The screen moves up, without being resized, so its bottom stays above the keyboard.
	case scroll

	var id: String { rawValue }

	var title: LocalizedStringKey {
		switch self {
		case .overlap: "Keyboard Covers the Screen"
		case .scroll: "Screen Scrolls Above the Keyboard"
		}
	}
}

struct ConsoleView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	@State private var vnc: VNCSession
	@State private var showKeyboard = false
	@State private var resetZoomToken = 0
	@State private var viewSize: CGSize = .zero
	/// Like Caker.app's window: the VM's display follows the console's size (and rotation), so the picture fills it.
	@AppStorage("ConsoleFitsVMDisplay") private var fitsVMDisplay = true
	@AppStorage("ConsoleKeyboardMode") private var keyboardMode = ConsoleKeyboardMode.scroll
	/// The last size asked for: asked once per console size, even if the guest settles on another one.
	@State private var requestedDisplaySize: CGSize?

	/// What decides the VM display size; a change restarts the (debounced) request.
	private struct FitRequest: Equatable {
		var viewSize: CGSize
		var connected: Bool
		var enabled: Bool
		var keyboardUp: Bool
	}

	init(session: ServerSession, name: String) {
		self.session = session
		self.name = name
		self._vnc = State(initialValue: VNCSession(name: name))
	}

	var body: some View {
		NavigationStack {
			ZStack {
				Color.black.ignoresSafeArea()

				VNCDisplay(vnc: vnc, showKeyboard: $showKeyboard, resetZoomToken: resetZoomToken, keyboardMode: keyboardMode)
					// The keyboard never shrinks the screen: it overlaps it, or the picture scrolls (see `ConsoleKeyboardMode`).
					.ignoresSafeArea(.keyboard)
					.onGeometryChange(for: CGSize.self) { $0.size } action: {
						// While the keyboard is up the console keeps the size it had: whatever the layout does meanwhile must not
						// reach the VM's display.
						if showKeyboard == false {
							viewSize = $0
						}
					}

				overlay
			}
			.ignoresSafeArea(.keyboard)
			.navigationTitle(name)
			.navigationBarTitleDisplayMode(.inline)
			.toolbarBackground(.visible, for: .navigationBar)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Done") {
						dismiss()
					}
				}

				ToolbarItemGroup(placement: .primaryAction) {
					Button {
						showKeyboard.toggle()
					} label: {
						Label("Keyboard", systemImage: showKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
					}
					.disabled(vnc.state != .connected)

					Menu {
						Button("Send Ctrl-Alt-Delete", systemImage: "command") {
							vnc.press(.forwardDelete, modifiers: [.control, .option])
						}

						Toggle(isOn: $fitsVMDisplay) {
							Label("Fit VM Display to the Screen", systemImage: "arrow.up.left.and.arrow.down.right")
						}

						Picker("Keyboard", selection: $keyboardMode) {
							ForEach(ConsoleKeyboardMode.allCases) { mode in
								Text(mode.title).tag(mode)
							}
						}

						Button("Reset Zoom", systemImage: "1.magnifyingglass") {
							resetZoomToken += 1
						}

						Divider()

						Button("Reconnect", systemImage: "arrow.triangle.2.circlepath") {
							vnc.stop()

							Task {
								await vnc.start(with: session)
							}
						}
					} label: {
						Label("More", systemImage: "ellipsis.circle")
					}
				}
			}
		}
		.task {
			await vnc.start(with: session)
		}
		.task(id: FitRequest(viewSize: viewSize, connected: vnc.state == .connected, enabled: fitsVMDisplay, keyboardUp: showKeyboard)) {
			await fitVMDisplay()
		}
		.onChange(of: fitsVMDisplay) {
			requestedDisplaySize = nil
		}
		.onDisappear {
			vnc.stop()
		}
	}

	/// Resizes the VM's display to the console once its size has settled (a rotation goes through several sizes).
	private func fitVMDisplay() async {
		guard fitsVMDisplay, showKeyboard == false, vnc.state == .connected, let target = ConsoleDisplayFit.size(for: viewSize, screenScale: UIScreen.main.scale) else {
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
				.tint(.white)
				.foregroundStyle(.white)
				.padding()
				.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
		case .failed(let reason):
			disconnected(String(localized: "Unable to show the screen of \(name)"), reason)
		case .closed:
			disconnected(String(localized: "Disconnected"), nil)
		case .connected:
			EmptyView()
		}
	}

	private func disconnected(_ title: String, _ reason: String?) -> some View {
		VStack(spacing: 12) {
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
			.buttonStyle(.borderedProminent)
		}
		.padding(24)
		.frame(maxWidth: 420)
		.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
		.padding()
	}
}

/// Hosts the UIKit view that draws the framebuffer and reads input.
private struct VNCDisplay: UIViewRepresentable {
	let vnc: VNCSession
	@Binding var showKeyboard: Bool
	let resetZoomToken: Int
	let keyboardMode: ConsoleKeyboardMode

	func makeUIView(context: Context) -> VNCDisplayView {
		let view = VNCDisplayView(vnc: vnc)

		view.onKeyboardHidden = {
			showKeyboard = false
		}

		return view
	}

	func updateUIView(_ view: VNCDisplayView, context: Context) {
		view.framebufferSize = vnc.framebufferSize
		view.keyboardMode = keyboardMode

		if showKeyboard, view.isFirstResponder == false {
			_ = view.becomeFirstResponder()
		} else if showKeyboard == false, view.isFirstResponder {
			_ = view.resignFirstResponder()
		}

		if view.resetZoomToken != resetZoomToken {
			view.resetZoomToken = resetZoomToken
			view.resetZoom()
		}
	}
}

/// Draws the VM's screen (aspect fit, with pinch zoom) and sends input:
/// - tap: left click; two-finger tap, long press or secondary click: right click;
/// - one-finger drag: left-button drag; pointer hover: mouse move;
/// - two-finger drag: scroll wheel (pans instead while zoomed in); trackpad/mouse scrolling: scroll wheel;
/// - pinch: zoom;
/// - keyboard (software, with Esc/Tab/Ctrl/Alt/arrow keys above it, or hardware).
final class VNCDisplayView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
	private let vnc: VNCSession
	/// The picture lives in a subview, not a bare sublayer, so the keyboard's animation can move it (UIKit only animates backing layers).
	private let imageHost = UIView()
	private var imageLayer: CALayer { imageHost.layer }
	private var zoom: CGFloat = 1
	private var offset: CGPoint = .zero
	private var dragButtonDown = false
	private var scrollRemainder: CGFloat = 0
	private var stickyControl = false
	private var stickyOption = false
	private var heldHardwareKeys: [UIKeyboardHIDUsage: [VNCKeyCode]] = [:]

	var onKeyboardHidden: (() -> Void)?
	var resetZoomToken = 0

	/// How much of the view the keyboard (with its key bar) covers.
	private var keyboardOverlap: CGFloat = 0
	/// How far the user moved the picture up while the keyboard is up; `nil` is the mode's own position (all the way up in scroll
	/// mode, not at all in overlap mode). Forgotten when the keyboard shows or hides.
	private var keyboardScroll: CGFloat?

	var keyboardMode: ConsoleKeyboardMode = .scroll {
		didSet {
			if keyboardMode != oldValue {
				keyboardScroll = nil
				setNeedsLayout()
			}
		}
	}

	var framebufferSize: CGSize = .zero {
		didSet {
			if framebufferSize != oldValue {
				setNeedsLayout()
			}
		}
	}

	init(vnc: VNCSession) {
		self.vnc = vnc
		super.init(frame: .zero)

		backgroundColor = .black
		isMultipleTouchEnabled = true
		clipsToBounds = true

		imageHost.isUserInteractionEnabled = false
		imageLayer.contentsGravity = .resize
		imageLayer.magnificationFilter = .linear
		addSubview(imageHost)

		vnc.onFrame = { [weak self] image in
			self?.imageLayer.contents = image
		}

		installGestures()

		NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	// MARK: - Layout and coordinates

	/// Where the whole framebuffer is drawn, in view points.
	private var imageFrame: CGRect {
		let frame = baseImageFrame

		return frame.offsetBy(dx: 0, dy: -keyboardShift(for: frame))
	}

	/// The same, before the keyboard moves it.
	private var baseImageFrame: CGRect {
		guard framebufferSize.width > 0, framebufferSize.height > 0, bounds.width > 0, bounds.height > 0 else {
			return bounds
		}

		let fit = min(bounds.width / framebufferSize.width, bounds.height / framebufferSize.height) * zoom
		let size = CGSize(width: framebufferSize.width * fit, height: framebufferSize.height * fit)

		return CGRect(x: (bounds.width - size.width) / 2 + offset.x, y: (bounds.height - size.height) / 2 + offset.y, width: size.width, height: size.height)
	}

	/// How far the picture can move up so that its bottom is above the keyboard (never more than the keyboard's height).
	private func maxKeyboardShift(for frame: CGRect) -> CGFloat {
		guard keyboardOverlap > 0 else {
			return 0
		}

		return min(max(frame.maxY - (bounds.height - keyboardOverlap), 0), keyboardOverlap)
	}

	/// How far the picture is moved up now: where the user left it, else the mode's own position.
	private func keyboardShift(for frame: CGRect) -> CGFloat {
		let maxShift = maxKeyboardShift(for: frame)

		guard maxShift > 0 else {
			return 0
		}

		return min(max(keyboardScroll ?? (keyboardMode == .scroll ? maxShift : 0), 0), maxShift)
	}

	@objc private func keyboardFrameChanged(_ notification: Notification) {
		guard let window, let info = notification.userInfo, let end = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
			return
		}

		let overlap: CGFloat

		if notification.name == UIResponder.keyboardWillHideNotification {
			overlap = 0
		} else {
			let covered = convert(window.convert(end, from: nil), from: window).intersection(bounds)

			overlap = covered.isNull ? 0 : covered.height
		}

		guard overlap != keyboardOverlap else {
			return
		}

		let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0.25
		let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? UInt(UIView.AnimationCurve.easeInOut.rawValue)

		keyboardOverlap = overlap
		keyboardScroll = nil
		setNeedsLayout()
		// The same duration and curve as the keyboard, so the picture moves with it.
		UIView.animate(withDuration: duration, delay: 0, options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]) {
			self.layoutIfNeeded()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		clampOffset()
		imageHost.frame = imageFrame
	}

	/// A view point in framebuffer pixels.
	private func framebufferPoint(_ point: CGPoint) -> CGPoint {
		let frame = imageFrame

		guard frame.width > 0, frame.height > 0 else {
			return .zero
		}

		return CGPoint(
			x: (point.x - frame.minX) / frame.width * framebufferSize.width,
			y: (point.y - frame.minY) / frame.height * framebufferSize.height
		)
	}

	/// Keeps the zoomed picture over the view: no black band appears on a side the picture is larger than.
	private func clampOffset() {
		guard framebufferSize.width > 0, bounds.width > 0 else {
			return
		}

		let fit = min(bounds.width / framebufferSize.width, bounds.height / framebufferSize.height) * zoom
		let maxX = max((framebufferSize.width * fit - bounds.width) / 2, 0)
		let maxY = max((framebufferSize.height * fit - bounds.height) / 2, 0)

		offset.x = min(max(offset.x, -maxX), maxX)
		offset.y = min(max(offset.y, -maxY), maxY)
	}

	func resetZoom() {
		zoom = 1
		offset = .zero
		setNeedsLayout()
	}

	// MARK: - Gestures

	private func installGestures() {
		let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))

		let secondaryClick = UITapGestureRecognizer(target: self, action: #selector(handleRightClick(_:)))
		secondaryClick.buttonMaskRequired = .secondary

		let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleRightClick(_:)))
		twoFingerTap.numberOfTouchesRequired = 2

		let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
		longPress.minimumPressDuration = 0.6
		longPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

		let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
		drag.maximumNumberOfTouches = 1

		let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
		twoFingerPan.minimumNumberOfTouches = 2
		twoFingerPan.maximumNumberOfTouches = 2

		// Trackpad and mouse wheel scrolling (no touches).
		let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
		scroll.allowedScrollTypesMask = .all
		scroll.maximumNumberOfTouches = 0

		let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
		let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))

		tap.require(toFail: twoFingerTap)
		drag.require(toFail: longPress)

		for recognizer in [tap, secondaryClick, twoFingerTap, longPress, drag, twoFingerPan, scroll, pinch, hover] {
			recognizer.delegate = self
			addGestureRecognizer(recognizer)
		}
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
		// Pinch and two-finger pan together: zoom and move at once.
		(gestureRecognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
			|| (gestureRecognizer is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
			|| gestureRecognizer is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer
	}

	@objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
		let point = framebufferPoint(recognizer.location(in: self))

		vnc.mouseMove(to: point)
		vnc.click(.left, at: point)
	}

	@objc private func handleRightClick(_ recognizer: UITapGestureRecognizer) {
		let point = framebufferPoint(recognizer.location(in: self))

		vnc.mouseMove(to: point)
		vnc.click(.right, at: point)
	}

	@objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
		guard recognizer.state == .began else {
			return
		}

		let point = framebufferPoint(recognizer.location(in: self))

		UIImpactFeedbackGenerator(style: .medium).impactOccurred()
		vnc.mouseMove(to: point)
		vnc.click(.right, at: point)
	}

	@objc private func handleDrag(_ recognizer: UIPanGestureRecognizer) {
		let point = framebufferPoint(recognizer.location(in: self))

		switch recognizer.state {
		case .began:
			dragButtonDown = true
			vnc.mouseMove(to: point)
			vnc.mouseDown(.left, at: point)
		case .changed:
			vnc.mouseMove(to: point)
		case .ended, .cancelled, .failed:
			if dragButtonDown {
				dragButtonDown = false
				vnc.mouseUp(.left, at: point)
			}
		default:
			break
		}
	}

	@objc private func handleTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
		let translation = recognizer.translation(in: self)

		if zoom > 1.01 {
			offset.x += translation.x
			offset.y += translation.y
			recognizer.setTranslation(.zero, in: self)
			setNeedsLayout()
		} else if maxKeyboardShift(for: baseImageFrame) > 0 {
			// The keyboard covers part of the picture: the fingers move the picture above it, to reach the input.
			let frame = baseImageFrame

			keyboardScroll = min(max(keyboardShift(for: frame) - translation.y, 0), maxKeyboardShift(for: frame))
			recognizer.setTranslation(.zero, in: self)
			setNeedsLayout()
		} else {
			scrollWheel(by: translation.y, at: recognizer.location(in: self))
			recognizer.setTranslation(.zero, in: self)
		}

		if recognizer.state == .ended {
			scrollRemainder = 0
		}
	}

	@objc private func handleScroll(_ recognizer: UIPanGestureRecognizer) {
		scrollWheel(by: recognizer.translation(in: self).y, at: recognizer.location(in: self))
		recognizer.setTranslation(.zero, in: self)

		if recognizer.state == .ended {
			scrollRemainder = 0
		}
	}

	/// One wheel step per 20 points of finger travel; content follows the fingers, like a scroll view.
	private func scrollWheel(by deltaY: CGFloat, at location: CGPoint) {
		scrollRemainder += deltaY

		let steps = Int(scrollRemainder / 20)

		guard steps != 0 else {
			return
		}

		scrollRemainder -= CGFloat(steps) * 20
		vnc.scroll(steps > 0 ? .up : .down, at: framebufferPoint(location), steps: UInt32(abs(steps)))
	}

	@objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
		guard recognizer.state == .changed || recognizer.state == .ended else {
			return
		}

		let location = recognizer.location(in: self)
		let newZoom = min(max(zoom * recognizer.scale, 1), 5)
		let factor = newZoom / zoom
		let center = CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)

		// Keep the point under the fingers where it is.
		offset.x += (center.x - location.x) * (factor - 1)
		offset.y += (center.y - location.y) * (factor - 1)
		zoom = newZoom
		recognizer.scale = 1

		if zoom <= 1.001 {
			offset = .zero
		}

		setNeedsLayout()
	}

	@objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
		if recognizer.state == .began || recognizer.state == .changed {
			vnc.mouseMove(to: framebufferPoint(recognizer.location(in: self)))
		}
	}

	// MARK: - Keyboard

	override var canBecomeFirstResponder: Bool { true }

	override func resignFirstResponder() -> Bool {
		let resigned = super.resignFirstResponder()

		if resigned {
			onKeyboardHidden?()
		}

		return resigned
	}

	var hasText: Bool { true }
	var autocorrectionType: UITextAutocorrectionType = .no
	var autocapitalizationType: UITextAutocapitalizationType = .none
	var spellCheckingType: UITextSpellCheckingType = .no
	var smartQuotesType: UITextSmartQuotesType = .no
	var smartDashesType: UITextSmartDashesType = .no
	var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
	var keyboardType: UIKeyboardType = .asciiCapable

	private var stickyModifiers: [VNCKeyCode] {
		(stickyControl ? [VNCKeyCode.control] : []) + (stickyOption ? [VNCKeyCode.option] : [])
	}

	func insertText(_ text: String) {
		for character in text {
			if character == "\n" {
				vnc.press(.return, modifiers: stickyModifiers)
			} else {
				vnc.type(String(character), modifiers: stickyModifiers)
			}
		}

		clearStickyModifiers()
	}

	func deleteBackward() {
		vnc.press(.delete, modifiers: stickyModifiers)
		clearStickyModifiers()
	}

	private func clearStickyModifiers() {
		guard stickyControl || stickyOption else {
			return
		}

		stickyControl = false
		stickyOption = false
		updateAccessoryButtons()
	}

	// Keys a software keyboard doesn't have.
	private lazy var accessoryBar: UIToolbar = {
		let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))

		func key(_ title: String, _ key: VNCKeyCode) -> UIBarButtonItem {
			UIBarButtonItem(title: title, primaryAction: UIAction { [weak self] _ in
				guard let self else { return }
				MainActor.assumeIsolated {
					self.vnc.press(key, modifiers: self.stickyModifiers)
					self.clearStickyModifiers()
				}
			})
		}

		func image(_ systemName: String, _ key: VNCKeyCode) -> UIBarButtonItem {
			UIBarButtonItem(image: UIImage(systemName: systemName), primaryAction: UIAction { [weak self] _ in
				guard let self else { return }
				MainActor.assumeIsolated {
					self.vnc.press(key, modifiers: self.stickyModifiers)
					self.clearStickyModifiers()
				}
			})
		}

		controlButton.primaryAction = UIAction(title: "Ctrl") { [weak self] _ in
			self?.stickyControl.toggle()
			self?.updateAccessoryButtons()
		}

		optionButton.primaryAction = UIAction(title: "Alt") { [weak self] _ in
			self?.stickyOption.toggle()
			self?.updateAccessoryButtons()
		}

		let hide = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), primaryAction: UIAction { [weak self] _ in
			_ = self?.resignFirstResponder()
		})

		bar.items = [
			key("Esc", .escape),
			key("Tab", .tab),
			controlButton,
			optionButton,
			.flexibleSpace(),
			image("arrow.left", .leftArrow),
			image("arrow.up", .upArrow),
			image("arrow.down", .downArrow),
			image("arrow.right", .rightArrow),
			.flexibleSpace(),
			hide,
		]

		bar.sizeToFit()

		return bar
	}()

	private let controlButton = UIBarButtonItem()
	private let optionButton = UIBarButtonItem()

	private func updateAccessoryButtons() {
		controlButton.isSelected = stickyControl
		optionButton.isSelected = stickyOption
	}

	override var inputAccessoryView: UIView? {
		accessoryBar
	}

	// Hardware keyboard: modifiers, special keys and shortcuts go here; plain characters go through insertText.

	private static let specialKeys: [UIKeyboardHIDUsage: VNCKeyCode] = [
		.keyboardReturnOrEnter: .return,
		.keyboardEscape: .escape,
		.keyboardDeleteOrBackspace: .delete,
		.keyboardDeleteForward: .forwardDelete,
		.keyboardTab: .tab,
		.keyboardLeftArrow: .leftArrow,
		.keyboardRightArrow: .rightArrow,
		.keyboardUpArrow: .upArrow,
		.keyboardDownArrow: .downArrow,
		.keyboardHome: .home,
		.keyboardEnd: .end,
		.keyboardPageUp: .pageUp,
		.keyboardPageDown: .pageDown,
		.keyboardInsert: .insert,
		.keyboardF1: .f1, .keyboardF2: .f2, .keyboardF3: .f3, .keyboardF4: .f4,
		.keyboardF5: .f5, .keyboardF6: .f6, .keyboardF7: .f7, .keyboardF8: .f8,
		.keyboardF9: .f9, .keyboardF10: .f10, .keyboardF11: .f11, .keyboardF12: .f12,
	]

	private static let modifierKeys: [UIKeyboardHIDUsage: VNCKeyCode] = [
		.keyboardLeftShift: .shift,
		.keyboardRightShift: .rightShift,
		.keyboardLeftControl: .control,
		.keyboardRightControl: .rightControl,
		.keyboardLeftAlt: .option,
		.keyboardRightAlt: .rightOption,
		.keyboardLeftGUI: .command,
		.keyboardRightGUI: .rightCommand,
	]

	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		var unhandled = Set<UIPress>()

		for press in presses {
			guard let key = press.key else {
				unhandled.insert(press)
				continue
			}

			var codes: [VNCKeyCode]

			if let modifier = Self.modifierKeys[key.keyCode] {
				codes = [modifier]
			} else if let special = Self.specialKeys[key.keyCode] {
				codes = [special]
			} else if key.modifierFlags.intersection([.control, .alternate, .command]).isEmpty == false, key.charactersIgnoringModifiers.isEmpty == false {
				// A shortcut (Ctrl-C...): the modifiers are already down on the VM, send the bare key.
				codes = VNCKeyCode.keyCodesFrom(characters: key.charactersIgnoringModifiers)
			} else {
				unhandled.insert(press)
				continue
			}

			codes.forEach { vnc.keyDown($0) }
			heldHardwareKeys[key.keyCode] = codes
		}

		if unhandled.isEmpty == false {
			super.pressesBegan(unhandled, with: event)
		}
	}

	override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		releaseHardware(presses)
		super.pressesEnded(presses, with: event)
	}

	override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		releaseHardware(presses)
		super.pressesCancelled(presses, with: event)
	}

	private func releaseHardware(_ presses: Set<UIPress>) {
		for press in presses {
			guard let key = press.key, let codes = heldHardwareKeys.removeValue(forKey: key.keyCode) else {
				continue
			}

			codes.reversed().forEach { vnc.keyUp($0) }
		}
	}
}
