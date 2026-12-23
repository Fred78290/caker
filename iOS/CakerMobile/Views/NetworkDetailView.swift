//
//  NetworkDetailView.swift
//  CakerMobile
//
//  A network's page: start/stop it, change its addresses and DNS (`caked networks configure`), delete it. Same rules as
//  Caker.app's network detail: only a caked-managed network, not the default one, while no running VM uses it.
//
import CakerMobileKit
import SwiftUI

struct NetworkDetailView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	/// The settings being edited; nil until the network is known, rebuilt when it changes behind the page's back.
	@State private var draft: NetworkSettings?
	/// What `draft` started from: the configure request only sends what differs from it.
	@State private var original: NetworkSettings?
	@State private var leaseText = ""
	@State private var busy = false
	@State private var saving = false
	@State private var failure: String?
	@State private var confirmDelete = false

	private var network: NetworkSummary? {
		session.networkList.first { $0.name == name }
	}

	var body: some View {
		Group {
			if let network {
				content(network)
			} else {
				ContentUnavailableView("\(name) is gone", systemImage: "questionmark.square.dashed", description: Text("This network no longer exists on the server."))
			}
		}
		.navigationTitle(name)
		.inlineNavigationTitle()
		.task {
			try? await session.reloadNetworks()
		}
		.onAppear(perform: resetDraftIfClean)
		.onChange(of: network) {
			resetDraftIfClean()
		}
	}

	private var isDirty: Bool {
		draft != nil && draft != original
	}

	private func content(_ network: NetworkSummary) -> some View {
		Form {
			Section {
				HStack {
					Circle()
						.fill(network.running ? Color.green : Color.gray)
						.frame(width: 10, height: 10)

					Text(network.running ? "Running" : "Stopped")

					Spacer()

					if busy {
						ProgressView()
					}

					Text(network.mode)
						.foregroundStyle(.secondary)
				}
				.readableRow()

				if network.managed {
					if network.running {
						Button("Stop Network", systemImage: "stop.fill") {
							run { try await $0.stopNetwork(name) }
						}
						.disabled(busy || saving)
					} else {
						Button("Start Network", systemImage: "play.fill") {
							run { try await $0.startNetwork(name) }
						}
						.disabled(busy || saving)
					}
				}

				if network.usedBy > 0 {
					LabeledContent("Used by", value: network.activeUsers > 0 ? "\(network.usedBy) VM(s), \(network.activeUsers) running" : "\(network.usedBy) VM(s)")
						.readableRow()
				}

				if network.description.isEmpty == false {
					Text(network.description)
						.font(.caption)
						.foregroundStyle(.secondary)
						.readableRow()
				}
			} footer: {
				if network.managed && network.running && network.activeUsers > 0 {
					Text("VMs that use the network lose their connection while it's stopped.")
				}
			}

			if let draft = Binding($draft) {
				settingsSection(network, draft: draft)
			}

			if let failure {
				Section {
					Label(failure, systemImage: "xmark.octagon.fill")
						.foregroundStyle(.red)
				}
			}

			if network.managed && network.name != "default" {
				Section {
					Button("Delete Network", systemImage: "trash", role: .destructive) {
						confirmDelete = true
					}
					.disabled(busy || saving)
				}
			}
		}
		.spacedLabels()
		.toolbar {
			if network.canBeEdited && isDirty {
				ToolbarItem(placement: .cancellationAction) {
					Button("Revert") {
						resetDraft()
					}
					.disabled(saving)
				}

				ToolbarItem(placement: .confirmationAction) {
					if saving {
						ProgressView()
					} else {
						Button("Save") {
							save(network)
						}
						.disabled(draft?.problem != nil || busy)
					}
				}
			}
		}
		// Unsaved changes: Revert/Save stand in for Back, like an iOS edit screen.
		.navigationBarBackButtonHidden(network.canBeEdited && isDirty)
		.confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
			Button("Delete", role: .destructive) {
				run {
					try await $0.deleteNetwork(name)
				}
			}
		} message: {
			Text("VMs attached to it lose this network the next time they start.")
		}
	}

	@ViewBuilder
	private func settingsSection(_ network: NetworkSummary, draft: Binding<NetworkSettings>) -> some View {
		let editable = network.canBeEdited && saving == false

		Section {
			addressField("Gateway", text: draft.gateway, editable: editable)
				.onChange(of: draft.wrappedValue.gateway) { _, gateway in
					// Like Caker.app: moving the start of the range moves its end to the last usable address.
					if let end = NetworkSettings.defaultDhcpEnd(gateway: gateway, netmask: draft.wrappedValue.netmask), gateway != original?.gateway {
						draft.wrappedValue.dhcpEnd = end
					}
				}
			addressField("DHCP end", text: draft.dhcpEnd, editable: editable)
			addressField("Netmask", text: draft.netmask, editable: editable)

			if editable {
				LabeledContent("DHCP lease") {
					TextField("Unchanged", text: $leaseText)
						.keyboardType(.numberPad)
						.multilineTextAlignment(.trailing)
						.onChange(of: leaseText) {
							draft.wrappedValue.dhcpLease = leaseText.isEmpty ? nil : Int32(leaseText) ?? 0
						}
				}
			}

			Toggle("DNS for the VMs", isOn: draft.dns)
				.disabled(editable == false)
		} header: {
			Text("Settings")
		} footer: {
			if let blocker = network.editBlocker {
				Text(blocker)
			} else if let problem = draft.wrappedValue.problem {
				Text(problem)
					.foregroundStyle(.red)
			} else if network.running && isDirty {
				Text("Saving restarts the network.")
			} else {
				Text("The gateway is the Mac's address on the network and the start of the DHCP range. The lease is in seconds.")
			}
		}
	}

	private func addressField(_ title: LocalizedStringKey, text: Binding<String>, editable: Bool) -> some View {
		LabeledContent(title) {
			if editable {
				TextField(title, text: text)
					.keyboardType(.decimalPad)
					.multilineTextAlignment(.trailing)
					.font(.body.monospacedDigit())
			} else {
				Text(text.wrappedValue)
					.font(.body.monospacedDigit())
					.foregroundStyle(.secondary)
			}
		}
	}

	private func resetDraft() {
		guard let network else {
			return
		}

		let settings = NetworkSettings(network)

		original = settings
		draft = settings
		leaseText = ""
		failure = nil
	}

	/// Follows the server's values unless the user has changes in progress.
	private func resetDraftIfClean() {
		if isDirty == false {
			resetDraft()
		}
	}

	private func save(_ network: NetworkSummary) {
		guard let draft, let original else {
			return
		}

		saving = true
		failure = nil

		Task {
			do {
				try await session.call { try await $0.configureNetwork(name, settings: draft, previous: original) }
				try? await session.reloadNetworks()
				resetDraft()
			} catch {
				failure = error.localizedDescription
			}

			saving = false
		}
	}

	private func run(_ action: @escaping (CakedConnection) async throws -> Void) {
		busy = true
		failure = nil

		Task {
			do {
				try await session.call(action)
			} catch {
				failure = error.localizedDescription
			}

			try? await session.reloadNetworks()
			busy = false
		}
	}
}
