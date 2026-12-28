//
//  BonjourBrowser.swift
//  CakerMobile
//
//  Finds caked services on the local network: `caked service listen` publishes `_caked._tcp`.
//
import CakerMobileKit
import Foundation
import Observation

struct DiscoveredServer: Identifiable, Hashable {
	var id: String { name }

	let name: String
	let host: String
	let port: Int
	/// What the service announces (TLS, password).
	let security: ServerSecurity
}

@MainActor
@Observable
final class BonjourBrowser {
	private(set) var servers: [DiscoveredServer] = []
	private(set) var isSearching = false

	@ObservationIgnored
	private var delegate: Delegate?

	/// Advanced by `stop()`, so an update still queued by a stopped search is ignored.
	@ObservationIgnored
	private var generation = 0

	func start() {
		guard delegate == nil else {
			return
		}

		let search = generation
		let delegate = Delegate { [weak self] servers in
			guard let self, self.generation == search else {
				return
			}

			self.servers = servers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
		}

		self.delegate = delegate
		isSearching = true
		delegate.start()
	}

	func stop() {
		generation += 1
		delegate?.stop()
		delegate = nil
		isSearching = false
	}

	/// Searches again from scratch, if a search is running: one doesn't always survive the app being suspended (the Apple TV
	/// going to sleep), and says nothing when it dies.
	func restart() {
		guard delegate != nil else {
			return
		}

		stop()
		// The new search only reports what it finds: a service that went away meanwhile would stay listed.
		servers = []
		start()
	}

	/// NetService is what the Mac side publishes with, and it resolves a service to a host name and port.
	private final class Delegate: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
		private let browser = NetServiceBrowser()
		private var services: [NetService] = []
		private let onUpdate: @MainActor ([DiscoveredServer]) -> Void

		init(onUpdate: @escaping @MainActor ([DiscoveredServer]) -> Void) {
			self.onUpdate = onUpdate
			super.init()
			browser.delegate = self
		}

		func start() {
			browser.searchForServices(ofType: "_caked._tcp.", inDomain: "local.")
		}

		func stop() {
			browser.stop()
			services.forEach { $0.stop() }
			services.removeAll()
		}

		private func publish() {
			let resolved = services.compactMap { service -> DiscoveredServer? in
				guard let host = service.hostName, service.port > 0 else {
					return nil
				}

				let txt = service.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]

				return DiscoveredServer(
					name: service.name,
					host: host.hasSuffix(".") ? String(host.dropLast()) : host,
					port: service.port,
					security: ServerSecurity(bonjourTXT: txt)
				)
			}

			let onUpdate = self.onUpdate

			Task { @MainActor in
				onUpdate(resolved)
			}
		}

		func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
			service.delegate = self
			services.append(service)
			service.resolve(withTimeout: 5)
		}

		func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
			services.removeAll { $0 == service }

			if moreComing == false {
				publish()
			}
		}

		func netServiceDidResolveAddress(_ sender: NetService) {
			publish()
		}

		func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
			publish()
		}
	}
}
