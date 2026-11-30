//
//  VirtualMachineListView.swift
//  CakerMobile
//
import CakerMobileKit
import SwiftUI

struct VirtualMachineListView: View {
	private enum Sheet: String, Identifiable {
		case create
		case tasks

		var id: String { rawValue }
	}

	let session: ServerSession
	@Binding var selection: String?

	@State private var search = ""
	@State private var sheet: Sheet?

	private var filtered: [VirtualMachineSummary] {
		guard search.isEmpty == false else {
			return session.virtualMachines
		}

		return session.virtualMachines.filter {
			$0.name.localizedCaseInsensitiveContains(search) || ($0.ipAddress?.contains(search) ?? false)
		}
	}

	var body: some View {
		@Bindable var session = session

		List(selection: $selection) {
			if case .failed(let reason) = session.state {
				Section {
					Label {
						VStack(alignment: .leading, spacing: 6) {
							Text("Unable to reach \(session.profile.name)")
								.font(.headline)
							Text(reason)
								.font(.callout)
								.foregroundStyle(.secondary)
							Button("Try Again") {
								session.connect()
							}
							.buttonStyle(.bordered)
						}
					} icon: {
						Image(systemName: "exclamationmark.triangle.fill")
							.foregroundStyle(.orange)
					}
				}
			}

			ForEach(filtered) { vm in
				VirtualMachineRow(vm: vm, screenshot: session.screenshots[vm.name], usage: session.usage[vm.name], isBusy: session.busy.contains(vm.name), isCapturing: session.capturing.contains(vm.name))
					.tag(vm.name)
					.contextMenu {
						actionsMenu(vm)
					}
					.swipeActions(edge: .leading) {
						if vm.state.canStart {
							Button("Start", systemImage: "play.fill") {
								Task { await session.perform(.start, on: vm.name) }
							}
							.tint(.green)
						} else if vm.state.canStop {
							Button("Stop", systemImage: "stop.fill") {
								Task { await session.perform(.stop, on: vm.name) }
							}
							.tint(.orange)
						}
					}
			}
		}
		.overlay {
			if session.hasLoaded && session.virtualMachines.isEmpty {
				ContentUnavailableView("No Virtual Machines", systemImage: "desktopcomputer", description: Text("This caked service has no virtual machine yet."))
			} else if session.hasLoaded == false && session.state == .connecting {
				ProgressView("Connecting to \(session.profile.name)…")
			}
		}
		.searchable(text: $search, prompt: "Name or IP address")
		.refreshable {
			await session.refresh()
		}
		.navigationTitle(session.profile.name)
		.toolbar {
			ToolbarItem(placement: .status) {
				LiveIndicator(isLive: session.isLive, state: session.state)
			}

			ToolbarItem(placement: .primaryAction) {
				Button("New Virtual Machine", systemImage: "plus") {
					sheet = .create
				}
			}

			ToolbarItem(placement: .primaryAction) {
				Menu {
					Button("Running Tasks", systemImage: "list.bullet.rectangle") {
						sheet = .tasks
					}

					Divider()

					Button("Reconnect", systemImage: "arrow.triangle.2.circlepath") {
						session.connect()
					}
				} label: {
					Label("More", systemImage: "ellipsis.circle")
				}
			}
		}
		.sheet(item: $sheet) { sheet in
			switch sheet {
			case .create:
				CreateVirtualMachineView(session: session) { name in
					selection = name
				}
			case .tasks:
				NavigationStack {
					TasksView(session: session)
				}
			}
		}
		.alert(
			"Error",
			isPresented: Binding(get: { session.lastError != nil }, set: { if $0 == false { session.lastError = nil } }),
			actions: { Button("OK", role: .cancel) {} },
			message: { Text(session.lastError ?? "") }
		)
	}

	@ViewBuilder
	private func actionsMenu(_ vm: VirtualMachineSummary) -> some View {
		ForEach(VirtualMachineAction.allCases.filter { $0 != .delete && $0.isAvailable(for: vm.state) }) { action in
			Button(action.title, systemImage: action.systemImage, role: action.isDestructive ? .destructive : nil) {
				Task { await session.perform(action, on: vm.name) }
			}
		}
	}
}

private struct LiveIndicator: View {
	let isLive: Bool
	let state: ServerSession.ConnectionState

	var body: some View {
		HStack(spacing: 6) {
			Circle()
				.fill(color)
				.frame(width: 8, height: 8)

			Text(text)
				.font(.caption)
				.foregroundStyle(.secondary)
		}
	}

	private var color: Color {
		switch state {
		case .connected:
			return isLive ? .green : .yellow
		case .connecting:
			return .orange
		case .failed:
			return .red
		case .disconnected:
			return .gray
		}
	}

	private var text: String {
		switch state {
		case .connected:
			return isLive ? String(localized: "Live") : String(localized: "Connected")
		case .connecting:
			return String(localized: "Connecting")
		case .failed:
			return String(localized: "Offline")
		case .disconnected:
			return String(localized: "Disconnected")
		}
	}
}

struct VirtualMachineRow: View {
	let vm: VirtualMachineSummary
	let screenshot: UIImage?
	let usage: VirtualMachineUsage?
	let isBusy: Bool
	var isCapturing = false

	var body: some View {
		HStack(spacing: 12) {
			ScreenshotThumbnail(image: screenshot, isMacOS: vm.isMacOS, isRunning: vm.state.isRunning, isLoading: isCapturing)
				.frame(width: 72, height: 48)

			VStack(alignment: .leading, spacing: 3) {
				Text(vm.name)
					.font(.headline)
					.lineLimit(1)

				HStack(spacing: 6) {
					StateBadge(state: vm.state)

					if let ip = vm.ipAddress, vm.state.isRunning {
						Text(ip)
							.font(.caption.monospacedDigit())
							.foregroundStyle(.secondary)
					}
				}

				if let usage {
					Text("CPU \(usage.cpuPercent, format: .number.precision(.fractionLength(0)))% · RAM \(usage.memoryFraction, format: .percent.precision(.fractionLength(0)))")
						.font(.caption2.monospacedDigit())
						.foregroundStyle(.secondary)
				}
			}

			Spacer(minLength: 0)

			if isBusy {
				ProgressView()
			}
		}
		.padding(.vertical, 2)
	}
}

struct ScreenshotThumbnail: View {
	let image: UIImage?
	let isMacOS: Bool
	let isRunning: Bool
	/// The screen is being fetched: a spinner instead of the placeholder icon.
	var isLoading = false

	var body: some View {
		ZStack {
			RoundedRectangle(cornerRadius: 6)
				.fill(Color.black.opacity(isRunning ? 0.85 : 0.08))

			if let image, isRunning {
				Image(uiImage: image)
					.resizable()
					.aspectRatio(contentMode: .fit)
			} else if isRunning, isLoading {
				ProgressView()
					.tint(.white)
			} else {
				Image(systemName: isMacOS ? "apple.logo" : "pc")
					.font(.title3)
					.foregroundStyle(isRunning ? Color.white.opacity(0.7) : Color.secondary)
			}
		}
		.clipShape(RoundedRectangle(cornerRadius: 6))
	}
}

struct StateBadge: View {
	let state: VirtualMachineState

	var body: some View {
		Text(title)
			.font(.caption2.weight(.semibold))
			.padding(.horizontal, 6)
			.padding(.vertical, 2)
			.background(color.opacity(0.18), in: Capsule())
			.foregroundStyle(color)
	}

	private var title: String {
		switch state {
		case .stopped:
			return String(localized: "Stopped")
		case .running:
			return String(localized: "Running")
		case .paused:
			return String(localized: "Paused")
		case .provisioning:
			return String(localized: "Provisioning")
		case .restarting:
			return String(localized: "Restarting")
		case .error:
			return String(localized: "Error")
		case .unknown:
			return String(localized: "Unknown")
		}
	}

	var color: Color {
		switch state {
		case .running:
			return .green
		case .paused:
			return .yellow
		case .provisioning, .restarting:
			return .blue
		case .error:
			return .red
		case .stopped, .unknown:
			return .gray
		}
	}
}
