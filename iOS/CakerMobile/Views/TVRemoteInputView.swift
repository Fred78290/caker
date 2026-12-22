//
//  TVRemoteInputView.swift
//  CakerMobile
//
//  What SwiftUI doesn't see on Apple TV: the keys of a hardware keyboard, the presses of the remote and swipes on it.
//
#if os(tvOS)
import UIKit

/// A focusable view that hands the keys and presses it receives to closures. The console and the terminal build on it.
class RemoteInputView: UIView {
	/// A key of a hardware keyboard went down (`true`) or up.
	var onKey: ((UIKey, Bool) -> Void)?
	/// A button of the remote. `true` when it was used; otherwise the system gets it (Back leaves the screen).
	var onPress: ((UIPress.PressType) -> Bool)?

	/// Presses taken on the way down, so their end isn't passed on either.
	private var consumed = Set<ObjectIdentifier>()
	private var heldKeys: [UIKeyboardHIDUsage: UIKey] = [:]

	override var canBecomeFocused: Bool { true }

	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		var unhandled = Set<UIPress>()

		for press in presses {
			// A keyboard's Return and Escape also come as the remote's buttons: the key wins.
			if let key = press.key, let onKey {
				heldKeys[key.keyCode] = key
				consumed.insert(ObjectIdentifier(press))
				onKey(key, true)
			} else if onPress?(press.type) == true {
				consumed.insert(ObjectIdentifier(press))
			} else {
				unhandled.insert(press)
			}
		}

		if unhandled.isEmpty == false {
			super.pressesBegan(unhandled, with: event)
		}
	}

	override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		let unhandled = release(presses)

		if unhandled.isEmpty == false {
			super.pressesEnded(unhandled, with: event)
		}
	}

	override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		let unhandled = release(presses)

		if unhandled.isEmpty == false {
			super.pressesCancelled(unhandled, with: event)
		}
	}

	private func release(_ presses: Set<UIPress>) -> Set<UIPress> {
		var unhandled = Set<UIPress>()

		for press in presses {
			if consumed.remove(ObjectIdentifier(press)) == nil {
				unhandled.insert(press)
			} else if let code = press.key?.keyCode, let key = heldKeys.removeValue(forKey: code) {
				onKey?(key, false)
			}
		}

		return unhandled
	}
}
#endif
