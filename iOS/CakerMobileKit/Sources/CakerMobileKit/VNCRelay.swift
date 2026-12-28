//
//  VNCRelay.swift
//  CakerMobileKit
//
//  Carries a VNC client's connection to a VM over caked's VncTunnel stream.
//
import CakedProtocol
import Foundation
import GRPC
import NIOCore
import NIOPosix

/// What caked says about a VM's VNC server (`VncInfos`).
public struct VNCEndpoint: Sendable, Equatable {
	/// The VNC password, from the URL caked returns (`vnc://:password@host:port`).
	public var password: String?
	/// The VM's display size, when caked knows it.
	public var width: Int
	public var height: Int
	/// The server understands a keyboard layout announcement (`VNCKeyboardLayout`). An older one must not be sent one.
	public var acceptsKeyboardLayout: Bool

	public init(password: String?, width: Int = 0, height: Int = 0, acceptsKeyboardLayout: Bool = false) {
		self.password = password
		self.width = width
		self.height = height
		self.acceptsKeyboardLayout = acceptsKeyboardLayout
	}

	/// Reads the reply of `VncInfos`. Nil when the VM has no VNC server (not running, or not run by the service).
	public init?(_ reply: Caked_Caked.Reply) {
		let vnc = reply.vms.vncURL

		guard let first = vnc.urls.first, let url = URLComponents(string: first) else {
			return nil
		}

		self.init(
			password: url.password.flatMap { $0.isEmpty ? nil : $0.removingPercentEncoding ?? $0 },
			width: Int(vnc.screenSize.width),
			height: Int(vnc.screenSize.height),
			acceptsKeyboardLayout: url.queryItems?.contains { $0.name == VNCKeyboardLayout.urlQueryName && $0.value == VNCKeyboardLayout.urlQueryValue } == true
		)
	}
}

/// A listener on 127.0.0.1 whose connections are each carried to the VM's VNC server by a `VncTunnel` call
/// (what `cakectl vnc` does). VNC clients only know host and port, hence the loopback hop.
public final class VNCRelay: @unchecked Sendable {
	private let client: Caked_ServiceNIOClient
	private let callOptions: CallOptions
	private let group: EventLoopGroup
	private var serverChannel: Channel?
	private let lock = NSLock()
	private var handlers: [ObjectIdentifier: VNCRelayHandler] = [:]

	/// The port to give the VNC client, once `start()` returned.
	public private(set) var port: Int = 0

	init(client: Caked_ServiceNIOClient, callOptions: CallOptions, group: EventLoopGroup) {
		self.client = client
		self.callOptions = callOptions
		self.group = group
	}

	deinit {
		serverChannel?.close(promise: nil)
	}

	/// Listens on 127.0.0.1 on a free port.
	public func start() async throws {
		let bootstrap = ServerBootstrap(group: group)
			.serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
			.serverChannelOption(ChannelOptions.backlog, value: 4)
			.childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
			.childChannelInitializer { [weak self] channel in
				guard let self else {
					return channel.close()
				}

				let handler = VNCRelayHandler(client: self.client, callOptions: self.callOptions) { [weak self] handler in
					self?.lock.withLock { _ = self?.handlers.removeValue(forKey: ObjectIdentifier(handler)) }
				}

				self.lock.withLock { self.handlers[ObjectIdentifier(handler)] = handler }

				return channel.pipeline.addHandler(handler)
			}

		let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()

		self.serverChannel = channel
		self.port = channel.localAddress?.port ?? 0
	}

	/// Stops listening and ends every tunnel.
	public func stop() async {
		let handlers = lock.withLock {
			let all = Array(self.handlers.values)
			self.handlers.removeAll()
			return all
		}

		handlers.forEach { $0.disconnect() }

		try? await serverChannel?.close().get()
		serverChannel = nil
	}

	var activeTunnels: Int {
		lock.withLock { handlers.count }
	}
}

/// One VNC client connection: bytes in both directions between the local socket and the gRPC stream.
final class VNCRelayHandler: ChannelInboundHandler, @unchecked Sendable {
	typealias InboundIn = ByteBuffer
	typealias OutboundOut = ByteBuffer

	private let client: Caked_ServiceNIOClient
	private let callOptions: CallOptions
	private let onClose: (VNCRelayHandler) -> Void
	private var call: BidirectionalStreamingCall<Caked_Caked.VncStream, Caked_Caked.VncStream>?
	private var channel: Channel?

	init(client: Caked_ServiceNIOClient, callOptions: CallOptions, onClose: @escaping (VNCRelayHandler) -> Void) {
		self.client = client
		self.callOptions = callOptions
		self.onClose = onClose
	}

	func channelActive(context: ChannelHandlerContext) {
		let channel = context.channel

		self.channel = channel

		let call = client.vncTunnel(callOptions: callOptions) { message in
			guard message.stream.isEmpty == false else {
				return
			}

			channel.eventLoop.execute {
				channel.writeAndFlush(ByteBuffer(data: message.stream), promise: nil)
			}
		}

		// The VM's side ended (VM stopped, service gone, refused): close the client's connection too.
		call.status.whenComplete { _ in
			channel.close(promise: nil)
		}

		self.call = call
		context.fireChannelActive()
	}

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		let buffer = unwrapInboundIn(data)

		guard let call else {
			return
		}

		call.sendMessage(.with { $0.stream = Data(buffer.readableBytesView) }, promise: nil)
	}

	func channelInactive(context: ChannelHandlerContext) {
		disconnect()
		onClose(self)
		context.fireChannelInactive()
	}

	func errorCaught(context: ChannelHandlerContext, error: Error) {
		context.close(promise: nil)
	}

	func disconnect() {
		guard let call else {
			return
		}

		self.call = nil
		// Cancel, not sendEnd: the VNC client is gone, there is nothing left to deliver, and on an ended request stream
		// caked only half-closes the VM's VNC socket, so its side of the tunnel would stay open until the VM stops.
		call.cancel(promise: nil)
		channel?.close(promise: nil)
	}
}
