//
//  PullHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 14/11/2025.
//
import Containerization
import ContainerizationArchive
import ContainerizationError
import ContainerizationExtras
import ContainerizationOCI
import Foundation
import GRPCLib
import Virtualization
import CakeAgentLib

/// Without this `localizedDescription`, which alerts show, only says "ContainerizationError error 1".
extension ContainerizationError: @retroactive LocalizedError {
	public var errorDescription: String? {
		guard let cause else {
			return self.message
		}

		return "\(self.message) (\(cause.localizedDescription))"
	}
}

public struct PullHandler {
	static func withAuthentication<T>(ref: String, _ body: @Sendable @escaping (_ auth: Authentication?) async throws -> T) async throws -> T {
		let ref = try Reference.parse(ref)

		guard let host = ref.resolvedDomain else {
			throw ContainerizationError(.invalidArgument, message: String(localized: "No host specified in image reference"))
		}

		let keychain = KeychainHelper(id: Utilities.keychainID)
		let authentication = try? keychain.lookup(domain: host)

		return try await body(authentication)
	}

	/// The platform to pull a multi-architecture Linux image for. nil, the whole image, for anything else: a Tart image
	/// is a single manifest, of macOS for some.
	private static func linuxPlatform(of reference: String, insecure: Bool, auth: Authentication?) async -> Platform? {
		do {
			let parsed = try Reference.parse(reference)

			guard let tag = parsed.tag ?? parsed.digest else {
				return nil
			}

			let client = try RegistryClient(reference: reference, insecure: insecure, auth: auth)
			let root = try await client.resolve(name: parsed.path, tag: tag)

			guard root.mediaType == ContainerizationOCI.MediaTypes.index || root.mediaType == ContainerizationOCI.MediaTypes.dockerManifestList else {
				return nil
			}

			let index: ContainerizationOCI.Index = try await client.fetch(name: parsed.path, descriptor: root)

			return index.manifests.contains { $0.platform == .current } ? .current : nil
		} catch {
			// The pull itself will say what is wrong
			return nil
		}
	}

	/// What the registry says the image is, read from its manifest so that a refused image isn't downloaded first.
	/// nil when that can't be told: the check made once the image is pulled then applies.
	static func remoteImageType(of reference: String, insecure: Bool, auth: Authentication?) async -> Manifest.ImageType? {
		do {
			let parsed = try Reference.parse(reference)

			guard let tag = parsed.tag ?? parsed.digest else {
				return nil
			}

			let client = try RegistryClient(reference: reference, insecure: insecure, auth: auth)
			var descriptor = try await client.resolve(name: parsed.path, tag: tag)

			if descriptor.mediaType == ContainerizationOCI.MediaTypes.index || descriptor.mediaType == ContainerizationOCI.MediaTypes.dockerManifestList {
				let index: ContainerizationOCI.Index = try await client.fetch(name: parsed.path, descriptor: descriptor)

				// A Caker image is listed for its own system, which may not be Linux
				guard let manifest = index.manifests.first(where: { $0.platform == .current }) ?? index.manifests.first else {
					return nil
				}

				descriptor = manifest
			}

			let manifest: Manifest = try await client.fetch(name: parsed.path, descriptor: descriptor)

			return try await manifest.imageType()
		} catch {
			return nil
		}
	}

	private static func notAContainerImage(_ reference: String) -> ServiceError {
		ServiceError(String(format: String(localized: "%@ is a virtual machine image (Tart or Caker), not a container image: create a virtual machine from it instead."), reference))
	}

	/// `location` receives the VM: a container image (rootfs layers only) gets a kernel and the disk `container` describes.
	public static func pull(location: VMLocation?, image: String, insecure: Bool, runMode: Utils.RunMode, container: ContainerBuildOptions = ContainerBuildOptions(), progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> PullReply {
		let home = try Home(runMode: runMode)
		let reference = try Reference.parse(ImageSource.dockerReference(image) ?? image)

		reference.normalize()

		let normalizedReference = reference.description
		let image = try await Self.withAuthentication(ref: normalizedReference) { auth in
			if location != nil && container.containerOnly, await Self.remoteImageType(of: normalizedReference, insecure: insecure, auth: auth) == .tart {
				throw Self.notAContainerImage(normalizedReference)
			}

			let platform = await Self.linuxPlatform(of: normalizedReference, insecure: insecure, auth: auth)

			return try await home.imageStore.pull(reference: normalizedReference, platform: platform, insecure: insecure, auth: auth)
		}

		let context = ProgressObserver.ProgressHandlerContext()

		if let location {
			let manifestType = try await image.manifest(for: .current).imageType()

			if manifestType == .tart && container.containerOnly {
				throw Self.notAContainerImage(normalizedReference)
			}

			if manifestType == .docker {
				try await ContainerVM.create(from: image, platform: .current, reference: normalizedReference, location: location, options: container, runMode: runMode, progressHandler: progressHandler)

				return PullReply(.init(rawValue: manifestType.rawValue)!, success: true, message: String(localized: "Success"))
			}

			let imageType = try await image.unpack(location) { event in
				var totalSize: Int64? = nil
				var currentSize: Int64? = nil

				event.forEach {
					if $0.event == "current-size" {
						currentSize = $0.value as? Int64
					} else if $0.event == "total-size" {
						totalSize = $0.value as? Int64
					}
				}

				if let totalSize, let currentSize {
					let fractionCompleted = (Double(currentSize) / Double(totalSize))

					if context.oldFractionCompleted != fractionCompleted {
						progressHandler(.progress(context, fractionCompleted))
						context.oldFractionCompleted = fractionCompleted
					}
				}
			}

			return PullReply(.init(rawValue: imageType.rawValue)!, success: true, message: String(localized: "Success"))
		} else {
			let imageType = try await image.manifest(for: .current).imageType()

			return PullReply(.init(rawValue: imageType.rawValue)!, success: true, message: String(localized: "Success"))
		}

	}

	public static func pull(name: String, image: String, insecure: Bool, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async -> PullReply {
		do {
			if StorageLocation(runMode: runMode).exists(name) {
				return PullReply(.unknown, success: false, message: String(localized: "VM already exists"))
			}

			let tempVMLocation: VMLocation = try VMLocation.tempDirectory(runMode: runMode)
			let storageLocation = StorageLocation(runMode: runMode)

			// Lock the temporary VM directory to prevent it's garbage collection
			let tmpVMDirLock = try FileLock(lockURL: tempVMLocation.rootURL)
			try tmpVMDirLock.lock()

			let reply = try await withTaskCancellationHandler(
				operation: {
					do {
						let result = try await Self.pull(location: tempVMLocation, image: image, insecure: insecure, runMode: runMode, progressHandler: progressHandler)

						try storageLocation.relocate(name, from: tempVMLocation)

						let location = try storageLocation.find(name)
						let config: CakeConfig
						let macAddress = VZMACAddress.randomLocallyAdministered()

						if result.imageType == .tart {
							config = try CakeConfig(location: location.rootURL, options: .init(name: name, diskFormat: .raw, password: "admin"))

							if config.os == .darwin {
								#if arch(arm64)
								config.ecid = VZMacMachineIdentifier().dataRepresentation
								#else
									throw ServiceError(String(localized: "macOS VMs are only supported on Apple Silicon Macs"))
								#endif
							}

						} else if try tempVMLocation.configURL.exists() == false {
							config = CakeConfig(
								location: location.rootURL,
								rootDisk: nil,
								diskFormat: .raw,
								os: .linux,
								autostart: false,
								configuredUser: "root",
								configuredPassword: nil,
								configuredGroup: "adm",
								configuredGroups: ["sudo"],
								configuredPlatform: .unknown,
								clearPassword: false,
								displayRefit: true,
								ifname: false,
								cpuCountMin: 1,
								memorySize: VMBuilder.memoryMinSize,
								memorySizeMin: VMBuilder.memoryMinSize,
								screenSize: .init(width: 1024, height: 768))

							config.useCloudInit = false
							config.agent = false

							if try location.nvramURL.exists() == false {
								_ = try VZEFIVariableStore(creatingVariableStoreAt: location.nvramURL)
							}

							// A container image: boot its kernel
							if try ContainerVM.configure(config, location: location) {
								config.diskSize = ContainerBuildOptions.defaultDiskSize * GiB
								config.cpuCount = 2
								config.memorySize = 1024 * MoB
							}
						} else {
							config = try tempVMLocation.config()

							config.vncPassword = UUID().uuidString

							config.networks = config.networks.map {
								if $0.isNAT() {
									return .init(network: $0.network, mode: $0.mode, macAddress: macAddress.string)
								} else {
									return $0.clone()
								}
							}

							if config.os == .linux && config.useCloudInit {
								let cloudInit = try CloudInit(
									plateform: config.configuredPlatform,
									userName: config.configuredUser,
									password: config.configuredPassword,
									mainGroup: config.configuredGroup,
									otherGroups: config.configuredGroups,
									clearPassword: config.configuredPassword != nil,
									sshAuthorizedKeyPath: nil,
									vendorDataPath: nil,
									userDataPath: nil,
									networkConfigPath: nil,
									netIfnames: config.ifname,
									runMode: runMode)

								try cloudInit.createDefaultCloudInit(config: config, name: name, cdromURL: URL(fileURLWithPath: cloudInitIso, relativeTo: location.configURL))
							}
						}

						config.macAddress = macAddress.string
						config.source = .oci

						try config.save()

						progressHandler(.terminated(.success(location.rootURL), "Pull terminated successfully"))

						return result
					} catch {
						try? FileManager.default.removeItem(at: tempVMLocation.rootURL)

						progressHandler(.terminated(.failure(error), "Pull failed"))

						throw error
					}
				},
				onCancel: {
					try? FileManager.default.removeItem(at: tempVMLocation.rootURL)
				})

			return PullReply(reply.imageType, success: true, message: String(localized: "Success"))
		} catch {
			return PullReply(.unknown, success: false, message: error.reason)
		}
	}
}
