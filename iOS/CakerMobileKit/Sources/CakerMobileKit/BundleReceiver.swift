//
//  BundleReceiver.swift
//  CakerMobileKit
//
//  Waits for a `.cakerauth` bundle sent over the local network, for Apple TV, which has no file picker, iCloud Drive or
//  AirDrop. A very small HTTP server: `GET /` is a page with a file field, `POST /upload` takes the file's bytes
//  (`curl --data-binary @tv.cakerauth http://<address>:<port>/upload` works too).
//
//  Only an encrypted bundle is accepted: it travels over plain HTTP, and it is opened with the pairing code typed on the
//  receiving device, which never crosses the network. An unencrypted one would let anyone on the network plant a certificate.
//
import Foundation
import Network

public final class BundleReceiver: @unchecked Sendable {
	public static let preferredPort: UInt16 = 5180
	/// A bundle is a few KB.
	public static let maximumSize = 64 * 1024
	private static let maximumHead = 8 * 1024
	private static let maximumConnections = 4
	/// A connection that hasn't finished by then is dropped.
	private static let connectionTimeout: TimeInterval = 30

	public enum Event: Equatable, Sendable {
		case listening(port: UInt16)
		case received(ClientAuthBundle)
		case failed(String)
	}

	/// The words of the page and of its answers, so the app can localize them.
	public struct Page: Sendable {
		public var title: String
		public var instructions: String
		public var sending: String
		public var unreachable: String
		public var received: String
		public var notABundle: String
		public var notEncrypted: String

		public init(
			title: String = "Send a certificate to Apple TV",
			instructions: String = "Choose the .cakerauth file. It is encrypted: type its pairing code on the Apple TV.",
			sending: String = "Sending…",
			unreachable: String = "Could not reach the Apple TV.",
			received: String = "Received. Type the pairing code on the Apple TV.",
			notABundle: String = "This is not a .cakerauth file.",
			notEncrypted: String = "This bundle is not encrypted, so it is not accepted over the network."
		) {
			self.title = title
			self.instructions = instructions
			self.sending = sending
			self.unreachable = unreachable
			self.received = received
			self.notABundle = notABundle
			self.notEncrypted = notEncrypted
		}
	}

	public let events: AsyncStream<Event>

	private let continuation: AsyncStream<Event>.Continuation
	private let queue = DispatchQueue(label: "CakerMobileKit.BundleReceiver")
	private let page: Page
	private let port: UInt16
	// Only touched on `queue`.
	private var listener: NWListener?
	private var connections: [ObjectIdentifier: NWConnection] = [:]
	private var stopped = false

	/// `port` 0 picks any free port; a port that is taken falls back to any free one too.
	public init(port: UInt16 = BundleReceiver.preferredPort, page: Page = Page()) {
		(events, continuation) = AsyncStream<Event>.makeStream()
		self.port = port
		self.page = page
	}

	public func start() {
		queue.async { [self] in
			if listener == nil, stopped == false {
				listen(on: port)
			}
		}
	}

	public func stop() {
		queue.async { [self] in
			stopped = true
			listener?.cancel()
			listener = nil
			connections.values.forEach { $0.cancel() }
			connections.removeAll()
			continuation.finish()
		}
	}

	/// The IPv4 addresses of this device on its wired and Wi-Fi interfaces.
	public static func localAddresses() -> [String] {
		var first: UnsafeMutablePointer<ifaddrs>?
		var addresses: [String] = []

		guard getifaddrs(&first) == 0 else {
			return []
		}

		defer {
			freeifaddrs(first)
		}

		for interface in sequence(first: first, next: { $0?.pointee.ifa_next }) {
			guard let interface, let address = interface.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else {
				continue
			}

			let flags = Int32(interface.pointee.ifa_flags)

			guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, String(cString: interface.pointee.ifa_name).hasPrefix("en") else {
				continue
			}

			var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))

			if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
				addresses.append(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
			}
		}

		return addresses
	}

	// MARK: - Server (on `queue`)

	private func listen(on port: UInt16) {
		do {
			let listener = try NWListener(using: .tcp, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any)

			listener.stateUpdateHandler = { [weak self, weak listener] state in
				guard let self, let listener, listener === self.listener else {
					return
				}

				switch state {
				case .ready:
					self.continuation.yield(.listening(port: listener.port?.rawValue ?? port))
				case .failed(let error):
					listener.cancel()
					self.listener = nil

					if port != 0 {
						self.listen(on: 0)
					} else {
						self.continuation.yield(.failed(error.localizedDescription))
					}
				default:
					break
				}
			}

			listener.newConnectionHandler = { [weak self] connection in
				self?.accept(connection)
			}

			self.listener = listener
			listener.start(queue: queue)
		} catch {
			if port != 0 {
				listen(on: 0)
			} else {
				continuation.yield(.failed(error.localizedDescription))
			}
		}
	}

	private func accept(_ connection: NWConnection) {
		guard connections.count < Self.maximumConnections else {
			connection.cancel()
			return
		}

		connections[ObjectIdentifier(connection)] = connection
		connection.stateUpdateHandler = { [weak self, weak connection] state in
			guard let self, let connection else {
				return
			}

			switch state {
			case .failed, .cancelled:
				self.connections.removeValue(forKey: ObjectIdentifier(connection))
			default:
				break
			}
		}
		connection.start(queue: queue)
		queue.asyncAfter(deadline: .now() + Self.connectionTimeout) { [weak connection] in
			connection?.cancel()
		}
		read(connection, buffer: Data())
	}

	private func read(_ connection: NWConnection, buffer: Data) {
		connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
			guard let self else {
				return
			}

			var buffer = buffer

			buffer.append(data ?? Data())

			if self.handle(buffer, on: connection) == false {
				return
			}

			if isComplete || error != nil {
				connection.cancel()
			} else {
				self.read(connection, buffer: buffer)
			}
		}
	}

	/// Answers once the request is complete. `true` while more bytes are needed.
	private func handle(_ buffer: Data, on connection: NWConnection) -> Bool {
		guard let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else {
			if buffer.count > Self.maximumHead {
				respond(connection, status: "431 Request Header Fields Too Large", text: "")
				return false
			}

			return true
		}

		let lines = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
		let request = lines[0].split(separator: " ")

		guard request.count >= 2 else {
			respond(connection, status: "400 Bad Request", text: "")
			return false
		}

		switch (request[0], request[1]) {
		case ("GET", "/"):
			respond(connection, status: "200 OK", text: html, type: "text/html")
		case ("POST", "/upload"):
			let length = Self.contentLength(of: lines)

			guard let length, length >= 0 else {
				respond(connection, status: "411 Length Required", text: page.notABundle)
				return false
			}

			guard length <= Self.maximumSize else {
				respond(connection, status: "413 Content Too Large", text: page.notABundle)
				return false
			}

			let body = buffer[end.upperBound...]

			guard body.count >= length else {
				return true
			}

			upload(Data(body.prefix(length)), on: connection)
		default:
			respond(connection, status: "404 Not Found", text: "")
		}

		return false
	}

	private static func contentLength(of lines: [String]) -> Int? {
		for line in lines.dropFirst() {
			let parts = line.split(separator: ":", maxSplits: 1)

			if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
				return Int(parts[1].trimmingCharacters(in: .whitespaces))
			}
		}

		return nil
	}

	private func upload(_ data: Data, on connection: NWConnection) {
		guard let bundle = try? ClientAuthBundle.decode(data) else {
			respond(connection, status: "400 Bad Request", text: page.notABundle)
			return
		}

		guard bundle.encryption != nil else {
			respond(connection, status: "400 Bad Request", text: page.notEncrypted)
			return
		}

		continuation.yield(.received(bundle))
		respond(connection, status: "200 OK", text: page.received)
	}

	private func respond(_ connection: NWConnection, status: String, text: String, type: String = "text/plain") {
		let body = Data(text.utf8)
		let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"

		connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self, weak connection] _ in
			// Closing at once can reset a client still sending (a refused upload): let it read the answer first.
			self?.queue.asyncAfter(deadline: .now() + 1) {
				connection?.cancel()
			}
		})
	}

	private var html: String {
		func escaped(_ text: String) -> String {
			text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
		}

		let title = escaped(page.title)
		let instructions = escaped(page.instructions)
		let sending = escaped(page.sending)
		let unreachable = escaped(page.unreachable)

		return """
			<!doctype html>
			<meta charset="utf-8">
			<meta name="viewport" content="width=device-width, initial-scale=1">
			<title>Caker</title>
			<body style="font-family: -apple-system, sans-serif; max-width: 32em; margin: 3em auto; padding: 0 1em">
			<h1>\(title)</h1>
			<p>\(instructions)</p>
			<input type="file" id="file" accept=".cakerauth">
			<p id="status" data-sending="\(sending)" data-unreachable="\(unreachable)"></p>
			<script>
			document.getElementById('file').onchange = async (event) => {
				const status = document.getElementById('status');
				const file = event.target.files[0];
				if (!file) return;
				status.textContent = status.dataset.sending;
				try {
					const answer = await fetch('/upload', { method: 'POST', body: file });
					status.textContent = await answer.text();
				} catch {
					status.textContent = status.dataset.unreachable;
				}
				event.target.value = '';
			};
			</script>
			"""
	}
}
