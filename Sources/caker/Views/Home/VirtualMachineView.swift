//
//  VirtualMachineView.swift
//  Caker
//
//  Created by Frederic BOLTZ on 14/07/2025.
//

import SwiftUI
import GRPCLib
import CakedLib

extension Shape {
	func fill<Fill: ShapeStyle, Stroke: ShapeStyle>(_ fillStyle: Fill, strokeBorder strokeStyle: Stroke, lineWidth: Double = 1) -> some View {
		if #available(macOS 26.0, *) {
			return
				self
				.fill(fillStyle)
				.background(fillStyle)
		} else {
			return
				self
				.fill(fillStyle)
				.stroke(strokeStyle, lineWidth: lineWidth)
				.background(fillStyle)
		}
	}
}

struct VirtualMachineView: View {
	@Environment(\.appearsActive) var appearsActive
	@Environment(\.materialActiveAppearance) var materialActiveAppearance

	private var selected: Bool
	private let radius: CGFloat = 12
	private let selectedSystemFill = Color(NSColor.secondarySystemFill)
	private let secondarySystemFill = Color(NSColor.tertiarySystemFill)
	private var vm: VirtualMachineDocumentState
	@State private var screenshot: NSImage?

#if TRACE_SWIFTUI_DEALLOC
	let tracker: TrackDealloc
#endif

	init(_ vm: VirtualMachineDocumentState, selected: Bool) {
		self.vm = vm
		self.selected = selected
		self.screenshot = vm.lastScreenshot
#if TRACE_SWIFTUI_DEALLOC
		self.tracker = TrackDealloc(from: "VirtualMachineView \(vm.url.absoluteString)")
#endif
	}

	var body: some View {
		let lightColor = HostVirtualMachineView.vmStatusColor(vm.status)
		let imageName = HostVirtualMachineView.vmActionIcon(vm.status)

		GeometryReader { geometry in
			RoundedRectangle(cornerRadius: radius)
				.fill(self.selected ? selectedSystemFill : secondarySystemFill, strokeBorder: .white, lineWidth: 0.2)
				.overlay {
					VStack(spacing: 0) {
						VStack(spacing: 6) {
							HStack(alignment: .center, spacing: 8) {
								GlossyCircle(color: lightColor)
									.frame(width: 12, height: 12)

								Text(vm.name)
									.font(.system(size: 14, weight: .semibold))
									.lineLimit(1)
								Spacer()

								Button(action: { self.vm.toggleAction() }) {
									Image(systemName: imageName)
										.font(.system(size: 14, weight: .medium))
								}
								.withButtonStyle(.borderless)
								.labelsHidden()
							}
							.padding(.horizontal, 12)
							.padding(.top, 10)

							HStack(spacing: 10) {
								Spacer()
								statBadge(systemImage: "cpu", value: "\(vm.cpuCount) vCPU")
								statBadge(systemImage: "internaldrive", value: vm.humanReadableDiskSize)
								statBadge(systemImage: "memorychip", value: vm.humanReadableMemorySize)
								Spacer()
							}
							.padding(.bottom, 8)
						}
						.background(
							UnevenRoundedRectangle(
								topLeadingRadius: radius,
								bottomLeadingRadius: 0,
								bottomTrailingRadius: 0,
								topTrailingRadius: radius
							)
							.fill(lightColor.opacity(0.10))
						)

						GeometryReader { geom in
							ZStack {
								Group {
									if let screenshot = self.screenshot {
										Image(nsImage: screenshot)
											.resizable()
											.blur(radius: 8)
											.aspectRatio(contentMode: .fill)
									} else {
										LinearGradient(
											colors: [Color(white: 0.12), Color(white: 0.05)],
											startPoint: .top,
											endPoint: .bottom
										)
									}
								}
								.frame(size: geom.size)
								.clipped()

								vm.osImage.frame(width: 72, height: 72)
							}
							.frame(size: geom.size)
						}
						.frame(maxWidth: .infinity, maxHeight: .infinity)
						.clipShape(
							UnevenRoundedRectangle(
								topLeadingRadius: 0,
								bottomLeadingRadius: radius,
								bottomTrailingRadius: radius,
								topTrailingRadius: 0
							)
						)
					}
					.frame(size: geometry.size)
				}
				.clipShape(RoundedRectangle(cornerRadius: radius))
				.frame(size: geometry.size)
				.withGlassEffect(GlassEffect.regular(nil, nil), in: RoundedRectangle(cornerRadius: radius))
				.onReceive(VirtualMachineDocument.NewScreenshot) { notification in
					if let screenshot: Data = self.vm.issuedNotificationFromDocument(notification) {
						self.screenshot = NSImage(data: screenshot)
					}
				}
		}
		.contextMenu {
			Self.contextMenu(self.vm) {
				self.open()
			}
		}
	}

	@ViewBuilder
	static func contextMenu(_ vm: VirtualMachineDocumentState, open: @escaping () -> Void) -> some View {
		Button("Open") {
			open()
		}
		Divider()
		
		if vm.status == .paused {
			Button("Resume") {
				vm.resumeFromUI()
			}
		} else if vm.status.isStopped {
			Button("Start") {
				vm.startFromUI()
			}.disabled(vm.status.isRunning)
		} else if vm.status.isRunning {
			Button("Stop") {
				vm.stopFromUI(force: vm.status != .running || NSEvent.modifierFlags.contains(.option))
			}.disabled(vm.canStop == false)
			
			Button("Pause") {
				vm.suspendFromUI()
			}.disabled(vm.canPause == false)
		}

		Divider()
		Button("Duplicate") {
			vm.duplicateVirtualMachine()
		}.disabled(vm.status.isRunning)

		Button("Rename") {
			vm.renameVirtualMachine()
		}.disabled(vm.status.isStopped == false)

		Button(vm.isContainer ? LocalizedStringKey("Delete container") : LocalizedStringKey("Delete VM")) {
			vm.deleteVirtualMachine()
		}.disabled(vm.status.isRunning)
	}

	@ViewBuilder
	func statBadge(systemImage: String, value: String) -> some View {
		HStack(spacing: 4) {
			Image(systemName: systemImage)
				.font(.system(size: 10, weight: .medium))
			Text(value)
				.font(.system(size: 11, weight: .medium, design: .monospaced))
		}
		.foregroundStyle(.secondary)
		.padding(.horizontal, 8)
		.padding(.vertical, 3)
		.background(Capsule().fill(.secondary.opacity(0.12)))
	}

	func open() {
		func showError(error: Error) {
			_ = Utilities.group.next().makeFutureWithTask {
				await alertError(error)
			}
		}

		let result = Utilities.group.next().makeFutureWithTask {
			await MainApp.app.openVirtualMachine(vm.url)
		}
		
		result.whenFailure { error in
			showError(error: error)
		}
	}

}

#Preview {
	VirtualMachineView(.init(AppState.shared.documents.first!), selected: false)
}

