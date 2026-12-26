import CakeAgentLib
import CryptoKit
import Foundation
import GRPCLib

extension NSError {
	func fileNotFound() -> Bool {
		return self.code == NSFileNoSuchFileError || self.code == NSFileReadNoSuchFileError
	}
}

extension Error {
	func fileNotFound() -> Bool {
		let nsError: NSError = self as NSError

		return nsError.fileNotFound()
			|| nsError.underlyingErrors.contains(where: {
				$0.fileNotFound()
			})
	}
}

/// A virtual machine's folder is named with a digest of its name, so that the name's length doesn't weigh on the paths of the
/// sockets inside it (`URL.maxSocketPathLength`). The name is kept in the VM's `cake.json`, and in `<cake home>/vmnames.json`
/// for the way back from a folder. VMs created before keep the folder that has their name.
public enum VMFolder {
	static let registryName = "vmnames.json"
	static let lockName = "vmnames.lock"
	static let minLength = 8
	public static let maxLength = 12

	/// Case and Unicode form don't make two names, as on the file system whose folders carried the names.
	public static func digest(of name: String, length: Int = maxLength) -> String {
		let canonical = name.precomposedStringWithCanonicalMapping.lowercased()
		let digest = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()

		return String(digest.prefix(length))
	}

	static func isDigest(_ folder: String) -> Bool {
		(minLength...maxLength).contains(folder.utf8.count) && folder.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
	}

	/// The name of the VM in a folder, which may be gone.
	static func name(of location: VMLocation) -> String {
		let folder = location.rootURL.deletingPathExtension().lastPathComponent

		guard isDigest(folder) else {
			return folder
		}

		if let name = names(storage: location.rootURL.deletingLastPathComponent())[folder] {
			return name
		}

		if let name = (try? location.config())?.vmName, digest(of: name, length: folder.utf8.count) == folder {
			return name
		}

		return folder
	}

	static func names(storage: URL) -> [String: String] {
		let url = storage.deletingLastPathComponent().appendingPathComponent(registryName, isDirectory: false)

		guard let data = try? Data(contentsOf: url), let names = try? JSONDecoder().decode([String: String].self, from: data) else {
			return [:]
		}

		return names
	}

	/// Entries stay when a VM goes: a folder's name is a digest of the VM's, so they can't become wrong.
	static func register(_ name: String, folder: String, storage: URL) throws {
		let home = storage.deletingLastPathComponent()
		let lockURL = home.appendingPathComponent(lockName, isDirectory: false)
		let descriptor = open(lockURL.path(percentEncoded: false), O_RDONLY | O_CREAT, 0o644)

		if descriptor >= 0 {
			close(descriptor)
		}

		let lock = try FileLock(lockURL: lockURL)

		try lock.lock()

		defer {
			try? lock.unlock()
		}

		var names = self.names(storage: storage)

		if names[folder] != name {
			names[folder] = name

			try JSONEncoder().encode(names).write(to: home.appendingPathComponent(registryName, isDirectory: false), options: .atomic)
		}
	}
}

public struct StorageLocation {
	public let rootURL: URL
	public let template: Bool

	public init(_ home: Home, runMode: Utils.RunMode, name: String = "vms") {
		self.template = name != "vms"
		self.rootURL = home.cakeHomeDirectory.appendingPathComponent(name, isDirectory: true)
		try? FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
	}

	public init(runMode: Utils.RunMode, name: String = "vms") {
		self.init(try! Home(runMode: runMode), runMode: runMode, name: name)
	}

	public init(runMode: Utils.RunMode, template: Bool) {
		self.init(runMode: runMode, name: template ? "templates" : "vms")
	}

	private func folderURL(_ folder: String) -> URL {
		rootURL.appendingPathComponent("\(folder).cakedvm", isDirectory: true)
	}

	/// What a VM's longest socket path leaves for its folder's name, within the digest's bounds.
	private var digestLength: Int {
		let room = URL.maxSocketPathLength - rootURL.path(percentEncoded: false).utf8.count - ".cakedvm/console".utf8.count

		return min(VMFolder.maxLength, max(VMFolder.minLength, room))
	}

	private func vmURL(_ name: String) -> URL {
		if name.starts(with: "vm://") {
			return rootURL.appendingPathComponent(String(name.dropFirst("vm://".count)), isDirectory: true)
		}

		let named = folderURL(name)

		// Templates are never run, and a VM created before folders carried a digest keeps the one with its name
		guard template == false, FileManager.default.fileExists(atPath: named.path(percentEncoded: false)) == false else {
			return named
		}

		return folderURL(VMFolder.digest(of: name, length: digestLength))
	}

	/// A VM by the folder it is in, which is what a directory watcher sees: the folder may be gone.
	public func location(folder: String) -> VMLocation {
		VMLocation(rootURL: folderURL(folder), template: self.template)
	}

	/// Keeps `name`, for a caller that fills `location`, the folder of that name, itself. `relocate` does it on its own.
	public func record(_ name: String, in location: VMLocation) throws {
		try register(name)
		storeName(name, in: location)
	}

	private func register(_ name: String) throws {
		let folder = vmURL(name).deletingPathExtension().lastPathComponent

		if self.template == false && VMFolder.isDigest(folder) {
			try VMFolder.register(name, folder: folder, storage: rootURL)
		}
	}

	/// The registry already has the name, so a VM whose `cake.json` can't take it is still found.
	private func storeName(_ name: String, in location: VMLocation) {
		guard self.template == false, FileManager.default.fileExists(atPath: location.cakeURL.path(percentEncoded: false)) else {
			return
		}

		do {
			let config = try location.config()

			config.vmName = name
			try config.save()
		} catch {
			Logger(self).warn("Unable to store the name of the VM \(name): \(error)")
		}
	}

	public func exists(_ name: String) -> Bool {
		VMLocation(rootURL: vmURL(name), template: self.template).inited
	}

	public func location(_ name: String) -> VMLocation {
		VMLocation(rootURL: vmURL(name), template: self.template)
	}

	public func find(_ name: String) throws -> VMLocation {
		let location = self.location(name)

		try location.validate().rootURL.updateAccessDate()

		return location
	}

	public func list() throws -> [String: VMLocation] {
		do {
			let vms: [VMLocation] = try FileManager.default.contentsOfDirectory(
				at: rootURL,
				includingPropertiesForKeys: [.isDirectoryKey],
				options: .skipsSubdirectoryDescendants
			).compactMap { url in
				let vmDir = VMLocation(rootURL: url, template: self.template)

				if !vmDir.inited {
					return nil
				}

				return vmDir
			}
			var result: [String: VMLocation] = [:]

			for vm in vms {
				result[vm.name] = vm
			}

			return result
		} catch {
			if error.fileNotFound() {
				return [:]
			}

			throw error
		}
	}

	public func relocate(_ name: String, from: VMLocation) throws {
		let vmURL = vmURL(name)

		try register(name)

		defer {
			storeName(name, in: VMLocation(rootURL: vmURL, template: self.template))
		}

		_ = try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
		do {
			_ = try FileManager.default.replaceItemAt(vmURL, withItemAt: from.rootURL)
		} catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain {
			guard let nsError = nsError.underlyingErrorForDomain(NSPOSIXErrorDomain), nsError.code == POSIXError.EXDEV.rawValue else {
				throw nsError
			}

			try FileManager.default.copyItem(at: from.rootURL, to: vmURL)
			try? FileManager.default.removeItem(at: from.rootURL)
		}
	}

	public func relocateByCopy(_ name: String, from: VMLocation) throws {
		let vmURL = vmURL(name)

		try register(name)

		defer {
			storeName(name, in: VMLocation(rootURL: vmURL, template: self.template))
		}

		_ = try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
		try FileManager.default.copyItem(at: from.rootURL, to: vmURL)
		try? FileManager.default.removeItem(at: from.rootURL)
	}
}

extension NSError {
	func underlyingErrorForDomain(_ userDomain: String) -> NSError? {
		return self.underlyingErrors.compactMap {
			let error = $0 as NSError

			if error.domain == userDomain {
				return error
			}

			return error.underlyingErrorForDomain(userDomain)
		}.first
	}
}

extension StorageLocation: PurgeableStorage {
	func type() -> String {
		"file"
	}

	func fqn(_ purgeable: any Purgeable) -> [String] {
		[purgeable.url.absoluteString]
	}

	func purgeables() throws -> [any Purgeable] {
		return try self.list().compactMap {
			if case .running = $1.status { return nil }
			return $1
		}
	}

}

