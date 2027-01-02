//
//  HomeView.swift
//  Caker
//
//  Created by Frederic BOLTZ on 13/07/2025.
//

import CakeAgentLib
import CakedLib
import GRPCLib
import SwiftUI

struct HomeView: View {
	@Environment(\.appearsActive) private var appearsActive

	private var appState = AppState.shared

	@State var navigationModel: NavigationModel
	@State private var presented: Bool = false
	@State private var mustShowDetailView: Bool = true
	@State private var window: NSWindow? = nil
	@State private var selectedCategory: Category = .virtualMachine

	init(navigationModel: NavigationModel) {
		self.navigationModel = navigationModel
	}

	private var deleteButtonDisabled: Bool {
		switch self.selectedCategory {
		case .templates:
			return navigationModel.selectedTemplate == nil
		case .virtualMachine, .containers:
			guard let vm = navigationModel.selectedVirtualMachine else {
				return true
			}

			return vm.status == .running
		case .networks:
			guard let network = navigationModel.selectedNetwork else {
				return true
			}

			return network.usedBy.used != 0 || [.nat, .bridged].contains(network.mode)
		case .images:
			return navigationModel.selectedRemote == nil
		case .cache:
			return navigationModel.selectedCachedImage == nil
		case .compose:
			return navigationModel.selectedComposeProject == nil
		case .certificates:
			return navigationModel.selectedCertificate == nil
		case .tasks:
			// Cancellation is done per-row, not via the toolbar Delete button.
			return true
		}
	}

	private var plusButtonDisabled: Bool {
		switch self.selectedCategory {
		case .templates, .tasks:
			return true
		case .cache:
			guard let image = navigationModel.selectedCachedImage else {
				return true
			}

			return CachedImageKind(cacheType: image.type).canCreateVirtualMachine == false
		default:
			return false
		}
	}

	var body: some View {
		self.navigationView
			.toolbar {
				ToolbarItemGroup(placement: .primaryAction) {
					self.connectButton

					Button("Delete", systemImage: "trash") {
						self.actionDelete()
					}.disabled(self.deleteButtonDisabled)

					Button("Plus", systemImage: "plus") {
						self.actionPlus()
					}.disabled(self.plusButtonDisabled)

					if self.selectedCategory == .compose {
						Button("Library", systemImage: "books.vertical") {
							self.navigationModel.composeLibraryToken += 1
						}
						.help("Browse the compose template library")
					}

					Spacer()
					
					if self.selectedCategory == .virtualMachine {
						Picker("View mode", selection: $navigationModel.virtualMachinesViewMode) {
							ForEach(VirtualMachinesViewMode.allCases) { mode in
								Image(systemName: mode.iconName)
									.help(mode.label)
									.tag(mode)
							}
						}
						.pickerStyle(.segmented)
						.labelsHidden()
						.frame(width: 76)
					}

					if haveDetailView {
						Button("Detail", systemImage: "sidebar.squares.right") {
							self.mustShowDetailView.toggle()
						}
					}
				}
			}
			.glassedSheet(isPresented: $presented) {
				self.sheet
					.colorSchemeForColor()
			}
			.onAppear {
				self.applyPendingSidebarRequest()
			}
			.onChange(of: self.navigationModel.pendingSidebarCategory) {
				self.applyPendingSidebarRequest()
			}
			.onChange(of: self.appState.connectionMode) {
				self.navigationModel.resetSelections()
			}.onChange(of: self.appState.virtualMachines) {
				if let selectedVirtualMachine = navigationModel.selectedVirtualMachine, self.appState.findVirtualMachineDocument(selectedVirtualMachine.url) == nil {
					navigationModel.selectedVirtualMachine = nil
				}
			}.onChange(of: self.appState.networks) {
				if let selectedNetwork = navigationModel.selectedNetwork {
					// The selection is a copy: refresh it so the detail pane follows state changes (running, usage, ...).
					if let current = self.appState.networks.first(where: { $0.name == selectedNetwork.name }) {
						if current != selectedNetwork {
							navigationModel.selectedNetwork = current
						}
					} else {
						navigationModel.selectedNetwork = nil
					}
				}
			}.onChange(of: self.appState.templates) {
				if let selectedTemplate = navigationModel.selectedTemplate, self.appState.templateExists(name: selectedTemplate.name) == false {
					navigationModel.selectedTemplate = nil
				}
			}.onChange(of: self.appState.remotes) {
				if let selectedRemote = navigationModel.selectedRemote, self.appState.remoteExists(name: selectedRemote.name) == false {
					navigationModel.selectedRemote = nil
				}
			}.onReceive(AppState.AppStateChanged) { notification in
				self.navigationModel.selectedTemplate = nil
				self.navigationModel.selectedVirtualMachine = nil
				self.navigationModel.selectedNetwork = nil
				self.navigationModel.selectedRemote = nil

				if self.appearsActive {
					self.appState.currentDocument = nil
				}
			}
	}

	@ViewBuilder
	var connectButton: some View {
		if self.appState.connectionMode == .remote {
			Button("Disconnect", systemImage: "rectangle.connected.to.line.below") {
				self.appState.connectToLocal()
			}
			.foregroundStyle(.green)
			.font(.system(size: 10, weight: .regular, design: .default))
		} else {
			Image(systemName: "circle")
				.resizable()
				.renderingMode(.template)
				.foregroundStyle(self.appState.connectionMode == .app ? .red : .green)
				.aspectRatio(contentMode: .fit)
				.opacity(0.8)
				.frame(width: 24, height: 24)
				.padding(4)
				.overlay {
					Image(systemName: "app.connected.to.app.below.fill")
						.resizable()
						.renderingMode(.template)
						.foregroundStyle(self.appState.connectionMode == .app ? .red : .green)
						.aspectRatio(contentMode: .fit)
						.opacity(0.8)
						.frame(width: 14, height: 14)
						.padding(4)
				}
		}
	}

	@ViewBuilder
	var navigationView: some View {
		if self.showDetailView {
			NavigationSplitView(columnVisibility: $navigationModel.navigationSplitViewVisibility) {
				self.sidebar
			} content: {
				self.content
			} detail: {
				self.detail
			}
		} else {
			NavigationSplitView(columnVisibility: $navigationModel.navigationSplitViewVisibility) {
				self.sidebar
			} detail: {
				self.content
			}
		}
	}

	/// Picks up a compose "Open"/"New compose project…" request the menu-bar extra made right
	/// before calling `openWindow(id: "home")` — see `NavigationModel.pendingSidebarCategory`'s doc
	/// comment for why this bridge exists instead of `CakerMenuBarExtraScene` touching
	/// `selectedCategory` directly (it's local `@State` here, not part of `NavigationModel`).
	private func applyPendingSidebarRequest() {
		guard let category = navigationModel.pendingSidebarCategory else {
			return
		}

		navigationModel.pendingSidebarCategory = nil

		if self.selectedCategory != category {
			self.selectedCategory = category
		}

		if category == .compose && navigationModel.pendingNewComposeProject {
			navigationModel.pendingNewComposeProject = false
			self.presented = true
		}
	}

	func selectedCategoryDidChanged(_ oldValue: Category, _ newValue: Category) {
		func clearSelectection(_ category: Category) {
			switch category {
			case .virtualMachine, .containers:
				navigationModel.selectedVirtualMachine = nil
			case .networks:
				navigationModel.selectedNetwork = nil
			case .images:
				navigationModel.selectedRemote = nil
			case .templates:
				navigationModel.selectedTemplate = nil
			case .tasks:
				break
			case .cache:
				navigationModel.selectedCachedImage = nil
			case .compose:
				navigationModel.selectedComposeProject = nil
			case .certificates:
				navigationModel.selectedCertificate = nil
			}
		}

		navigationModel.newSelectedCategory(newValue)

		clearSelectection(oldValue)
		clearSelectection(newValue)
	}

	var haveDetailView: Bool {
		guard self.selectedCategory != .virtualMachine else {
			// Mosaic mode already shows a live screenshot/status on every tile, so the detail
			// column only makes sense once the VM collection is shown as a plain list.
			return self.navigationModel.virtualMachinesViewMode == .list
		}

		// A task entry (id + title) is too sparse to warrant its own detail column.
		guard self.selectedCategory != .tasks, self.selectedCategory != .cache, self.selectedCategory != .certificates else {
			return false
		}

		if self.selectedCategory == .templates && self.navigationModel.selectedTemplate == nil {
			return false
		}

		if self.selectedCategory == .networks && self.navigationModel.selectedNetwork == nil {
			return false
		}

		if self.selectedCategory == .compose && self.navigationModel.selectedComposeProject == nil {
			return false
		}

		return true
	}

	var showDetailView: Bool {
		switch self.selectedCategory {
		case .virtualMachine:
			guard self.navigationModel.virtualMachinesViewMode == .list, navigationModel.selectedVirtualMachine != nil else {
				return false
			}
		case .containers:
			guard navigationModel.selectedVirtualMachine != nil else {
				return false
			}
		case .networks:
			guard navigationModel.selectedNetwork != nil else {
				return false
			}
		case .images:
			guard navigationModel.selectedRemote != nil else {
				return false
			}
		case .templates:
			guard navigationModel.selectedTemplate != nil else {
				return false
			}
		case .compose:
			guard navigationModel.selectedComposeProject != nil else {
				return false
			}
		case .tasks, .cache, .certificates:
			return false
		}

		return mustShowDetailView
	}

	var minContentSize: CGFloat? {
		switch self.selectedCategory {
		case .images:
			return nil
		case .templates:
			return nil
		case .networks:
			return nil
		case .tasks, .cache, .compose, .certificates, .containers:
			return nil
		case .virtualMachine:
			guard self.navigationModel.virtualMachinesViewMode == .mosaic else {
				return nil
			}

			return VirtualMachinesView.cellWidth + (VirtualMachinesView.cellSpacing * 2)
		}
	}

	var idealContentSize: CGFloat {
		switch self.selectedCategory {
		case .images:
			return 200
		case .templates:
			return 200
		case .networks:
			return 200
		case .tasks, .cache, .compose, .certificates:
			return 200
		case .containers:
			return 240
		case .virtualMachine:
			guard self.navigationModel.virtualMachinesViewMode == .mosaic else {
				return 240
			}

			return (VirtualMachinesView.cellWidth + (VirtualMachinesView.cellSpacing * 2)) * max(1, min(2, CGFloat(self.navigationModel.documents(containers: false).count)))
		}
	}

	var idealDetailSize: CGFloat {
		switch self.selectedCategory {
		case .images:
			return 450
		case .templates:
			return 400
		case .networks:
			return 450
		case .tasks, .cache, .certificates:
			return 400
		case .compose:
			return 380
		case .virtualMachine, .containers:
			return 340
		}
	}

	var maxContentSize: CGFloat {
		switch self.selectedCategory {
		case .images:
			return 200
		case .templates:
			return 200
		case .networks:
			return 200
		case .tasks, .cache, .compose, .certificates:
			return 200
		case .containers:
			return 240
		case .virtualMachine:
			return (VirtualMachinesView.cellWidth + VirtualMachinesView.cellSpacing * 2) * max(1, min(3, CGFloat(self.navigationModel.documents(containers: false).count)))
		}
	}

	/// `NavigationModel.categories` itself stays the full static list (other code may reference it
	/// generically) — the `.tasks` category is filtered out here instead, only when there's no
	/// separate `caked` process to have tasks in (`.app` connection mode, i.e. VMs running embedded
	/// in-process). See `TasksHandler`'s doc comment for why there's no `.app`-mode fallback for it.
	var visibleCategories: [Category] {
		NavigationModel.categories.filter { $0 != .tasks || self.appState.connectionMode != .app }
	}

	@ViewBuilder
	var sidebar: some View {
		SideBarView(categories: self.visibleCategories, selectedCategory: $selectedCategory)
			.frame(minWidth: 200, maxWidth: 200)
			.navigationSplitViewColumnWidth(200)
			.navigationSplitViewStyle(.prominentDetail)
			.onChange(of: self.selectedCategory) { oldValue, newValue in
				// The Detail button only exists for the VM list: don't leave the other categories without details.
				self.mustShowDetailView = true
				self.selectedCategoryDidChanged(oldValue, newValue)
			}
			.windowAccessor($window) {
				if let window = $0 {
					window.titlebarAppearsTransparent = true
					window.titleVisibility = .hidden
					window.toolbarStyle = .unified
					// The content extends under the transparent titlebar, so the area above the sidebar gets
					// the sidebar's own background; the sidebar list insets itself below the traffic lights.
					window.styleMask.insert(.fullSizeContentView)
				}
			}
	}

	@ViewBuilder
	var content: some View {
		GeometryReader { geometry in
			switch self.selectedCategory {
			case .images:
				RemotesView(navigationModel: navigationModel)
			case .templates:
				TemplatesView(navigationModel: navigationModel)
			case .networks:
				NetworksView(navigationModel: navigationModel)
			case .virtualMachine:
				VirtualMachinesView(navigationModel: navigationModel, columns: VirtualMachinesView.buildColumns(geometry.size))
			case .containers:
				VirtualMachinesView(navigationModel: navigationModel, columns: VirtualMachinesView.buildColumns(geometry.size), containers: true)
			case .tasks:
				TasksView(navigationModel: navigationModel)
			case .cache:
				ImageCacheView(navigationModel: navigationModel)
			case .compose:
				ComposeView(navigationModel: navigationModel)
			case .certificates:
				CertificatesView(navigationModel: navigationModel)
			}
		}.navigationSplitViewColumnWidth(min: self.minContentSize, ideal: self.idealContentSize)
	}

	@ViewBuilder
	var detail: some View {
		GeometryReader { geometry in
			switch self.selectedCategory {
			case .virtualMachine, .containers:
				if let selectedVirtualMachine = navigationModel.selectedVirtualMachine {
					VirtualMachineDetailView(vm: selectedVirtualMachine)
						.background(Color(NSColor.tertiarySystemFill))
				} else {
					EmptyView()
				}
			case .networks:
				if let selectedNetwork = navigationModel.selectedNetwork {
					EditableNetworkDetailView(
						network: selectedNetwork,
						reloadNetwork: Binding<Bool>(
							get: {
								false
							},
							set: { newValue in
								if newValue {
									DispatchQueue.main.async {
										self.appState.reloadNetworks()

										guard let id = navigationModel.selectedNetwork?.id else {
											return
										}

										navigationModel.selectedNetwork = self.appState.networks.first {
											$0.id == id
										}
									}
								}
							}
						)
					)
					.id(selectedNetwork.configurationRevision)
					.background(Color(NSColor.tertiarySystemFill))
				} else {
					EmptyView()
				}
			case .images:
				if let selectedRemote = navigationModel.selectedRemote {
					RemoteDetailView(remote: selectedRemote)
						.background(Color(NSColor.tertiarySystemFill))
				} else {
					EmptyView()
				}
			case .templates:
				if let selectedTemplate = navigationModel.selectedTemplate {
					TemplateDetailView(template: selectedTemplate)
						.background(Color(NSColor.tertiarySystemFill))
				} else {
					EmptyView()
				}
			case .compose:
				if let selectedComposeProject = navigationModel.selectedComposeProject {
					ComposeDetailView(project: selectedComposeProject)
						.background(Color(NSColor.tertiarySystemFill))
				} else {
					EmptyView()
				}
			case .tasks, .cache, .certificates:
				EmptyView()
			}
		}
		.navigationSplitViewColumnWidth(min: self.idealDetailSize, ideal: self.idealDetailSize, max: self.idealDetailSize)
	}

	@ViewBuilder
	var sheet: some View {
		switch self.selectedCategory {
		case .virtualMachine:
			VirtualMachineWizard(connectionManager: AppState.shared.connectionManager, sheet: true)
				.colorSchemeForColor()
				.restorationState(.disabled)
				.frame(width: 730, height: 750)
		case .containers:
			VirtualMachineWizard(connectionManager: AppState.shared.connectionManager, sheet: true, presetContainer: true)
				.colorSchemeForColor()
				.restorationState(.disabled)
				.frame(width: 730, height: 750)
		case .networks:
			NetworkWizard()
				.colorSchemeForColor()
				.restorationState(.disabled)
				.frame(size: CGSize(width: 600, height: 400))
		case .images:
			RemoteWizard()
				.colorSchemeForColor()
				.restorationState(.disabled)
		case .cache:
			if let image = navigationModel.selectedCachedImage {
				VirtualMachineWizard(connectionManager: AppState.shared.connectionManager, sheet: true, presetCachedImage: image)
					.colorSchemeForColor()
					.restorationState(.disabled)
					.frame(width: 730, height: 750)
			}
		case .compose:
			ComposeEditorView(
				client: AppState.shared.connectionManager.serviceClient,
				runMode: AppState.shared.connectionManager.connectionMode.runMode
			) {
				self.navigationModel.composeReloadToken += 1
			}
			.colorSchemeForColor()
		default:
			Text("Hello, World!")
		}
	}

	func actionDelete() {
		Task { @MainActor in
			switch self.selectedCategory {
			case .virtualMachine, .containers:
				if let selectedVirtualMachine = navigationModel.selectedVirtualMachine {
					selectedVirtualMachine.deleteVirtualMachine()
					navigationModel.selectedVirtualMachine = nil
				}
			case .networks:
				if let selectedNetwork = navigationModel.selectedNetwork {
					self.appState.deleteNetwork(name: selectedNetwork.name)
					navigationModel.selectedNetwork = nil
				}
			case .images:
				if let selectedRemote = navigationModel.selectedRemote {
					self.appState.deleteRemote(name: selectedRemote.name)
					navigationModel.selectedRemote = nil
				}
			case .templates:
				if let selectedTemplate = navigationModel.selectedTemplate {
					self.appState.deleteTemplate(name: selectedTemplate.name)
					navigationModel.selectedTemplate = nil
				}
			case .cache:
				if let image = navigationModel.selectedCachedImage {
					ImageCacheView.confirmAndDelete(image) {
						self.navigationModel.selectedCachedImage = nil
						self.navigationModel.cacheReloadToken += 1
					}
				}
			case .compose:
				if let project = navigationModel.selectedComposeProject {
					ComposeView.confirmAndDelete(project) {
						self.navigationModel.selectedComposeProject = nil
						self.navigationModel.composeReloadToken += 1
					} onCancel: {
					}
				}
			case .certificates:
				if let certificate = navigationModel.selectedCertificate {
					CertificatesView.confirmAndDelete(certificate) {
						self.navigationModel.selectedCertificate = nil
						self.navigationModel.certificatesReloadToken += 1
					}
				}
			case .tasks:
				// Cancellation is done per-row by TasksView, not this toolbar button
				// (see deleteButtonDisabled, which keeps it disabled for this category).
				break
			}
		}
	}

	func actionPlus() {
		switch self.selectedCategory {
		case .virtualMachine, .containers:
			self.presented = true
		case .networks:
			self.presented = true
		case .images:
			self.presented = true
		case .templates:
			self.presented = false
		case .tasks:
			self.presented = false
		case .cache:
			self.presented = navigationModel.selectedCachedImage != nil
		case .compose:
			self.presented = true
		case .certificates:
			// CertificatesView presents its own creation sheet when this token changes.
			self.presented = false
			self.navigationModel.certificateCreateToken += 1
		}
	}
}

/// The empty state of every list of the home window, centered in the room the list would take.
struct EmptyListView<Actions: View>: View {
	var description: LocalizedStringKey? = nil
	@ViewBuilder var actions: () -> Actions

	var body: some View {
		ContentUnavailableView {
			Label("Empty list", systemImage: "tray")
		} description: {
			if let description {
				Text(description)
			}
		} actions: {
			self.actions()
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

extension EmptyListView where Actions == EmptyView {
	init() {
		self.init(actions: { EmptyView() })
	}
}

#Preview {
	HomeView(navigationModel: NavigationModel())
}
