//
//  ConsoleDisplayFit.swift
//  CakerMobileKit
//
//  The VM display size that fills the console, like Caker.app's window resizing the VM's display (`displayRefit`).
//
import CoreGraphics

public enum ConsoleDisplayFit {
	/// A guest needs at least this much room to be usable (a GNOME or Windows desktop at a phone's size in points isn't).
	public static let minimumLongSide: CGFloat = 1024
	public static let minimumShortSide: CGFloat = 600

	/// The display size, in pixels, with the shape of `viewSize` (points): one VM pixel per point, so text is as big as
	/// the phone's own, scaled up evenly (at most `screenScale` times) until the display is large enough for a desktop.
	/// The width is a multiple of 4 and the height even, as `VNCSession.resizeDisplay` sends. Nil for a view too small to
	/// mean anything (being laid out, or hidden).
	public static func size(for viewSize: CGSize, screenScale: CGFloat) -> CGSize? {
		guard viewSize.width >= 100, viewSize.height >= 100 else {
			return nil
		}

		let long = max(viewSize.width, viewSize.height)
		let short = min(viewSize.width, viewSize.height)
		let factor = min(max(1, minimumLongSide / long, minimumShortSide / short), max(screenScale, 1))

		let width = (Int((viewSize.width * factor).rounded()) / 4) * 4
		let height = (Int((viewSize.height * factor).rounded()) / 2) * 2

		return CGSize(width: width, height: height)
	}
}
