//
//  DeleteHandler..swift
//  Caker
//
//  Created by Frederic BOLTZ on 07/02/2025.
//
import Foundation
import GRPCLib
import NIO

public struct DeleteHandler {
	static func tryDeleteLocal(name: String, runMode: Utils.RunMode) -> DeletedObject {
		func doIt(_ location: VMLocation) throws -> DeletedObject {
			if case .running = location.status {
				return DeletedObject(source: "vm", name: location.name, deleted: false, reason: String(localized: "VM is running"))
			} else {
				try FileManager.default.removeItem(at: location.rootURL)
				return DeletedObject(source: "vm", name: location.name, deleted: true, reason: String(localized: "VM deleted"))
			}
		}

		do {
			if let location = try? StorageLocation(runMode: runMode).find(name) {
				return try doIt(location)
			} else if let vmURL = URL(spaced: name) {
				let location: VMLocation

				if vmURL.isFileURL || VMLocation.supportedSchemes.contains(vmURL.scheme) {
					location = try VMLocation.newVMLocation(vmURL: vmURL, runMode: runMode)
				} else {
					return DeletedObject(source: "vm", name: name, deleted: false, reason: String(localized: "VM not found"))
				}

				return try doIt(location)
			}
		} catch {
			return DeletedObject(source: "vm", name: name, deleted: false, reason: error.reason)
		}

		return DeletedObject(source: "unknown", name: name, deleted: false, reason: String(localized: "Unsupported URL"))
	}

	public static func delete(names: [String], runMode: Utils.RunMode) throws -> [DeletedObject] {
		/// The image cache of one remote. Only the one asked for: opening a cache creates its folder, so building them
		/// all left an empty folder for every remote.
		func remoteCache(_ scheme: String) throws -> SimpleStreamsImageCache? {
			guard let value = try Home(runMode: runMode).remoteDatabase().remote[scheme], let url = URL(string: value), let name = url.host(percentEncoded: false) else {
				return nil
			}

			return try SimpleStreamsImageCache(name: name, runMode: runMode)
		}

		return try names.compactMap { name in
			if let u = URL(spaced: name), let scheme = u.scheme, VMLocation.supportedSchemes.contains(scheme) == false && u.isFileURL == false {
				var purgeableStorages: [String: CommonCacheImageCache] = [
					CloudImageCache.scheme: try CloudImageCache(runMode: runMode),
					RawImageCache.scheme: try RawImageCache(runMode: runMode),
					IsoCache.scheme: try IsoCache(runMode: runMode),
					OCIImageCache.scheme: try OCIImageCache(runMode: runMode),
					SimpleStreamsImageCache.scheme: try SimpleStreamsImageCache(runMode: runMode),
				]

				#if arch(arm64)
					purgeableStorages[IPSWCache.scheme] = try IPSWCache(runMode: runMode)
				#endif

				if scheme == OCIImageCache.scheme {
					let contentStore = try PurgeableContentStore(runMode: runMode)
					let purgeables = try contentStore.purgeables()

					if let purgeable = purgeables.first(where: {
						contentStore.fqn($0).contains(u.absoluteString)
					}) {
						try purgeable.delete()

						return DeletedObject(source: scheme, name: purgeable.name, deleted: true, reason: String.empty)
					}
				}

				if let cache = purgeableStorages[scheme] {
					let purgeables = try cache.purgeables()

					if let purgeable = purgeables.first(where: { cache.fqn($0).contains(u.absoluteString) }) {
						try purgeable.delete()
						return DeletedObject(source: cache.location, name: purgeable.name, deleted: true, reason: String.empty)
					}

				} else if let cache = try remoteCache(scheme) {
					if let entry = cache.findCache(fingerprintOrAlias: u.vmName) {
						// An image's purgeable removes its folder (`<fingerprint>/disk.img`) with the entry; `deleteCache`
						// alone only drops the entry and left the image on disk.
						if let image = try cache.purgeables(remote: scheme).first(where: { $0.fingerprint == entry.fingerprint }) {
							try image.delete()
						} else {
							try cache.deleteCache(fingerprint: entry.fingerprint)
						}

						return DeletedObject(source: cache.location, name: name, deleted: true, reason: String.empty)
					}
				} else {
					return DeletedObject(source: scheme, name: name, deleted: false, reason: String(localized: "Unsupported URL scheme"))
				}

				return DeletedObject(source: scheme, name: u.lastPathComponent, deleted: false, reason: String(localized: "Object not found"))
			}

			return tryDeleteLocal(name: name, runMode: runMode)
		}
	}

	public static func delete(location: VMLocation, runMode: Utils.RunMode) -> DeleteReply {
		do {
			try location.delete()

			return DeleteReply(
				objects: [
					DeletedObject(source: "vm", name: location.name, deleted: true, reason: String(localized: "VM not found"))
				], success: true, reason: String(localized: "Success"))

		} catch {
			return DeleteReply(
				objects: [
					DeletedObject(source: "vm", name: location.name, deleted: false, reason: String(localized: "VM not found"))
				], success: false, reason: error.reason)
		}
	}

	public static func delete(name: String, runMode: Utils.RunMode) -> DeleteReply {
		do {
			let location = try StorageLocation(runMode: runMode).find(name)

			return delete(location: location, runMode: runMode)
		} catch {
			return DeleteReply(
				objects: [
					DeletedObject(source: "vm", name: name, deleted: false, reason: error.reason)
				], success: false, reason: error.reason)
		}
	}

	public static func delete(vmURL: URL, runMode: Utils.RunMode) -> DeleteReply {
		do {
			let location = try VMLocation.newVMLocation(vmURL: vmURL, runMode: runMode)

			return delete(location: location, runMode: runMode)
		} catch {
			return DeleteReply(
				objects: [
					DeletedObject(source: "vm", name: vmURL.absoluteString, deleted: false, reason: String(localized: "VM not found"))
				], success: false, reason: error.reason)
		}
	}

	public static func delete(all: Bool, names: [String], runMode: Utils.RunMode) -> DeleteReply {
		var names = names

		do {
			if all {
				names = try StorageLocation(runMode: runMode).list().map { $0.key }
			}

			return DeleteReply(objects: try DeleteHandler.delete(names: names, runMode: runMode), success: true, reason: String(localized: "Success"))
		} catch {
			return DeleteReply(objects: [], success: false, reason: error.reason)
		}
	}
}
