//
//  CakerMobileApp.swift
//  CakerMobile
//
//  Caker for iPhone and iPad: browse and drive the virtual machines of a remote caked service.
//
import SwiftUI

@main
struct CakerMobileApp: App {
	@State private var model = AppModel()
	@State private var showSplash = true
	@Environment(\.scenePhase) private var scenePhase

	var body: some Scene {
		WindowGroup {
			RootView()
				.environment(model)
				.onOpenURL { model.receive($0) }
				.overlay {
					if showSplash {
						SplashView()
							.transition(.opacity)
					}
				}
				.task {
					// Long enough to read the version, short enough not to stand in the way: the app is ready well before.
					try? await Task.sleep(for: .seconds(1.2))

					withAnimation(.easeOut(duration: 0.35)) {
						showSplash = false
					}
				}
		}
		.onChange(of: scenePhase) { _, phase in
			switch phase {
			case .active:
				model.resume()
			case .background:
				model.pause()
			default:
				break
			}
		}
	}
}
