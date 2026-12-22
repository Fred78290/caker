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
		case certificates

		var id: String { rawValue }
	}

	@Environment(AppModel.self) private var model
	let session: ServerSession
	@Binding var selection: String?

	@State private var search = ""
	@State private var sheet: Sheet?
	@State private var editor: ServerEditorRequest?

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
							HStack {
								Button("Try Again") {
									session.connect()
								}

								// A refused or expired client certificate is fixed in the server's settings.
								Button("Edit Server") {
									editor = ServerEditorRequest(profile: session.profile, secrets: model.secrets(for: session.profile.id), isNew: false)
								}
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
					.listRow(selecting: vm.name, in: $selection)
					.contextMenu {
						actionsMenu(vm)
					}
					.rowSwipeActions(edge: .leading) {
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
		.listSearch(text: $search, prompt: "Name or IP address")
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

					// A certificate is only used over TLS: a plain connection has nothing to do with them.
					if session.profile.security != .plain {
						Button("Client Certificates", systemImage: "person.badge.key") {
							sheet = .certificates
						}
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
		.formSheet(item: $sheet) { sheet in
			Group {
				switch sheet {
				case .create:
					CreateVirtualMachineView(session: session) { name in
						selection = name
					}
				case .tasks:
					NavigationStack {
						TasksView(session: session)
					}
				case .certificates:
					ClientCertificatesView(session: session)
				}
			}
			.presentationSizing(.page)
		}
		.formSheet(item: $editor) { request in
			// Saving reconnects the session with the new settings.
			ServerEditorView(request: request) { profile, secrets in
				model.save(profile, secrets: secrets)
			}
			.presentationSizing(.page)
		}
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
			ScreenshotThumbnail(image: screenshot, osIcon: OSIcon.name(for: vm), isRunning: vm.state.isRunning, isLoading: isCapturing)
				.frame(width: 72, height: 48)

			VStack(alignment: .leading, spacing: 3) {
				HStack(spacing: 6) {
					/*OSIconView(name: OSIcon.name(for: vm))
						.frame(width: 18, height: 18)*/

					Text(vm.name)
						.font(.headline)
						.lineLimit(1)
				}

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
	/// The picture of the VM's system (`OSIcon`), shown while there is no screen.
	let osIcon: String
	var isDetail: Bool = false
	let isRunning: Bool
	/// The screen is being fetched: a spinner instead of the placeholder icon.
	var isLoading = false

	var body: some View {
		ZStack {
			RoundedRectangle(cornerRadius: 6)
				.fill(Color(red: 0.11, green: 0.09, blue: 0.08))

			if let image, isRunning {
				Image(uiImage: image)
					.resizable()
					.aspectRatio(contentMode: .fit)
			}

			// At most 56 pt, as in Caker's VM page: the icons are 128 px and blur when stretched over a large preview.
			if isDetail {
				if isRunning, isLoading {
					ProgressView()
						.tint(.white)
				}
			} else {
				OSIconView(name: osIcon)
					.frame(maxWidth: 56, maxHeight: 56)
					.padding(6)
					.opacity(isRunning ? 0.8 : 1)
			}
		}
		.clipShape(RoundedRectangle(cornerRadius: 6))
	}
}

/// One of the system icons bundled from the Mac app's `Resources/icons`, like Caker.app's home window shows for each VM.
struct OSIconView: View {
	let name: String

	var body: some View {
		if let image = Self.image(named: name) {
			Image(uiImage: image)
				.resizable()
				.aspectRatio(contentMode: .fit)
				.accessibilityHidden(true)
		} else {
			Image(systemName: name == "mac" ? "apple.logo" : "pc")
				.resizable()
				.aspectRatio(contentMode: .fit)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
		}
	}

	@MainActor private static var cache: [String: UIImage] = [:]

	@MainActor private static func image(named name: String) -> UIImage? {
		if let image = cache[name] {
			return image
		}

		guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "icons"), let image = UIImage(contentsOfFile: url.path) else {
			#if DEBUG
			print("Missing icon for \(name) in Bundle.main \(Bundle.main.bundleURL.path)")
			#endif
			return nil
		}

		cache[name] = image
		return image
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
