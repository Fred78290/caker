import AppKit
import Carbon
import Foundation
import RoyalVNCKit
import CakeAgentLib
import GRPCLib

let kVK_ANSI_Exclam = kVK_ANSI_1
let kVK_ANSI_Number = kVK_ANSI_3
let kVK_ANSI_Dollar = kVK_ANSI_4
let kVK_ANSI_Percent = kVK_ANSI_5
let kVK_ANSI_Ampersand = kVK_ANSI_7
let kVK_ANSI_LeftParen = kVK_ANSI_9
let kVK_ANSI_RightParen = kVK_ANSI_0
let kVK_ANSI_Asterisk = kVK_ANSI_8
let kVK_ANSI_Plus = kVK_ANSI_Equal
let kVK_ANSI_Caret = kVK_ANSI_6
let kVK_ANSI_Underscore = kVK_ANSI_Minus

// Source - https://stackoverflow.com/a
// Posted by jjrscott, modified by community. See post 'Timeline' for change history
// Retrieved 2025-12-05, License - CC BY-SA 4.0

//
//  CGKeyCodeInitializers.swift
//
//  Created by John Scott on 09/02/2022.
//

typealias HandleKeyMapping = (_ keyCode: CGKeyCode, _ event: NSEvent.ModifierFlags, _ characters: String?, _ charactersIgnoringModifiers: String?) -> Void

protocol Keymapper {
	func setupKeyMapper() throws
	func mapVNCKey(_ vncKey: UInt32, isDown: Bool, sendKeyEvent: HandleKeyMapping)
	/// Maps the characters received from now on for this layout.
	func useKeyboardLayout(_ layout: VNCKeyboardLayout)
}

extension Keymapper {
	func useKeyboardLayout(_ layout: VNCKeyboardLayout) {}
}

func newKeyMapper() -> Keymapper {
	VNCKeyMapper()
}

extension VNCKeyboardLayout {
	/// Apple's layout with these characters; nil for the Mac's own.
	var inputSourceID: String? {
		let name: String

		switch self {
		case .system: return nil
		case .us: name = "US"
		case .british: name = "British"
		case .irish: name = "Irish"
		case .french: name = "French"
		case .belgian: name = "Belgian"
		case .swissFrench: name = "SwissFrench"
		case .canadianFrench: name = "Canadian-CSA"
		case .german: name = "German"
		case .austrian: name = "Austrian"
		case .swissGerman: name = "SwissGerman"
		case .spanish: name = "Spanish-ISO"
		case .latinAmerican: name = "LatinAmerican"
		case .italian: name = "Italian-Pro"
		case .portuguese: name = "Portuguese"
		case .brazilian: name = "Brazilian-ABNT2"
		case .dutch: name = "Dutch"
		case .danish: name = "Danish"
		case .norwegian: name = "Norwegian"
		case .swedish: name = "Swedish-Pro"
		case .finnish: name = "Finnish"
		case .polish: name = "PolishPro"
		}

		return "com.apple.keylayout." + name
	}
}

/// The key and modifiers that type each character of one of macOS's keyboard layouts, installed or not. Call on the main
/// thread (Text Input Sources).
struct KeyboardLayoutKeys {
	struct Key: Equatable {
		let keyCode: CGKeyCode
		let modifiers: NSEvent.ModifierFlags
	}

	/// Apple's ANSI keyboard, so the result doesn't depend on the keyboard plugged into the Mac.
	private static let keyboardType: UInt32 = 40

	/// The keypad's digits and operators: a guest may read them as arrows (Num Lock off), so they are never used.
	private static let keypad: Set<Int> = [
		kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadClear, kVK_ANSI_KeypadDivide, kVK_ANSI_KeypadEnter,
		kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals, kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
		kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9, kVK_JIS_KeypadComma,
	]

	private let keys: [String: Key]

	init?(inputSourceID: String) {
		let filter = [kTISPropertyInputSourceID as String: inputSourceID] as CFDictionary

		guard let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
			let source = sources.first,
			let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
		else {
			return nil
		}

		let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
		// Fewest modifiers first: a character keeps the simplest way to type it.
		let levels: [(NSEvent.ModifierFlags, Int)] = [([], 0), (.shift, shiftKey), (.option, optionKey), (NSEvent.ModifierFlags.shift.union(.option), shiftKey | optionKey)]
		var keys: [String: Key] = [:]

		data.withUnsafeBytes { buffer in
			guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
				return
			}

			for (modifiers, carbonModifiers) in levels {
				for keyCode in 0..<128 where Self.keypad.contains(keyCode) == false {
					var deadKeyState: UInt32 = 0
					var length = 0
					var characters = [UniChar](repeating: 0, count: 4)
					let status = UCKeyTranslate(
						layout, UInt16(keyCode), UInt16(kUCKeyActionDown), UInt32(carbonModifiers >> 8) & 0xFF, Self.keyboardType,
						OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length, &characters)

					guard status == noErr, length > 0 else {
						continue
					}

					let text = String(utf16CodeUnits: characters, count: length)

					if keys[text] == nil, text.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) {
						keys[text] = Key(keyCode: CGKeyCode(keyCode), modifiers: modifiers)
					}
				}
			}
		}

		guard keys.isEmpty == false else {
			return nil
		}

		self.keys = keys
	}

	subscript(character: String) -> Key? {
		keys[character]
	}
}

extension CGEventFlags {
	var appKitFlags: NSEvent.ModifierFlags {
		var flags: NSEvent.ModifierFlags = []

		if contains(.maskControl) { flags.insert(.control) }
		if contains(.maskShift) { flags.insert(.shift) }
		if contains(.maskAlternate) { flags.insert(.option) }
		if contains(.maskControl) { flags.insert(.control) }
		if contains(.maskNumericPad) { flags.insert(.numericPad) }
		if contains(.maskSecondaryFn) { flags.insert(.function) }
		if contains(.maskHelp) { flags.insert(.help) }

		return flags
	}
}

extension NSEvent.ModifierFlags {
	var cgEventFlag: CGEventFlags {
		var flags: CGEventFlags = []

		if self.contains(.command) || self.contains(.leftCommand) || self.contains(.rightCommand) {
			flags.insert(.maskCommand)
		}

		if self.contains(.control) || self.contains(.leftControl) || self.contains(.rightControl) {
			flags.insert(.maskControl)
		}

		if self.contains(.option) || self.contains(.leftOption) || self.contains(.rightOption) {
			flags.insert(.maskAlternate)
		}

		if self.contains(.numericPad) {
			flags.insert(.maskNumericPad)
		}

		if self.contains(.function) {
			flags.insert(.maskSecondaryFn)
		}

		if self.contains(.help) {
			flags.insert(.maskHelp)
		}

		return flags
	}

	var keysym: UInt32? {
		if self.contains(.rightCommand) {
			return Keysyms.XK_Alt_R
		}

		if self.contains(.rightOption) {
			return Keysyms.XK_Meta_R
		}

		if self.contains(.leftCommand) {
			return Keysyms.XK_Alt_L
		}

		if self.contains(.rightControl) {
			return Keysyms.XK_Control_R
		}

		if self.contains(.rightShift) {
			return Keysyms.XK_Shift_R
		}

		if self.contains(.leftOption) {
			return Keysyms.XK_Meta_L
		}

		if self.contains(.leftControl) {
			return Keysyms.XK_Control_L
		}

		if self.contains(.leftShift) {
			return Keysyms.XK_Shift_L
		}

		if self.contains(.capsLock) {
			return Keysyms.XK_Caps_Lock
		}

		if self.contains(.function) {
			return Keysyms.XK_function
		}

		return nil
	}
}

extension NSEvent.SpecialKey {
	var keysym: UInt32? {
		switch self {
		case .backTab: return Keysyms.XK_3270_BackTab
		case .backspace: return Keysyms.XK_BackSpace
		case .begin: return Keysyms.XK_Begin
		case .break: return Keysyms.XK_Break
		case .carriageReturn: return Keysyms.XK_Return
		case .clearDisplay: return Keysyms.XK_Clear
		//case .clearLine: return Keysyms.XK_Clear
		case .delete: return Keysyms.XK_BackSpace
		//case .deleteCharacter: return Keysyms.XK_Delete
		case .deleteForward: return Keysyms.XK_Delete
		//case .deleteLine: return Keysyms.XK_Delete
		case .downArrow: return Keysyms.XK_Down
		case .end: return Keysyms.XK_End
		case .enter: return Keysyms.XK_KP_Enter
		case .execute: return Keysyms.XK_Execute
		case .f1: return Keysyms.XK_F1
		case .f2: return Keysyms.XK_F2
		case .f3: return Keysyms.XK_F3
		case .f4: return Keysyms.XK_F4
		case .f5: return Keysyms.XK_F5
		case .f6: return Keysyms.XK_F6
		case .f7: return Keysyms.XK_F7
		case .f8: return Keysyms.XK_F8
		case .f9: return Keysyms.XK_F9
		case .f10: return Keysyms.XK_F10
		case .f11: return Keysyms.XK_F11
		case .f12: return Keysyms.XK_F12
		case .f13: return Keysyms.XK_F13
		case .f14: return Keysyms.XK_F14
		case .f15: return Keysyms.XK_F15
		case .f16: return Keysyms.XK_F16
		case .f17: return Keysyms.XK_F17
		case .f18: return Keysyms.XK_F18
		case .f19: return Keysyms.XK_F19
		case .f20: return Keysyms.XK_F20
		case .f21: return Keysyms.XK_F21
		case .f22: return Keysyms.XK_F22
		case .f23: return Keysyms.XK_F23
		case .f24: return Keysyms.XK_F24
		case .f25: return Keysyms.XK_F25
		case .f26: return Keysyms.XK_F26
		case .f27: return Keysyms.XK_F27
		case .f28: return Keysyms.XK_F28
		case .f29: return Keysyms.XK_F29
		case .f30: return Keysyms.XK_F30
		case .f31: return Keysyms.XK_F31
		case .f32: return Keysyms.XK_F32
		case .f33: return Keysyms.XK_F33
		case .f34: return Keysyms.XK_F34
		case .f35: return Keysyms.XK_F35
		case .find: return Keysyms.XK_Find
		//case .formFeed: return Keysyms.XK_Return
		case .help: return Keysyms.XK_Help
		case .home: return Keysyms.XK_Home
		case .insert: return Keysyms.XK_Insert
		//case .insertLine: return Keysyms.XK_Insert
		//case .insertCharacter: :KeysymsXK_Insert
		case .leftArrow: return Keysyms.XK_Left
		case .lineSeparator: return Keysyms.XK_Linefeed
		case .menu: return Keysyms.XK_Return
		case .modeSwitch: return Keysyms.XK_Mode_switch
		case .newline: return Keysyms.XK_Return
		case .next: return Keysyms.XK_Next
		case .pageDown: return Keysyms.XK_Page_Down
		case .pageUp: return Keysyms.XK_Page_Up
		case .pause: return Keysyms.XK_Pause
		case .prev: return Keysyms.XK_PreviousCandidate
		case .print: return Keysyms.XK_Print
		case .printScreen: return Keysyms.XK_3270_PrintScreen
		case .paragraphSeparator: return Keysyms.XK_paragraph
		case .redo: return Keysyms.XK_Redo
		case .reset: return Keysyms.XK_3270_Reset
		case .rightArrow: return Keysyms.XK_Right
		case .scrollLock: return Keysyms.XK_Scroll_Lock
		case .stop: return Keysyms.XK_Cancel
		case .select: return Keysyms.XK_Select
		case .sysReq: return Keysyms.XK_Sys_Req
		//case .system: :KeysymsXK_Sys_Req
		case .tab: return Keysyms.XK_Tab
		case .undo: return Keysyms.XK_Undo
		case .upArrow: return Keysyms.XK_Up
		default:
			return nil
		}
	}
}

extension CGKeyCode {
	public init?(character: String) {
		if let keyCode = Initializers.shared.characterKeys[character] {
			self = keyCode
		} else {
			return nil
		}
	}

	public init?(specialKey: UInt32) {
		if let keyCode = Initializers.shared.specialKeys[specialKey] {
			self = keyCode
		} else {
			return nil
		}
	}

	public init?(modifierKey: UInt32) {
		if let keyCode = Initializers.shared.modifierFlagKeys[modifierKey] {
			self = keyCode
		} else {
			return nil
		}
	}

	static func charactersIgnoringModifiers(_ keyCode: CGKeyCode, shift: Bool) -> String? {
		guard var result = Initializers.shared.keysCharacters[keyCode] else {
			return nil
		}

		if shift {
			result = result.uppercased()
		}

		return result
	}

	static func modifiersForCharacter(_ characters: String?) -> NSEvent.ModifierFlags? {
		guard let characters else {
			return nil
		}

		return Initializers.shared.charactersModifiers[characters]
	}

	static func characterForKeysym(_ vncKey: UInt32) -> String? {
		// Convert VNC codes to characters
		if vncKey >= 0x20 && vncKey <= 0x7E {
			// ASCII printable characters
			if let scalar = UnicodeScalar(vncKey) {
				return String(Character(scalar))
			}

			return nil
		}

		// Special characters
		switch vncKey {
		case 0x08, 0xFF08: return "\u{8}"  // Backspace
		case 0x09, 0xFF09: return "\t"  // Tab
		case 0x0D, 0xFF0D: return "\r"  // Return
		case 0x1B, 0xFF1B: return "\u{1B}"  // Escape
		case 0x0020: return " "  // Space
		default:
			return nil
		}
	}

	struct Initializers {
		let specialKeys: [UInt32: CGKeyCode]
		let characterKeys: [String: CGKeyCode]
		let modifierFlagKeys: [UInt32: CGKeyCode]
		let keysCharacters: [CGKeyCode: String]
		let charactersModifiers: [String: NSEvent.ModifierFlags]

		static var shared: Initializers! = nil

		init() throws {
			var specialKeys: [UInt32: CGKeyCode] = [:]
			var characterKeys: [String: CGKeyCode] = [:]
			var keysCharacters: [CGKeyCode: String] = [:]
			var modifierFlagKeys: [UInt32: CGKeyCode] = [:]
			var charactersModifiers: [String: NSEvent.ModifierFlags] = [:]
			let eventSource = CGEventSource(stateID: .privateState)
			let modifiers: [NSEvent.ModifierFlags] = [
				[],
				.init(rawValue: 0x100),
				.shift,
				.option,
				.capsLock,
				.shift.union(.option),
			]

			for keyCode in (0..<128).map({ CGKeyCode($0) }) {
				guard let cgevent = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true) else {
					throw ServiceError(String(localized: "Unable to create CGEvent for \(keyCode)"))
				}

				if let nsevent = NSEvent(cgEvent: cgevent) {
					var hasHandledKeyCode = false

					if nsevent.type == .keyDown {
						if let specialKey = nsevent.specialKey {
							if let keysym = specialKey.keysym {
								hasHandledKeyCode = true
								specialKeys[keysym] = keyCode
							}
						} else {
							modifiers.forEach { modifier in
								if let characters = nsevent.characters(byApplyingModifiers: modifier) {
									hasHandledKeyCode = true

									if characterKeys[characters] == nil {
										characterKeys[characters] = keyCode
										charactersModifiers[characters] = modifier
										if let charactersIgnoringModifiers = nsevent.charactersIgnoringModifiers {
											keysCharacters[keyCode] = charactersIgnoringModifiers
										}
									}
								}
							}
						}
					} else if nsevent.type == .flagsChanged {
						if let keysym = nsevent.modifierFlags.keysym {
							hasHandledKeyCode = true
							modifierFlagKeys[keysym] = keyCode
						}
					} else {
						#if DEBUG
							Logger("CGKeyCode").debug("Unknown event type for keycode \(keyCode): \(nsevent.type)")
						#endif
					}

					#if DEBUG
						if hasHandledKeyCode == false {
							Logger("CGKeyCode").debug("Unhandled keycode: \(keyCode): \(nsevent.type)")
						}
					#endif
				} else {
					throw ServiceError(String(localized: "unable to create NSEvent"))
				}
			}

			self.specialKeys = specialKeys
			self.characterKeys = characterKeys
			self.modifierFlagKeys = modifierFlagKeys
			self.keysCharacters = keysCharacters
			self.charactersModifiers = charactersModifiers
		}
	}
}

extension NSEvent.ModifierFlags: @retroactive Hashable {}

extension OptionSet {
	public func first(_ options: Self.Element...) -> Self.Element? {
		for option in options {
			if contains(option) {
				return option
			}
		}
		return nil
	}
}

extension VNCKeyCode {
	public static let capslock = VNCKeyCode(Keysyms.XK_Caps_Lock)
	public static let shiftlock = VNCKeyCode(Keysyms.XK_Shift_Lock)
	
	public static let ansiKeypad0 = VNCKeyCode(Keysyms.XK_KP_0)
	public static let ansiKeypad1 = VNCKeyCode(Keysyms.XK_KP_1)
	public static let ansiKeypad2 = VNCKeyCode(Keysyms.XK_KP_2)
	public static let ansiKeypad3 = VNCKeyCode(Keysyms.XK_KP_3)
	public static let ansiKeypad4 = VNCKeyCode(Keysyms.XK_KP_4)
	public static let ansiKeypad5 = VNCKeyCode(Keysyms.XK_KP_5)
	public static let ansiKeypad6 = VNCKeyCode(Keysyms.XK_KP_6)
	public static let ansiKeypad7 = VNCKeyCode(Keysyms.XK_KP_7)
	public static let ansiKeypad8 = VNCKeyCode(Keysyms.XK_KP_8)
	public static let ansiKeypad9 = VNCKeyCode(Keysyms.XK_KP_9)
	
	public static let f20 = VNCKeyCode(Keysyms.XK_F20)
	public static let f21 = VNCKeyCode(Keysyms.XK_F21)
	public static let f22 = VNCKeyCode(Keysyms.XK_F22)
	public static let f23 = VNCKeyCode(Keysyms.XK_F23)
	public static let f24 = VNCKeyCode(Keysyms.XK_F24)
	public static let f25 = VNCKeyCode(Keysyms.XK_F25)
	public static let f26 = VNCKeyCode(Keysyms.XK_F26)
	public static let f27 = VNCKeyCode(Keysyms.XK_F27)
	public static let f28 = VNCKeyCode(Keysyms.XK_F28)
	public static let f29 = VNCKeyCode(Keysyms.XK_F29)
	public static let f30 = VNCKeyCode(Keysyms.XK_F30)
	public static let f31 = VNCKeyCode(Keysyms.XK_F31)
	public static let f32 = VNCKeyCode(Keysyms.XK_F32)
	public static let f33 = VNCKeyCode(Keysyms.XK_F33)
	public static let f34 = VNCKeyCode(Keysyms.XK_F34)
	public static let f35 = VNCKeyCode(Keysyms.XK_F35)
}

extension VNCKeyCode {
	public static let vncSpecialKeyCodeToKeyCodeMapping: [UInt32: CGKeyCode] = [
		VNCKeyCode.capslock.rawValue: CGKeyCodes.capsLock,
		VNCKeyCode.shiftlock.rawValue: CGKeyCodes.capsLock,
		0x1008_FF2B: CGKeyCodes.function,

		VNCKeyCode.shift.rawValue: CGKeyCodes.shift,
		VNCKeyCode.rightShift.rawValue: CGKeyCodes.rightShift,

		VNCKeyCode.control.rawValue: CGKeyCodes.control,
		VNCKeyCode.rightControl.rawValue: CGKeyCodes.rightControl,

		VNCKeyCode.option.rawValue: CGKeyCodes.option,
		VNCKeyCode.optionForARD.rawValue: CGKeyCodes.option,
		VNCKeyCode.rightOption.rawValue: CGKeyCodes.rightOption,
		VNCKeyCode.rightOptionForARD.rawValue: CGKeyCodes.rightOption,

		VNCKeyCode.command.rawValue: CGKeyCodes.command,
		VNCKeyCode.commandForARD.rawValue: CGKeyCodes.command,
		VNCKeyCode.rightCommand.rawValue: CGKeyCodes.command,
		VNCKeyCode.rightCommandForARD.rawValue: CGKeyCodes.rightCommand,

		VNCKeyCode.`return`.rawValue: CGKeyCodes.return,
		VNCKeyCode.forwardDelete.rawValue: CGKeyCodes.forwardDelete,
		VNCKeyCode.space.rawValue: CGKeyCodes.space,
		VNCKeyCode.delete.rawValue: CGKeyCodes.delete,
		VNCKeyCode.tab.rawValue: CGKeyCodes.tab,
		VNCKeyCode.escape.rawValue: CGKeyCodes.escape,
		VNCKeyCode.leftArrow.rawValue: CGKeyCodes.leftArrow,
		VNCKeyCode.upArrow.rawValue: CGKeyCodes.upArrow,
		VNCKeyCode.rightArrow.rawValue: CGKeyCodes.rightArrow,
		VNCKeyCode.downArrow.rawValue: CGKeyCodes.downArrow,
		VNCKeyCode.pageUp.rawValue: CGKeyCodes.pageUp,
		VNCKeyCode.pageDown.rawValue: CGKeyCodes.pageDown,
		VNCKeyCode.end.rawValue: CGKeyCodes.end,
		VNCKeyCode.home.rawValue: CGKeyCodes.home,
		VNCKeyCode.insert.rawValue: CGKeyCodes.help,

		VNCKeyCode.ansiKeypad0.rawValue: CGKeyCodes.ansiKeypad0,
		VNCKeyCode.ansiKeypad1.rawValue: CGKeyCodes.ansiKeypad1,
		VNCKeyCode.ansiKeypad2.rawValue: CGKeyCodes.ansiKeypad2,
		VNCKeyCode.ansiKeypad3.rawValue: CGKeyCodes.ansiKeypad3,
		VNCKeyCode.ansiKeypad4.rawValue: CGKeyCodes.ansiKeypad4,
		VNCKeyCode.ansiKeypad5.rawValue: CGKeyCodes.ansiKeypad5,
		VNCKeyCode.ansiKeypad6.rawValue: CGKeyCodes.ansiKeypad6,
		VNCKeyCode.ansiKeypad7.rawValue: CGKeyCodes.ansiKeypad7,
		VNCKeyCode.ansiKeypad8.rawValue: CGKeyCodes.ansiKeypad8,
		VNCKeyCode.ansiKeypad9.rawValue: CGKeyCodes.ansiKeypad9,

		VNCKeyCode.ansiKeypadClear.rawValue: CGKeyCodes.ansiKeypadClear,
		VNCKeyCode.ansiKeypadEquals.rawValue: CGKeyCodes.ansiKeypadEquals,
		VNCKeyCode.ansiKeypadDivide.rawValue: CGKeyCodes.ansiKeypadDivide,
		VNCKeyCode.ansiKeypadMultiply.rawValue: CGKeyCodes.ansiKeypadMultiply,
		VNCKeyCode.ansiKeypadMinus.rawValue: CGKeyCodes.ansiKeypadMinus,
		VNCKeyCode.ansiKeypadPlus.rawValue: CGKeyCodes.ansiKeypadPlus,
		VNCKeyCode.ansiKeypadEnter.rawValue: CGKeyCodes.ansiKeypadEnter,
		VNCKeyCode.ansiKeypadDecimal.rawValue: CGKeyCodes.ansiKeypadDecimal,

		VNCKeyCode.f1.rawValue: CGKeyCodes.f1,
		VNCKeyCode.f2.rawValue: CGKeyCodes.f2,
		VNCKeyCode.f3.rawValue: CGKeyCodes.f3,
		VNCKeyCode.f4.rawValue: CGKeyCodes.f4,
		VNCKeyCode.f5.rawValue: CGKeyCodes.f5,
		VNCKeyCode.f6.rawValue: CGKeyCodes.f6,
		VNCKeyCode.f7.rawValue: CGKeyCodes.f7,
		VNCKeyCode.f8.rawValue: CGKeyCodes.f8,
		VNCKeyCode.f9.rawValue: CGKeyCodes.f9,
		VNCKeyCode.f10.rawValue: CGKeyCodes.f10,
		VNCKeyCode.f11.rawValue: CGKeyCodes.f11,
		VNCKeyCode.f12.rawValue: CGKeyCodes.f12,
		VNCKeyCode.f13.rawValue: CGKeyCodes.f13,
		VNCKeyCode.f14.rawValue: CGKeyCodes.f14,
		VNCKeyCode.f15.rawValue: CGKeyCodes.f15,
		VNCKeyCode.f16.rawValue: CGKeyCodes.f16,
		VNCKeyCode.f17.rawValue: CGKeyCodes.f17,
		VNCKeyCode.f18.rawValue: CGKeyCodes.f18,
		VNCKeyCode.f19.rawValue: CGKeyCodes.f19,
		VNCKeyCode.f20.rawValue: CGKeyCodes.f20,
	]

	public static func to(vncKeyCode: UInt32) -> CGKeyCode? {
		return Self.vncSpecialKeyCodeToKeyCodeMapping[vncKeyCode]
	}
}

public class VNCKeyMapper: Keymapper {
	private var currentModifiers: NSEvent.ModifierFlags = NSEvent.ModifierFlags(rawValue: 0x100)
	/// The layout the client says it types with; nil: the Mac's.
	private var layoutKeys: KeyboardLayoutKeys?

	func useKeyboardLayout(_ layout: VNCKeyboardLayout) {
		layoutKeys = layout.inputSourceID.flatMap { KeyboardLayoutKeys(inputSourceID: $0) }
	}

	static func setupKeyMapper() throws {
		if CGKeyCode.Initializers.shared == nil {
			CGKeyCode.Initializers.shared = try CGKeyCode.Initializers.init()
		}
	}

	func setupKeyMapper() throws {
		try Self.setupKeyMapper()
	}

	/// Nil for a key there is no way to send.
	private func vncKeyCodeTo(vncKeyCode: UInt32) -> (keyCode: CGKeyCode, modifier: Bool, characters: String?, modifiersForCharacter: NSEvent.ModifierFlags?)? {
		if let keyCode = CGKeyCode(modifierKey: vncKeyCode) {
			return (keyCode, true, CGKeyCode.characterForKeysym(vncKeyCode), nil)
		}

		if let keyCode = CGKeyCode(specialKey: vncKeyCode) {
			return (keyCode, false, CGKeyCode.characterForKeysym(vncKeyCode), nil)
		}

		if let keyCode = VNCKeyCode.to(vncKeyCode: vncKeyCode) {
			return (keyCode, false, CGKeyCode.characterForKeysym(vncKeyCode), nil)
		}

		// ASCII printable characters
		if let scalar = UnicodeScalar(vncKeyCode) {
			let characters = String(scalar)

			if let layoutKeys {
				// A character the layout doesn't have is left out: the Mac's key for it would type something else.
				guard let key = layoutKeys[characters] else {
					return nil
				}

				return (key.keyCode, false, characters, key.modifiers)
			}

			guard let keyCode = CGKeyCode(character: characters) else {
				#if DEBUG
					Logger(self).debug("Not found: key=\(vncKeyCode.hexa)")
				#endif

				// An emoji's number is no key code (16 bits).
				return CGKeyCode(exactly: vncKeyCode).map { ($0, false, characters, nil) }
			}

			return (keyCode, false, String(scalar), CGKeyCode.modifiersForCharacter(characters))
		} else {
			#if DEBUG
				Logger(self).debug("Not unicode found: key=\(vncKeyCode.hexa)")
			#endif
		}

		let characters = CGKeyCode.characterForKeysym(vncKeyCode)

		return CGKeyCode(exactly: vncKeyCode).map { ($0, false, characters, CGKeyCode.modifiersForCharacter(characters)) }
	}

	func mapVNCKey(_ vncKey: UInt32, isDown: Bool, sendKeyEvent: HandleKeyMapping) {
		guard let result = self.vncKeyCodeTo(vncKeyCode: vncKey) else {
			return
		}

		var currentModifiers = self.currentModifiers

		if result.modifier {
			switch result.keyCode {
			case CGKeyCodes.shift:
				if isDown {
					self.currentModifiers.insert(.leftShift.union(.shift))
				} else {
					self.currentModifiers.remove(.leftShift.union(.shift))
				}
			case CGKeyCodes.rightShift:
				if isDown {
					self.currentModifiers.insert(.rightShift.union(.shift))
				} else {
					self.currentModifiers.remove(.rightShift.union(.shift))
				}

			case CGKeyCodes.control:
				if isDown {
					self.currentModifiers.insert(.leftControl.union(.control))
				} else {
					self.currentModifiers.remove(.leftControl.union(.control))
				}
			case CGKeyCodes.rightControl:
				if isDown {
					self.currentModifiers.insert(.rightControl.union(.control))
				} else {
					self.currentModifiers.remove(.rightControl.union(.control))
				}

			case CGKeyCodes.option:
				if isDown {
					self.currentModifiers.insert(.leftOption.union(.option))
				} else {
					self.currentModifiers.remove(.leftOption.union(.option))
				}
			case CGKeyCodes.rightOption:
				if isDown {
					self.currentModifiers.insert(.rightOption.union(.option))
				} else {
					self.currentModifiers.remove(.rightOption.union(.option))
				}

			case CGKeyCodes.command:
				if isDown {
					self.currentModifiers.insert(.leftCommand.union(.command))
				} else {
					self.currentModifiers.remove(.leftCommand.union(.command))
				}
			case CGKeyCodes.rightCommand:
				if isDown {
					self.currentModifiers.insert(.rightCommand.union(.command))
				} else {
					self.currentModifiers.remove(.rightCommand.union(.command))
				}

			case CGKeyCodes.capsLock:
				if isDown {
					self.currentModifiers.insert(.capsLock)
				} else {
					self.currentModifiers.remove(.capsLock)
				}

			case CGKeyCodes.help:
				if isDown {
					self.currentModifiers.insert(.help)
				} else {
					self.currentModifiers.remove(.help)
				}

			case CGKeyCodes.function:
				if isDown {
					self.currentModifiers.insert(.function)
				} else {
					self.currentModifiers.remove(.function)
				}
			default:
				break
			}

			currentModifiers = self.currentModifiers
		}

		if let modifier = result.modifiersForCharacter {
			currentModifiers = modifier
		}

		let charactersIgnoringModifiers = CGKeyCode.charactersIgnoringModifiers(result.keyCode, shift: self.currentModifiers.contains(.shift))

		sendKeyEvent(result.keyCode, currentModifiers, result.characters, charactersIgnoringModifiers)
	}
}
