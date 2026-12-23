//
//  NetworksView.swift
//  CakerMobile
//
import CakerMobileKit
import SwiftUI

struct NetworksView: View {
	let session: ServerSession
	/// The network shown in the detail column (`NetworkDetailView`).
	@Binding var selection: String?

	@State private var loading = true
	@State private var error: String?
	@State private var busy: Set<String> = []
	@State private var pendingDelete: NetworkSummary?
	@State private var showCreate = false

	var body: some View {
		List(selection: $selection) {
			if let error {
				Text(error)
					.foregroundStyle(.secondary)
			}

			ForEach(session.networkList) { network in
				NetworkRow(network: network, isBusy: busy.contains(network.name))
					.listRow(selecting: network.name, in: $selection)
					.rowSwipeActions(edge: .trailing) {
						if network.managed && network.name != "default" {
							Button("Delete", systemImage: "trash", role: .destructive) {
								pendingDelete = network
							}
						}
					}
					.rowSwipeActions(edge: .leading) {
						if network.managed {
							if network.running {
								Button("Stop", systemImage: "stop.fill") {
									run(network.name) { try await $0.stopNetwork(network.name) }
								}
								.tint(.orange)
							} else {
								Button("Start", systemImage: "play.fill") {
									run(network.name) { try await $0.startNetwork(network.name) }
								}
								.tint(.green)
							}
						}
					}
					.contextMenu {
						if network.managed {
							if network.running {
								Button("Stop", systemImage: "stop.fill") {
									run(network.name) { try await $0.stopNetwork(network.name) }
								}
							} else {
								Button("Start", systemImage: "play.fill") {
									run(network.name) { try await $0.startNetwork(network.name) }
								}
							}

							if network.name != "default" {
								Button("Delete", systemImage: "trash", role: .destructive) {
									pendingDelete = network
								}
							}
						}
					}
			}
		}
		.spacedLabels()
		.overlay {
			if loading && session.networkList.isEmpty {
				ProgressView()
			} else if session.networkList.isEmpty && error == nil {
				ContentUnavailableView("No Networks", systemImage: "network")
			}
		}
		.navigationTitle("Networks")
		.toolbar {
			ToolbarItem(placement: .primaryAction) {
				Button("New Network", systemImage: "plus") {
					showCreate = true
				}
			}
		}
		.refreshable { await load() }
		// Not `.task`: see ImageCacheView, a stray disappear while the page is pushed would cancel the load for good.
		.onAppear { Task { await load() } }
		.formSheet(isPresented: $showCreate) {
			CreateNetworkView(session: session) {
				Task { await load() }
			}
			.presentationSizing(.page)
		}
		.confirmationDialog(
			"Delete \(pendingDelete?.name ?? "")?",
			isPresented: Binding(get: { pendingDelete != nil }, set: { if $0 == false { pendingDelete = nil } }),
			titleVisibility: .visible
		) {
			if let network = pendingDelete {
				Button("Delete", role: .destructive) {
					if selection == network.name {
						selection = nil
					}

					run(network.name) { try await $0.deleteNetwork(network.name) }
				}
			}
		} message: {
			Text("VMs attached to it lose this network the next time they start.")
		}
	}

	private func load() async {
		do {
			try await session.reloadNetworks()
			error = nil
		} catch {
			// SwiftUI cancels a load when the view goes away or reloads: not a failure to show.
			guard Task.isCancelled == false else {
				return
			}

			self.error = error.localizedDescription
		}

		loading = false
	}

	private func run(_ name: String, _ action: @escaping (CakedConnection) async throws -> Void) {
		busy.insert(name)

		Task {
			do {
				try await session.call(action)
			} catch {
				session.lastError = "\(name): \(error.localizedDescription)"
			}

			busy.remove(name)
			await load()
		}
	}
}

private struct NetworkRow: View {
	let network: NetworkSummary
	let isBusy: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack {
				Circle()
					.fill(network.running ? Color.green : Color.gray)
					.frame(width: 8, height: 8)

				Text(network.name)
					.font(.headline)

				Spacer()

				if isBusy {
					ProgressView()
				}

				Text(network.mode)
					.font(.caption)
					.foregroundStyle(.secondary)
			}

			if network.gateway.isEmpty == false {
				// caked sends the gateway with its prefix (192.168.32.1/24) and often no netmask.
				Text(network.gateway.contains("/") || network.netmask.isEmpty ? network.gateway : "\(network.gateway) / \(network.netmask)")
					.font(.caption.monospacedDigit())
					.foregroundStyle(.secondary)
			}

			if network.description.isEmpty == false {
				Text(network.description)
					.font(.caption)
					.foregroundStyle(.secondary)
			}

			if network.usedBy > 0 {
				Text("Used by \(network.usedBy) VM(s)")
					.font(.caption2)
					.foregroundStyle(.secondary)
			}
		}
	}
}

/// A new caked-managed network (`caked networks create`).
struct CreateNetworkView: View {
	let session: ServerSession
	let onCreated: () -> Void

	@Environment(\.dismiss) private var dismiss
	@State private var draft = NetworkDraft(name: "net-\(Int.random(in: 100...999))")
	@State private var leaseText = ""
	@State private var running = false
	@State private var failure: String?

	var body: some View {
		NavigationStack {
			Form {
				Section("Network") {
					TextField("Name", text: $draft.name)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()

					Picker("Mode", selection: $draft.mode) {
						Text("Shared (NAT)").tag(NetworkMode.shared)
						Text("Host only").tag(NetworkMode.host)
					}
				}

				Section {
					TextField("Gateway", text: $draft.gateway)
						.keyboardType(.decimalPad)
					TextField("DHCP end", text: $draft.dhcpEnd)
						.keyboardType(.decimalPad)
					TextField("Netmask", text: $draft.netmask)
						.keyboardType(.decimalPad)
					TextField("DHCP lease (seconds)", text: $leaseText)
						.keyboardType(.numberPad)
						.onChange(of: leaseText) {
							draft.dhcpLease = Int32(leaseText)
						}
					Toggle("DNS for the VMs", isOn: $draft.dns)
				} header: {
					Text("Addresses")
				} footer: {
					if let problem = draft.problem(capabilities: session.capabilities) {
						Text(problem)
							.foregroundStyle(.red)
					} else {
						Text("The gateway is the Mac's address on the network and the start of the DHCP range.")
					}
				}

				if let failure {
					Section {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
					}
				}
			}
			.spacedLabels()
			.disabled(running)
			.navigationTitle("New Network")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") { dismiss() }
				}

				ToolbarItem(placement: .confirmationAction) {
					if running {
						ProgressView()
					} else {
						Button("Create") {
							create()
						}
						.disabled(draft.problem(capabilities: session.capabilities) != nil)
					}
				}
			}
		}
	}

	private func create() {
		let draft = self.draft

		running = true
		failure = nil

		Task {
			do {
				try await session.call { try await $0.createNetwork(draft) }
				onCreated()
				dismiss()
			} catch {
				failure = error.localizedDescription
			}

			running = false
		}
	}
}

struct TasksView: View {
	let session: ServerSession

	@Environment(\.dismiss) private var dismiss
	@State private var tasks: [TaskSummary] = []
	@State private var error: String?
	@State private var loading = true
	@State private var pendingCancel: TaskSummary?

	var body: some View {
		List {
			if let error {
				Text(error)
					.foregroundStyle(.secondary)
			}

			ForEach(tasks) { task in
				VStack(alignment: .leading, spacing: 2) {
					Text(task.title)
					Text(task.id)
						.font(.caption2.monospaced())
						.foregroundStyle(.secondary)
				}
				.readableRow()
				.rowSwipeActions {
					Button("Cancel Task", systemImage: "xmark.circle", role: .destructive) {
						pendingCancel = task
					}
				}
				.contextMenu {
					Button("Cancel Task", systemImage: "xmark.circle", role: .destructive) {
						pendingCancel = task
					}
				}
			}
		}
		.spacedLabels()
		.overlay {
			if loading {
				ProgressView()
			} else if tasks.isEmpty && error == nil {
				ContentUnavailableView("No Running Task", systemImage: "checkmark.circle", description: Text("Builds, launches and provisioning in progress on the server appear here."))
			}
		}
		.navigationTitle("Running Tasks")
		.inlineNavigationTitle()
		.toolbar {
			ToolbarItem(placement: .confirmationAction) {
				Button("Done") { dismiss() }
			}
		}
		.confirmationDialog(
			"Cancel \(pendingCancel?.title ?? "")?",
			isPresented: Binding(get: { pendingCancel != nil }, set: { if $0 == false { pendingCancel = nil } }),
			titleVisibility: .visible
		) {
			Button("Cancel Task", role: .destructive) {
				if let task = pendingCancel {
					Task {
						do {
							try await session.cancelTask(task.id)
						} catch {
							self.error = ErrorText.describe(error)
						}

						await load()
					}
				}
			}
		}
		.refreshable { await load() }
		.task {
			// No push for tasks: poll while the sheet is open, like the Mac app.
			while Task.isCancelled == false {
				await load()
				try? await Task.sleep(for: .seconds(3))
			}
		}
	}

	private func load() async {
		do {
			tasks = try await session.tasks()
			error = nil
		} catch {
			// SwiftUI cancels a load when the view goes away or reloads: not a failure to show.
			guard Task.isCancelled == false else {
				return
			}

			self.error = ErrorText.describe(error)
		}

		loading = false
	}
}
