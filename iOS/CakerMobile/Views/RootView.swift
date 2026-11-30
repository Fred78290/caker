//
//  RootView.swift
//  CakerMobile
//
//  Servers | virtual machines | details. Three columns on iPad, a navigation stack on iPhone.
//
import CakerMobileKit
import SwiftUI

struct RootView: View {
	@Environment(AppModel.self) private var model
	@State private var selectedVirtualMachine: String?
	@State private var columnVisibility: NavigationSplitViewVisibility = .all

	var body: some View {
		@Bindable var model = model

		NavigationSplitView(columnVisibility: $columnVisibility) {
			ServerListView()
		} content: {
			if let session = model.session {
				VirtualMachineListView(session: session, selection: $selectedVirtualMachine)
			} else {
				ContentUnavailableView(
					"No Server Selected",
					systemImage: "server.rack",
					description: Text("Choose a caked service, or add one with the + button.")
				)
			}
		} detail: {
			if let session = model.session, let name = selectedVirtualMachine {
				VirtualMachineDetailView(session: session, name: name)
					.id("\(session.profile.id)-\(name)")
			} else {
				ContentUnavailableView("No Virtual Machine Selected", systemImage: "desktopcomputer")
			}
		}
		.onChange(of: model.selectedServerID) {
			selectedVirtualMachine = nil
		}
		.alert(
			"Error",
			isPresented: Binding(get: { model.lastError != nil }, set: { if $0 == false { model.lastError = nil } }),
			actions: { Button("OK", role: .cancel) {} },
			message: { Text(model.lastError ?? "") }
		)
	}
}
