import CakeAgentLib
import Dispatch
import Foundation
import GRPCLib
import NIOCore
import SwiftUI
import Synchronization
import Virtualization

extension BuildOptions {
	/// Resolves `options.imageId` (set by `--alias <id>`, e.g. `--alias macos12`, or decoded off
	/// the wire for a `cakectl` build — see `BuildOptions.imageId`'s doc comment) into an actual
	/// `options.image` URL/`options.imageSource`, overriding whatever `--image` argument default
	/// was already there. Must run before `options.image`/`options.imageSource` are first used,
	/// i.e. before `cloneImage`. A no-op when `imageId` isn't set.
	public func resolveImageId() throws -> BuildOptions {
		guard let imageId = self.imageId else {
			return self
		}

		guard let resolution = VMImageCatalog.reloadIfChanged().resolveShorthand(imageId) else {
			// Shouldn't normally happen — `--alias`'s ids are meant to come from this same
			// catalog (see `caked aliases`/`cakectl aliases`) — but `imageId` could arrive over
			// gRPC from a newer cakectl than this caked's catalog knows about, or the caller
			// could have typed an id by hand.
			throw ServiceError(String(format: String(localized: "Unknown catalog image id '%@'. Run 'caked aliases' or 'cakectl aliases' to see the known ids, or pass an explicit image URL instead."), imageId))
		}

		var options = self

		options.imageId = nil
		options.image = resolution.url
		options.imageSource = resolution.imageSource

		// Bonus synergy: a macOS id (e.g. "macos12") already matches a MacOSVersion raw value —
		// auto-populate macosVersion from it when the caller didn't already pass --macos-version
		// explicitly, so PackerLite template selection doesn't have to re-derive it from the
		// (now catalog-resolved) IPSW filename.
		if options.macosVersion == nil, let macosVersion = resolution.macosVersion {
			options.macosVersion = macosVersion
		}

		// Also raise cpu/memory to the catalog entry's own minimum — the wizard and web
		// UI already do this when an entry is picked there (see `VMImageEntry
		// .applyMinimumResources` in `Sources/caker/Views/VirtualMachineWizard.swift` and the
		// equivalent logic in `webui/src/pages/CreateInstanceModal.tsx`), this brings `--alias`
		// in line with them; never lowers a value the caller already set higher via
		// `--cpus`/`--memory`.
		options.cpu = max(options.cpu, resolution.minCPU)
		options.memory = max(options.memory, resolution.minMemoryMiB)

		if options.imageSource?.isMacOS ?? false {
			options.diskSize = max(options.diskSize, 40)
		} else if options.image.contains("debian") && self.user == "admin" {
			throw ServiceError(String(localized: "Debian 12+ ISO images no longer allow the default user 'admin'. Please use '--user <username>' to specify a different username."))
		}

		return options
	}

	// The VM's account is already fully determined by --user/--password (see
	// `configuredUser`/`configuredPassword` above) — reuse it here instead of
	// letting the template declare its own, so there's exactly one source of truth.
	public func setupVariables(_ config: VirtualMachineConfiguration, runMode: Utils.RunMode) -> [String: String] {
		var variables = self.provisionVarsDict

		variables["username"] = config.configuredUser
		variables["password"] = config.configuredPassword ?? "admin"

		if variables["hostname"] == nil {
			variables["hostname"] = self.name
		}

		if let keys = try? CloudInit.sshAuthorizedKeys(sshAuthorizedKeyPath: self.sshAuthorizedKey, runMode: runMode) {
			variables["ssh_authorized_key"] = keys.joined(separator: "\n")
		}

		return variables
	}
}

public struct BuildHandler {
	/// A macOS guest is built in its final folder: what an interrupted or failed build leaves there isn't a VM.
	static func removeUnfinishedBuild(_ location: VMLocation, createdHere: Bool) {
		if createdHere && location.inited == false {
			try? FileManager.default.removeItem(at: location.rootURL)
		}
	}

	/// Held by the build writing into a VM's final folder, so that no other one of that name does: nil when one
	/// already is, in this process or another.
	static func lockFinalLocation(_ location: VMLocation, runMode: Utils.RunMode) throws -> FileLock? {
		try tryLock(location.rootURL.lastPathComponent, in: Home(runMode: runMode).temporaryDirectory)
	}

	/// The lock of `name` in `directory`, nil when it is already held, in this process or another.
	static func tryLock(_ name: String, in directory: URL) throws -> FileLock? {
		let lockURL = directory.appendingPathComponent("\(name).lock", isDirectory: false)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		// O_EXCL never replaces an existing file: everyone locks the same one
		let created = open(lockURL.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL, 0o600)

		if created >= 0 {
			close(created)
		}

		let lock = try FileLock(lockURL: lockURL)

		return try lock.trylock() ? lock : nil
	}

	public static func build(options: BuildOptions, runMode: Utils.RunMode, queue: DispatchQueue? = nil, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async -> BuildedReply {
		if options.name.count > URL.maxVirtualMachineNameLength {
			return BuildedReply(name: options.name, builded: false, reason: String(localized: "Virtual machine name \(String(options.name)) is limited to \(URL.maxVirtualMachineNameLength) characters"))
		}

		let handler = progressHandler

		let progressHandler: ProgressObserver.BuildProgressHandler = { progress in
			handler(progress)
		}

		do {
			// `directLocation` below depends on the *resolved* image source, but an `imageId` (`--alias`,
			// compose's `image: alias:<id>`, a gRPC `imageId`) is otherwise only resolved inside
			// `VMBuilder.buildVM`, i.e. after that decision: an `alias:macos15` carrying the Ubuntu
			// placeholder image would be built in a temporary directory and relocated afterwards.
			// Resolving again later is a no-op, `imageId` being cleared here.
			if options.imageId != nil {
				await VMImageCatalog.refreshLatestImages()
			}

			let options = try options.resolveImageId()
			let storageLocation = StorageLocation(runMode: runMode)

			if storageLocation.exists(options.name) {
				return BuildedReply(name: options.name, builded: false, reason: String(localized: "VM already exists"))
			}

			if options.bridgedNetwork {
				guard CakedKeyConfig.bridgedNetwork.string() != nil else {
					return BuildedReply(name: options.name, builded: false, reason: String(localized: "Any bridged network is not configured"))
				}
			}

			let imageSource = options.imageSource ?? .qcow2
			let directLocation = imageSource.isMacOS && Bundle.runInCaker == false
			let location = storageLocation.location(options.name)
			let tempVMLocation = directLocation ? location : try VMLocation.tempDirectory(options.identifier, runMode: runMode)
			let tmpVMDirLock: FileLock?
			var finalLocationLock: FileLock? = nil

			if directLocation {
				guard let lock = try lockFinalLocation(location, runMode: runMode) else {
					return BuildedReply(name: options.name, builded: false, reason: String(format: String(localized: "VM %@ is already being built"), options.name))
				}

				finalLocationLock = lock

				// Another build may have finished since the first check
				if storageLocation.exists(options.name) {
					return BuildedReply(name: options.name, builded: false, reason: String(localized: "VM already exists"))
				}
			}

			// Only then is it this build's to remove
			let createdHere = directLocation && FileManager.default.fileExists(atPath: tempVMLocation.rootURL.path(percentEncoded: false)) == false

			if directLocation {
				try FileManager.default.createDirectory(at: tempVMLocation.rootURL, withIntermediateDirectories: true)
				tmpVMDirLock = nil
			} else {
				tmpVMDirLock = try FileLock(lockURL: tempVMLocation.rootURL)
			}

			try tmpVMDirLock?.lock()

			var cancelled = false

			defer {
				location.removePID()
				if directLocation == false {
					try? FileManager.default.removeItem(at: tempVMLocation.rootURL)
				} else {
					removeUnfinishedBuild(tempVMLocation, createdHere: createdHere)
				}

				// Only now: what was just removed must not have been another build's
				try? finalLocationLock?.unlock()
			}

			try await withTaskCancellationHandler(
				operation: {
					var terminatedSent = false

					do {
						let result = try await VMBuilder.buildVM(options.identifier, vmName: options.name, location: tempVMLocation, options: options, runMode: runMode, queue: queue) { progress in
							if case .terminated(_, _) = progress {
								terminatedSent = true
							}

							progressHandler(progress)
						}

						if directLocation == false {
							try storageLocation.relocate(options.name, from: tempVMLocation)
						}

						if result.autoinstall && result.imageSource == .iso {
							if SupportedPlatform(rawValue: result.image) == .windows {
								// Windows has its own unattended installer (see WindowsInstaller); PackerLite's OCR-driven
								// templates can't drive it, since nothing is shown while Windows' installer runs.
								let config = try location.config()
								let installer = WindowsInstaller(
									location: location, config: config, windowsISO: URL(spaced: result.image)!, username: config.configuredUser, password: config.configuredPassword ?? "admin", productKey: result.provisionVarsDict[WindowsInstallationMedia.productKeyVariable], frameSegmentMiB: result.provisionVarsDict[WindowsInstallationMedia.frameSegmentVariable], audio: result.provisionVarsDict[WindowsInstallationMedia.audioVariable], autologon: result.provisionVarsDict[WindowsInstallationMedia.autologonVariable], whqlOnly: result.provisionVarsDict[WindowsInstallationMedia.whqlOnlyVariable], wizardID: result.identifier, queue: queue, runMode: runMode)

								try await installer.install(progressHandler: progressHandler)
							} else {
								// An explicit --template always wins; otherwise falls back to a built-in template for
								// the distro auto-detected from the ISO filename/URL (see PackerLiteTemplateResolver).
								// Resolves to nil, not an error, for platforms with no PackerLite template — Ubuntu
								// (its own cloud-init/subiquity autoinstall handles this instead) or an unrecognized
								// distro — in which case no provisioning runs unless --template was given.
								let config = try location.config()
								let imageURL = URL(spaced: result.image)!
								let explicitTemplate = (result.provisionTemplate?.isEmpty == false) ? result.provisionTemplate : nil

								if let content = try PackerLiteTemplateResolver.resolveLinuxTemplate(explicitPath: explicitTemplate, imageURL: imageURL, desktop: config.osDesktop) {
									let template = try await PackerLiteTemplate.load(from: content, variables: result.setupVariables(config, runMode: runMode))

									try await Task.sleep(nanoseconds: 2 * 100_000_000)

									try await PackerLiteEngine.internalProvisionning(id: result.identifier, location: location, config: config, template: template, runMode: runMode) { progress in
										let progress = progress.progressValue

										if case .terminated(_, _) = progress {
											terminatedSent = true
										}

										progressHandler(progress)
									}
								} else {
									Logger(self).info("No PackerLite template found for \(imageURL.lastPathComponent), skipping provisioning")
								}
							}
						}

						progressHandler(.terminated(.success(location.rootURL), "Build VM finished successfully"))
					} catch is CancellationError {
						cancelled = true
						progressHandler(.terminated(.failure(CancellationError()), "Build VM cancelled"))
					} catch {
						let nsError = error as NSError

						if nsError.domain == VZErrorDomain && nsError.code == VZError.operationCancelled.rawValue {
							cancelled = true
							progressHandler(.terminated(.failure(CancellationError()), "Build VM cancelled"))
						} else {
							if terminatedSent == false {
								progressHandler(.terminated(.failure(error), "Build VM failed"))
							}

							throw error
						}
					}
				},
				onCancel: {
					cancelled = true
				})

			return BuildedReply(name: options.name, builded: cancelled == false, reason: cancelled ? String(localized: "Cancelled") : String(localized: "VM created"))
		} catch {
			return BuildedReply(name: options.name, builded: false, reason: error.reason)
		}
	}
}
