//
//  NetworksView.swift
//  CakerMobile
//
import CakerMobileKit
import SwiftUI

struct NetworksView: View {
	let session: ServerSession

	@Environment(\.dismiss) private var dismiss
	@State private var networks: [NetworkSummary] = []
	@State private var error: String?
	@State private var loading = true

	var body: some View {
		List {
			if let error {
				Text(error)
					.foregroundStyle(.secondary)
			}

			ForEach(networks) { network in
				VStack(alignment: .leading, spacing: 4) {
					HStack {
						Circle()
							.fill(network.running ? Color.green : Color.gray)
							.frame(width: 8, height: 8)

						Text(network.name)
							.font(.headline)

						Spacer()

						Text(network.mode)
							.font(.caption)
							.foregroundStyle(.secondary)
					}

					if network.gateway.isEmpty == false {
						Text("\(network.gateway) / \(network.netmask)")
							.font(.caption.monospacedDigit())
							.foregroundStyle(.secondary)
					}

					if network.description.isEmpty == false {
						Text(network.description)
							.font(.caption)
							.foregroundStyle(.secondary)
					}
				}
			}
		}
		.overlay {
			if loading {
				ProgressView()
			} else if networks.isEmpty && error == nil {
				ContentUnavailableView("No Networks", systemImage: "network")
			}
		}
		.navigationTitle("Networks")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			ToolbarItem(placement: .confirmationAction) {
				Button("Done") { dismiss() }
			}
		}
		.refreshable { await load() }
		.task { await load() }
	}

	private func load() async {
		do {
			networks = try await session.networks()
			error = nil
		} catch {
			self.error = ErrorText.describe(error)
		}

		loading = false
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
				.swipeActions {
					Button("Cancel Task", systemImage: "xmark.circle", role: .destructive) {
						pendingCancel = task
					}
				}
			}
		}
		.overlay {
			if loading {
				ProgressView()
			} else if tasks.isEmpty && error == nil {
				ContentUnavailableView("No Running Task", systemImage: "checkmark.circle", description: Text("Builds, launches and provisioning in progress on the server appear here."))
			}
		}
		.navigationTitle("Running Tasks")
		.navigationBarTitleDisplayMode(.inline)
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
			self.error = ErrorText.describe(error)
		}

		loading = false
	}
}
