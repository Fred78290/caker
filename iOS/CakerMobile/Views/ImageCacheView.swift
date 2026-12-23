//
//  ImageCacheView.swift
//  CakerMobile
//
//  caked's image cache: what it has downloaded, deleting an entry, creating a VM from one (Caker.app's "Image cache").
//
import CakerMobileKit
import SwiftUI

struct ImageCacheView: View {
	let session: ServerSession

	@State private var loading = true
	@State private var error: String?
	@State private var search = ""
	@State private var pendingDelete: CachedImage?
	@State private var createFrom: CachedImage?
	@State private var deleting: Set<String> = []

	private var filtered: [CachedImage] {
		guard search.isEmpty == false else {
			return session.cachedImages
		}

		return session.cachedImages.filter {
			$0.name.localizedCaseInsensitiveContains(search) || $0.kindLabel.localizedCaseInsensitiveContains(search)
		}
	}

	private var groups: [(title: String, images: [CachedImage])] {
		Dictionary(grouping: filtered, by: \.kindLabel)
			.map { ($0.key, $0.value) }
			.sorted { $0.title < $1.title }
	}

	var body: some View {
		List {
			if let error {
				Text(error)
					.foregroundStyle(.secondary)
			}

			ForEach(groups, id: \.title) { group in
				Section(group.title) {
					ForEach(group.images) { image in
						CachedImageRow(image: image, isBusy: deleting.contains(image.id)) {
							createFrom = image
						}
							.readableRow {
								if image.buildSource != nil {
									createFrom = image
								}
							}
							.rowSwipeActions(edge: .trailing) {
								Button("Delete", systemImage: "trash", role: .destructive) {
									pendingDelete = image
								}
							}
							.rowSwipeActions(edge: .leading) {
								if image.buildSource != nil {
									Button("New VM", systemImage: "plus") {
										createFrom = image
									}
									.tint(.blue)
								}
							}
							.contextMenu {
								if image.buildSource != nil {
									Button("New Virtual Machine…", systemImage: "plus") {
										createFrom = image
									}
								}

								Button("Delete", systemImage: "trash", role: .destructive) {
									pendingDelete = image
								}
							}
					}
				}
			}
		}
		.spacedLabels()
		.overlay {
			if loading && session.cachedImages.isEmpty {
				ProgressView()
			} else if session.cachedImages.isEmpty && error == nil {
				ContentUnavailableView("Empty Cache", systemImage: "externaldrive", description: Text("Images caked downloads to build VMs appear here."))
			}
		}
		.listSearch(text: $search, prompt: "Name or kind")
		.navigationTitle("Image Cache")
		.refreshable { await load() }
		// Not `.task`: pushing a server's page can send this view a disappear while it stays on screen, which cancels a
		// `.task` for good and leaves the spinner up. The load is short and only fills the session.
		.onAppear { Task { await load() } }
		.formSheet(item: $createFrom) { image in
			CreateVirtualMachineView(session: session, preset: image)
				.presentationSizing(.page)
		}
		.confirmationDialog(
			"Delete \(pendingDelete?.name ?? "")?",
			isPresented: Binding(get: { pendingDelete != nil }, set: { if $0 == false { pendingDelete = nil } }),
			titleVisibility: .visible
		) {
			if let image = pendingDelete {
				Button("Delete", role: .destructive) {
					delete(image)
				}
			}
		} message: {
			Text("caked downloads it again the next time a VM needs it. VMs already built from it keep working.")
		}
	}

	private func load() async {
		do {
			try await session.reloadCachedImages()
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

	private func delete(_ image: CachedImage) {
		deleting.insert(image.id)

		Task {
			do {
				try await session.call { try await $0.deleteCachedImage(image) }
			} catch {
				session.lastError = "\(image.name): \(error.localizedDescription)"
			}

			deleting.remove(image.id)
			await load()
		}
	}
}

private struct CachedImageRow: View {
	let image: CachedImage
	let isBusy: Bool
	/// Builds a VM from the entry; nil when caked can't build from this kind of entry.
	let onCreate: () -> Void

	var body: some View {
		HStack {
			VStack(alignment: .leading, spacing: 3) {
				Text(image.name)
					.lineLimit(2)

				HStack(spacing: 8) {
					if image.sizeOnDisk > 0 {
						Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: image.sizeOnDisk), countStyle: .file))
					}

					if let lastUsed = image.lastUsed ?? image.created {
						Text(lastUsed, format: .relative(presentation: .named))
					}
				}
				.font(.caption)
				.foregroundStyle(.secondary)

				if let fqn = image.fqn.first {
					Text(fqn)
						.font(.caption2.monospaced())
						.foregroundStyle(.tertiary)
						.lineLimit(1)
						.truncationMode(.middle)
				}
			}

			Spacer(minLength: 0)

			if isBusy {
				ProgressView()
			} else if image.buildSource != nil {
				// Visible, like Caker.app's "+" on the row: the swipe and the context menu are easy to miss.
				#if os(tvOS)
				// The whole row is the button there.
				Image(systemName: "plus.circle")
					.imageScale(.large)
				#else
				Button(action: onCreate) {
					Image(systemName: "plus.circle")
						.imageScale(.large)
				}
				.buttonStyle(.borderless)
				.accessibilityLabel("New Virtual Machine…")
				#endif
			}
		}
	}
}
