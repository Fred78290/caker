//
//  ServerHomeView.swift
//  CakerMobile
//
//  A server's sections, like the categories of Caker.app's home window.
//
import CakerMobileKit
import SwiftUI

enum ServerSection: String, CaseIterable, Identifiable {
	case virtualMachines
	case compose
	case networks
	case images

	var id: String { rawValue }

	var title: String {
		switch self {
		case .virtualMachines:
			return String(localized: "VMs")
		case .compose:
			return String(localized: "Compose")
		case .networks:
			return String(localized: "Networks")
		case .images:
			return String(localized: "Images")
		}
	}

	var systemImage: String {
		switch self {
		case .virtualMachines:
			return "desktopcomputer"
		case .compose:
			return "square.stack.3d.up"
		case .networks:
			return "network"
		case .images:
			return "externaldrive"
		}
	}
}

struct ServerHomeView: View {
	let session: ServerSession
	@Binding var section: ServerSection
	@Binding var virtualMachine: String?
	@Binding var compose: String?
	@Binding var network: String?

	var body: some View {
		Group {
			switch section {
			case .virtualMachines:
				VirtualMachineListView(session: session, selection: $virtualMachine)
			case .compose:
				ComposeListView(session: session, selection: $compose)
			case .networks:
				NetworksView(session: session, selection: $network)
			case .images:
				ImageCacheView(session: session)
			}
		}
		// A large title under the section picker's inset comes out blank or blurred on iOS 27.
		.navigationBarTitleDisplayMode(.inline)
		.safeAreaInset(edge: .top, spacing: 0) {
			Picker("Section", selection: $section) {
				ForEach(ServerSection.allCases) { section in
					Text(section.title).tag(section)
				}
			}
			.pickerStyle(.segmented)
			.padding(.horizontal)
			.padding(.vertical, 8)
			.background(.bar)
		}
		// Every section reports a failed action through `session.lastError`, so the alert sits above them all.
		.alert(
			"Error",
			isPresented: Binding(get: { session.lastError != nil }, set: { if $0 == false { session.lastError = nil } }),
			actions: { Button("OK", role: .cancel) {} },
			message: { Text(session.lastError ?? "") }
		)
	}
}
