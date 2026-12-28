//
//  ServerListView.swift
//  CakerMobile
//
import CakerMobileKit
import SwiftUI

/// What the server editor opens on.
struct ServerEditorRequest: Identifiable {
	let id = UUID()
	let profile: ServerProfile
	let secrets: ServerSecrets
	let isNew: Bool
}

struct ServerListView: View {
	@Environment(AppModel.self) private var model
	@Environment(\.scenePhase) private var scenePhase
	@State private var browser = BonjourBrowser()
	@State private var editor: ServerEditorRequest?
	@State private var pendingRemoval: ServerProfile?
	/// Set when an incoming bundle was unlocked: the editor opens once the bundle's sheet is gone.
	@State private var editorAfterBundle: ServerEditorRequest?

	var body: some View {
		@Bindable var model = model

		List(selection: $model.selectedServerID) {
			Section {
				if model.servers.isEmpty {
					Text("No server yet. Add the address of a Mac running `caked service listen`, or pick one found nearby.")
						.font(.callout)
						.foregroundStyle(.secondary)
				}

				ForEach(model.servers) { server in
					ServerRow(server: server, isConnected: model.session?.profile.id == server.id ? model.session?.state : nil, certificate: model.certificates[server.id]) {
						edit(server)
					}
						.listRow(selecting: server.id, in: $model.selectedServerID)
						.contextMenu {
							Button("Edit", systemImage: "pencil") {
								edit(server)
							}

							Button("Remove", systemImage: "trash", role: .destructive) {
								pendingRemoval = server
							}
						}
						.rowSwipeActions {
							Button("Remove", systemImage: "trash", role: .destructive) {
								pendingRemoval = server
							}

							Button("Edit", systemImage: "pencil") {
								edit(server)
							}
							.tint(.blue)
						}
				}
				.onMove { model.move(fromOffsets: $0, toOffset: $1) }
				// The red delete control of Edit mode; asks first, like the other ways to remove a server.
				.onDelete { offsets in
					pendingRemoval = offsets.first.map { model.servers[$0] }
				}
			} header: {
				Text("Servers")
			} footer: {
				#if os(tvOS)
				if model.servers.isEmpty == false {
					Text("Hold the click on a server to edit or remove it.")
				}
				#endif
			}

			let nearby = browser.servers.filter { found in
				model.servers.contains { $0.host.caseInsensitiveCompare(found.host) == .orderedSame && $0.port == found.port } == false
			}

			Section {
				ForEach(nearby) { found in
					Button {
						editor = ServerEditorRequest(
							profile: ServerProfile(name: found.name, host: found.host, port: found.port, security: found.security),
							secrets: ServerSecrets(),
							isNew: true
						)
					} label: {
						Label {
							VStack(alignment: .leading) {
								Text(found.name)
								Text("\(found.host):\(String(found.port)) · \(found.security.title)")
									.font(.caption)
									.foregroundStyle(.secondary)
							}
						} icon: {
							Image(systemName: "dot.radiowaves.left.and.right")
						}
					}
				}
			} header: {
				HStack {
					Text("Nearby")

					if browser.isSearching {
						ProgressView()
							.controlSize(.mini)
					}
				}
			} footer: {
				if nearby.isEmpty {
					Text("caked services on this network appear here.")
				}
			}
		}
		.spacedLabels()
		.navigationTitle("Caker")
		.toolbar {
			ToolbarItem(placement: .primaryAction) {
				Button("Add Server", systemImage: "plus") {
					editor = ServerEditorRequest(profile: ServerProfile(name: "", host: ""), secrets: ServerSecrets(), isNew: true)
				}
			}

			#if !os(tvOS)
			ToolbarItem(placement: .topBarLeading) {
				EditButton()
			}
			#endif
		}
		.formSheet(item: $editor) { request in
			ServerEditorView(request: request) { profile, secrets in
				model.save(profile, secrets: secrets)

				if request.isNew {
					model.selectedServerID = profile.id
				}
			}
			// The default form size on iPad needs scrolling to reach the certificates.
			.presentationSizing(.page)
		}
		.formSheet(
			item: Binding(get: { model.incomingBundle }, set: { model.incomingBundle = $0 }),
			onDismiss: {
				if let request = editorAfterBundle {
					editorAfterBundle = nil
					editor = request
				}
			}
		) { bundle in
			IncomingBundleView(bundle: bundle) { request in
				editorAfterBundle = request
			}
			.presentationSizing(.page)
		}
		.confirmationDialog(
			"Remove \(pendingRemoval?.name ?? "")?",
			isPresented: Binding(get: { pendingRemoval != nil }, set: { if $0 == false { pendingRemoval = nil } }),
			titleVisibility: .visible
		) {
			Button("Remove", role: .destructive) {
				if let server = pendingRemoval {
					model.remove(server.id)
				}
			}
		} message: {
			Text("Its password and certificates are deleted from this device. Nothing changes on the server.")
		}
		.onAppear { browser.start() }
		.onDisappear { browser.stop() }
		.onChange(of: scenePhase) { _, phase in
			if phase == .active {
				browser.restart()
			}
		}
	}

	private func edit(_ server: ServerProfile) {
		editor = ServerEditorRequest(profile: server, secrets: model.secrets(for: server.id), isNew: false)
	}
}

private struct ServerRow: View {
	let server: ServerProfile
	let isConnected: ServerSession.ConnectionState?
	let certificate: CertificateInfo?
	let onEdit: () -> Void

	var body: some View {
		HStack {
			Label {
				VStack(alignment: .leading, spacing: 2) {
					Text(server.name.isEmpty ? server.host : server.name)

					Text(server.displayAddress)
						.font(.caption)
						.foregroundStyle(.secondary)

					certificateBadge
				}
			} icon: {
				Image(systemName: server.security.usesTLS ? "lock.shield" : "server.rack")
					.foregroundStyle(iconColor)
			}

			Spacer(minLength: 8)

			#if !os(tvOS)
			// Always visible, in Edit mode too (where swipe actions and the row's own tap don't apply). Borderless, so a
			// tap on it edits instead of selecting the row.
			Button {
				onEdit()
			} label: {
				Image(systemName: "info.circle")
					.imageScale(.large)
			}
			.buttonStyle(.borderless)
			.accessibilityLabel("Edit \(server.name.isEmpty ? server.host : server.name)")
			#endif
		}
	}

	/// Only when there is something to do about the client certificate: it ended, or ends soon.
	@ViewBuilder
	private var certificateBadge: some View {
		switch certificate?.state {
		case .expired:
			Label("Certificate expired", systemImage: "xmark.octagon.fill")
				.font(.caption)
				.foregroundStyle(.red)
		case .expiresSoon(let days):
			Label("Certificate expires in \(days) days", systemImage: "exclamationmark.triangle.fill")
				.font(.caption)
				.foregroundStyle(.orange)
		case .notYetValid:
			Label("Certificate not valid yet", systemImage: "clock.badge.exclamationmark.fill")
				.font(.caption)
				.foregroundStyle(.red)
		case .valid, nil:
			EmptyView()
		}
	}

	private var iconColor: Color {
		switch isConnected {
		case .connected:
			return .green
		case .failed:
			return .red
		case .connecting:
			return .orange
		default:
			return .secondary
		}
	}
}
