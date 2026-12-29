import AppKit
import Carbon
import Foundation
import GRPCLib
import RoyalVNCKit
import XCTest

@testable import CakedLib

/// A client that says which keyboard layout it types with gets the keys of that layout, whatever the Mac's own is.
@MainActor
final class VNCKeyboardLayoutTests: XCTestCase {
	private final class Guest: NSView {
		private(set) var keys: [(code: UInt16, shift: Bool)] = []

		override var acceptsFirstResponder: Bool { true }

		override func keyDown(with event: NSEvent) {
			keys.append((event.keyCode, event.modifierFlags.contains(.shift)))
		}
	}

	private final class Client: NSObject, RoyalVNCKit.VNCConnectionDelegate, @unchecked Sendable {
		var ready = false

		func connection(_ connection: RoyalVNCKit.VNCConnection, stateDidChange connectionState: RoyalVNCKit.VNCConnection.ConnectionState) {}
		func connection(_ connection: RoyalVNCKit.VNCConnection, credentialFor authenticationType: RoyalVNCKit.VNCAuthenticationType, completion: @escaping ((any RoyalVNCKit.VNCCredential)?) -> Void) { completion(nil) }
		func connection(_ connection: RoyalVNCKit.VNCConnection, didCreateFramebuffer framebuffer: RoyalVNCKit.VNCFramebuffer) { ready = true }
		func connection(_ connection: RoyalVNCKit.VNCConnection, didResizeFramebuffer framebuffer: RoyalVNCKit.VNCFramebuffer) {}
		func connection(_ connection: RoyalVNCKit.VNCConnection, didUpdateFramebuffer framebuffer: RoyalVNCKit.VNCFramebuffer, x: UInt16, y: UInt16, width: UInt16, height: UInt16) {}
		func connection(_ connection: RoyalVNCKit.VNCConnection, didUpdateCursor cursor: RoyalVNCKit.VNCCursor) {}
	}

	private func pump(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
		let end = Date().addingTimeInterval(seconds)

		while Date() < end && condition() == false {
			RunLoop.main.run(until: Date().addingTimeInterval(0.02))
		}
	}

	private func press(_ keysym: UInt32, on connection: RoyalVNCKit.VNCConnection) {
		connection.keyDown(RoyalVNCKit.VNCKeyCode(keysym))
		connection.keyUp(RoyalVNCKit.VNCKeyCode(keysym))
	}

	private func press(_ character: Character, on connection: RoyalVNCKit.VNCConnection) {
		for key in RoyalVNCKit.VNCKeyCode.withCharacter(character) {
			connection.keyDown(key)
			connection.keyUp(key)
		}
	}

	func testTheAnnouncedLayoutChoosesTheKeys() throws {
		let guest = Guest(frame: NSRect(x: 0, y: 0, width: 640, height: 480))

		guest.wantsLayer = true

		let server = try VNCServer(guest, name: "keyboard", password: nil, port: 0, allInet: false)

		try server.start()

		let client = Client()
		let settings = RoyalVNCKit.VNCConnection.Settings(
			isDebugLoggingEnabled: false, hostname: "127.0.0.1", port: server.port, isShared: true, isScalingEnabled: false, useDisplayLink: false,
			inputMode: .forwardKeyboardShortcutsEvenIfInUseLocally, isClipboardRedirectionEnabled: false, colorDepth: .depth24Bit, frameEncodings: .default)
		let connection = RoyalVNCKit.VNCConnection(settings: settings, logger: VNCConnectionLogger(false))

		connection.delegate = client
		connection.connect()

		defer {
			connection.disconnect()
			server.stop()
		}

		pump(5) { client.ready }
		XCTAssertTrue(client.ready, "the loopback VNC handshake did not complete")

		func typed(_ text: String, expecting count: Int) -> [(code: UInt16, shift: Bool)] {
			let before = guest.keys.count

			text.forEach { press($0, on: connection) }
			pump(3) { guest.keys.count >= before + count }
			pump(0.2)

			return Array(guest.keys.dropFirst(before))
		}

		press(VNCKeyboardLayout.us.keysym, on: connection)

		let us = typed("aqw;A~", expecting: 6)

		XCTAssertEqual(us.map { Int($0.code) }, [kVK_ANSI_A, kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_Semicolon, kVK_ANSI_A, kVK_ANSI_Grave])
		XCTAssertEqual(us.map(\.shift), [false, false, false, false, true, true])

		press(VNCKeyboardLayout.french.keysym, on: connection)

		// Same characters, the keys of a French keyboard: A and Q, W and Z are swapped, the digits need Shift (and never the keypad).
		let french = typed("aqw1", expecting: 4)

		XCTAssertEqual(french.map { Int($0.code) }, [kVK_ANSI_Q, kVK_ANSI_A, kVK_ANSI_Z, kVK_ANSI_1])
		XCTAssertEqual(french.map(\.shift), [false, false, false, true])

		// A character the layout doesn't have types nothing, and an emoji (no 16-bit key code) no longer crashes the server.
		XCTAssertEqual(RoyalVNCKit.VNCKeyCode.withCharacter("😀").map(\.rawValue), [0x1F600], "the client does send an emoji")
		press(VNCKeyboardLayout.us.keysym, on: connection)
		XCTAssertEqual(typed("é😀a", expecting: 1).map { Int($0.code) }, [kVK_ANSI_A])

		press(VNCKeyboardLayout.system.keysym, on: connection)
		XCTAssertEqual(typed("😀 ", expecting: 1).map { Int($0.code) }, [kVK_Space])
	}

	func testTheServerURLSaysItUnderstandsTheAnnouncement() throws {
		let server = try VNCServer(NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64)), name: "keyboard", password: "secret", port: 0, allInet: false)
		let url = try XCTUnwrap(server.urls.first)

		XCTAssertEqual(url.query(), "keyboard=1")
		XCTAssertEqual(url.password(), "secret")
		XCTAssertEqual(url.port, Int(server.port))
	}

	func testKeysymsAndLanguages() {
		for layout in VNCKeyboardLayout.allCases {
			XCTAssertEqual(VNCKeyboardLayout(keysym: layout.keysym), layout)
		}

		// A layout a later client knows and this one doesn't, and ordinary keys.
		XCTAssertEqual(VNCKeyboardLayout(keysym: 0x1CAF_0FFF), .system)
		XCTAssertNil(VNCKeyboardLayout(keysym: 0x61))
		XCTAssertNil(VNCKeyboardLayout(keysym: 0x1F600))

		let languages: [String: VNCKeyboardLayout] = [
			"en-US": .us, "en-GB": .british, "fr-FR": .french, "fr-CH": .swissFrench, "fr-CA": .canadianFrench, "nl-BE": .belgian, "de-DE": .german,
			"es-ES": .spanish, "es-MX": .latinAmerican, "pt-BR": .brazilian, "ru-RU": .system, "zh-Hans": .system,
		]

		for (language, layout) in languages {
			XCTAssertEqual(VNCKeyboardLayout(language: language), layout, language)
		}

		// Says nothing about a layout: the previous one stays.
		XCTAssertNil(VNCKeyboardLayout(language: "emoji"))
		XCTAssertNil(VNCKeyboardLayout(language: "dictation"))
		XCTAssertNil(VNCKeyboardLayout(language: nil))
	}

	func testEveryLayoutHasItsCharacters() {
		for layout in VNCKeyboardLayout.allCases {
			guard let id = layout.inputSourceID else {
				XCTAssertEqual(layout, .system)

				continue
			}

			let keys = KeyboardLayoutKeys(inputSourceID: id)

			XCTAssertNotNil(keys?["a"], id)
			XCTAssertNotNil(keys?["1"], id)
		}
	}
}
