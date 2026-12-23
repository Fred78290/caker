//
//  HardwareKeys.swift
//  CakerMobile
//
//  The keys of a hardware keyboard, as the VM's VNC server takes them.
//
import RoyalVNCKit
import UIKit

extension VNCKeyCode {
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

	/// What to hold down for a modifier, a special key or a shortcut; `nil` for a plain character.
	static func hardwareCodes(for key: UIKey) -> [VNCKeyCode]? {
		if let modifier = modifierKeys[key.keyCode] {
			return [modifier]
		}

		if let special = specialKeys[key.keyCode] {
			return [special]
		}

		// A shortcut (Ctrl-C...): the modifiers are already down on the VM, send the bare key.
		if key.modifierFlags.intersection([.control, .alternate, .command]).isEmpty == false, key.charactersIgnoringModifiers.isEmpty == false {
			return VNCKeyCode.keyCodesFrom(characters: key.charactersIgnoringModifiers)
		}

		return nil
	}
}
