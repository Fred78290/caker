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
	@Environment(\.scenePhase) private var scenePhase

	var body: some Scene {
		WindowGroup {
			RootView()
				.environment(model)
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
