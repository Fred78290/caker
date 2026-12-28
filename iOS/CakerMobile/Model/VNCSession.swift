//
//  VNCSession.swift
//  CakerMobile
//
//  A live VNC session on a VM: RoyalVNCKit connected to a loopback relay that goes through caked's VncTunnel.
//
import CakerMobileKit
import CoreGraphics
import Foundation
import Observation
import RoyalVNCKit

@MainActor
@Observable
final class VNCSession {
	enum State: Equatable {
		case idle
		case connecting
		case connected
		case failed(String)
		case closed
	}

	private(set) var state: State = .idle
	/// The screen has been shown at least once: losing it afterwards is a lost link, worth reconnecting by itself.
	@ObservationIgnored
	private(set) var hasConnected = false
	/// Size of the VM's display, in pixels.
	private(set) var framebufferSize: CGSize = .zero

	/// Receives every new picture of the screen. Set by the view; pictures don't go through SwiftUI.
	@ObservationIgnored
	var onFrame: ((CGImage) -> Void)?

	@ObservationIgnored
	private var relay: VNCRelay?
	@ObservationIgnored
	private var connection: VNCConnection?
	@ObservationIgnored
	private var proxy: VNCDelegateProxy?
	/// The language of the keyboard being typed on (`en-US`), so the VM gets the characters of that layout. Set by the view.
	@ObservationIgnored
	var keyboardLanguage: (@MainActor () -> String?)?
	@ObservationIgnored
	private var acceptsKeyboardLayout = false
	/// The layout the server was last told; nil until it is told one.
	@ObservationIgnored
	private var announcedLayout: VNCKeyboardLayout?
	/// Which connection attempt is current. `stop()` moves it on, so a start still waiting leaves the state alone.
	@ObservationIgnored
	private var attempt = 0

	let name: String

	init(name: String) {
		self.name = name
	}

	var isLost: Bool {
		hasConnected && (state == .closed || state.isFailure)
	}

	func start(with session: ServerSession) async {
		guard state == .idle || state == .closed || state.isFailure else {
			return
		}

		// What a lost connection left behind.
		tearDown()
		state = .connecting

		let attempt = attempt
		var started: VNCRelay?

		do {
			let endpoint = try await session.vncEndpoint(of: name)

			guard attempt == self.attempt else {
				return
			}

			guard let relay = session.vncRelay(for: name) else {
				throw CakedClientError.failed(String(localized: "Not connected"))
			}

			started = relay
			try await relay.start()

			guard attempt == self.attempt else {
				await relay.stop()
				return
			}

			self.relay = relay
			acceptsKeyboardLayout = endpoint.acceptsKeyboardLayout
			// The console may have been closed meanwhile: nothing would stop this connection.
			try Task.checkCancellation()

			if endpoint.width > 0, endpoint.height > 0 {
				framebufferSize = CGSize(width: endpoint.width, height: endpoint.height)
			}

			let settings = VNCConnection.Settings(
				isDebugLoggingEnabled: false,
				hostname: "127.0.0.1",
				port: UInt16(relay.port),
				isShared: true,
				isScalingEnabled: true,
				useDisplayLink: false,
				// Not .none: RoyalVNCKit drops every key event with it. The other modes are about macOS event taps;
				// on iOS they only let keys through.
				inputMode: .forwardKeyboardShortcutsEvenIfInUseLocally,
				isClipboardRedirectionEnabled: false,
				colorDepth: .depth24Bit,
				frameEncodings: VNCFrameEncodingType.defaultFrameEncodings
			)

			let proxy = VNCDelegateProxy(password: endpoint.password, owner: self, attempt: attempt)
			let connection = VNCConnection(settings: settings)

			connection.delegate = proxy
			self.proxy = proxy
			self.connection = connection
			connection.connect()
		} catch {
			// Only this attempt's relay: a newer one may be running.
			if attempt == self.attempt {
				state = .failed(ErrorText.describe(error))
				relay = nil
			}

			await started?.stop()
		}
	}

	/// One picture of the VM's screen over VNC: connects, keeps the last frame received `settle` after the first one (the full screen arrives ~0.2 s after connecting)
	/// (the first frame can still be partly drawn), disconnects. The failure says why there is no picture (the VM has
	/// no VNC server, the connection failed, nothing arrived in `timeout`).
	static func snapshot(of name: String, with session: ServerSession, settle: Duration = .milliseconds(400), timeout: Duration = .seconds(8)) async -> Result<CGImage, CakedClientError> {
		func outcome(_ image: CGImage?, _ reason: @autoclosure () -> String) -> Result<CGImage, CakedClientError> {
			image.map { .success($0) } ?? .failure(.failed(reason()))
		}

		final class Frames {
			var latest: CGImage?
			var firstAt: ContinuousClock.Instant?
		}

		let clock = ContinuousClock()
		let frames = Frames()
		let vnc = VNCSession(name: name)

		vnc.onFrame = { image in
			frames.latest = image

			if frames.firstAt == nil {
				frames.firstAt = clock.now
			}
		}

		defer {
			vnc.stop()
		}

		await vnc.start(with: session)

		let deadline = clock.now + timeout

		while clock.now < deadline, Task.isCancelled == false {
			switch vnc.state {
			case .failed(let reason):
				return .failure(.failed(reason))
			case .closed:
				return outcome(frames.latest, String(localized: "the VNC connection closed before any picture arrived"))
			default:
				break
			}

			if let first = frames.firstAt, clock.now - first >= settle {
				return outcome(frames.latest, String(localized: "no picture"))
			}

			try? await Task.sleep(for: .milliseconds(100))
		}

		let state: String

		switch vnc.state {
		case .connected:
			state = String(localized: "connected, but the VM sent no picture")
		case .connecting, .idle:
			state = String(localized: "the VNC connection didn't complete")
		default:
			state = String(describing: vnc.state)
		}

		return outcome(frames.latest, String(localized: "nothing in \(Int(timeout.components.seconds)) s: \(state)"))
	}

	func stop() {
		tearDown()

		if state != .closed && state.isFailure == false {
			state = .closed
		}
	}

	private func tearDown() {
		attempt += 1
		connection?.disconnect()
		connection = nil
		proxy = nil
		acceptsKeyboardLayout = false
		announcedLayout = nil

		if let relay {
			Task {
				await relay.stop()
			}
		}

		relay = nil
	}

	// MARK: - Called by the delegate proxy (main thread)

	fileprivate func connectionStateChanged(_ status: VNCConnection.Status, error: Error?, attempt: Int) {
		guard attempt == self.attempt else {
			return
		}

		switch status {
		case .connecting:
			state = .connecting
		case .connected:
			state = .connected
			hasConnected = true
		case .disconnecting:
			break
		case .disconnected:
			if let error {
				state = .failed(error.localizedDescription)
			} else if state != .closed {
				state = .closed
			}
		}
	}

	fileprivate func framebufferResized(_ size: CGSize) {
		framebufferSize = size
	}

	fileprivate func frame(_ image: CGImage) {
		onFrame?(image)
	}

	// MARK: - Input, in framebuffer pixels

	private func clamp(_ point: CGPoint) -> (UInt16, UInt16) {
		let x = min(max(point.x, 0), max(framebufferSize.width - 1, 0))
		let y = min(max(point.y, 0), max(framebufferSize.height - 1, 0))

		return (UInt16(x), UInt16(y))
	}

	func mouseMove(to point: CGPoint) {
		let (x, y) = clamp(point)

		connection?.mouseMove(x: x, y: y)
	}

	func mouseDown(_ button: VNCMouseButton, at point: CGPoint) {
		let (x, y) = clamp(point)

		connection?.mouseButtonDown(button, x: x, y: y)
	}

	func mouseUp(_ button: VNCMouseButton, at point: CGPoint) {
		let (x, y) = clamp(point)

		connection?.mouseButtonUp(button, x: x, y: y)
	}

	func click(_ button: VNCMouseButton, at point: CGPoint) {
		mouseDown(button, at: point)
		mouseUp(button, at: point)
	}

	func scroll(_ wheel: VNCMouseWheel, at point: CGPoint, steps: UInt32) {
		let (x, y) = clamp(point)

		connection?.mouseWheel(wheel, x: x, y: y, steps: steps)
	}

	func keyDown(_ key: VNCKeyCode) {
		announceKeyboardLayout()
		connection?.keyDown(key)
	}

	/// Tells the server which layout the keys come from, when it changed since the last key.
	private func announceKeyboardLayout() {
		guard acceptsKeyboardLayout, state == .connected, let connection,
			let layout = VNCKeyboardLayout(language: keyboardLanguage?()), layout != announcedLayout
		else {
			return
		}

		connection.keyDown(VNCKeyCode(layout.keysym))
		connection.keyUp(VNCKeyCode(layout.keysym))
		announcedLayout = layout
	}

	func keyUp(_ key: VNCKeyCode) {
		connection?.keyUp(key)
	}

	/// Types text, holding the given modifiers around each key.
	func type(_ text: String, modifiers: [VNCKeyCode] = []) {
		modifiers.forEach { keyDown($0) }

		for key in VNCKeyCode.keyCodesFrom(characters: text) {
			keyDown(key)
			keyUp(key)
		}

		modifiers.reversed().forEach { keyUp($0) }
	}

	func press(_ key: VNCKeyCode, modifiers: [VNCKeyCode] = []) {
		modifiers.forEach { keyDown($0) }
		keyDown(key)
		keyUp(key)
		modifiers.reversed().forEach { keyUp($0) }
	}

	/// Asks the VM to change its display to this size (pixels). Ignored by a guest that can't follow.
	func resizeDisplay(to size: CGSize) {
		// Even sides, width a multiple of 4 (see WindowsDisplayLimit.aligned on the Mac side).
		let width = (Int(size.width) / 4) * 4
		let height = (Int(size.height) / 2) * 2

		guard width >= 320, height >= 240 else {
			return
		}

		connection?.setDesktopSize(CGSize(width: width, height: height))
	}
}

private extension VNCSession.State {
	var isFailure: Bool {
		if case .failed = self {
			return true
		}

		return false
	}
}

/// RoyalVNCKit calls its delegate on its own threads. This hops to the main thread, and turns framebuffer updates into
/// pictures off the main thread, at most one in flight (updates arriving meanwhile are folded into the next picture).
private final class VNCDelegateProxy: NSObject, VNCConnectionDelegate, @unchecked Sendable {
	private let password: String?
	private weak var owner: VNCSession?
	private let attempt: Int
	private let renderQueue = DispatchQueue(label: "CakerMobile.VNCRender", qos: .userInteractive)
	private let lock = NSLock()
	private var rendering = false
	private var pending = false

	init(password: String?, owner: VNCSession, attempt: Int) {
		self.password = password
		self.owner = owner
		self.attempt = attempt
	}

	func connection(_ connection: VNCConnection, stateDidChange connectionState: VNCConnection.ConnectionState) {
		let status = connectionState.status
		let error = connectionState.error

		let attempt = attempt

		Task { @MainActor [weak owner] in
			owner?.connectionStateChanged(status, error: error, attempt: attempt)
		}
	}

	func connection(_ connection: VNCConnection, credentialFor authenticationType: VNCAuthenticationType, completion: @escaping (VNCCredential?) -> Void) {
		completion(VNCPasswordCredential(password: password ?? ""))
	}

	func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {
		resized(framebuffer)
		render(framebuffer)
	}

	func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) {
		resized(framebuffer)
		render(framebuffer)
	}

	func connection(_ connection: VNCConnection, didUpdateFramebuffer framebuffer: VNCFramebuffer, x: UInt16, y: UInt16, width: UInt16, height: UInt16) {
		render(framebuffer)
	}

	func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) {}

	private func resized(_ framebuffer: VNCFramebuffer) {
		let size = framebuffer.cgSize

		Task { @MainActor [weak owner] in
			owner?.framebufferResized(size)
		}
	}

	private func render(_ framebuffer: VNCFramebuffer) {
		let start: Bool = lock.withLock {
			if rendering {
				pending = true
				return false
			}

			rendering = true
			return true
		}

		guard start else {
			return
		}

		renderQueue.async { [weak self] in
			self?.renderLoop(framebuffer)
		}
	}

	private func renderLoop(_ framebuffer: VNCFramebuffer) {
		while true {
			if let image = framebuffer.cgImage {
				DispatchQueue.main.async { [weak owner] in
					MainActor.assumeIsolated {
						owner?.frame(image)
					}
				}
			}

			let again: Bool = lock.withLock {
				if pending {
					pending = false
					return true
				}

				rendering = false
				return false
			}

			if again == false {
				return
			}
		}
	}
}
