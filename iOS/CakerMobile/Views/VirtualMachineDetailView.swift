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
	@State private var showConsole = false
	@State private var showShell = false
	@State private var agentUpdated = false
	@State private var actionsWidth: CGFloat = 0
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass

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
				// A container has no screen: nothing to picture, and no console
				if vm.isContainer == false {
					ScreenshotThumbnail(image: session.screenshots[vm.name], osIcon: OSIcon.name(for: vm), isDetail: true, isRunning: vm.state.isRunning, isLoading: session.capturing.contains(vm.name))
						.aspectRatio(16 / 10, contentMode: .fit)
						#if os(tvOS)
						// The full width of a TV would push every action below the screen.
						.frame(maxHeight: 420)
						#endif
						.frame(maxWidth: .infinity)
						// Only a tap opens the console from the picture: Apple TV uses the button below.
						#if !os(tvOS)
						.overlay(alignment: .bottomTrailing) {
							if vm.state.isRunning {
								Label("Console", systemImage: "play.display")
									.font(.caption.weight(.semibold))
									.padding(.horizontal, 8)
									.padding(.vertical, 4)
									.background(.ultraThinMaterial, in: Capsule())
									.padding(8)
							}
						}
						#endif
						.onTapGesture {
							showConsole = vm.state.isRunning
						}
						.listRowInsets(EdgeInsets())
				}

				HStack {
					OSIconView(name: OSIcon.name(for: vm))
						.frame(width: 28, height: 28)

					StateBadge(state: vm.state)

					if session.busy.contains(vm.name) {
						ProgressView()
							.padding(.leading, 4)
					}

					Spacer()

					#if !os(tvOS)
					if vm.state.isRunning && vm.isContainer == false {
						Text("Tap the screen for the live console")
							.font(.caption2)
							.foregroundStyle(.secondary)
					}
					#endif
				}
				.readableRow()

				if vm.state.isRunning, session.screenshots[vm.name] == nil, let failure = session.screenshotFailures[vm.name] {
					Label("No picture of the screen: \(failure)", systemImage: "exclamationmark.triangle")
						.font(.caption)
						.foregroundStyle(.secondary)
						.readableRow()
				}
			}

			Section {
				actionButtons(vm)
			}

			if vm.state.isRunning && (vm.isContainer == false || vm.state == .running) {
				Section {
					if vm.isContainer == false {
						Button {
							showConsole = true
						} label: {
							Label("Open Console", systemImage: "play.display")
						}
					}

					if vm.state == .running {
						Button {
							showShell = true
						} label: {
							Label("Open Shell", systemImage: "terminal")
						}

						// A container's agent can't be updated
						if vm.isContainer == false {
							updateAgentButton(vm)
						}
					}
				} footer: {
					if vm.isContainer {
						Text("The shell is a terminal through the VM's agent, like `cakectl sh`.")
					} else {
						Text("The console shows the VM's screen live over VNC. The shell is a terminal through the VM's agent, like `cakectl sh`.")
					}
				}
			}

			if let usage = session.usage[vm.name] {
				Section("Activity") {
					UsageGauge(title: "CPU (\(usage.cpuCount) cores)", fraction: usage.cpuPercent / 100, value: "\(usage.cpuPercent.formatted(.number.precision(.fractionLength(0))))%")
						.readableRow()

					UsageGauge(title: "Memory", fraction: usage.memoryFraction, value: "\(bytes(usage.memoryUsed)) / \(bytes(usage.memoryTotal))")
						.readableRow()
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
						.readableRow()
				}

				if let lastUsed = vm.lastUsed {
					LabeledContent("Last used", value: lastUsed, format: .relative(presentation: .named))
						.readableRow()
				}
			}

			if vm.state == .running {
				agentSection
			}
		}
		.spacedLabels()
		.navigationTitle(vm.name)
		.inlineNavigationTitle()
		.refreshable {
			await session.refresh()
			await loadDetails(vm)
		}
		// Not `.task`: opening this page a second time on iPhone, SwiftUI sends it a disappear while it stays on screen, which
		// cancelled the load for good and left the page without the guest's details, offering to update a current agent.
		.onChange(of: vm.state, initial: true) {
			Task { await loadDetails(vm) }
		}
		// The last screen of a running VM, refreshed every 10 seconds while this page shows (not while the console,
		// which has the live one, is open).
		/*.task(id: "\(vm.state.isRunning)-\(showConsole)") {
			guard vm.state.isRunning, showConsole == false else {
				return
			}

			while Task.isCancelled == false {
				await session.refreshScreenshot(of: vm.name)
				try? await Task.sleep(for: .seconds(10))
			}
		}*/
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
		// On iPhone this page covers the list that shows the failed actions, so it has to show them itself.
		.alert(
			"Error",
			isPresented: Binding(get: { horizontalSizeClass == .compact && session.lastError != nil }, set: { if $0 == false { session.lastError = nil } }),
			actions: { Button("OK", role: .cancel) {} },
			message: { Text(session.lastError ?? "") }
		)
		.fullScreenCover(isPresented: $showConsole) {
			ConsoleView(session: session, name: vm.name)
		}
		// Full screen like the console: a sheet on iPad is a small box, too small for a terminal.
		.fullScreenCover(isPresented: $showShell) {
			ShellView(session: session, name: vm.name)
		}
	}

	// Offered whether or not the agent answers: an agent that doesn't is a reason to install it again.
	private func updateAgentButton(_ vm: VirtualMachineSummary) -> some View {
		Button {
			agentUpdated = false

			Task {
				if await session.updateAgent(of: vm.name) {
					agentUpdated = true
					// The agent restarts with the install
					try? await Task.sleep(for: .seconds(2))
					await loadDetails(vm)
				}
			}
		} label: {
			HStack {
				if details?.agentIsNewer == true {
					Label("Downgrade Agent", systemImage: "arrow.uturn.backward.circle")
				} else if details?.agentIsCurrent == true {
					Label("Reinstall Agent", systemImage: "arrow.clockwise.circle")
				} else {
					Label("Update Agent", systemImage: "arrow.down.circle")
				}

				Spacer()

				if session.updatingAgent.contains(vm.name) {
					ProgressView()
				} else if let version = details?.availableAgentVersion {
					Text("\(version) available")
						.font(.caption)
						.foregroundStyle(.secondary)
				} else if let details, details.agentIsNewer {
					Text(verbatim: details.installerAgentVersion)
						.font(.caption)
						.foregroundStyle(.secondary)
				} else if agentUpdated {
					Image(systemName: "checkmark.circle.fill")
						.foregroundStyle(.green)
						.accessibilityLabel("Agent updated")
				}
			}
		}
		.disabled(session.busy.contains(vm.name))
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
					.readableRow()
				}
			}
		} else if let detailsError {
			Section("Guest") {
				Text(detailsError)
					.font(.callout)
					.foregroundStyle(.secondary)
					.readableRow()
			}
		}
	}

	/// One row when the six titles fit at full size, else two rows of three: shrinking each title to fit its own button
	/// gave them different sizes.
	private func actionButtons(_ vm: VirtualMachineSummary) -> some View {
		let actions = VirtualMachineAction.allCases
		let columns = actionsWidth < 600 ? 3 : actions.count

		return Grid(horizontalSpacing: 10, verticalSpacing: 10) {
			ForEach(Array(stride(from: 0, to: actions.count, by: columns)), id: \.self) { first in
				GridRow {
					ForEach(actions[first..<min(first + columns, actions.count)]) { action in
						actionButton(action, on: vm)
					}
				}
			}
		}
		// Each row takes the height of its tallest button, which the others then fill.
		.fixedSize(horizontal: false, vertical: true)
		.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
		.padding(.vertical, 4)
	}

	private func actionButton(_ action: VirtualMachineAction, on vm: VirtualMachineSummary) -> some View {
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
					.frame(minHeight: Self.symbolHeight) // same height for every symbol, so the labels line up
				Text(action.title)
					.font(.caption2)
					// With a large text size, two words wrap ("Forcer l'arrêt").
					.lineLimit(action.title.contains(" ") ? 2 : 1)
					.multilineTextAlignment(.center)
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
		}
		.rowButtonStyle()
		.tint(action.isDestructive ? .red : .accentColor)
		.disabled(session.busy.contains(vm.name) || action.isAvailable(for: vm.state) == false)
	}

	/// Taller than the tallest symbol of the actions, which Apple TV draws much larger.
	#if os(tvOS)
	private static let symbolHeight: CGFloat = 68
	#else
	private static let symbolHeight: CGFloat = 28
	#endif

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
					.selectableText()
			}
			.readableRow()
		}
	}

	private func bytes(_ value: UInt64) -> String {
		ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
	}

	private func duration(_ seconds: TimeInterval) -> String {
		let formatter = DateComponentsFormatter()

		formatter.allowedUnits = [.day, .hour, .minute]
		formatter.unitsStyle = .abbreviated

		return formatter.string(from: seconds) ?? "\(Int(seconds))s"
	}
}

extension String {
	var nilIfEmpty: String? {
		isEmpty ? nil : self
	}
}
