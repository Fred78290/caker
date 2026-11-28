import Dispatch
import Foundation
import GRPCLib
import NIOCore
import Virtualization

public struct ConfigureHandler {
	public static func configure(name: String, options: ConfigureOptions, runMode: Utils.RunMode) -> ConfiguredReply {
		do {
			let location = try StorageLocation(runMode: runMode).find(name)
			let config = try location.config()

			if let user = options.user {
				config.configuredUser = user
			}

			if let password = options.password {
				config.configuredPassword = password
			}

			if let cpu = options.cpu {
				config.cpuCount = cpu
			}

			if let memory = options.memory {
				config.memorySize = memory * MoB
			}

			if options.randomMAC {
				config.macAddress = VZMACAddress.randomLocallyAdministered().string
			} else if let macAddress = options.macAddress {
				guard let address = VZMACAddress(string: macAddress) else {
					throw ServiceError(String(format: String(localized: "Invalid MAC address: %@"), macAddress))
				}

				config.macAddress = address.string
			}

			if let displayRefit = options.displayRefit {
				config.displayRefit = displayRefit
			}

			if let seamless = options.seamless {
				config.seamless = seamless
			}

			if let autostart = options.autostart {
				config.autostart = autostart
			}

			if let nested = options.nested {
				config.nested = nested
			}

			if let mounts = options.mounts {
				config.mounts = mounts
			}

			if let networks = options.networks {
				config.networks = networks
			}

			if let sockets = options.sockets {
				config.sockets = sockets
			}

			if let consoleURL = options.consoleURL {
				config.console = consoleURL.description
			}

			if let forwardedPort = options.forwardedPort {
				config.forwardedPorts = forwardedPort
			}

			if let attachedDisks = options.attachedDisks {
				config.attachedDisks = attachedDisks
			}

			if let dynamicPortForwarding = options.dynamicPortForwarding {
				config.dynamicPortForwarding = dynamicPortForwarding
			}

			if let suspendable = options.suspendable, config.os == .darwin {
				config.suspendable = suspendable
			}

			try config.save()

			if let diskSize = options.diskSize, config.rootDisk == nil {
				config.diskSize = diskSize * GiB

				if case .running = location.status {
					throw ServiceError(String(localized: "VM is running, please stop it before resizing the disk"))
				}

				if Bundle.isApplicationSandboxed && Bundle.mustUseUnixTask == false && config.diskFormat == .asif {
					throw ServiceError(String(localized: "Resize disk is not available in sandboxed mode with command line interface, use the Caker application instead or `diskutil image resize --size=\(diskSize)G \"\(location.diskURL.path(percentEncoded: false))\"`"))
				}

				if config.os == .linux {
					try location.resizeDisk(diskSize, format: config.diskFormat)
				} else {
					try location.expandDisk(diskSize, format: config.diskFormat)
				}
			}

			return ConfiguredReply(name: name, configured: true, reason: String(localized: "VM reconfigured"))
		} catch {
			return ConfiguredReply(name: name, configured: false, reason: error.reason)
		}
	}
}
