//
//  VirtualMachinesView.swift
//  Caker
//
//  Created by Frederic BOLTZ on 13/07/2025.
//

import CakedLib
import SwiftUI

struct VirtualMachinesView: View {
	static let cellWidth: CGFloat = 480
	static let cellHeight: CGFloat = 364
	static let cellSpacing: CGFloat = 10

#if TRACE_SWIFTUI_DEALLOC
	let tracker = TrackDealloc(from: "VirtualMachinesView")
#endif

	@Environment(\.appearsActive) private var appearsActive
	var appState: AppState = .shared
	@State var navigationModel: NavigationModel
	@State var columns: [GridItem]
	/// True for the containers. They have no screen to show on a tile, so they are only ever a list.
	var containers: Bool = false
	@AppStorage("VirtualMachinesViewMode") private var viewMode: VirtualMachinesViewMode = .mosaic

	private var sortedDocuments: [VirtualMachineDocumentState] {
		self.navigationModel.documents(containers: self.containers)
	}

	private func openDocument(_ document: VirtualMachineDocumentState) {
		self.navigationModel.selectedVirtualMachine = document

		if self.appearsActive, let vmDocument = AppState.shared.findVirtualMachineDocument(document.url) {
			AppState.shared.currentDocument = vmDocument
		}

		Task {
			await MainApp.app.openVirtualMachine(document.url)
		}
	}

	private func selectDocument(_ document: VirtualMachineDocumentState) {
		self.navigationModel.selectedVirtualMachine = document

		if self.appearsActive, let vmDocument = AppState.shared.findVirtualMachineDocument(document.url) {
			AppState.shared.currentDocument = vmDocument
		}
	}

	@ViewBuilder
	func virtualMachineView(_ document: VirtualMachineDocumentState) -> some View {
		let selected = self.navigationModel.selectedVirtualMachine?.id == document.id

		VirtualMachineView(document, selected: selected)
			.frame(size: .init(width: Self.cellWidth, height: Self.cellHeight))
	}

	var body: some View {
		switch self.containers ? .list : self.viewMode {
		case .mosaic:
			self.mosaicBody
		case .list:
			self.listBody
		}
	}

	@ViewBuilder
	private var mosaicBody: some View {
		if self.sortedDocuments.isEmpty {
			EmptyListView()
		} else {
			GeometryReader { geometry in
				ScrollView {
					LazyVGrid(columns: self.columns, alignment: .leading, spacing: Self.cellSpacing) {
						ForEach(self.sortedDocuments, id: \.url) { document in
							self.virtualMachineView(document)
								.onTapGesture(count: 2) {
									self.openDocument(document)
								}
								.onTapGesture {
									self.selectDocument(document)
								}
						}
					}
					.padding(Self.cellSpacing)
				}
			}
			.frame(minWidth: Self.cellWidth + Self.cellSpacing, maxWidth: .infinity, minHeight: Self.cellWidth + Self.cellSpacing, maxHeight: .infinity)
			.onGeometryChange(for: CGRect.self) { proxy in
				proxy.frame(in: .global)
			} action: { newValue in
				self.columns = Self.buildColumns(newValue.size)
			}
		}
	}

	@ViewBuilder
	private func listRow(_ document: VirtualMachineDocumentState) -> some View {
		HStack(spacing: 12) {
			document.osImage
				.frame(width: 28, height: 28)

			VStack(alignment: .leading, spacing: 2) {
				Text(document.name)
					.font(.system(size: 13, weight: .semibold))
					.lineLimit(1)
				Text(document.status.humanReadable)
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
			}

			Spacer()

			GlossyCircle(color: HostVirtualMachineView.vmStatusColor(document.status))
				.frame(width: 10, height: 10)
		}
		.padding(.vertical, 4)
		.contentShape(Rectangle())
		.gesture(
			DragGesture(minimumDistance: 0)
				.onChanged({ _ in
					self.selectDocument(document)
				}).simultaneously(with: TapGesture(count: 2).onEnded {
					self.openDocument(document)
			 })
		)
	}

	@ViewBuilder
	private var listBody: some View {
		if self.sortedDocuments.isEmpty {
			EmptyListView()
		} else {
			List(self.sortedDocuments, id: \.self, selection: $navigationModel.selectedVirtualMachine) { document in
				self.listRow(document)
			}
			.contextMenu(forSelectionType: VirtualMachineDocumentState.self) { selection in
				if let document = selection.first {
					Button("Open") {
						self.openDocument(document)
					}
					Divider()
					
					if document.status == .paused {
						Button("Resume") {
							document.resumeFromUI()
						}
					} else if document.canStart {
						Button("Start") {
							document.startFromUI()
						}.disabled(document.status.isRunning)
					}

					Button("Stop") {
						document.stopFromUI(force: document.status != .running || NSEvent.modifierFlags.contains(.option))
					}.disabled(document.canStop == false)

					Button("Pause") {
						document.suspendFromUI()
					}.disabled(document.canPause == false)

					Divider()
					Button("Duplicate") {
						document.duplicateVirtualMachine()
					}.disabled(document.status.isRunning)

					Button("Rename") {
						document.renameVirtualMachine()
					}.disabled(document.status.isStopped == false)

					Button(self.containers ? LocalizedStringKey("Delete container") : LocalizedStringKey("Delete VM")) {
						document.deleteVirtualMachine()
					}.disabled(document.status.isRunning)
				}
			} primaryAction: { selection in
				if let document = selection.first {
					self.selectDocument(document)
				}
			}
			.listStyle(.inset(alternatesRowBackgrounds: true))
			.onChange(of: self.navigationModel.selectedVirtualMachine) { _, newValue in
				if self.appearsActive, let document = newValue.flatMap({ AppState.shared.findVirtualMachineDocument($0.url) }) {
					AppState.shared.currentDocument = document
				}
			}
		}
	}

	static func buildColumns(_ size: CGSize) -> [GridItem] {
		let numOfColums = max(Int(size.width) / Int(cellWidth - cellSpacing), 1)
		return Array(repeating: GridItem(.fixed(cellWidth)), count: numOfColums)
	}
}
