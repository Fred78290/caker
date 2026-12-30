import CakeAgentLib
import Crypto
import Foundation
import GRPC
import GRPCLib
import NIO
import NIOSSL
import Semaphore
import SwiftASN1
import X509

extension VNCInfos {
	init(_ from: Vmrun_VNCEndPointReply) {
		self.urls = from.vncURL
		if from.hasScreenSize {
			self.screenSize = .init(width: Int(from.screenSize.width), height: Int(from.screenSize.height))
		} else {
			self.screenSize = nil
		}
	}
}

extension Vmrun_ScreenSize {
	init(_ from: (width: Int, height: Int)) {
		self.width = Int32(from.width)
		self.height = Int32(from.height)
	}
}

extension Caked_MountReply {
	func toCaked() -> Vmrun_MountReply {
		.init(self)
	}
}

extension DirectorySharingAttachment {
	fileprivate func toMountVirtioFS() -> Vmrun_MountVirtioFS {
		Vmrun_MountVirtioFS.with {
			$0.source = self.source
			$0.name = self.name
			$0.uid = Int32(self.uid)
			$0.gid = Int32(self.gid)
			$0.readonly = self.readOnly

			if let destination {
				$0.target = destination
			}
		}
	}
}

extension Vmrun_MountVirtioFSReply {
	func toMountVirtioFS() -> MountVirtioFS {
		MountVirtioFS.with {
			$0.name = self.name
			if case .error(let value) = self.response {
				$0.reason = value
				$0.mounted = false
			} else {
				$0.reason = String.empty
				$0.mounted = true
			}
		}
	}
}

extension Vmrun_MountReply {
	func toMountInfos() -> MountInfos {
		if case .error(let value) = self.response {
			return MountInfos.with {
				$0.success = false
				$0.reason = value
				$0.mounts = self.mounts.map { $0.toMountVirtioFS() }
			}
		}

		return MountInfos.with {
			$0.success = true
			$0.reason = String(localized: "Success")
			$0.mounts = self.mounts.map { $0.toMountVirtioFS() }
		}
	}
}

extension Vmrun_MountRequest {
	init(_ command: Vmrun_MountCommand, attachments: DirectorySharingAttachments) {
		self.command = command
		self.mounts = attachments.map {
			$0.toMountVirtioFS()
		}
	}

	func toCaked() -> Caked.MountRequest {
		Caked.MountRequest.with {
			$0.mounts = self.mounts.map { mount in
				Caked.MountRequest.MountVirtioFS.with {
					$0.name = mount.name
					$0.target = mount.target
					$0.uid = Int32(mount.uid)
					$0.gid = Int32(mount.gid)
					$0.readonly = mount.readonly
				}
			}
		}
	}
}

extension Vmrun_MountReply {
	init(_ from: Caked_MountReply) {
		self = Vmrun_MountReply.with { mountReply in
			if from.success {
				mountReply.response = .success(true)
			} else {
				mountReply.response = .error(from.reason)
			}

			mountReply.mounts = from.mounts.map { mountVirtioFSReply in
				Vmrun_MountVirtioFSReply.with {
					$0.name = mountVirtioFSReply.name
					if mountVirtioFSReply.mounted {
						$0.success = true
					} else {
						$0.error = mountVirtioFSReply.reason
					}
				}
			}
		}
	}
}

class GRPCVMRunServiceClient: VMRunServiceClient {
	let client: Vmrun_ServiceNIOClient
	let location: VMLocation

	public static func createClient(location: VMLocation, runMode: Utils.RunMode) throws -> GRPCVMRunServiceClient {
		let listeningAddress = location.serviceURL
		let target: ConnectionTarget
		let connectionTimeout: TimeInterval = 5
		let retries: ConnectionBackoff.Retries = .upTo(1)

		if listeningAddress.scheme == "unix" || listeningAddress.isFileURL {
			target = ConnectionTarget.unixDomainSocket(listeningAddress.path(percentEncoded: false))
		} else if listeningAddress.scheme == "tcp" {
			target = ConnectionTarget.hostAndPort(listeningAddress.host ?? "127.0.0.1", listeningAddress.port ?? GRPCVMRunService.defaultVMRunServicePort)
		} else {
			throw ServiceError(String(localized: "unsupported address scheme: \(listeningAddress.hiddenPasswordURL.absoluteString)"))
		}

		var clientConfiguration = ClientConnection.Configuration.default(target: target, eventLoopGroup: Utilities.group.next())
		let certLocation = try CertificatesLocation.createAgentCertificats(runMode: runMode)

		clientConfiguration.tlsConfiguration = try GRPCTLSConfiguration.makeClientConfiguration(
			caCert: certLocation.caCertURL.path(percentEncoded: false),
			tlsKey: certLocation.clientKeyURL.path(percentEncoded: false),
			tlsCert: certLocation.clientCertURL.path(percentEncoded: false))

		if retries != .unlimited {
			clientConfiguration.connectionBackoff = ConnectionBackoff(maximumBackoff: connectionTimeout, minimumConnectionTimeout: connectionTimeout, retries: retries)
		} else {
			clientConfiguration.connectionBackoff = ConnectionBackoff(maximumBackoff: connectionTimeout)
		}

		return GRPCVMRunServiceClient(location: location, client: Vmrun_ServiceNIOClient(channel: ClientConnection(configuration: clientConfiguration)))
	}

	/// For the quick calls (VNC end point, screen size): they run in `withAsyncResult`, which blocks the caller's thread,
	/// often a cooperative one serving an RPC (`List` asks every running VM). Without a time limit, a `vmrun` that
	/// doesn't answer held those threads until none was left and caked stopped serving anything.
	static let quickCallOptions = CallOptions(timeLimit: .timeout(.seconds(5)))

	private init(location: VMLocation, client: Vmrun_ServiceNIOClient) {
		self.location = location
		self.client = client
	}

	deinit {
		// Each client has its own connection to the VM's vmrun, and `List` makes one per running VM on every call:
		// left open, they pile up for as long as caked runs.
		_ = self.client.channel.close()
	}

	var vncInfos: VNCInfos {
		do {
			#if USE_ASYNC_RESULT
				let result = try withAsyncResult {
					try await self.client.vncEndPoint(Vmrun_Empty(), callOptions: Self.quickCallOptions).response.get()
				}
			#else
				let result = try self.client.vncEndPoint(Vmrun_Empty(), callOptions: Self.quickCallOptions).response.wait()
			#endif

			return VNCInfos(result)
		} catch {
			Logger(self).error("Failed to get VNC infos: \(error)")

			return VNCInfos(urls: [], screenSize: nil)
		}
	}

	var screenSize: (width: Int, height: Int) {
		get {
			do {
				#if USE_ASYNC_RESULT
					let result = try withAsyncResult {
						try await self.client.getScreenSize(Vmrun_Empty(), callOptions: Self.quickCallOptions).response.get()
					}
				#else
					let result = try self.client.getScreenSize(Vmrun_Empty(), callOptions: Self.quickCallOptions).response.wait()
				#endif

				return (Int(result.width), Int(result.height))
			} catch {
				Logger(self).error("Failed to get screen size: \(error)")
				return (0, 0)
			}
		}

		set {
			do {
				#if USE_ASYNC_RESULT
					_ = try withAsyncResult {
						try await self.client.setScreenSize(
							Vmrun_ScreenSize.with {
								$0.width = Int32(newValue.width)
								$0.height = Int32(newValue.height)
							}, callOptions: Self.quickCallOptions
						).response.get()
					}
				#else
					_ = try self.client.setScreenSize(
						Vmrun_ScreenSize.with {
							$0.width = Int32(newValue.width)
							$0.height = Int32(newValue.height)
						}, callOptions: Self.quickCallOptions
					).response.wait()
				#endif
			} catch {
				Logger(self).error("Failed to set screen size: \(error)")
			}
		}
	}

	func share(mounts: DirectorySharingAttachments) throws -> MountInfos {
		#if USE_ASYNC_RESULT
			return try withAsyncResult {
				try await self.client.mount(Vmrun_MountRequest(.mount, attachments: mounts)).response.get().toMountInfos()
			}
		#else
			try self.client.mount(Vmrun_MountRequest(.mount, attachments: mounts)).response.wait().toMountInfos()
		#endif
	}

	func unshare(mounts: DirectorySharingAttachments) throws -> MountInfos {
		#if USE_ASYNC_RESULT
			try withAsyncResult {
				try await self.client.mount(Vmrun_MountRequest(.umount, attachments: mounts)).response.get().toMountInfos()
			}
		#else
			try self.client.mount(Vmrun_MountRequest(.umount, attachments: mounts)).response.wait().toMountInfos()
		#endif
	}

	func setScreenSize(width: Int, height: Int) throws {
		#if USE_ASYNC_RESULT
			_ = try withAsyncResult {
				try await self.client.setScreenSize(
					Vmrun_ScreenSize.with {
						$0.width = Int32(width)
						$0.height = Int32(height)
					}, callOptions: Self.quickCallOptions
				).response.get()
			}
		#else
			_ = try client.setScreenSize(
				Vmrun_ScreenSize.with {
					$0.width = Int32(width)
					$0.height = Int32(height)
				}, callOptions: Self.quickCallOptions
			).response.wait()
		#endif
	}

	func installAgent(timeout: UInt) throws -> (installed: Bool, reason: String) {
		#if USE_ASYNC_RESULT
			try withAsyncResult {
				let reply = try await self.client.installAgent(
					.with {
						$0.timeout = Int32(timeout)
					}
				).response.get()

				return (reply.installed, reply.reason)
			}
		#else
			let reply = try self.client.installAgent(
				.with {
					$0.timeout = Int32(timeout)
				}
			).response.wait()

			return (reply.installed, reply.reason)
		#endif
	}

	func startGrandCentralUpdate(frequency: Int32) throws -> (success: Bool, reason: String) {
		#if USE_ASYNC_RESULT
			try withAsyncResult {
				let reply = try await self.client.startGrandCentralUpdate(.with { $0.frequency = frequency }).response.get()

				return (reply.success, reply.reason)
			}
		#else
			let reply = try self.client.startGrandCentralUpdate(.with { $0.frequency = frequency }).response.wait()

			return (reply.success, reply.reason)
		#endif
	}

	func stopGrandCentralUpdate() throws -> (success: Bool, reason: String) {
		#if USE_ASYNC_RESULT
			try withAsyncResult {
				let reply = try await self.client.stopGrandCentralUpdate(.init()).response.get()

				return (reply.success, reply.reason)
			}
		#else
			let reply = try self.client.stopGrandCentralUpdate(.init()).response.wait()

			return (reply.success, reply.reason)
		#endif
	}

	func signal(signal: SignalType) throws -> (success: Bool, reason: String) {
		#if USE_ASYNC_RESULT
			try withAsyncResult {
				let reply = try await self.client.signal(
					.with {
						$0.type = .init(rawValue: Int(signal.rawValue)) ?? .empty
					}
				).response.get()

				return (reply.success, reply.reason)
			}
		#else
			let reply = try self.client.signal(
				.with {
					$0.type = .init(rawValue: Int(signal.rawValue)) ?? .empty
				}
			).response.wait()

			return (reply.success, reply.reason)
		#endif
	}
}

class GRPCVMRunService: VMRunService, @unchecked Sendable, Vmrun_ServiceAsyncProvider, VMRunServiceServerProtocol {
	static let defaultVMRunServicePort = 5000
	var server: Server? = nil

	#if TRACE_DEINIT
		deinit {
			print("GRPCVMRunService deinit")
		}
	#endif

	func createServer() throws -> EventLoopFuture<Server> {
		let listeningAddress = self.vm.location.serviceURL
		let target: ConnectionTarget

		if listeningAddress.isFileURL || listeningAddress.scheme == "unix" {
			try listeningAddress.deleteIfFileExists()
			target = ConnectionTarget.unixDomainSocket(listeningAddress.path(percentEncoded: false))
		} else if listeningAddress.scheme == "tcp" {
			target = ConnectionTarget.hostAndPort(listeningAddress.host ?? "127.0.0.1", listeningAddress.port ?? GRPCVMRunService.defaultVMRunServicePort)
		} else {
			throw ServiceError(String(localized: "unsupported listening address scheme: \(String(describing: listeningAddress.scheme))"))
		}

		var serverConfiguration = Server.Configuration.default(target: target, eventLoopGroup: self.group, serviceProviders: [self])

		serverConfiguration.tlsConfiguration = try GRPCTLSConfiguration.makeServerConfiguration(
			caCert: self.certLocation.caCertURL.path(percentEncoded: false),
			tlsKey: self.certLocation.serverKeyURL.path(percentEncoded: false),
			tlsCert: self.certLocation.serverCertURL.path(percentEncoded: false))

		return Server.start(configuration: serverConfiguration)
	}

	func serve() {
		Task {
			#if DEBUG
				self.logger.debug("Start GRPC VMRunService server")
			#endif

			do {
				self.server = try await self.createServer().get()

				#if DEBUG
					self.logger.debug("GRPC VMRunService server started")
				#endif
			} catch {
				self.logger.error("Failed to start GRPC VMRunService server: \(error)")
			}
		}
	}

	func stop() {
		#if DEBUG
			self.logger.debug("Stop GRPC VMRunService server")
		#endif

		if let server = self.server {
			try? server.close().wait()

			#if DEBUG
				self.logger.debug("Stopped GRPC VMRunService server")
			#endif
		}
	}

	func vncEndPoint(request: Vmrun_Empty, context: GRPCAsyncServerCallContext) async throws -> Vmrun_VNCEndPointReply {
		guard let vncURL = self.vm.vncURL else {
			return Vmrun_VNCEndPointReply()
		}

		return Vmrun_VNCEndPointReply.with { reply in
			reply.vncURL = vncURL.map(\.absoluteString)
			reply.screenSize = .init(self.vm.getScreenSize())
		}
	}

	func installAgent(request: Vmrun_InstalledAgentRequest, context: GRPC.GRPCAsyncServerCallContext) async throws -> Vmrun_InstalledAgentReply {
		do {
			let installed = try await self.installAgent(timeout: UInt(request.timeout))

			return .with {
				$0.installed = installed
			}
		} catch {
			return .with {
				$0.installed = false
				$0.reason = error.reason
			}
		}
	}

	func mount(request: Vmrun_MountRequest, context: GRPCAsyncServerCallContext) async throws -> Vmrun_MountReply {
		return self.mount(request: request.toCaked(), umount: false).toCaked()
	}

	func umount(request: Vmrun_MountRequest, context: GRPCAsyncServerCallContext) async throws -> Vmrun_MountReply {
		return self.mount(request: request.toCaked(), umount: true).toCaked()
	}

	func setScreenSize(request: Vmrun_ScreenSize, context: GRPCAsyncServerCallContext) async throws -> Vmrun_Empty {
		self.setScreenSize(width: Int(request.width), height: Int(request.height))

		return Vmrun_Empty()
	}

	func getScreenSize(request: Vmrun_Empty, context: GRPCAsyncServerCallContext) async throws -> Vmrun_ScreenSize {
		let screenSize = self.vm.getScreenSize()

		return Vmrun_ScreenSize.with {
			$0.width = Int32(screenSize.0)
			$0.height = Int32(screenSize.1)
		}
	}

	func startGrandCentralUpdate(request: Vmrun_FrequencyRequest, context: GRPCAsyncServerCallContext) async throws -> Vmrun_GrandCentralUpdateReply {
		do {
			try await self.vm.startGrandCentralUpdate(frequency: request.frequency, runMode: self.runMode)
		} catch {
			return .with {
				$0.success = false
				$0.reason = error.reason
			}
		}

		return .with {
			$0.success = true
		}
	}

	func stopGrandCentralUpdate(request: Vmrun_Empty, context: GRPCAsyncServerCallContext) async throws -> Vmrun_GrandCentralUpdateReply {
		self.vm.stopGrandCentralUpdate()

		return .with {
			$0.success = true
		}
	}

	func signal(request: Vmrun_SignalRequest, context: GRPCAsyncServerCallContext) async throws -> Vmrun_SignalReply {
		var result: Int32 = -1

		self.logger.debug("Received signal: \(request.type)")

		switch request.type {
		case .shutdown:
			result = kill(getpid(), SIGINT)
		case .forceStop:
			result = kill(getpid(), SIGHUP)
		case .suspend:
			result = kill(getpid(), SIGUSR1)
		case .requestStop:
			result = kill(getpid(), SIGUSR2)
		default:
			return .with {
				$0.success = false
				$0.reason = String(localized: "Unknown signal type: \(request.type.rawValue)")
			}
		}

		return .with {
			$0.success = result == 0
			$0.reason = result != 0 ? String(cString: strerror(errno)) : ""
		}
	}

}
