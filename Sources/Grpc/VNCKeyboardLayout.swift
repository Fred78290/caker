//
//  VNCKeyboardLayout.swift
//
//  The keyboard layout a VNC client types with, told to caked's VNC server so that a character it sends becomes the key that
//  produces it on a VM set to that layout, not on the Mac's own layout. Shared with the iPhone app (a symbolic link in
//  CakerMobileKit).
//

/// Told as a key event with a private keysym, so no VNC library change is needed. Only a server whose URL has `keyboard=1`
/// understands it: an older one must never receive it.
public enum VNCKeyboardLayout: UInt32, CaseIterable, Sendable {
	/// The Mac's own layout, what a server uses until it is told otherwise.
	case system = 0
	case us
	case british
	case irish
	case french
	case belgian
	case swissFrench
	case canadianFrench
	case german
	case austrian
	case swissGerman
	case spanish
	case latinAmerican
	case italian
	case portuguese
	case brazilian
	case dutch
	case danish
	case norwegian
	case swedish
	case finnish
	case polish

	/// The query item of a VNC URL saying the server understands the announcement.
	public static let urlQueryName = "keyboard"
	public static let urlQueryValue = "1"

	private static let keysymBase: UInt32 = 0x1CAF_0000

	public var keysym: UInt32 {
		Self.keysymBase + self.rawValue
	}

	/// Nil for a key that is no announcement. A layout this version doesn't know means the Mac's.
	public init?(keysym: UInt32) {
		guard keysym & 0xFFFF_0000 == Self.keysymBase else {
			return nil
		}

		self = VNCKeyboardLayout(rawValue: keysym & 0xFFFF) ?? .system
	}

	/// The layout for the language iOS gives a keyboard (`en-US`, `fr-CH`...). Nil when the language says nothing about a
	/// layout (the emoji keyboard, dictation), so the previous one stays.
	public init?(language: String?) {
		let parts = (language ?? "").split(separator: "-").map(String.init)

		guard let code = parts.first?.lowercased(), (2...3).contains(code.count) else {
			return nil
		}

		let region = parts.dropFirst().last { $0.count == 2 }?.uppercased() ?? ""

		switch (code, region) {
		case ("en", "GB"): self = .british
		case ("en", "IE"): self = .irish
		case ("en", _): self = .us
		case ("fr", "BE"), ("nl", "BE"): self = .belgian
		case ("fr", "CH"): self = .swissFrench
		case ("fr", "CA"): self = .canadianFrench
		case ("fr", _): self = .french
		case ("de", "CH"): self = .swissGerman
		case ("de", "AT"): self = .austrian
		case ("de", _): self = .german
		case ("es", "ES"), ("es", ""): self = .spanish
		case ("es", _): self = .latinAmerican
		case ("it", _): self = .italian
		case ("pt", "BR"): self = .brazilian
		case ("pt", _): self = .portuguese
		case ("nl", _): self = .dutch
		case ("da", _): self = .danish
		case ("nb", _), ("nn", _), ("no", _): self = .norwegian
		case ("sv", _): self = .swedish
		case ("fi", _): self = .finnish
		case ("pl", _): self = .polish
		default: self = .system
		}
	}
}
