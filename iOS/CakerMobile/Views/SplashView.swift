//
//  SplashView.swift
//  CakerMobile
//
//  Takes over from the launch screen: same background and logo at the same place (iOS centers `LaunchLogo` at its own
//  size), with a progress view and the app's version under the logo. The launch screen itself is static (Info.plist's
//  `UILaunchScreen`), so it can't show either.
//
import SwiftUI

struct SplashView: View {
	var body: some View {
		ZStack {
			Color("LaunchBackground")
				.ignoresSafeArea()

			Image("LaunchLogo")
				.accessibilityHidden(true)
				// Under the logo without moving it, so nothing jumps when the launch screen gives way to this view.
				.overlay(alignment: .bottom) {
					VStack(spacing: 14) {
						ProgressView()
							.controlSize(.large)
							.tint(.white)

						Text(Self.version)
							.font(.footnote.monospacedDigit())
							.foregroundStyle(.white.opacity(0.85))
					}
					.fixedSize()
					.padding(.top, 24)
					.alignmentGuide(.bottom) { $0[.top] }
				}
		}
		.accessibilityElement(children: .combine)
		.accessibilityLabel(Text("Caker is starting, \(Self.version)"))
	}

	/// "Version 1.0.4415", with the build number too when it differs (the App Store build uses the same number for both).
	static var version: String {
		let info = Bundle.main.infoDictionary ?? [:]
		let short = info["CFBundleShortVersionString"] as? String ?? "?"
		let build = info["CFBundleVersion"] as? String ?? ""

		if build.isEmpty || build == short || short.hasSuffix(".\(build)") {
			return String(localized: "Version \(short)")
		}

		return String(localized: "Version \(short) (\(build))")
	}
}

#Preview {
	SplashView()
}
