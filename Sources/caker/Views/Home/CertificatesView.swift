//
//  CertificatesView.swift
//  Caker
//
//  The client certificates the connected caked service issued (`caked auth list`): create, renew and delete them. Modeled on
//  `TasksView` (selection, then inline row actions) and, like Compose, it works in every connection mode.
//
import CakedLib
import GRPCLib
import SwiftUI

struct CertificateCreation: Identifiable {
	let id = UUID()
	/// The certificate being replaced, for a renewal.
	let renewing: ClientCertificateRecord?
}

struct CertificatesView: View {
	private static let pollInterval: Duration = .seconds(5)
	/// A certificate that ends within this many days is shown as expiring soon.
	private static let expiresSoonDays = 30

	@Bindable var navigationModel: NavigationModel

	@State private var certificates: [ClientCertificateRecord] = []
	@State private var loadError: String? = nil
	@State private var loaded = false
	@State private var creation: CertificateCreation? = nil

	var body: some View {
		GeometryReader { geom in
			if self.certificates.isEmpty {
				VStack(alignment: .center) {
					if let loadError {
						ContentUnavailableView("Unable to load certificates", systemImage: "exclamationmark.triangle", description: Text(loadError))
					} else if self.loaded {
						ContentUnavailableView {
							Label("No client certificates", systemImage: "person.badge.key")
						} description: {
							Text("A client certificate lets an app or a command-line client connect to this service without a password.")
						} actions: {
							Button("New Certificate…") {
								self.creation = .init(renewing: nil)
							}
							.withButtonStyle(.borderedProminent)
						}
					} else {
						ProgressView()
					}
				}.frame(width: geom.size.width, height: geom.size.height)
			} else {
				// `id: \.self`: the selection is a record, and `List` only selects rows whose ID has the selection's type
				List(self.certificates, id: \.self, selection: $navigationModel.selectedCertificate) { certificate in
					self.row(certificate)
				}
				.contextMenu(forSelectionType: ClientCertificateRecord.self) { selection in
					if let certificate = selection.first {
						Button("Renew…", systemImage: "arrow.triangle.2.circlepath") {
							self.creation = .init(renewing: certificate)
						}

						Button("Delete…", systemImage: "trash", role: .destructive) {
							Self.confirmAndDelete(certificate) {
								self.refresh()
							}
						}
					}
				}
				.listStyle(.inset(alternatesRowBackgrounds: true))
				.frame(size: geom.size)
			}
		}
		.task {
			await self.pollLoop()
		}
		.onChange(of: navigationModel.certificatesReloadToken) {
			self.refresh()
		}
		.onChange(of: navigationModel.certificateCreateToken) {
			self.creation = .init(renewing: nil)
		}
		.glassedSheet(item: $creation) { creation in
			CertificateCreateView(
				renewing: creation.renewing,
				existingNames: Set(self.certificates.map(\.name))
			) {
				self.navigationModel.certificatesReloadToken += 1
			}
			.colorSchemeForColor()
		}
	}

	@ViewBuilder
	private func row(_ certificate: ClientCertificateRecord) -> some View {
		let state = Self.state(of: certificate)

		HStack(spacing: 12) {
			ZStack {
				RoundedRectangle(cornerRadius: 9)
					.fill(Color.brown.gradient)
					.frame(width: 38, height: 38)
				Image(systemName: "person.badge.key")
					.resizable()
					.aspectRatio(contentMode: .fit)
					.foregroundStyle(.white)
					.frame(width: 20, height: 20)
			}

			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 6) {
					GlossyCircle(color: state.color)
						.frame(width: 9, height: 9)
					Text(certificate.name)
						.font(.system(size: 13, weight: .semibold))
				}

				Text(state.text)
					.font(.system(size: 11))
					.foregroundStyle(state.isProblem ? state.color : Color.secondary)

				Text(certificate.fingerprint)
					.font(.system(size: 10, design: .monospaced))
					.foregroundStyle(.tertiary)
					.lineLimit(1)
					.truncationMode(.middle)

				if ICloudAuthLocation.hasBundle(name: certificate.name, fingerprint: certificate.fingerprint) {
					Label("Bundle waiting in iCloud", systemImage: "icloud")
						.font(.system(size: 10))
						.foregroundStyle(.secondary)
				}
			}

			Spacer()

			if certificate == navigationModel.selectedCertificate {
				Button {
					self.creation = .init(renewing: certificate)
				} label: {
					self.actionIcon("arrow.triangle.2.circlepath", color: .blue)
				}
				.withButtonStyle(.borderless)
				.controlSize(.small)
				.help(Text("Renew: issue a new certificate to replace this one"))

				Button {
					Self.confirmAndDelete(certificate) {
						if self.navigationModel.selectedCertificate == certificate {
							self.navigationModel.selectedCertificate = nil
						}

						self.refresh()
					}
				} label: {
					self.actionIcon("trash", color: .red)
				}
				.withButtonStyle(.borderless)
				.controlSize(.small)
				.help(Text("Delete: new connections made with this certificate are refused"))
			}
		}
		.padding(.vertical, 4)
		.contentShape(Rectangle())
	}

	private func actionIcon(_ systemName: String, color: Color) -> some View {
		ZStack {
			RoundedRectangle(cornerRadius: 9)
				.fill(color.gradient)
				.frame(width: 30, height: 30)
			Image(systemName: systemName)
				.resizable()
				.aspectRatio(contentMode: .fit)
				.foregroundStyle(.white)
				.frame(width: 16, height: 16)
		}
	}

	struct ValidityState {
		let text: String
		let color: Color
		let isProblem: Bool
	}

	static func state(of certificate: ClientCertificateRecord, now: Date = Date()) -> ValidityState {
		let date = certificate.expiresAt.formatted(date: .abbreviated, time: .omitted)

		if certificate.isExpired(at: now) {
			return .init(text: String(format: String(localized: "Expired on %@"), date), color: .red, isProblem: true)
		}

		let days = Calendar.current.dateComponents([.day], from: now, to: certificate.expiresAt).day ?? 0

		if days <= Self.expiresSoonDays {
			return .init(text: String(format: String(localized: "Expires in %lld days (%@)"), days, date), color: .orange, isProblem: true)
		}

		return .init(text: String(format: String(localized: "Valid until %@"), date), color: .green, isProblem: false)
	}

	private func pollLoop() async {
		while !Task.isCancelled {
			self.refresh()

			try? await Task.sleep(for: Self.pollInterval)
		}
	}

	private func refresh() {
		let client = AppState.shared.connectionManager.serviceClient
		let runMode = AppState.shared.connectionManager.connectionMode.runMode

		DispatchQueue.global(qos: .utility).async {
			do {
				let certificates = try CertificatesHandler.list(client: client, runMode: runMode)

				DispatchQueue.main.async {
					if self.certificates != certificates {
						self.certificates = certificates
					}

					// Deleted here or by another client: the Delete button must not stay on it
					if let selected = self.navigationModel.selectedCertificate, certificates.contains(selected) == false {
						self.navigationModel.selectedCertificate = nil
					}

					self.loadError = nil
					self.loaded = true
				}
			} catch {
				DispatchQueue.main.async {
					self.loadError = error.localizedDescription
					self.loaded = true
				}
			}
		}
	}

	/// Asks for confirmation, then deletes the certificate (and its iCloud bundle, if one is still waiting). `onDeleted` runs on the
	/// main thread after a successful delete.
	static func confirmAndDelete(_ certificate: ClientCertificateRecord, onDeleted: @escaping () -> Void) {
		// NSAlert.runModal() must run on the main thread.
		DispatchQueue.main.async {
			let alert = NSGlassEffectAlert()

			alert.messageText = String(localized: "Delete client certificate")
			alert.informativeText = String(format: String(localized: "Delete the certificate \"%@\"? New connections made with it are refused. A connection already open stays open until it ends. This action cannot be undone."), certificate.name)
			alert.alertStyle = .critical
			alert.addButton(withTitle: String(localized: "Delete"))
			alert.addButton(withTitle: String(localized: "Cancel"))

			guard alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn else {
				return
			}

			let client = AppState.shared.connectionManager.serviceClient
			let runMode = AppState.shared.connectionManager.connectionMode.runMode

			DispatchQueue.global(qos: .utility).async {
				do {
					let deleted = try CertificatesHandler.delete(client: client, runMode: runMode, fingerprint: certificate.fingerprint)

					ICloudAuthLocation.removeBundle(name: deleted.name, fingerprint: deleted.fingerprint)

					DispatchQueue.main.async {
						onDeleted()
					}
				} catch {
					DispatchQueue.main.async {
						alertError(error)
					}
				}
			}
		}
	}
}
