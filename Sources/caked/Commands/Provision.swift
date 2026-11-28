import AppKit
import ArgumentParser
import CakeAgentLib
import CakedLib
import Combine
import Foundation
import GRPCLib
import NIO
import Semaphore

/// Drives an already-installed macOS VM's Setup Assistant unattended via PackerLite — the same
/// engine `caked build`/`create` run automatically for `.ipsw` sources with `--autoinstall`, exposed
/// here as a standalone step for VMs that skipped it at build time (or need it re-run). Run directly
/// against `caked` on the host where the VM lives.
struct Provision: AsyncParsableCommand {
	static let configuration = ProvisionOptions.configuration

	@OptionGroup(title: String(localized: "Global options"))
	var common: CommonOptions

	@OptionGroup(title: String(localized: "Provisioning options"))
	var provision: ProvisionOptions

	@OptionGroup
	var replyPipe: ReplyPipeOptions

	/// Set by the service: the request's variables (a JSON array of `key=value`), in a private file rather than on the
	/// command line, which is logged and visible to every local user.
	@Option(name: .customLong("vars-file"), help: ArgumentHelp(visibility: .private))
	var varsFile: String? = nil

	/// `--var` and the variables of `--vars-file`.
	func variables() throws -> [String] {
		guard let varsFile = self.varsFile else {
			return self.provision.vars
		}

		return self.provision.vars + (try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: varsFile))))
	}

	var locations: (StorageLocation, VMLocation) {
		let path = self.provision.name

		if StorageLocation(runMode: self.common.runMode).exists(path) {
			let storageLocation = StorageLocation(runMode: self.common.runMode)
			let vm = try! storageLocation.find(path)

			return (storageLocation, vm)
		} else {
			let u: URL = URL(fileURLWithPath: path)
			let parent = u.deletingLastPathComponent()
			let storage = parent.deletingLastPathComponent()
			let storageLocation = StorageLocation(runMode: self.common.runMode, name: storage.lastPathComponent)
			let vm = VMLocation(rootURL: parent, template: storageLocation.template)

			return (storageLocation, vm)
		}
	}

	mutating func validate() throws {
		Logger.setLevel(self.common.logLevel)

		// Run by the service: its request has the variables, and `run` makes these checks and reports a failure to its client
		guard self.replyPipe.replyFD == nil else {
			return
		}

		let (_, location) = self.locations

		if location.inited == false {
			throw ValidationError(String(localized: "VM at \(self.provision.name) does not exist"))
		}

		if case .running = location.status {
			throw ValidationError(String(localized: "VM at \(self.provision.name) is running — stop it first"))
		}

		let config = try location.config()

		if config.os != .darwin {
			if let template = self.provision.template {
				if FileManager.default.fileExists(atPath: template.expandingTildeInPath) == false {
					throw ValidationError(String(localized: "Provisioning template file does not exist: \(template)"))
				}
			} else if PackerLiteTemplateResolver.hasBuiltInLinuxTemplate(for: config.configuredPlatform) == false {
				throw ValidationError(String(localized: "No built-in provisioning template for \(config.configuredPlatform.rawValue) — provide one with --template"))
			}
		}

		try self.provision.mergeProvisionVars(provisionVars: ProvisionVariablesStore.load())

		if config.provisioned {
			throw ValidationError(String(localized: "VM at \(self.provision.name) is already provisioned — Setup Assistant only runs on first boot, so running PackerLite again would just hang"))
		}
	}

	@MainActor
	func run() async throws {
		let writer = self.replyPipe.writer()
		let pending = PendingCancellation()

		// Ctrl-C (the service's SIGINT when it runs this command) cancels the provisioning, which then stops the VM.
		// Installed before the VM starts: a cancel that arrives meanwhile is applied as soon as it can be.
		Root.cancelOnInterrupt {
			pending.cancel()
		}

		do {
			try await self.startProvisioning(writer: writer, pending: pending)
		} catch {
			let cancelled = error is CancellationError

			// Run by the service: the failure goes to its client, as the provisioning's own final reply would
			writer?.send(ProvisionStreamEncoder.failure(name: self.provision.name, reason: cancelled ? TemporaryVMCancellation.cancelledReason : error.reason))

			if cancelled {
				throw ArgumentParser.ExitCode(130)
			}

			throw error
		}
	}

	@MainActor
	private func startProvisioning(writer: ReplyPipeWriter?, pending: PendingCancellation) async throws {
		// Run by the service, the argument is a VM name, as in its request: looking it up reports a missing VM plainly
		let (storageLocation, location) = try writer == nil ? self.locations : (StorageLocation(runMode: self.common.runMode), StorageLocation(runMode: self.common.runMode).find(self.provision.name))
		let logger = Logger(self)
		let config = try location.config()
		var templatePath: URL? = nil
		// Run by the service, the VM gets the RPC's display (a VNC server only with --foreground) and never a window
		let showWindow = self.provision.foreground && writer == nil
		let display: VMRunHandler.DisplayMode = writer == nil ? (self.provision.foreground ? .all : .vnc) : (self.provision.foreground ? .vnc : .none)

		if location.status.isRunning {
			throw ServiceError(String(localized: "The VM is already running"))
		}

		guard config.source.supportProvisionning else {
			throw ServiceError(String(localized: "Provisioning is only supported for macOS VMs or Linux VMs from iso"))
		}

		guard config.provisioned == false else {
			throw ServiceError(String(localized: "The VM is already provisioned"))
		}

		if let template = self.provision.template {
			templatePath = URL(fileURLWithPath: template.expandingTildeInPath)
		}

		// Load earlier to avoid starting the VM if the template is invalid
		let template = try CakedLib.ProvisionHandler.loadTemplate(
			location, template: templatePath?.path(percentEncoded: false),
			macosVersion: self.provision.macosVersion, variables: try self.variables(), runMode: self.common.runMode)

		let promise = Utilities.group.next().makePromise(of: Void.self)
		let semaphore = AsyncSemaphore(value: 0)
		let encoder = ProvisionStreamEncoder()

		defer {
			location.removePID()
		}

		if pending.isCancelled {
			throw CancellationError()
		}

		do {
			FileManager.default.createFile(atPath: location.provisionningURL.path(percentEncoded: false), contents: nil)

			let (handler, vm, cancellation) = try await CakedLib.ProvisionHandler.provision(
				location: location,
				storageLocation: storageLocation,
				display: display,
				template: template,
				runMode: self.common.runMode,
				queue: ProvisionHandler.provisionQueue,
				promise: promise
			) { progress in
				if let writer {
					if let reply = encoder.reply(for: progress) {
						writer.send(reply)
					}

					return
				}

				switch progress.progressValue {
				case .progress:
					// Silent
					break
				default:
					ProgressObserver.progressHandler(progress.progressValue)
				}
			}

			// A Ctrl-C that arrived while the VM was starting is applied now
			pending.set(cancellation)

			promise.futureResult.whenComplete { result in
				if case .failure(let error) = result, error as? CancellationError == nil {
					logger.error("Provisioning failed: \(error.localizedDescription)")
				}

				location.removePID()

				DispatchQueue.main.async {
					if showWindow {
						NSApplication.shared.terminate(self)
					} else {
						semaphore.signal()
					}
				}
			}

			if showWindow {
				MainApp.runUI(vm, params: handler, cancellation: cancellation)
			} else {
				await semaphore.wait()
			}
		} catch {
			promise.fail(error)
			throw error
		}
	}
}

/// The provisioning's cancellation, known once it has started: a cancel requested before that is kept and applied then.
private final class PendingCancellation: @unchecked Sendable {
	private let lock = NSLock()
	private var cancelled = false
	private var target: Cancellable? = nil

	var isCancelled: Bool {
		self.lock.withLock { self.cancelled }
	}

	func cancel() {
		let target: Cancellable? = self.lock.withLock {
			self.cancelled = true

			return self.target
		}

		target?.cancel()
	}

	func set(_ target: Cancellable) {
		let cancelNow = self.lock.withLock {
			self.target = target

			return self.cancelled
		}

		if cancelNow {
			target.cancel()
		}
	}
}
