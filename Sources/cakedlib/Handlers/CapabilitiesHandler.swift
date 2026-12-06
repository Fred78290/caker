import Foundation
import GRPCLib

/// What this caked can do and where its limits are, so a client (cakectl, Caker.app, the iPhone app) can tell the user before a
/// build or a configuration fails: the name lengths depend on the length of the cake home, and a sandboxed (App Store) caked only
/// creates host unix sockets inside its own container.
public struct CapabilitiesHandler {
	/// The maximum length of a virtual machine name, never negative.
	public static func maxVirtualMachineNameLength() -> Int {
		max(0, URL.maxVirtualMachineNameLength)
	}

	/// The maximum length of a network name, never negative.
	public static func maxNetworkNameLength() -> Int {
		max(0, URL.maxNetworkNameLength)
	}

	/// Whether `path`, the host side of a unix socket forward or socket device, can be used by this caked, and why not.
	public static func checkSocketPath(_ path: String, runMode: Utils.RunMode) -> Caked_Reply.CapabilitiesReply.SocketPathCheck {
		let resolved = (path as NSString).expandingTildeInPath

		func verdict(_ reason: String?) -> Caked_Reply.CapabilitiesReply.SocketPathCheck {
			.with {
				$0.path = path
				$0.resolved = resolved
				$0.valid = reason == nil
				$0.reason = reason ?? ""
			}
		}

		if path.isEmpty {
			return verdict(String(localized: "The socket path must be defined"))
		}

		if resolved.hasPrefix("/") == false {
			return verdict(String(localized: "The socket path must be absolute"))
		}

		let length = resolved.utf8.count

		if length > URL.maxSocketPathLength {
			return verdict(String(format: String(localized: "The socket path is %lld bytes long, the limit is %lld"), length, URL.maxSocketPathLength))
		}

		if Utilities.isSandboxedPath(resolved, runMode: runMode) == false {
			let home = (try? Utils.getHome(runMode: runMode).path(percentEncoded: false)) ?? ""

			return verdict(String(format: String(localized: "The socket path must be inside the sandbox folder %@"), home))
		}

		return verdict(nil)
	}

	public static func capabilities(socketPaths: [String], runMode: Utils.RunMode) -> Caked_Reply.CapabilitiesReply {
		let sandboxed = Bundle.isApplicationSandboxed
		let home = (try? Utils.getHome(runMode: runMode).path(percentEncoded: false)) ?? ""
		var isMacOSSupported = false

		#if arch(arm64)
			isMacOSSupported = true
		#endif

		return .with {
			$0.version = CI.version
			$0.architecture = Architecture.current() == .arm64 ? "arm64" : "x86_64"
			$0.sandboxed = sandboxed
			$0.cakeHome = home
			$0.userHome = NSHomeDirectory()
			$0.maxVirtualMachineNameLength = UInt32(Self.maxVirtualMachineNameLength())
			$0.maxNetworkNameLength = UInt32(Self.maxNetworkNameLength())
			$0.maxSocketPathLength = UInt32(URL.maxSocketPathLength)
			$0.socketDirectories = sandboxed && home.isEmpty == false ? [home] : []
			$0.supportsMacOsguests = isMacOSSupported
			$0.supportsWindowsGuests = sandboxed == false
			$0.diskFormats = SupportedDiskFormat.allCases.map(\.rawValue)
			$0.socketPaths = socketPaths.map { Self.checkSocketPath($0, runMode: runMode) }
		}
	}
}
