//
//  ClientCertificatesView.swift
//  CakerMobile
//
//  The client certificates a service has issued (`caked auth list`): create one, delete one, and renew the certificate this device
//  connects with. The private key of a new certificate is shown once, as on the Mac: share the files or use it on this device.
//
import CakerMobileKit
import SwiftUI

struct ClientCertificatesView: View {
	@Environment(AppModel.self) private var model
	@Environment(\.dismiss) private var dismiss

	let session: ServerSession

	@State private var entries: [ClientCertificateEntry] = []
	@State private var loading = true
	@State private var working = false
	@State private var error: String?
	@State private var pendingDelete: ClientCertificateEntry?
	@State private var creating = false
	@State private var issued: IssuedClientCertificate?
	@State private var oldCertificate: ClientCertificateEntry?

	/// The session to call: saving new credentials replaces the server's session, so the one this view was given can be stale.
	private var activeSession: ServerSession {
		if let current = model.session, current.profile.id == session.profile.id {
			return current
		}

		return session
	}

	private var deviceCertificatePEM: String? {
		model.secrets(for: session.profile.id).clientCertificatePEM
	}

	private var thisDevice: ClientCertificateEntry? {
		entries.first { $0.isCertificate(pem: deviceCertificatePEM) }
	}

	private var canRenew: Bool {
		model.servers.first(where: { $0.id == session.profile.id })?.security == .mutualTLS
	}

	var body: some View {
		NavigationStack {
			List {
				if let error {
					Section {
						Label(error, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
							.font(.callout)
					}
				}

				Section {
					if loading && entries.isEmpty {
						HStack {
							ProgressView()
							Text("Loading…")
								.foregroundStyle(.secondary)
						}
					} else if entries.isEmpty {
						Text("No client certificate issued by this service yet.")
							.foregroundStyle(.secondary)
					}

					ForEach(entries) { entry in
						row(entry)
							.readableRow()
							.rowSwipeActions(edge: .trailing) {
								Button("Delete", systemImage: "trash", role: .destructive) {
									pendingDelete = entry
								}
							}
							.contextMenu {
								Button("Delete", systemImage: "trash", role: .destructive) {
									pendingDelete = entry
								}
							}
					}
				} header: {
					Text("Client certificates")
				} footer: {
					Text("A deleted certificate stops working within a few seconds, even for a connection that is already open.")
				}

				if canRenew {
					Section {
						Button("Renew This Device's Certificate", systemImage: "arrow.triangle.2.circlepath") {
							renew()
						}
						.disabled(working)
					} footer: {
						Text("Creates a new certificate, switches this device to it, and then offers to delete the old one once the connection works.")
					}
				}
			}
			.refreshable {
				await reload()
			}
			.overlay {
				if working {
					ProgressView()
						.padding(24)
						.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
				}
			}
			.navigationTitle("Client Certificates")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Done") {
						dismiss()
					}
				}

				// A new certificate for another device has to be shared, which Apple TV can't do.
				#if !os(tvOS)
				ToolbarItem(placement: .primaryAction) {
					Button("New Certificate", systemImage: "plus") {
						creating = true
					}
					.disabled(working)
				}
				#endif
			}
			.task {
				await reload()
			}
			.formSheet(isPresented: $creating) {
				NewClientCertificateView(existing: Set(entries.map(\.name))) { name, days in
					await create(name: name, days: days)
				}
				.presentationSizing(.page)
			}
			.formSheet(item: $issued) { issued in
				IssuedCertificateView(issued: issued, canUse: true) {
					model.useCertificate(issued, for: session.profile.id)
					self.issued = nil
					Task { await reload() }
				}
				.presentationSizing(.page)
			}
			.alert(
				"Delete Certificate",
				isPresented: Binding(get: { pendingDelete != nil }, set: { if $0 == false { pendingDelete = nil } }),
				presenting: pendingDelete
			) { entry in
				Button("Delete", role: .destructive) {
					delete(entry)
				}

				Button("Cancel", role: .cancel) {}
			} message: { entry in
				if entry.isCertificate(pem: deviceCertificatePEM) {
					Text("This device connects with \(entry.name). It will be refused, and you will need another certificate or the password to connect again.")
				} else {
					Text("Connections made with \(entry.name) are refused, and the ones open are closed within a few seconds.")
				}
			}
			.alert(
				"Delete the old certificate?",
				isPresented: Binding(get: { oldCertificate != nil }, set: { if $0 == false { oldCertificate = nil } }),
				presenting: oldCertificate
			) { entry in
				Button("Delete \(entry.name)", role: .destructive) {
					delete(entry)
				}

				Button("Keep", role: .cancel) {}
			} message: { entry in
				Text("This device now connects with the new certificate. \(entry.name) is no longer needed here.")
			}
		}
	}

	private func row(_ entry: ClientCertificateEntry) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			HStack {
				Text(entry.name)

				if entry.isCertificate(pem: deviceCertificatePEM) {
					Text("This device")
						.font(.caption2)
						.padding(.horizontal, 6)
						.padding(.vertical, 1)
						.background(.green.opacity(0.2), in: Capsule())
						.foregroundStyle(.green)
				}
			}

			expiry(entry)

			Text(entry.shortFingerprint)
				.font(.caption.monospaced())
				.foregroundStyle(.secondary)
		}
	}

	@ViewBuilder
	private func expiry(_ entry: ClientCertificateEntry) -> some View {
		switch entry.state() {
		case .expired:
			Text("Expired \(entry.expiresAt.formatted(date: .abbreviated, time: .omitted))")
				.font(.caption)
				.foregroundStyle(.red)
		case .expiresSoon(let days):
			Text("Expires in \(days) days")
				.font(.caption)
				.foregroundStyle(.orange)
		default:
			Text("Valid until \(entry.expiresAt.formatted(date: .abbreviated, time: .omitted))")
				.font(.caption)
				.foregroundStyle(.secondary)
		}
	}

	// MARK: Actions

	private func reload() async {
		loading = true
		defer { loading = false }

		do {
			entries = try await activeSession.call { try await $0.clientCertificates() }
			error = nil
		} catch is CancellationError {
		} catch {
			self.error = error.localizedDescription
		}
	}

	/// Returns whether the certificate was created, so the form closes only then.
	private func create(name: String, days: Int) async -> Bool {
		do {
			issued = try await activeSession.call { try await $0.createClientCertificate(name: name, days: days) }
			await reload()

			return true
		} catch {
			self.error = error.localizedDescription

			return false
		}
	}

	private func delete(_ entry: ClientCertificateEntry) {
		working = true

		Task {
			defer { working = false }

			do {
				try await activeSession.call { try await $0.deleteClientCertificate(entry) }
				await reload()
			} catch {
				self.error = error.localizedDescription
			}
		}
	}

	/// Creates the certificate that replaces this device's, uses it, and offers to delete the old one once the connection works
	/// with the new one (until then the old one is kept, so a failed renewal leaves nothing broken).
	private func renew() {
		let old = thisDevice
		let name = ClientCertificateRules.renewalName(for: old?.name ?? "ios", existing: Set(entries.map(\.name)))

		working = true
		error = nil

		Task {
			defer { working = false }

			do {
				let created = try await activeSession.call { try await $0.createClientCertificate(name: name) }

				model.useCertificate(created, for: session.profile.id)

				guard await waitUntilConnected() else {
					error = String(localized: "The new certificate \(name) was saved, but the connection with it did not come up. The old certificate was kept.")

					return
				}

				await reload()

				if let old, entries.contains(where: { $0.fingerprint == old.fingerprint }) {
					oldCertificate = old
				}
			} catch {
				self.error = error.localizedDescription
			}
		}
	}

	private func waitUntilConnected() async -> Bool {
		for _ in 0..<30 {
			if let current = model.session, current.profile.id == session.profile.id, current.state == .connected {
				return true
			}

			try? await Task.sleep(for: .milliseconds(500))
		}

		return false
	}
}

extension IssuedClientCertificate: @retroactive Identifiable {
	public var id: String { entry.fingerprint }
}

/// The name and validity of a certificate to create.
struct NewClientCertificateView: View {
	@Environment(\.dismiss) private var dismiss

	let existing: Set<String>
	/// Creates the certificate; true when it worked, so the form closes.
	let onCreate: (String, Int) async -> Bool

	@State private var name = ""
	@State private var days = ClientCertificateRules.defaultDays
	@State private var working = false

	private var problem: String? {
		if existing.contains(name) {
			return String(localized: "A certificate named \(name) already exists")
		}

		return name.isEmpty ? nil : ClientCertificateRules.problem(name: name)
	}

	private var canCreate: Bool {
		name.isEmpty == false && problem == nil && ClientCertificateRules.problem(days: days) == nil && working == false
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("Name", text: $name)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()

					ValueStepper(value: $days, range: 1...ClientCertificateRules.maximumDays, step: 30) {
						Text("Valid for \(days) days")
					}
				} footer: {
					if let problem {
						Text(problem)
							.foregroundStyle(.red)
					} else {
						Text("The service signs the certificate with its own CA. Its private key is shown once, after creating it.")
					}
				}
			}
			.disabled(working)
			.navigationTitle("New Certificate")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") {
						dismiss()
					}
				}

				ToolbarItem(placement: .confirmationAction) {
					Button("Create") {
						working = true

						Task {
							let created = await onCreate(name, days)

							working = false

							if created {
								dismiss()
							}
						}
					}
					.disabled(canCreate == false)
				}
			}
		}
	}
}

/// A certificate that was just issued. The private key is not kept by the service: share the files now, or use the certificate on
/// this device.
struct IssuedCertificateView: View {
	@Environment(\.dismiss) private var dismiss

	let issued: IssuedClientCertificate
	let canUse: Bool
	let onUse: () -> Void

	@State private var files: [URL] = []
	@State private var failure: String?

	#if os(tvOS)
	private static let deviceImage = "appletv"
	#else
	private static let deviceImage = "iphone"
	#endif

	var body: some View {
		NavigationStack {
			List {
				if let failure {
					Section {
						Label(failure, systemImage: "xmark.octagon.fill")
							.foregroundStyle(.red)
							.font(.callout)
					}
				}

				Section {
					LabeledContent("Name", value: issued.entry.name)
						.readableRow()
					LabeledContent("Valid until", value: issued.entry.expiresAt.formatted(date: .abbreviated, time: .omitted))
						.readableRow()
					LabeledContent("Fingerprint", value: issued.entry.shortFingerprint)
						.readableRow()
				}

				Section {
					#if !os(tvOS)
					if files.isEmpty == false {
						ShareLink(items: files) {
							Label("Share the Files", systemImage: "square.and.arrow.up")
						}
					}
					#endif

					if canUse {
						Button("Use on This Device", systemImage: Self.deviceImage) {
							onUse()
						}
					}
				} footer: {
					#if os(tvOS)
					// Apple TV can't share files.
					Group {
						if canUse {
							Text("The service does not keep the private key: it can't be shown again. Use the certificate on this Apple TV now, or delete it.")
						} else {
							Text("Apple TV can't share files and the service does not keep the private key. Delete this certificate and create those of other devices with `cakectl auth create`.")
						}
					}
					.fixedSize(horizontal: false, vertical: true)
					#else
					Text("The service does not keep the private key: it can't be shown again. Share \(issued.entry.name).pem, \(issued.entry.name).key and ca.pem now, or use the certificate on this device.")
					#endif
				}
			}
			.navigationTitle("Certificate Created")
			.inlineNavigationTitle()
			.toolbar {
				ToolbarItem(placement: .confirmationAction) {
					Button("Done") {
						dismiss()
					}
				}
			}
			.task {
				do {
					files = try issued.writeFiles()
				} catch {
					failure = error.localizedDescription
				}
			}
			.onDisappear {
				IssuedClientCertificate.discard(files)
			}
		}
	}
}
