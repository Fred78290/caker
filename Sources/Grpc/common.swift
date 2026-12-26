import ArgumentParser
import CakeAgentLib
import Combine
import CryptoKit
import Dynamic
import Foundation
import NIOPortForwarding
import ObjectiveC
import Security
import System
import Virtualization

public let defaultUbuntuImage = "https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img"

public let KiB: UInt64 = 1000
public let MiB: UInt64 = KiB * KiB
public let GiB: UInt64 = MiB * KiB

public let KoB: UInt64 = 1024
public let MoB: UInt64 = KoB * KoB
public let GoB: UInt64 = MoB * KoB

extension UserDefaults {
	// Returns the suite name used for shared UserDefaults between Caker.app and caked.
	// Permit test targets to override the suite name by setting the CAKED_USER_DEFAULT_SUITE_NAME environment variable.
	public static let userDefaultSuiteName: String = {
		guard let suiteName = ProcessInfo.processInfo.environment["CAKED_USER_DEFAULT_SUITE_NAME"] else {
			return "group.\(Utils.cakerSignature)"
		}

		return suiteName
	}()

	public static let shared: UserDefaults = {
		if let shared = UserDefaults(suiteName: UserDefaults.userDefaultSuiteName) {
			return shared
		}

		Logger("UserDefaults").error("Failed to create shared: \(UserDefaults.userDefaultSuiteName)")
		return UserDefaults.standard
	}()
}

extension Bundle {
	public static var runInCaker: Bool = false

	private static var _cacheIsSandboxed: Bool? = nil
	private static var _mustUseUnixTask: Bool? = nil

	public static var fileAccessRestricted: Bool {
		guard isApplicationSandboxed else {
			return false
		}

		return runInCaker == false
	}

	public static var mustUseUnixTask: Bool {
		guard let mustUseUnixTask = _mustUseUnixTask else {
			var mustUseUnixTask = isApplicationSandboxed

			if mustUseUnixTask {
				mustUseUnixTask = runInCaker
			}

			_mustUseUnixTask = mustUseUnixTask

			return mustUseUnixTask
		}

		return mustUseUnixTask
	}

	public static var isApplicationSandboxed: Bool {
		get {
			guard let isSandboxed = _cacheIsSandboxed else {
				_cacheIsSandboxed = Bundle.main.isSandboxed
				
				return _cacheIsSandboxed!
			}
			
			return isSandboxed
		} set {
			_cacheIsSandboxed = newValue
		}
	}

	public var isSandboxed: Bool {
		let defaultFlags: SecCSFlags = .init(rawValue: 0)
		var staticCode: SecStaticCode? = nil

		if SecStaticCodeCreateWithPath(self.bundleURL as CFURL, defaultFlags, &staticCode) == errSecSuccess {
			guard let staticCode else {
				return false
			}

			if SecStaticCodeCheckValidityWithErrors(staticCode, SecCSFlags(rawValue: kSecCSBasicValidateOnly), nil, nil) == errSecSuccess {
				let requirementText = "entitlement[\"com.apple.security.app-sandbox\"] exists" as CFString
				var sandboxRequirement: SecRequirement?
				if SecRequirementCreateWithString(requirementText, defaultFlags, &sandboxRequirement) == errSecSuccess {
					if SecStaticCodeCheckValidityWithErrors(staticCode, defaultFlags, sandboxRequirement, nil) == errSecSuccess {
						return true
					}
				}
			}
		}

		return false
	}
}

extension FileManager {
	public static var realHomeDirectoryForCurrentUser: URL {
		let home: String = getpwuid(getuid()).flatMap { pw in
			pw.pointee.pw_dir.map { String(cString: $0) }
		} ?? NSHomeDirectory()

		return URL(fileURLWithPath: home, isDirectory: true)
	}
}

public struct Utils {
	public static let cakerSignature = "com.aldunelabs.caker"
	private static var homeDirectories: [Bool: URL] = [:]
	// Services answer calls in parallel: two threads writing the dictionary at once crash the process.
	private static let homeDirectoriesLock = NSLock()

	public enum RunMode: Sendable, Codable {
		case system
		case user
		case app

		public var isSystem: Bool {
			return self == .system
		}

		public var isUser: Bool {
			return self != .system
		}

		public static var current: RunMode = .app
	}

	public static func isNestedVirtualizationSupported() -> Bool {
		if #available(macOS 15, *) {
			return VZGenericPlatformConfiguration.isNestedVirtualizationSupported
		}

		return false
	}

	/// Discards the cached home directory so a subsequent `getHome` call re-resolves it.
	/// Must be called after relocating the cake home directory to a new path.
	public static func resetHomeCache() {
		homeDirectoriesLock.withLock {
			homeDirectories.removeAll()
		}
	}

	public static func getHome(runMode: RunMode, createItIfNotExists: Bool = true) throws -> URL {
		homeDirectoriesLock.lock()
		defer { homeDirectoriesLock.unlock() }

		guard let cakeHomeDir = homeDirectories[runMode.isSystem] else {
			var cakeHomeDir: URL

			if let customHome = ProcessInfo.processInfo.environment["CAKE_HOME"] {
				cakeHomeDir = URL(fileURLWithPath: customHome, isDirectory: true)
			} else if Bundle.isApplicationSandboxed == false, let relocatedHome = CakedKeyConfig.cakeHome.string(), relocatedHome.isEmpty == false {
				// Non-App Store builds only: the App Store build is sandboxed and must always use
				// its App Group container, which cannot be relocated.
				cakeHomeDir = URL(fileURLWithPath: relocatedHome, isDirectory: true)
			} else if Bundle.isApplicationSandboxed {
				if runMode.isSystem {
					cakeHomeDir = URL(fileURLWithPath: "/var/root/Library/Group Containers/group.\(cakerSignature)")
				} else {
					cakeHomeDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.\(cakerSignature)")!
				}
			} else if runMode.isSystem || geteuid() == 0 {
				let paths = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .systemDomainMask, true)
				var applicationSupportDirectory = URL(fileURLWithPath: paths.first!, isDirectory: true)

				applicationSupportDirectory = URL(
					fileURLWithPath: cakerSignature,
					isDirectory: true,
					relativeTo: applicationSupportDirectory)
				cakeHomeDir = applicationSupportDirectory
			} else {
				cakeHomeDir = FileManager.default
					.homeDirectoryForCurrentUser
					.appendingPathComponent(".cake", isDirectory: true)
			}

			if createItIfNotExists && FileManager.default.fileExists(atPath: cakeHomeDir.path(percentEncoded: false)) == false {
				try FileManager.default.createDirectory(at: cakeHomeDir, withIntermediateDirectories: true)
			}

			// Always a directory URL: resolvingSymlinksInPath keeps a trailing slash or not depending on whether the directory
			// existed when the URL was made, so the same home printed differently before and after it was created.
			cakeHomeDir = URL(fileURLWithPath: cakeHomeDir.resolvingSymlinksInPath().path(percentEncoded: false), isDirectory: true)

			homeDirectories[runMode.isSystem] = cakeHomeDir.absoluteURL

			return cakeHomeDir
		}

		return cakeHomeDir
	}

	public static func getDefaultServerAddress(runMode: RunMode) throws -> String {
		if let cakeListenAddress = ProcessInfo.processInfo.environment["CAKE_LISTEN_ADDRESS"] {
			return cakeListenAddress
		} else {
			return try Utils.getHome(runMode: runMode).socketPath(name: "caked").absoluteString
		}
	}

	public static func getOutputLog(runMode: RunMode) -> String {
		if runMode.isSystem {
			// Prefer the canonical system logs directory
			let varLog = URL(fileURLWithPath: "/var/log", isDirectory: true)
			let varLogFile = varLog.appendingPathComponent("caked.log")
			// Attempt to ensure directory exists (it should), and that we can write there. If not, fall back to /Library/Logs.
			if FileManager.default.isWritableFile(atPath: varLog.path(percentEncoded: false)) || geteuid() == 0 {
				return varLogFile.path(percentEncoded: false)
			}

			let libraryLogs = URL(fileURLWithPath: "/Library/Logs", isDirectory: true)
			// Try to create /Library/Logs if missing (usually exists) and return fallback
			try? FileManager.default.createDirectory(at: libraryLogs, withIntermediateDirectories: true)
			return libraryLogs.appendingPathComponent("caked.log").path(percentEncoded: false)
		}

		let logsDir: URL
		if let userLibrary = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
			logsDir = userLibrary.appendingPathComponent("Logs", isDirectory: true)
			// Ensure Logs directory exists (it normally does, but be safe for sandbox or custom homes)
			try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
			return logsDir.appendingPathComponent("caked.log").path(percentEncoded: false)
		} else {
			// Fallback to home directory if Library could not be resolved
			let home = FileManager.default.homeDirectoryForCurrentUser
			let fallback = home.appendingPathComponent("Library/Logs", isDirectory: true)
			try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
			return fallback.appendingPathComponent("caked.log").path(percentEncoded: false)
		}
	}

	public static func saveToTempFile(_ data: Data) throws -> String {
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent(UUID().uuidString)
			.appendingPathExtension("txt")

		try data.write(to: url)

		return url.absoluteURL.path(percentEncoded: false)
	}

}

public enum CreatedNetworkMode: uint64, CaseIterable, ExpressibleByArgument, Codable, Sendable {
	public var defaultValueDescription: String { "shared" }

	public static let allValueStrings: [String] = CreatedNetworkMode.allCases.map { "\($0)" }

	case shared = 0
	case host = 1

	public init?(argument: String) {
		switch argument {
		case "host":
			self = .host
		case "shared":
			self = .shared
		default:
			return nil
		}
	}

	public var stringValue: String {
		switch self {
		case .host:
			return "host"
		case .shared:
			return "shared"
		}
	}
}

public struct ClientCertificatesLocation: Codable {
	public let caCertURL: URL
	public let clientKeyURL: URL
	public let clientCertURL: URL

	public init(certHome: URL) {
		self.caCertURL = URL(fileURLWithPath: "ca.pem", relativeTo: certHome).absoluteURL
		self.clientKeyURL = URL(fileURLWithPath: "client.key", relativeTo: certHome).absoluteURL
		self.clientCertURL = URL(fileURLWithPath: "client.pem", relativeTo: certHome).absoluteURL
	}

	public static func getCertificats(runMode: Utils.RunMode) throws -> ClientCertificatesLocation {
		return ClientCertificatesLocation(certHome: URL(fileURLWithPath: "certs", isDirectory: true, relativeTo: try Utils.getHome(runMode: runMode)))
	}

	public func exists() -> Bool {
		return FileManager.default.fileExists(atPath: self.clientKeyURL.path(percentEncoded: false)) && FileManager.default.fileExists(atPath: self.clientCertURL.path(percentEncoded: false))
	}
}

/// A `<name>.cakercert` (certificate, private key and CA in one PEM file) split into the three files the TLS configuration reads.
/// They live in a private temporary directory (0700, files 0600) that is removed when the process exits.
public struct CombinedCredentialFiles {
	public let caCert: String
	public let tlsCert: String
	public let tlsKey: String

	public init(contentsOf path: String) throws {
		let expanded = NSString(string: path).expandingTildeInPath
		let text: String

		do {
			text = try String(contentsOfFile: expanded, encoding: .utf8)
		} catch {
			throw ValidationError(String(format: String(localized: "Can't read %@: %@"), path, error.localizedDescription))
		}

		let credentials: ClientCredentials

		do {
			credentials = try ClientCredentials.classify([text])
		} catch {
			throw ValidationError(String(format: String(localized: "%@ is not a client certificate file: %@"), path, error.localizedDescription))
		}

		guard let ca = credentials.caCertificatePEM, let certificate = credentials.clientCertificatePEM, let key = credentials.clientKeyPEM else {
			throw ValidationError(String(format: String(localized: "%@ must hold the CA, the client certificate and its private key"), path))
		}

		let directory = FileManager.default.temporaryDirectory.appending(path: "cakercert-\(UUID().uuidString)", directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

		func write(_ name: String, _ content: String) throws -> String {
			let url = directory.appending(path: name, directoryHint: .notDirectory)

			try Data((content.hasSuffix("\n") ? content : content + "\n").utf8).write(to: url, options: .atomic)
			try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))

			return url.path(percentEncoded: false)
		}

		self.caCert = try write("ca.pem", ca)
		self.tlsCert = try write("client.pem", certificate)
		self.tlsKey = try write("client.key", key)

		Self.cleanup.register(directory)
	}

	private final class Cleanup: @unchecked Sendable {
		private let lock = NSLock()
		private var directories: [URL] = []
		private var installed = false

		func register(_ directory: URL) {
			self.lock.lock()
			defer { self.lock.unlock() }

			self.directories.append(directory)

			if self.installed == false {
				self.installed = true
				atexit { CombinedCredentialFiles.cleanup.removeAll() }
			}
		}

		func removeAll() {
			self.lock.lock()
			defer { self.lock.unlock() }

			for directory in self.directories {
				try? FileManager.default.removeItem(at: directory)
			}

			self.directories.removeAll()
		}
	}

	private static let cleanup = Cleanup()
}

extension Data {
	public func toHexString() -> String {
		return self.map { String(format: "%02X ", $0) }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
	}

	public var sha256str: String {
		return SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
	}
}

extension String {
	public static let fingerprint64 = try! NSRegularExpression(pattern: "^[0-9a-fA-F]{64}$")
	public static let fingerprint12 = try! NSRegularExpression(pattern: "^[0-9a-fA-F]{12}$")
	public static let grpcSeparator: String = "|"

	public func isFingerPrint() -> Bool {
		if Self.fingerprint64.firstMatch(in: self, options: [], range: NSRange(location: 0, length: self.count)) != nil {
			return true
		}

		if Self.fingerprint12.firstMatch(in: self, options: [], range: NSRange(location: 0, length: self.count)) != nil {
			return true
		}

		return false
	}

	public var deletingPathExtension: String {
		return (self as NSString).deletingPathExtension
	}

	public var expandingTildeInPath: String {
		guard self.hasPrefix("~") else {
			return self
		}

		let currentHome = FileManager.realHomeDirectoryForCurrentUser.path(percentEncoded: false)

		// "~" or "~/..."
		if self == "~" {
			return currentHome
		}

		if self.hasPrefix("~/") {
			return currentHome + String(self.dropFirst(2))
		}

		// "~user" or "~user/..."
		let afterTilde = self.index(after: self.startIndex)
		let slashIndex = self[afterTilde...].firstIndex(of: "/")
		let userEnd = slashIndex ?? self.endIndex
		let user = String(self[afterTilde..<userEnd])
		let rest = slashIndex.map { String(self[$0...]) } ?? ""

		guard let pw = getpwnam(user), let dir = pw.pointee.pw_dir else {
			return self
		}

		return String(cString: dir) + rest
	}

	public init(errno: Errno) {
		self = String(cString: strerror(errno.rawValue))
	}

	public init(errno: Int32) {
		self = String(cString: strerror(errno))
	}

	public func stringBeforeLast(before: Character) -> String {
		if let r = self.lastIndex(of: before) {
			return String(self[self.startIndex..<r])
		} else {
			return self
		}
	}

	public func stringAfterLast(after: Character) -> String {
		if let r = self.lastIndex(of: after) {
			guard let start = self.index(r, offsetBy: 1, limitedBy: self.endIndex) else {
				return String.empty
			}
			return String(self[start..<self.endIndex])
		} else {
			return self
		}
	}

	public func stringBefore(before: String) -> String {
		if let r = self.range(of: before) {
			return String(self[self.startIndex..<r.lowerBound])
		} else {
			return self
		}
	}

	public func stringAfter(after: String) -> String {
		if let r = self.range(of: after) {
			return String(self[r.upperBound..<self.endIndex])
		} else {
			return self
		}
	}

	public func substring(_ bounds: PartialRangeUpTo<Int>) -> String {
		guard let endIndex = self.index(self.startIndex, offsetBy: bounds.upperBound, limitedBy: self.endIndex) else {
			return self
		}

		return String(self[self.startIndex..<endIndex])
	}

	public func substring(_ bounds: Range<Int>) -> String {
		guard let startIndex = self.index(self.startIndex, offsetBy: bounds.lowerBound, limitedBy: self.endIndex) else {
			return String.empty
		}

		guard let endIndex = self.index(self.startIndex, offsetBy: bounds.upperBound, limitedBy: self.endIndex) else {
			return self
		}

		return String(self[startIndex..<endIndex])
	}

	public func base64DecodedString() -> String {
		guard let data = Data(base64Encoded: self) else {
			return String.empty
		}

		return String(data: data, encoding: .utf8) ?? String.empty
	}

	public func base64EncodedString() -> String {
		self.data(using: .utf8)?.base64EncodedString() ?? String.empty
	}

	public func encrypt(key: String) throws -> String {
		let symmetricKey = SymmetricKey(data: Data(key.utf8))
		let cypher = try AES.GCM.seal(self.data(using: .utf8)!, using: symmetricKey)

		guard let combined = cypher.combined else {
			throw NSError(domain: NSOSStatusErrorDomain, code: Int(Errno.invalidArgument.rawValue), userInfo: ["description": "encryption failed"])
		}

		return "[[ENCRYPTED]:\(combined.base64EncodedString())]"
	}

	public func decrypt(key: String) throws -> String {
		if self.starts(with: "[[ENCRYPTED]:") && self.last == "]" {
			let symmetricKey = SymmetricKey(data: Data(key.utf8))
			let crypted = self.substring(13..<self.count - 1)
			let sealedBox = try AES.GCM.SealedBox(combined: Data(base64Encoded: crypted)!)

			guard let decrypted = String(data: try AES.GCM.open(sealedBox, using: symmetricKey), encoding: .utf8) else {
				throw NSError(domain: NSOSStatusErrorDomain, code: Int(Errno.invalidArgument.rawValue), userInfo: ["description": "decryption failed"])
			}

			return decrypted
		}

		return self
	}

	public static var empty = ""
}

extension URL {
	public static let maxSocketPathLength = 103

	public static let maxNetworkNameLength = {
		guard let home = try? Utils.getHome(runMode: Utils.RunMode.current) else {
			fatalError("Failed to get current home")
		}

		return URL.maxSocketPathLength - home.path(percentEncoded: false).count - "net".count - 4
	}()

	/// A VM's folder is `<name>.cakedvm`, and a file name stops at 255 bytes. Sockets don't limit it: when a path in the folder
	/// is too long for one, the VM's short name stands for it (see `socketPath(name:shortenedName:)`).
	public static let maxVirtualMachineNameLength = 255 - ".cakedvm".utf8.count

	/// A VM's name is its guest's host name, which has a limit of its own.
	public static let maxHostNameLength = 63

	public static func hostName(for vmName: String) -> String {
		guard vmName.count > maxHostNameLength else {
			return vmName
		}

		return String(vmName.prefix(maxHostNameLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
	}

	public init?(spaced: String) {
		self.init(string: spaced.replacingOccurrences(of: " ", with: "%20"))
	}

	public var hiddenPasswordURL: URL {
		guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
			return self
		}

		if let user = components.user, user.isEmpty == false {
			components.user = "****"
		}

		if let password = components.password, password.isEmpty == false {
			components.password = "****"
		}

		return components.url ?? self
	}

	/// The socket `name` of this folder. A unix socket's path is limited: past it, the socket goes elsewhere, under
	/// `shortenedName`, or under the folder's name when there is none. `shortenedName` is only asked for then.
	public func socketPath(name: String, shortenedName: @autoclosure () -> String? = nil) -> URL {
		let socketPath = self.appendingPathComponent(name, isDirectory: false).absoluteURL

		guard socketPath.path(percentEncoded: false).utf8.count > Self.maxSocketPathLength else {
			return URL(spaced: "unix://\(socketPath.path(percentEncoded: false))")!
		}

		let shortName = shortenedName() ?? self.lastPathComponent.deletingPathExtension

		if Bundle.isApplicationSandboxed {
			guard let home = try? Utils.getHome(runMode: Utils.RunMode.current) else {
				fatalError("Something goes wrong with your home directory")
			}

			let tempPath = home.appendingPathComponent(shortName, isDirectory: false).appendingPathExtension(name)
			Logger(self).debug("Socket path \(socketPath.path(percentEncoded: false)) is too long, using \(tempPath.path(percentEncoded: false))")
			return tempPath
		} else {
			return URL(spaced: "unix://\(NSTemporaryDirectory())\(shortName).\(name)")!
		}
	}

	public func fileSize() throws -> UInt64 {
		guard self.isFileURL else {
			throw NSError(domain: NSOSStatusErrorDomain, code: Int(Errno.badAddress.rawValue), userInfo: ["description": "not a file url"])
		}
		let attrs = try FileManager.default.attributesOfItem(atPath: self.absoluteURL.path(percentEncoded: false))

		return (attrs[.size] as? NSNumber)?.uint64Value ?? 0
	}

	public func fileReference() -> String? {
		guard self.isFileURL else {
			return nil
		}

		let url: NSURL = NSURL(fileURLWithPath: self.absoluteURL.path(percentEncoded: false))
		let dyn = Dynamic(url, memberName: "fileReferenceURL")

		return dyn.asString
	}

	public func stringContent() throws -> String {
		return try String(contentsOf: self, encoding: .utf8)
	}
}

extension FileWrapper {
	public var contentsURL: NSURL? {
		guard let field = class_getInstanceVariable(FileWrapper.self, "_contentsURL") else {
			return nil
		}

		guard let value = object_getIvar(self, field) as? NSURL else {
			return nil
		}

		return value
	}
}

extension FileManager {
	// Applique récursivement les attributs à tous les fichiers et dossiers d'un chemin
	public func setAttributesRecursively(_ attributes: [FileAttributeKey: Any], atPath path: String) throws {
		var isDir: ObjCBool = false

		if self.fileExists(atPath: path, isDirectory: &isDir) {
			try self.setAttributes(attributes, ofItemAtPath: path)

			if isDir.boolValue {
				let contents = try self.contentsOfDirectory(atPath: path)

				for item in contents {
					let fullPath = (path as NSString).appendingPathComponent(item)

					try self.setAttributesRecursively(attributes, atPath: fullPath)
				}
			}
		}
	}
}

extension NSView {
	public func screenCoordinates() -> CGRect {
		return self.window!.convertToScreen(self.convert(self.bounds, to: nil))
	}

	public func imageRepresentationSync(in bounds: NSRect) -> NSBitmapImageRep? {
		if let imageRepresentation = bitmapImageRepForCachingDisplay(in: bounds) {
			cacheDisplay(in: bounds, to: imageRepresentation)

			return imageRepresentation
		}

		return nil
	}

	@MainActor
	public func imageRepresentation(in bounds: NSRect) -> NSBitmapImageRep? {
		return imageRepresentationSync(in: bounds)
	}

	@objc open func image(in bounds: NSRect) -> NSImage? {
		if let imageRepresentation = imageRepresentation(in: bounds), let cgImage = imageRepresentation.cgImage {
			return NSImage(cgImage: cgImage, size: .init(width: cgImage.width, height: cgImage.height))
		}

		return nil
	}

	@objc open func image() -> NSImage? {
		self.image(in: self.bounds)
	}
}

extension NSWindow {
	public func resizeContentView(to size: CGSize, animated: Bool) {
		let titleBarHeight: CGFloat = self.frame.height - self.contentLayoutRect.height
		var frame = self.frame

		frame = self.frameRect(forContentRect: NSMakeRect(frame.origin.x, frame.origin.y, size.width, size.height + titleBarHeight))
		frame.origin.y += self.frame.size.height
		frame.origin.y -= frame.size.height

		self.setFrame(frame, display: true, animate: animated)
	}
}

extension NSImage {
	public var pngData: Data? {
		guard let cgref = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
			return nil
		}

		let newrep = NSBitmapImageRep(cgImage: cgref)
		newrep.size = self.size
		return newrep.representation(using: .png, properties: [:])
	}

	public var cgImage: CGImage? {
		return self.cgImage(forProposedRect: nil, context: nil, hints: nil)
	}

	public func blurred(radius: CGFloat = 10.0) -> NSImage? {
		guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
			return nil
		}

		let ciImage = CIImage(cgImage: cgImage)
		let filter = CIFilter(name: "CIGaussianBlur")

		filter?.setValue(ciImage, forKey: kCIInputImageKey)
		filter?.setValue(radius, forKey: kCIInputRadiusKey)

		guard let outputImage = filter?.outputImage else {
			return nil
		}

		let ciContext = CIContext()
		let rect = CGRect(origin: .zero, size: self.size)

		guard let cgBlurred = ciContext.createCGImage(outputImage, from: rect) else {
			return nil
		}

		let blurredImage = NSImage(size: self.size)

		blurredImage.lockFocus()

		NSGraphicsContext.current?.cgContext.draw(cgBlurred, in: rect)

		blurredImage.unlockFocus()

		return blurredImage
	}
}

// Wrap the spawned Task into a Cancellable so the signature matches
public struct TaskCancellable<T>: Cancellable where T: Sendable {
	let task: Task<T, Error>

	public init(_ handler: @escaping () async throws -> T) {
		self.task = Task {
			try await handler()
		}
	}

	public func cancel() {
		task.cancel()
	}
}

extension Task {
	/// Executes the given async closure synchronously, waiting for it to finish before returning.
	///
	/// **Warning**: Do not call this from a thread used by Swift Concurrency (e.g. an actor, including global actors like MainActor) if the closure - or anything it calls transitively via `await` - might be bound to that same isolation context.  Doing so may result in deadlock.
	public static func sync(_ code: sending () async throws(Failure) -> Success) throws(Failure) -> Success {  // 1
		let semaphore = DispatchSemaphore(value: 0)

		nonisolated(unsafe) var result: Result<Success, Failure>? = nil  // 2

		withoutActuallyEscaping(code) {  // 3
			nonisolated(unsafe) let sendableCode = $0  // 4

			let coreTask = Task<Void, Never>.detached(priority: .userInitiated) { @Sendable () async -> Void in  // 5
				do {
					result = .success(try await sendableCode())
				} catch {
					result = .failure(error as! Failure)
				}
			}

			Task<Void, Never>.detached(priority: .userInitiated) {  // 6
				await coreTask.value
				semaphore.signal()
			}

			semaphore.wait()
		}

		return try result!.get()  // 7
	}
}

public func withAsyncResult<T>(builder: @escaping () async throws -> T) throws -> T {
	let semaphore = DispatchSemaphore(value: 0)
	let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
	let err = UnsafeMutablePointer<Error?>.allocate(capacity: 1)

	defer {
		pointer.deallocate()
		err.deallocate()
	}

	Task.detached(priority: .userInitiated) {
		err.pointee = nil

		do {
			await pointer.initialize(to: try builder())
		} catch {
			#if DEBUG
			Logger("Task").error("Error in withAsyncResult: \(error)")
			#endif
			err.pointee = error
		}
		semaphore.signal()
	}

	semaphore.wait()

	if let error = err.pointee {
		throw error
	}

	return pointer.pointee
}

extension Error {
	public var reason: String {
		"\(self)"
	}
}
