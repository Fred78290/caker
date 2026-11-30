//
//  VirtualMachineDetailView.swift
//  CakerMobile
//
import CakerMobileKit
import SwiftUI

struct VirtualMachineDetailView: View {
	let session: ServerSession
	let name: String

	@State private var details: VirtualMachineDetails?
	@State private var detailsError: String?
	@State private var confirm: VirtualMachineAction?
	@State private var showScreen = false
	@State private var showShell = false

	var body: some View {
		if let vm = session.virtualMachine(named: name) {
			content(vm)
		} else {
			ContentUnavailableView("\(name) is gone", systemImage: "questionmark.square.dashed", description: Text("This virtual machine no longer exists on the server."))
		}
	}

	private func content(_ vm: VirtualMachineSummary) -> some View {
		List {
			Section {
				Button {
					showScreen = true
				} label: {
					ScreenshotThumbnail(image: session.screenshots[vm.name], isMacOS: vm.isMacOS, isRunning: vm.state.isRunning)
						.aspectRatio(16 / 10, contentMode: .fit)
						.frame(maxWidth: .infinity)
				}
				.buttonStyle(.plain)
				.disabled(session.screenshots[vm.name] == nil || vm.state.isRunning == false)
				.listRowInsets(EdgeInsets())

				HStack {
					StateBadge(state: vm.state)

					if session.busy.contains(vm.name) {
						ProgressView()
							.padding(.leading, 4)
					}

					Spacer()

					if vm.state.isRunning && session.screenshots[vm.name] != nil {
						Text("Screen refreshes every few seconds")
							.font(.caption2)
							.foregroundStyle(.secondary)
					}
				}
			}

			Section {
				actionButtons(vm)
			}

			if vm.state == .running {
				Section {
					Button {
						showShell = true
					} label: {
						Label("Open Shell", systemImage: "terminal")
					}
				} footer: {
					Text("A terminal in the VM through its agent, like `cakectl sh`.")
				}
			}

			if let usage = session.usage[vm.name] {
				Section("Activity") {
					Gauge(value: min(usage.cpuPercent, 100), in: 0...100) {
						Text("CPU (\(usage.cpuCount) cores)")
					} currentValueLabel: {
						Text("\(usage.cpuPercent, format: .number.precision(.fractionLength(0)))%")
					}

					Gauge(value: usage.memoryFraction) {
						Text("Memory")
					} currentValueLabel: {
						Text("\(bytes(usage.memoryUsed)) / \(bytes(usage.memoryTotal))")
					}
				}
			}

			Section("Configuration") {
				row("Address", vm.ipAddress)
				row("Operating system", [vm.osName, vm.osRelease].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
				row("CPUs", vm.cpuCount.map { String($0) })
				row("Memory", vm.memorySize.map { bytes($0) })
				row("Disk", vm.diskSize > 0 ? bytes(vm.diskSize) : nil)
				row("Used on disk", vm.sizeOnDisk > 0 ? bytes(vm.sizeOnDisk) : nil)

				if let created = vm.created {
					LabeledContent("Created", value: created, format: .dateTime)
				}

				if let lastUsed = vm.lastUsed {
					LabeledContent("Last used", value: lastUsed, format: .relative(presentation: .named))
				}
			}

			if vm.state == .running {
				agentSection
			}
		}
		.navigationTitle(vm.name)
		.navigationBarTitleDisplayMode(.inline)
		.refreshable {
			await session.refresh()
			await loadDetails(vm)
		}
		.task(id: vm.state) {
			await loadDetails(vm)
		}
		.confirmationDialog(
			confirm.map { "\($0.title) \(vm.name)?" } ?? "",
			isPresented: Binding(get: { confirm != nil }, set: { if $0 == false { confirm = nil } }),
			titleVisibility: .visible
		) {
			if let action = confirm {
				Button(action.title, role: .destructive) {
					Task { await session.perform(action, on: vm.name) }
				}
			}
		} message: {
			switch confirm {
			case .delete:
				Text("The virtual machine and its disk are deleted from the server. This can't be undone.")
			case .forceStop:
				Text("The virtual machine is turned off without shutting down its system, like pulling the plug.")
			default:
				EmptyView()
			}
		}
		.fullScreenCover(isPresented: $showScreen) {
			ScreenView(session: session, name: vm.name)
		}
		.sheet(isPresented: $showShell) {
			ShellView(session: session, name: vm.name)
		}
	}

	@ViewBuilder
	private var agentSection: some View {
		if let details {
			Section("Guest") {
				row("Host name", details.hostname)
				row("System", [details.osName.nilIfEmpty, details.release].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
				row("Addresses", details.ipAddresses.joined(separator: "\n").nilIfEmpty)
				row("Uptime", details.uptime.map { duration($0) })
				row("Processes", details.processes.map { String($0) })
				row("Agent", details.agentVersion.nilIfEmpty)

				ForEach(details.disks, id: \.self) { disk in
					LabeledContent(disk.mount.isEmpty ? disk.device : disk.mount) {
						Text("\(bytes(disk.used)) / \(bytes(disk.size))")
					}
				}
			}
		} else if let detailsError {
			Section("Guest") {
				Text(detailsError)
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}

	private func actionButtons(_ vm: VirtualMachineSummary) -> some View {
		let busy = session.busy.contains(vm.name)

		return HStack(spacing: 10) {
			ForEach(VirtualMachineAction.allCases) { action in
				Button {
					if action.isDestructive {
						confirm = action
					} else {
						Task { await session.perform(action, on: vm.name) }
					}
				} label: {
					VStack(spacing: 4) {
						Image(systemName: action.systemImage)
							.font(.title3)
						Text(action.title)
							.font(.caption2)
							.lineLimit(1)
							.minimumScaleFactor(0.7)
					}
					.frame(maxWidth: .infinity)
				}
				.buttonStyle(.borderless)
				.tint(action.isDestructive ? .red : .accentColor)
				.disabled(busy || action.isAvailable(for: vm.state) == false)
			}
		}
		.padding(.vertical, 4)
	}

	private func loadDetails(_ vm: VirtualMachineSummary) async {
		guard vm.state == .running else {
			details = nil
			detailsError = nil
			return
		}

		do {
			details = try await session.details(of: vm.name)
			detailsError = nil
		} catch {
			details = nil
			detailsError = String(localized: "The agent of the VM did not answer: \(ErrorText.describe(error))")
		}
	}

	@ViewBuilder
	private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
		if let value {
			LabeledContent(title) {
				Text(value)
					.multilineTextAlignment(.trailing)
					.textSelection(.enabled)
			}
		}
	}

	private func bytes(_ value: UInt64) -> String {
		ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
	}

	private func duration(_ seconds: UInt64) -> String {
		let formatter = DateComponentsFormatter()

		formatter.allowedUnits = [.day, .hour, .minute]
		formatter.unitsStyle = .abbreviated

		return formatter.string(from: TimeInterval(seconds)) ?? "\(seconds)s"
	}
}

/// The VM's screen, full screen, zoomable. It is the screenshot the service pushes every few seconds, not a live console.
struct ScreenView: View {
	let session: ServerSession
	let name: String

	@Environment(\.dismiss) private var dismiss
	@State private var scale: CGFloat = 1
	@GestureState private var pinch: CGFloat = 1

	var body: some View {
		NavigationStack {
			ZStack {
				Color.black.ignoresSafeArea()

				if let image = session.screenshots[name] {
					Image(uiImage: image)
						.resizable()
						.aspectRatio(contentMode: .fit)
						.scaleEffect(scale * pinch)
						.gesture(
							MagnifyGesture()
								.updating($pinch) { value, state, _ in
									state = value.magnification
								}
								.onEnded { value in
									scale = min(max(scale * value.magnification, 1), 5)
								}
						)
						.onTapGesture(count: 2) {
							withAnimation {
								scale = scale > 1 ? 1 : 2
							}
						}
				} else {
					ContentUnavailableView("No Screenshot", systemImage: "photo")
						.foregroundStyle(.white)
				}
			}
			.navigationTitle(name)
			.navigationBarTitleDisplayMode(.inline)
			.toolbarBackground(.visible, for: .navigationBar)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button("Done") {
						dismiss()
					}
				}
			}
		}
	}
}

extension String {
	var nilIfEmpty: String? {
		isEmpty ? nil : self
	}
}
