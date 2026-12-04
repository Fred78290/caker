//  ServiceListView.swift
//  Caker
//
//  Created by Frederic BOLTZ on 21/04/2026.
//

import Foundation
import SwiftUI
import CakedLib
import CakeAgentLib
import GRPCLib
import Darwin

extension ConnectionManager {
	func isConnected(to service: NetService) -> Bool {
		guard connectionMode == .remote else { return false }
		guard let serviceURL = self.serviceURL, serviceURL.port == service.port else { return false }
		guard let connectedHost = normalizedHost(serviceURL.host) else { return false }

		if let serviceHost = normalizedHost(service.hostName), connectedHost == serviceHost {
			return true
		}

		return resolvedAddressHosts(for: service).contains(connectedHost)
	}

	private func normalizedHost(_ host: String?) -> String? {
		guard let host else { return nil }

		let normalizedHost = host
			.trimmingCharacters(in: .whitespacesAndNewlines)
			.trimmingCharacters(in: CharacterSet(charactersIn: "."))
			.lowercased()

		return normalizedHost.isEmpty ? nil : normalizedHost
	}

	private func resolvedAddressHosts(for service: NetService) -> Set<String> {
		guard let addresses = service.addresses else { return [] }

		return Set(addresses.compactMap { addressData in
			guard !addressData.isEmpty else { return nil }

			var storage = sockaddr_storage()
			let storageSize = min(addressData.count, MemoryLayout<sockaddr_storage>.size)

			return addressData.withUnsafeBytes { rawBuffer in
				guard let baseAddress = rawBuffer.baseAddress else { return nil }

				memcpy(&storage, baseAddress, storageSize)

				var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
				let result = withUnsafePointer(to: &storage) {
					$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
						getnameinfo(
							$0,
							socklen_t(addressData.count),
							&hostBuffer,
							socklen_t(hostBuffer.count),
							nil,
							0,
							NI_NUMERICHOST
						)
					}
				}

				guard result == 0 else { return nil }
				return normalizedHost(String(cString: hostBuffer))
			}
		})
	}
}

extension NetService {
	var tlsIsRequired: Bool {
		guard let txtRecordData = self.txtRecordData() else {
			return false
		}
		
		let txtRecord = NetService.dictionary(fromTXTRecord: txtRecordData)

		guard let value = txtRecord["tls"], let stringValue = String(data: value, encoding: .utf8) else {
			return false
		}

		return stringValue.lowercased() == "true"
	}

	/// Whether a client certificate can be used with this service. A recent `caked` announces it (`clientcert`: TLS with a CA); an older
	/// one doesn't, and then only a TLS service without a password is known to take one (it can't be reached otherwise).
	var acceptsClientCertificates: Bool {
		guard let txtRecordData = self.txtRecordData() else {
			return false
		}

		let txtRecord = NetService.dictionary(fromTXTRecord: txtRecordData)

		if let value = txtRecord["clientcert"], let stringValue = String(data: value, encoding: .utf8) {
			return stringValue.lowercased() == "true"
		}

		let secure = txtRecord["secure"].flatMap { String(data: $0, encoding: .utf8) }?.lowercased() == "true"

		return self.tlsIsRequired && secure == false
	}

	func serviceURL(_ password: String? = nil) -> URL {
		var serviceURL = URLComponents()

		serviceURL.host = self.hostName
		serviceURL.port = self.port
		serviceURL.scheme = self.tlsIsRequired ? "tcps" : "tcp"
		serviceURL.password = password

		return serviceURL.url!
	}
}

@Observable class ServiceListViewModel {
	var services: [NetService] = []
	var isScanning: Bool = false

	private var serviceLister: BonjourServiceLister?

	func startScanning(serviceType: String = "_caked._tcp.", domain: String = "local.") {
		guard !isScanning else { return }

		serviceLister = BonjourServiceLister(
			serviceType: serviceType,
			domain: domain
		) { [weak self] services in
			DispatchQueue.main.async {
				self?.services = services
			}
		}

		serviceLister?.start()
		isScanning = true
	}

	func stopScanning() {
		serviceLister?.stop()
		serviceLister = nil
		isScanning = false
		services = []
	}

	deinit {
		stopScanning()
	}
}

struct ServiceListView: View {
	@Environment(\.openWindow) var openWindow
	@Environment(\.dismiss) var dismiss
	@State private var viewModel = ServiceListViewModel()

	@State private var selectedService: NetService? = nil
    @State private var isPresentingPasswordPrompt: Bool = false
    @State private var enteredPassword: String = ""
	@State private var displayAlert: Bool = false
	@State private var errorMessage: String? = nil
    @State private var isPresentingManualSheet: Bool = false

	@State private var manualAddress: String = ""
	@State private var manualPort: Int = Caked.defaultServicePort
    @State private var manualPassword: String = ""
    @State private var manualUseTLS: Bool = true
    @State private var manualError: String? = nil
	@State private var certificates = RemoteCertificateModel()

	private var serviceType: String = "_caked._tcp."
	private var domain: String = "local."

	private func checkIfPasswordIsRequired(service: NetService) -> Bool {
		guard let txtRecordData = service.txtRecordData() else {
			return false
		}
		
		let txtRecord = NetService.dictionary(fromTXTRecord: txtRecordData)

		guard let value = txtRecord["secure"], let stringValue = String(data: value, encoding: .utf8) else {
			return false
		}

		return stringValue.lowercased() == "true"
	}

	private func connectToRemote(_ serviceURL: URL) {
		AppState.shared.connectToRemote(serviceURL)
		self.openWindow(id: "home")
		self.dismiss()
	}

	private func connect(_ service: NetService) {
		self.selectedService = service
        self.enteredPassword = ""

		self.certificates.load(for: service.serviceURL())

		if checkIfPasswordIsRequired(service: service) || self.needsCertificate(service) {
			self.isPresentingPasswordPrompt = true
		} else {
			let serviceURL = service.serviceURL()

			self.errorMessage = nil
			self.displayAlert = false

			checkIfServiceIsReachable(serviceURL) { (reachable, reason) in
				if reachable {
					self.connectToRemote(serviceURL)
				} else {
					self.failedToConnect(service.description, errorMessage: reason)
				}
			}
		}
	}

	/// A TLS service without a password is reached with a client certificate: ask for one when neither this service nor this Mac has one.
	private func needsCertificate(_ service: NetService) -> Bool {
		guard service.acceptsClientCertificates else {
			return false
		}

		if RemoteServerCredentials.location(for: service.serviceURL(), runMode: .user) != nil {
			return false
		}

		return ((try? ClientCertificatesLocation.getCertificats(runMode: .user))?.exists() ?? false) == false
	}

	private func failedToConnect(_ service: String, errorMessage: String?) {
		if let errorMessage = errorMessage {
			self.errorMessage = String(localized: "Failed to connect to the service \(service).\nPlease check the address and try again.\n\n\(errorMessage)")
		} else {
			self.errorMessage = String(localized: "The service \(service) is unreachable.")
		}

		self.displayAlert = true
	}

	private func checkIfServiceIsReachable(_ serviceURL: URL, handler: @MainActor @escaping (Bool, String?) -> Void) {
		_ = Utilities.group.next().makeFutureWithTask {
			do {
				_ = try await ServiceHandler.createCakedServiceClient(serviceURL: serviceURL, runMode: .user).checkReliability(.init()).response.get()

				await handler(true, nil)
			} catch {
				Logger(self).error("Failed to connect to service at \(serviceURL.hiddenPasswordURL): \(error)")
				await handler(false, error.reason)
			}
		}
	}

	private func handlePasswordSubmit(_ done: @escaping () -> Void) {
        guard let service = selectedService else {
            isPresentingPasswordPrompt = false
            return
        }

		let serviceURL = service.serviceURL(enteredPassword.isEmpty ? nil : enteredPassword)

		do {
			try self.certificates.save(for: service.serviceURL())
		} catch {
			self.errorMessage = error.localizedDescription
			self.displayAlert = true

			return
		}

		Logger(self).debug("Attempting to connect to \(serviceURL.hiddenPasswordURL)")
		
		self.errorMessage = nil
		self.displayAlert = false

		checkIfServiceIsReachable(serviceURL) { (reachable, reason) in
			isPresentingPasswordPrompt = false
			enteredPassword = ""

			if reachable {
				self.connectToRemote(serviceURL)
			} else {
				self.failedToConnect(service.description, errorMessage: reason)
			}

			done()
		}
    }

	private func manualConnect() {
		let address = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)

		guard address.isEmpty == false else {
			manualError = String(localized: "Please enter an address.")
			return
		}

		guard (1...65535).contains(manualPort) else {
			manualError = String(localized: "Please enter a valid port (1-65535).")
			return
		}

		var serviceURL = URLComponents()

		serviceURL.host = address
		serviceURL.port = manualPort
		serviceURL.scheme = manualUseTLS ? "tcps" : "tcp"
		serviceURL.password = manualPassword.isEmpty ? nil : manualPassword

		guard let url = serviceURL.url else {
			manualError = String(localized: "Please enter a valid hostname or IP address.")
			return
		}

		if manualUseTLS, let base = self.manualServiceURL {
			do {
				try self.certificates.save(for: base)
			} catch {
				manualError = error.localizedDescription
				return
			}
		}

		checkIfServiceIsReachable(url) { (reachable, reason) in
			if reachable {
				isPresentingManualSheet = false

				self.connectToRemote(url)
			} else {
				manualError = reason
			}
		}
	}

	/// The address typed in the manual sheet, without password: the key the service's certificate is kept under.
	private var manualServiceURL: URL? {
		let host = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)

		guard host.isEmpty == false, (1...65535).contains(manualPort) else {
			return nil
		}

		var components = URLComponents()

		components.host = host
		components.port = manualPort
		components.scheme = "tcps"

		return components.url
	}

	func askPassword() -> some View {
		VStack(spacing: 16) {
			Text("Enter Password")
				.font(.headline)
			if let service = selectedService {
				Text("for \(service.name)")
					.font(.subheadline)
					.foregroundStyle(.secondary)
			}
			SecureField("Password", text: $enteredPassword)
				.withTextFieldStyle(.roundedBorder)
				.onSubmit {
					handlePasswordSubmit { }
				}

			if let service = selectedService, service.acceptsClientCertificates {
				Divider()

				RemoteCertificateSection(model: certificates, serviceURL: service.serviceURL())
			}
			HStack(spacing: 8) {
				Button("Cancel") {
					isPresentingPasswordPrompt = false
					enteredPassword = ""
				}
				PasswordConnectButton(certificates: certificates, password: $enteredPassword) { done in
					handlePasswordSubmit { done() }
				}
			}
		}
		.padding()
		.frame(width: 440)
	}

	func askManualConnection() -> some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("Connect to Server")
				.font(.headline)

			VStack(alignment: .leading, spacing: 8) {
				LabeledContent("Address (host or ip)") {
					TextField("", text: $manualAddress)
						.withTextFieldStyle(.roundedBorder)
						.disableAutocorrection(true)
						.textCase(.lowercase)
				}

				LabeledContent("Port") {
					Spacer()
					TextField("", value: $manualPort, format: .number)
						.withTextFieldStyle(.roundedBorder)
						.frame(width: 50)
				}

				LabeledContent("Password (optional)") {
					SecureField("", text: $manualPassword)
						.withTextFieldStyle(.roundedBorder)
				}

				Toggle("Use TLS", isOn: $manualUseTLS)
			}

			if manualUseTLS {
				RemoteCertificateSection(model: certificates, serviceURL: manualServiceURL)
			}

			if let manualError {
				Text(manualError)
					.font(.footnote)
					.foregroundStyle(.red)
			}

			HStack(spacing: 8) {
				Spacer()
				Button("Cancel") {
					isPresentingManualSheet = false
					manualError = nil
				}
				.withButtonStyle(.bordered)
				AsyncButton("Connect") { done in
					self.manualConnect()
					done()
				}
				.withButtonStyle(.borderedProminent)
				.keyboardShortcut(.defaultAction)
				.disabled(manualAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualPort == 0)
			}
		}
		.padding()
		.frame(width: 450)
	}

	var body: some View {
		VStack {
			// Services list
			GroupBox(
				content: {
					GeometryReader { geom in
						if viewModel.services.isEmpty {
							VStack(alignment: .center) {
								ContentUnavailableView("No services found", systemImage: "antenna.radiowaves.left.and.right.slash")
							}.frame(width: geom.size.width)
						} else {
							List(selection: $selectedService) {
								ForEach(viewModel.services, id: \.name) { service in
									let connected = AppState.shared.connectionManager.isConnected(to: service)

									ServiceRowView(service: service,
												   selected: service == selectedService,
												   connected: connected,
												   onConnect: { service in
										self.connect(service)
									})
									.tag(service)
									.contextMenu {
										if service.acceptsClientCertificates {
											Button("Choose Client Certificate…") {
												self.selectedService = service
												self.enteredPassword = ""
												self.certificates.load(for: service.serviceURL())
												self.isPresentingPasswordPrompt = true
											}
										}

										if connected {
											Button("Disconnect") {
												AppState.shared.connectToLocal()
											}
										} else {
											Button("Connect") {
												self.connect(service)
											}
										}
									}
									.onTapGesture(count: 2) {
										if connected {
											AppState.shared.connectToLocal()
										} else {
											self.connect(service)
										}
									}
								}
							}
							.frame(minHeight: geom.size.height)
							.alternatingRowBackgrounds()
							.clipShape(RoundedRectangle(cornerRadius: 6))
							.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(CGColor.init(gray: 0.8, alpha: 0.4)), lineWidth: 1))
						}
					}
				},
				label: {
					HStack {
						Text("Discovered servers (\(viewModel.services.count))")
							.font(.headline)
						Spacer()
						if viewModel.isScanning {
							Image(systemName: "antenna.radiowaves.left.and.right")
								.foregroundColor(.blue)
								.symbolEffect(.pulse)
						}
					}
				}
			)
			.padding()

			HStack {
				Spacer()
				Button {
					certificates.load(for: nil)
					isPresentingManualSheet = true
				} label: {
					Label("Connect to a server…", systemImage: "link.badge.plus")
				}
				.withButtonStyle(.bordered)
			}
			.padding(.horizontal)
			.padding(.bottom)
		}
		.onAppear {
			viewModel.startScanning()
		}
		.onDisappear {
			viewModel.stopScanning()
		}
		.alert("Unable to connect", isPresented: $displayAlert) {
			VStack(alignment: .center, spacing: 5) {
				Label("Unable to connect to \(selectedService?.name ?? "the server")", systemImage: "exclamationmark.triangle.fill")
					.font(.headline)
					.foregroundColor(.red)

				if let errorMessage {
					Text(errorMessage)
						.font(.body)
						.foregroundColor(.secondary)
				}

				Button("OK", role: .cancel, action: {
					self.errorMessage = nil
					self.displayAlert = false
				})
			}
		}
        .glassedSheet(isPresented: $isPresentingPasswordPrompt) {
			self.askPassword()
        }
        .glassedSheet(isPresented: $isPresentingManualSheet) {
			self.askManualConnection()
        }
	}
}

struct ServiceRowView: View {
	let service: NetService
	let selected: Bool
	let connected: Bool
	let onConnect: (NetService) -> Void

	private var txtRecord: [String: Data] {
		guard let data = service.txtRecordData() else { return [:] }
		return NetService.dictionary(fromTXTRecord: data)
	}

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			ZStack {
				RoundedRectangle(cornerRadius: 9)
					.fill((connected ? Color.green : Color.blue).gradient)
					.frame(width: 38, height: 38)
				Image(systemName: connected ? "checkmark.circle" : "network")
					.font(.system(size: 16, weight: .semibold))
					.foregroundStyle(.white)
			}

			VStack(alignment: .leading, spacing: 3) {
				Text(service.name)
					.font(.system(size: 13, weight: .semibold))

				HStack(spacing: 6) {
					if let hostName = service.hostName, service.port > 0 {
						Text(verbatim: "\(hostName):\(String(service.port))")
							.font(.system(size: 11, design: .monospaced))
							.foregroundStyle(.secondary)
					} else if service.port > 0 {
						Text(verbatim: ":\(String(service.port))")
							.font(.system(size: 11, design: .monospaced))
							.foregroundStyle(.secondary)
					}

					let secureEntries = txtRecord.filter { ["tls", "secure"].contains($0.key.lowercased()) }

					ForEach(secureEntries.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
						if let stringValue = String(data: value, encoding: .utf8) {
							Text("\(key): \(stringValue)")
								.font(.system(size: 11))
								.foregroundStyle(.secondary)
								.padding(.horizontal, 5)
								.padding(.vertical, 1)
								.background(Capsule().fill(.secondary.opacity(0.10)))
						}
					}
				}
			}

			Spacer()

			if selected {
				if connected {
					Button("Disconnect") {
						AppState.shared.connectToLocal()
					}
					.withButtonStyle(.bordered)
				} else {
					Button("Connect") {
						onConnect(service)
					}
					.withButtonStyle(.borderedProminent)
				}
			} else {
				GlossyCircle(color: connected ? .green : .secondary)
					.frame(width: 10, height: 10)
			}
		}
		.padding(.vertical, 4)
	}
}

#Preview {
	ServiceListView()
}


/// The Connect button of the password prompt. It reads the certificate model itself: the prompt is shown in an AppKit sheet whose
/// content is rebuilt outside SwiftUI's observation, so neither a certificate imported nor a password typed while it is open
/// would enable a button whose state the parent view computed.
private struct PasswordConnectButton: View {
	@Bindable var certificates: RemoteCertificateModel
	@Binding var password: String
	let action: (@escaping () -> Void) -> Void

	var body: some View {
		AsyncButton("Connect") { done in
			action(done)
		}
		.withButtonStyle(.borderedProminent)
		.keyboardShortcut(.defaultAction)
		.disabled(password.isEmpty && certificates.isUsable == false)
	}
}
