//
//  RootView.swift
//  CakerMobile
//
//  Servers | a server's VMs, compose projects, networks or image cache | details. Three columns on iPad, a navigation
//  stack on iPhone and Apple TV.
//
import CakerMobileKit
import SwiftUI

struct RootView: View {
	@Environment(AppModel.self) private var model
	@State private var selectedVirtualMachine: String?
	@State private var selectedCompose: String?
	@State private var selectedNetwork: String?
	@State private var section: ServerSection = .virtualMachines
	@State private var columnVisibility: NavigationSplitViewVisibility = .all

	var body: some View {
		navigation
			.onChange(of: model.selectedServerID) {
				// A server opens on its VMs: a Compose, Networks or Images list pushed with the page gets a stray disappear
				// from SwiftUI that cancels its `.task` (load or polling) and leaves it on a spinner.
				section = .virtualMachines
				selectedVirtualMachine = nil
				selectedCompose = nil
				selectedNetwork = nil
			}
			.alert(
				"Error",
				isPresented: Binding(get: { model.lastError != nil }, set: { if $0 == false { model.lastError = nil } }),
				actions: { Button("OK", role: .cancel) {} },
				message: { Text(model.lastError ?? "") }
			)
	}

	#if os(tvOS)
	// The split view can't be driven with the remote (a column with nothing to focus is a dead end), so Apple TV pushes one
	// page after the other, and Back returns.
	private var navigation: some View {
		NavigationStack {
			ServerListView()
				.navigationDestination(isPresented: isShown(Bindable(model).selectedServerID)) {
					if let session = model.selectedSession {
						pages(of: session)
					}
				}
		}
	}

	private func pages(of session: ServerSession) -> some View {
		ServerHomeView(session: session, section: $section, virtualMachine: $selectedVirtualMachine, compose: $selectedCompose, network: $selectedNetwork)
			.navigationDestination(isPresented: isShown($selectedVirtualMachine)) {
				if let name = selectedVirtualMachine {
					VirtualMachineDetailView(session: session, name: name)
				}
			}
			.navigationDestination(isPresented: isShown($selectedCompose)) {
				if let name = selectedCompose {
					ComposeDetailView(session: session, name: name)
				}
			}
			.navigationDestination(isPresented: isShown($selectedNetwork)) {
				if let name = selectedNetwork {
					NetworkDetailView(session: session, name: name)
				}
			}
	}

	private func isShown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
		Binding(get: { value.wrappedValue != nil }, set: { if $0 == false { value.wrappedValue = nil } })
	}
	#else
	private var navigation: some View {
		@Bindable var model = model

		return NavigationSplitView(columnVisibility: $columnVisibility) {
			ServerListView()
		} content: {
			if let session = model.selectedSession {
				ServerHomeView(session: session, section: $section, virtualMachine: $selectedVirtualMachine, compose: $selectedCompose, network: $selectedNetwork)
			} else {
				ContentUnavailableView(
					"No Server Selected",
					systemImage: "server.rack",
					description: Text("Choose a caked service, or add one with the + button.")
				)
			}
		} detail: {
			if let session = model.selectedSession {
				switch section {
				case .virtualMachines:
					if let name = selectedVirtualMachine {
						VirtualMachineDetailView(session: session, name: name)
							.id("\(session.profile.id)-\(name)")
					} else {
						ContentUnavailableView("No Virtual Machine Selected", systemImage: "desktopcomputer")
					}
				case .compose:
					if let name = selectedCompose {
						ComposeDetailView(session: session, name: name)
							.id("\(session.profile.id)-compose-\(name)")
					} else {
						ContentUnavailableView("No Project Selected", systemImage: "square.stack.3d.up")
					}
				case .networks:
					if let name = selectedNetwork {
						NetworkDetailView(session: session, name: name)
							.id("\(session.profile.id)-network-\(name)")
					} else {
						ContentUnavailableView("No Network Selected", systemImage: "network")
					}
				case .images:
					ContentUnavailableView(section.title, systemImage: section.systemImage, description: Text("Swipe or long-press an item for its actions."))
				}
			} else {
				ContentUnavailableView("No Virtual Machine Selected", systemImage: "desktopcomputer")
			}
		}
	}
	#endif
}
