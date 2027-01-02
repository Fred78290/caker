import CakeAgentLib
import Foundation
import GRPCLib
import SwiftUI
import Virtualization

let cloudInitIso = "cloud-init.iso"

extension VirtualMachine {
	func stopServiceForProvisionning() {
		if let timer = self.env.timer {
			timer.invalidate()
			self.env.timer = nil
		}

		if let service = self.env.vmrunService {
			service.stop()

			self.env.vmrunService = nil
		}
	}

	func startServiceForProvisionning() throws {
		try self.env.startVMRunService(.grpc, vm: self)

		self.env.timer = self.startScreenshotTimer(timeInterval: self.env.mode == .provisioning ? kScreenshotProvisioningPeriodSeconds : kScreenshotPeriodSeconds)

		self.env.vmrunService.serve()
	}

	func restartAfterIPSW() async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.vmQueue.async {
				let vm = self.virtualMachine

				func start() {
					vm.start { result in
						switch result {
						case .success():
							continuation.resume()
						case .failure(let error):
							continuation.resume(throwing: error)
						}
					}
				}

				if self.virtualMachine.canStop {
					self.virtualMachine.stop { error in
						if let error = error {
							continuation.resume(throwing: error)
						} else {
							start()
						}
					}
				} else if self.virtualMachine.canStart {
					start()
				}
			}
		}
	}
}

public struct VMBuilder {
	public static let IPSWStartNotification = NSNotification.Name("IPSWStartNotification")
	public static let IPSWTerminatedNotification = NSNotification.Name("IPSWTerminatedNotification")
	public static let WinPEStartNotification = NSNotification.Name("WinPEStartNotification")
	public static let WinPETerminatedNotification = NSNotification.Name("WinPETerminatedNotification")

	public static let memoryMinSize: UInt64 = 512 * MoB
	static let windowsMinCPU: UInt16 = 2
	static let windowsMinMemory: UInt64 = 4096
	static let windowsMinDiskSize: UInt64 = 64

	private static func build(id: UUID, vmName: String, location: VMLocation, options: BuildOptions, runMode: Utils.RunMode, queue: DispatchQueue? = nil, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws {
		let imageSource = options.imageSource!
		let imageURL = URL(spaced: options.image)!
		var autoinstall = options.autoinstall
		var config: CakeConfig! = nil
		var attachedDisks = options.attachedDisks
		var password = options.password
		var virtualizedOS: VirtualizedOS = .linux
		var netIfnames = options.netIfnames
		var mainGroup = options.mainGroup

		defer {
			location.removePID()
		}

		if password == nil && imageSource.supportProvisionning {
			password = "admin"
		}

		// Create config
		#if arch(arm64)
			if imageSource == .ipsw {
				let image = try await withCheckedThrowingContinuation { continuation in
					VZMacOSRestoreImage.load(from: imageURL) { result in
						continuation.resume(with: result)
					}
				}

				guard let requirements = image.mostFeaturefulSupportedConfiguration else {
					throw ServiceError(String(localized: "Unsupported restore image"))
				}

				_ = try VZMacAuxiliaryStorage(creatingStorageAt: location.nvramURL, hardwareModel: requirements.hardwareModel)

				virtualizedOS = .darwin

				config = CakeConfig(
					location: location.rootURL,
					rootDisk: options.root,
					diskFormat: options.diskFormat,
					os: virtualizedOS,
					autostart: options.autostart,
					configuredUser: options.user,
					configuredPassword: password,
					configuredGroup: options.mainGroup,
					configuredGroups: options.otherGroup,
					configuredPlatform: .unknown,
					clearPassword: options.clearPassword,
					displayRefit: options.displayRefit,
					ifname: options.netIfnames,
					cpuCountMin: max(UInt16(requirements.minimumSupportedCPUCount), options.cpu),
					memorySize: max(requirements.minimumSupportedMemorySize, options.memory * MoB),
					memorySizeMin: requirements.minimumSupportedMemorySize,
					screenSize: options.screenSize
				)

				config.hardwareModel = requirements.hardwareModel.dataRepresentation
				config.ecid = VZMacMachineIdentifier().dataRepresentation
				config.useCloudInit = false
				config.agent = false
				config.nested = options.nested
				config.attachedDisks = attachedDisks
				config.sshAuthorizedKey = options.sshAuthorizedKey
			}
		#endif

		if config == nil {
			if imageSource == .oci && ContainerVM.holdsImage(location) {
				// A container image: its disk holds no boot loader, the VM boots a kernel of its own
				config = ContainerVM.newConfiguration(location: location, options: options)
				try ContainerVM.configure(config, location: location)

				if options.user != BuildOptions.defaultUser {
					Logger("VMBuilder").warn("\(vmName) is built from a container image: its shells run as root, --user and --password are ignored")
				}
			} else if imageSource == .oci {
				config = try CakeConfig(location: location.rootURL, options: options)
			} else if try location.configURL.exists() {
				config = try location.config()

				config.macAddress = VZMACAddress.randomLocallyAdministered().string

				if virtualizedOS == .darwin {
					#if arch(arm64)
						config.ecid = VZMacMachineIdentifier().dataRepresentation
					#else
						throw ServiceError(String(localized: "macOS VMs are only supported on Apple Silicon Macs"))
					#endif
				}
			} else {
				// Desktop vs. server variant of the same distro (e.g. Fedora Workstation vs. Fedora
				// Server), detected the same way as configuredPlatform above — from the image
				// URL/filename, not the ISO's actual contents. Defaults to server (false) when
				// neither word appears, matching osDesktop's own default. Persisted here (like
				// osName for macOS) so a later standalone `caked provision` has it without needing
				// the original ISO.
				let imageNameLowercased = options.image.lowercased()
				let plateform = SupportedPlatform(rawValue: imageNameLowercased)

				// By default openSUSE keep eth0X for interfaces, but we want to use the default VZVirtualMachineNetworkDeviceAttachment interface name (enX) for consistency with other distros. adm group is not available on openSUSE, so we need to use root group instead.
				// This is a temporary workaround until we have a better solution for openSUSE.
				if plateform == .openSUSE {
					netIfnames = false
					if mainGroup == "adm" {
						mainGroup = "root"
					}
				}

				// Create NVRAM
				_ = try VZEFIVariableStore(creatingVariableStoreAt: location.nvramURL)

				if imageSource == .iso {
					if plateform == .windows {
						#if APPSTORE
							throw ServiceError(String(localized: "Windows 11 ISO installation is not supported in the App Store version of Caked. Please use the direct download version from https://caked.app/download"))
						#else
							virtualizedOS = .windows
							autoinstall = true
						#endif
					} else {
						attachedDisks.append(DiskAttachement(diskPath: URL(spaced: options.image)!))
					}
				}

				config = CakeConfig(
					location: location.rootURL,
					rootDisk: options.root,
					diskFormat: options.diskFormat,
					os: virtualizedOS,
					autostart: options.autostart,
					configuredUser: options.user,
					configuredPassword: password,
					configuredGroup: mainGroup,
					configuredGroups: options.otherGroup,
					configuredPlatform: SupportedPlatform(rawValue: options.image),
					clearPassword: options.clearPassword,
					displayRefit: options.displayRefit,
					ifname: netIfnames,
					cpuCountMin: options.cpu,
					memorySize: options.memory * MoB,
					memorySizeMin: Self.memoryMinSize,
					screenSize: options.screenSize)

				let autoinstall = autoinstall && imageSource == .iso

				config.useCloudInit = (imageSource != .iso || autoinstall) && virtualizedOS == .linux
				config.agent = (imageSource != .iso || autoinstall) && virtualizedOS == .linux
				config.nested = options.nested
				config.seamless = options.seamless && virtualizedOS == .linux
				config.attachedDisks = attachedDisks
				config.sshAuthorizedKey = options.sshAuthorizedKey
				config.ecid = VZGenericMachineIdentifier().dataRepresentation
				config.osName = plateform.rawValue
				config.osDesktop = imageNameLowercased.contains("workstation") || imageNameLowercased.contains("desktop")
			}
		}

		if let config = config {
			// Create or resize disk
			if config.rootDisk == nil {
				config.diskSize = options.diskSize * GiB

				if virtualizedOS == .darwin {
					try location.expandDisk(options.diskSize, format: config.diskFormat)
				} else {
					try location.resizeDisk(options.diskSize, format: config.diskFormat, ignoreSmaller: true)
				}
			}

			config.networks = options.allNetworks
			config.mounts = options.mounts
			config.sockets = options.sockets
			config.console = options.consoleURL?.description
			config.forwardedPorts = options.forwardedPorts
			config.dynamicPortForwarding = options.dynamicPortForwarding
			config.suspendable = options.suspendable && virtualizedOS == .darwin
			config.instanceID = "i-\(String(format: "%x", Int(Date().timeIntervalSince1970)))"
			config.source = imageSource
			// Resolved after every configuration branch (new, loaded from an image or an existing config): the build option
			// decides for this VM, true or false, but only a Linux guest (not Windows, which also reports .linux) can have it.
			config.seamless = options.seamless && config.os == .linux && config.isWindowsGuest == false && config.isDirectBoot == false

			try config.save()

			if virtualizedOS == .linux && config.useCloudInit {
				let cloudInit = try CloudInit(
					plateform: SupportedPlatform(rawValue: options.image),
					userName: options.user,
					password: password,
					mainGroup: mainGroup,
					otherGroups: options.otherGroup,
					clearPassword: options.clearPassword,
					sshAuthorizedKeyPath: options.sshAuthorizedKey,
					vendorDataPath: options.vendorData,
					userDataPath: options.userData,
					networkConfigPath: options.networkConfig,
					netIfnames: netIfnames,
					runMode: runMode)

				try cloudInit.createDefaultCloudInit(config: config, name: vmName, cdromURL: URL(fileURLWithPath: cloudInitIso, relativeTo: location.configURL))
				// What the seed carries (agent password, service flags) is recorded by writing it
				try config.save()
			}

			#if arch(arm64)
				if imageSource == .ipsw {
					let installer = try IPSWInstaller(location: location, config: config, wizardID: id, runMode: runMode, queue: queue)

					try location.writeProvisionning()

					let vm = try await installer.installIPSW(imageURL, progressHandler: progressHandler)

					func doCancel() {
						if let vm {
							vm.stopServiceForProvisionning()
							vm.stopGrandCentralUpdate()
						}
					}

					defer {
						doCancel()
					}

					do {
						// options.macosVersion is GRPCLib's MacOSVersion (kept separate so GRPCLib doesn't need to
						// depend on CakedLib) — bridge it to CakedLib's own MacOSVersion by raw value.
						let explicitMacOSVersion = options.macosVersion.flatMap { MacOSVersion(rawValue: $0.rawValue) }

						// Record which macOS version this VM is running — using the exact same detection
						// PackerLite itself uses (IPSW filename, falling back to --macos-version) — regardless
						// of whether --autoinstall provisions it right now. `caked packerlite` reads this back
						// later for VMs provisioned after the fact.
						let resolvedMacOSVersion = PackerLiteTemplateResolver.resolveVersion(explicitVersion: explicitMacOSVersion, ipswURL: imageURL)

						config.osName = resolvedMacOSVersion.name?.rawValue
						config.osRelease = resolvedMacOSVersion.version

						try config.save()

						if let vm, autoinstall {
							try await Task.sleep(nanoseconds: 2 * 100_000_000)

							try await vm.restartAfterIPSW()

							// wins, otherwise the resolved macOS version above picks a built-in template. Resolve
							// throws if neither works.
							let content = try PackerLiteTemplateResolver.resolve(explicitPath: options.provisionTemplate, explicitVersion: resolvedMacOSVersion.name, ipswURL: imageURL)

							let template = try await PackerLiteTemplate.load(from: content, variables: options.setupVariables(config, runMode: runMode))

							try await PackerLiteEngine.provision(vm: vm, template: template, runningIP: nil, runMode: runMode, waitIPTimeout: 180) { progress in
								progressHandler(progress.progressValue)
							}

							try await vm.stopVM()
						}
					} catch is CancellationError {
						Logger(self).info("Provisioning cancelled, stopping VM and service...")
					} catch {
						throw error
					}
				}
			#endif
		}
	}

	public static func cloneImage(vmName: String, location: VMLocation, options: BuildOptions, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> BuildOptions {
		var options = options
		var sourceImage = options.imageSource
		let remoteDb = try Home(runMode: runMode).remoteDatabase()
		let remotes = remoteDb.keys.map { $0 }

		func aliasImage(_ image: String) -> String {
			if image.contains(":///") {
				return image.stringAfter(after: ":///")
			} else if image.contains("://") {
				return image.stringAfter(after: "://")
			} else if image.contains(":/") {
				return image.stringAfter(after: ":/")
			} else {
				return image.stringAfter(after: ":")
			}
		}

		// The wizard says the image is an OCI one apart from its name, which then needs no scheme
		if options.imageSource == .oci {
			options.image = ImageSource.ociURL(options.image)
		} else if let reference = ImageSource.dockerReference(options.image) {
			options.image = "ocis://\(reference)"
		}

		guard var imageURL = URL(spaced: options.image) else {
			throw ServiceError(String(localized: "unsupported url: \(options.image)"))
		}

		if sourceImage == nil {
			var scheme: String

			if let s = imageURL.scheme {
				scheme = s

				if s == "http" && imageURL.pathExtension == "iso" {
					scheme = "iso"
				} else if s == "https" && imageURL.pathExtension == "iso" {
					scheme = "isos"
				} else if imageURL.pathExtension == "ipsw" {
					scheme = "ipsw"
				}
			} else {
				scheme = imageURL.pathExtension
			}

			if let imageSource = ImageSource.schemes[scheme] {
				sourceImage = imageSource
				if imageURL.host == nil {
					imageURL = URL(fileURLWithPath: imageURL.path(percentEncoded: false).expandingTildeInPath)
				} else if var components = URLComponents(url: imageURL, resolvingAgainstBaseURL: false) {
					switch scheme {
					case "qcow2", "imgs", "isos", "ipsw", "https", "ocis":
						components.scheme = "https"
					default:
						components.scheme = "http"
					}

					imageURL = components.url!
				}
			} else if remotes.contains(scheme) {
				imageURL = URL(spaced: options.image)!
				sourceImage = .stream
			} else {
				throw ServiceError(String(localized: "unsupported url: \(options.image)"))
			}

			options.imageSource = sourceImage
		} else {
			imageURL = URL(spaced: options.image)!
		}

		let imageIsFile = imageURL.isFileURL || imageURL.host == nil

		// A local installer ISO is only attached to the VM, never read while building: without this
		// check a missing file gives a VM with a blank disk and nothing to boot from.
		if sourceImage == .iso && imageIsFile {
			let isoPath = imageURL.path(percentEncoded: false)
			var isDirectory: ObjCBool = false

			if FileManager.default.fileExists(atPath: isoPath, isDirectory: &isDirectory) == false || isDirectory.boolValue {
				throw ServiceError(String(format: String(localized: "Installer ISO not found: %@"), isoPath))
			}
		}

		if let root = options.root {
			let root = root.expandingTildeInPath

			if FileManager.default.fileExists(atPath: root) == false {
				throw ServiceError(String(localized: "Root disk not found at expected location: \(root)"))
			}

			if sourceImage?.isMacOS ?? false {
				#if arch(arm64)
					if imageIsFile == false {
						options.image = try await CloudImageConverter.downloadIPSW(remoteURL: imageURL, runMode: runMode, progressHandler: progressHandler).absoluteString
					}
				#else
					throw ServiceError(String(localized: "IPSW is only available on arm64 architecture: \(options.image)"))
				#endif
			} else if sourceImage == .iso {
				if imageIsFile == false {
					options.image = try await CloudImageConverter.downloadISO(remoteURL: imageURL, runMode: runMode, progressHandler: progressHandler).absoluteString
				}
			} else {
				throw ServiceError(String(localized: "Using root disk support only ISO and IPSW images installation"))
			}

			return options
		}

		let diskURL = location.diskURL

		if FileManager.default.fileExists(atPath: diskURL.path(percentEncoded: false)) {
			throw ServiceError(String(localized: "VM already exists"))
		}

		if sourceImage == .raw {
			let temporaryDiskURL: URL = try Home(runMode: runMode).temporaryDirectory.appendingPathComponent("tmp-disk-\(UUID().uuidString)")

			if imageIsFile {
				imageURL.resolveSymlinksInPath()
				try FileManager.default.copyItem(at: imageURL, to: temporaryDiskURL)
			} else {
				imageURL = try await CloudImageConverter.downloadRemoteFile(fromURL: imageURL, toURL: temporaryDiskURL, runMode: runMode, progressHandler: progressHandler)
			}

			_ = try FileManager.default.replaceItemAt(diskURL, withItemAt: temporaryDiskURL)
			try? FileManager.default.removeItem(at: temporaryDiskURL)
		} else if sourceImage == .template {
			guard let templateName = imageURL.host else {
				throw ServiceError(String(localized: "Wrong URL for template"))
			}

			let templateLocation = try StorageLocation(runMode: runMode, template: true).find(templateName)

			try templateLocation.copyTo(location)
		} else if sourceImage == .qcow2 {
			if imageIsFile {
				try CloudImageConverter.convertCloudImageToRaw(from: imageURL, to: diskURL, progressHandler: progressHandler)
			} else {
				try await CloudImageConverter.retrieveCloudImageAndConvert(from: imageURL, to: diskURL, runMode: runMode, progressHandler: progressHandler)
			}
		} else if sourceImage == .oci {
			let ociImage = options.image.stringAfter(after: "//")
			let pulled = try await PullHandler.pull(location: location, image: ociImage, insecure: ["http", "oci"].contains(imageURL.scheme), runMode: runMode, container: ContainerBuildOptions(options), progressHandler: progressHandler)

			if pulled.success == false {
				throw ServiceError(pulled.message)
			}
		} else if sourceImage == .iso {
			if imageIsFile == false {
				options.image = try await CloudImageConverter.downloadISO(remoteURL: imageURL, runMode: runMode, progressHandler: progressHandler).absoluteString
			}

		} else if sourceImage?.isMacOS ?? false {
			#if arch(arm64)
				if imageIsFile == false {
					options.image = try await CloudImageConverter.downloadIPSW(remoteURL: imageURL, runMode: runMode, progressHandler: progressHandler).absoluteString
				}
			#else
				throw ServiceError(String(localized: "IPSW is only available on arm64 architecture: \(options.image)"))
			#endif
		} else if sourceImage == .stream {
			let scheme = imageURL.scheme!

			guard let remoteContainerServer = remoteDb.get(scheme) else {
				throw ServiceError(String(localized: "remote stream \(scheme) not found"))
			}

			guard let remoteContainerServerURL: URL = URL(string: remoteContainerServer) else {
				throw ServiceError(String(localized: "malformed url: \(remoteContainerServer)"))
			}

			let aliasImage = aliasImage(options.image)
			let simpleStream = try await SimpleStreamProtocol(baseURL: remoteContainerServerURL, runMode: runMode)
			let image: LinuxContainerImage = try await simpleStream.GetImageAlias(alias: String(aliasImage), runMode: runMode)

			try await image.retrieveSimpleStreamImageAndConvert(to: diskURL, runMode: runMode, progressHandler: progressHandler)
		} else {
			throw ServiceError(String(localized: "unsupported image url: \(options.image)"))
		}

		return options
	}

	static func buildVM(_ id: UUID = UUID(), vmName: String, location: VMLocation, options: BuildOptions, runMode: Utils.RunMode, queue: DispatchQueue?, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> BuildOptions {
		if options.imageId != nil {
			await VMImageCatalog.refreshLatestImages()
		}

		var resolvedOptions = try options.resolveImageId()

		if resolvedOptions.imageSource == .iso {
			if SupportedPlatform(rawValue: resolvedOptions.image) == .windows {
				resolvedOptions.autoinstall = true

				if resolvedOptions.cpu < Self.windowsMinCPU || resolvedOptions.memory < Self.windowsMinMemory || resolvedOptions.diskSize < Self.windowsMinDiskSize {
					// Windows 11's own minimums (4 GiB RAM, 2 CPUs, 64 GB disk). The bundled template bypasses Setup's
					// hardware checks, which only lets the install start — it doesn't make a smaller VM usable.
					Logger("VMBuilder").warn(
						"Windows 11 needs at least \(Self.windowsMinCPU) CPUs, \(Self.windowsMinMemory)MB memory and a \(Self.windowsMinDiskSize)GB disk; \(vmName) is configured with \(resolvedOptions.cpu) CPUs, \(resolvedOptions.memory)MB and \(resolvedOptions.diskSize)GB — pass --cpus/--memory/--disk-size accordingly. Automatically adjusting the VM configuration to meet the minimum requirements."
					)

					resolvedOptions.cpu = max(resolvedOptions.cpu, Self.windowsMinCPU)
					resolvedOptions.memory = max(resolvedOptions.memory, Self.windowsMinMemory)
					resolvedOptions.diskSize = max(resolvedOptions.diskSize, Self.windowsMinDiskSize)
				}
			} else if resolvedOptions.imageSource == .iso, resolvedOptions.cpu == BuildOptions.defaultCPU, resolvedOptions.memory == BuildOptions.defaultMemory {
				// An `--alias`-resolved ISO already had cpu/memory raised to its catalog entry's own
				// minimum above (see `resolveImageId`'s "Also raise cpu/memory..." step) — every entry's
				// minimum is well above the bare defaults, so this only fires for a plain `--image
				// some.iso` build with no `--alias`/`--cpus`/`--memory` override, where there's no catalog
				// minimum to fall back on at all. Most ISO installers need more than 1 CPU/512MB to boot
				// reliably, so this is worth a heads-up rather than a silent under-provisioned build.
				Logger("VMBuilder").warn(
					"Building \(vmName) from an ISO image with the default \(BuildOptions.defaultCPU) CPU / \(BuildOptions.defaultMemory)MB memory — most installers need more to boot reliably; pass --cpus/--memory explicitly, or --alias with a matching catalog id, to size the VM appropriately."
				)

			}
		}

		let options = try await self.cloneImage(vmName: vmName, location: location, options: resolvedOptions, runMode: runMode, progressHandler: progressHandler)

		try await self.build(id: id, vmName: vmName, location: location, options: options, runMode: runMode, queue: queue, progressHandler: progressHandler)

		return options
	}
}
