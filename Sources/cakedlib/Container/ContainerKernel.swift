import ContainerizationArchive
import Crypto
import Foundation
import GRPCLib
import Gzip

/// Docker images carry no kernel: as with Docker, a container VM boots one that is kept outside of the image.
///
/// Without `--kernel` it comes from a pinned Kata Containers release (the kernel Apple's `container` tool
/// recommends), unless `<CAKE_HOME>/kernels/vmlinux-<arch>` replaces it.
public enum ContainerKernel {
	static let kataVersion = "3.20.0"
	static let directoryName = "kernels"

	struct KataRelease {
		let archive: String
		let sha256: String
		/// The link, in the archive, that points to the kernel to boot
		let link: String

		var url: URL {
			URL(string: "https://github.com/kata-containers/kata-containers/releases/download/\(ContainerKernel.kataVersion)/\(archive)")!
		}
	}

	static func kataRelease(for architecture: Architecture) throws -> KataRelease {
		switch architecture {
		case .arm64, .aarch64:
			return KataRelease(
				archive: "kata-static-\(kataVersion)-arm64.tar.xz",
				sha256: "e190d41ce15943e5aaf8c54e3c6538f6b556f74c9ace516a67c018c863e78d35",
				link: "vmlinux.container")
		case .amd64, .amd64v2, .amd64v3, .x86_64:
			return KataRelease(
				archive: "kata-static-\(kataVersion)-amd64.tar.xz",
				sha256: "bc6bc429cbf28199193cff5dea449991153842971be8ab95f07b954e4baecef5",
				link: "vmlinuz.container")
		default:
			throw ServiceError(String(format: String(localized: "No Linux kernel is available for %@"), architecture.description))
		}
	}

	/// Where the kernels shared by the container VMs are kept; each VM boots its own copy.
	static func directory(runMode: Utils.RunMode) throws -> URL {
		let directory = try Home(runMode: runMode).cakeHomeDirectory.appendingPathComponent(directoryName, isDirectory: true)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

		return directory
	}

	static func remoteURL(_ source: String) -> URL? {
		guard let url = URL(string: source), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
			return nil
		}

		return url
	}

	private static func localFile(_ source: String) throws -> URL {
		let url = URL(fileURLWithPath: source.expandingTildeInPath)

		guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
			throw ServiceError(String(format: String(localized: "File not found: %@"), url.path(percentEncoded: false)))
		}

		return url
	}

	/// Whether `header` starts like a kernel Virtualization.framework can boot.
	static func isBootableKernel(_ header: Data, architecture: Architecture) -> Bool {
		let bytes = [UInt8](header.prefix(1024))

		func matches(_ magic: String, at offset: Int) -> Bool {
			let expected = [UInt8](magic.utf8)

			return bytes.count >= offset + expected.count && Array(bytes[offset..<(offset + expected.count)]) == expected
		}

		switch architecture {
		case .arm64, .aarch64:
			// An uncompressed Image: Documentation/arch/arm64/booting.rst
			return matches("ARMd", at: 56)
		default:
			// A bzImage, or an ELF vmlinux
			return matches("HdrS", at: 0x202) || bytes.starts(with: [0x7f, 0x45, 0x4c, 0x46])
		}
	}

	/// Writes a VM's kernel to `destination`: `source` (a file or an http(s) URL) or the default kernel.
	static func install(from source: String?, to destination: URL, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws {
		let architecture = Architecture.current()
		var downloaded: URL? = nil
		let kernel: URL

		defer {
			if let downloaded {
				try? FileManager.default.removeItem(at: downloaded)
			}
		}

		if let source, source.isEmpty == false {
			if let url = remoteURL(source) {
				let file = try temporaryFile(runMode: runMode)

				downloaded = file
				try await download(url, to: file, progressHandler: progressHandler)
				kernel = file
			} else {
				kernel = try localFile(source)
			}
		} else {
			kernel = try await defaultKernel(runMode: runMode, progressHandler: progressHandler)
		}

		var data = try Data(contentsOf: kernel, options: .mappedIfSafe)

		if data.isGzipped {
			data = try data.gunzipped()
		}

		guard isBootableKernel(data, architecture: architecture) else {
			throw ServiceError(String(format: String(localized: "%@ is not a Linux kernel that can be booted on %@"), source ?? kernel.lastPathComponent, architecture.description))
		}

		try data.write(to: destination, options: .atomic)
	}

	/// Writes a VM's initial ramdisk to `destination`, from a file or an http(s) URL.
	static func installInitrd(from source: String, to destination: URL, runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws {
		if let url = remoteURL(source) {
			try await download(url, to: destination, progressHandler: progressHandler)
		} else {
			try? FileManager.default.removeItem(at: destination)
			try FileManager.default.copyItem(at: localFile(source), to: destination)
		}
	}

	private static func temporaryFile(runMode: Utils.RunMode) throws -> URL {
		try directory(runMode: runMode).appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: false)
	}

	private static func download(_ url: URL, to destination: URL, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws {
		progressHandler(.step(String(format: String(localized: "Downloading %@"), url.lastPathComponent)))

		try await Curl(fromURL: url).get(store: destination, observer: ProgressObserver(progressHandler: progressHandler).log("Fetching \(url.lastPathComponent)"))
	}

	static func defaultKernel(runMode: Utils.RunMode, progressHandler: @escaping ProgressObserver.BuildProgressHandler) async throws -> URL {
		let architecture = Architecture.current()
		let directory = try directory(runMode: runMode)
		let replacement = directory.appendingPathComponent("vmlinux-\(architecture.rawValue)", isDirectory: false)

		if FileManager.default.fileExists(atPath: replacement.path(percentEncoded: false)) {
			return replacement
		}

		let release = try kataRelease(for: architecture)
		let cached = directory.appendingPathComponent("vmlinux-\(architecture.rawValue)-kata-\(kataVersion)", isDirectory: false)

		// One download at a time, whatever process asks for it
		let lock = try FileLock(lockURL: directory)

		while try lock.trylock() == false {
			try await Task.sleep(for: .seconds(1))
		}

		defer { try? lock.unlock() }

		if FileManager.default.fileExists(atPath: cached.path(percentEncoded: false)) == false {
			let archive = try temporaryFile(runMode: runMode)

			defer { try? FileManager.default.removeItem(at: archive) }

			try await download(release.url, to: archive, progressHandler: progressHandler)

			guard try sha256(of: archive) == release.sha256 else {
				throw ServiceError(String(format: String(localized: "The checksum of %@ doesn't match"), release.archive))
			}

			progressHandler(.step(String(localized: "Extracting the Linux kernel")))

			try extractFile(named: release.link, in: "opt/kata/share/kata-containers/", prefix: "vmlinu", from: archive, to: cached)
		}

		return cached
	}

	static func sha256(of url: URL) throws -> String {
		let handle = try FileHandle(forReadingFrom: url)

		defer { try? handle.close() }

		var hasher = SHA256()

		while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), chunk.isEmpty == false {
			try Task.checkCancellation()
			hasher.update(data: chunk)
		}

		return hasher.finalize().map { String(format: "%02x", $0) }.joined()
	}

	/// Extracts `link`, or the file it points to, from `folder` of an archive. The archive is read once and a link
	/// can come after the file it names, so every file starting with `prefix` is set aside until the end.
	static func extractFile(named link: String, in folder: String, prefix: String, from archive: URL, to destination: URL) throws {
		let staging = destination.deletingLastPathComponent().appendingPathComponent(".extract-\(UUID().uuidString)", isDirectory: true)

		try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

		defer { try? FileManager.default.removeItem(at: staging) }

		var links: [String: String] = [:]
		var files: Set<String> = []
		let reader = try ArchiveReader(file: archive)
		var buffer = [UInt8](repeating: 0, count: 1024 * 1024)

		for (entry, stream) in reader.makeStreamingIterator() {
			try Task.checkCancellation()

			guard var path = entry.path else {
				continue
			}

			if path.hasPrefix("./") {
				path.removeFirst(2)
			}

			guard path.hasPrefix(folder) else {
				continue
			}

			let name = String(path.dropFirst(folder.count))

			guard name.isEmpty == false, name.hasPrefix(prefix), name.contains("/") == false else {
				continue
			}

			if let target = entry.hardlink ?? (entry.fileType == .symbolicLink ? entry.symlinkTarget : nil) {
				links[name] = String(target.split(separator: "/").last ?? "")
			} else if entry.fileType == .regular {
				let file = staging.appendingPathComponent(name, isDirectory: false)

				FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)

				let handle = try FileHandle(forWritingTo: file)

				defer { try? handle.close() }

				while true {
					let count = buffer.withUnsafeMutableBufferPointer { stream.read($0.baseAddress!, maxLength: $0.count) }

					if count < 0 {
						throw ServiceError(String(format: String(localized: "Unable to read %@"), archive.lastPathComponent))
					}

					if count == 0 {
						break
					}

					try handle.write(contentsOf: buffer[0..<count])
				}

				files.insert(name)
			}
		}

		var name = link
		var visited: Set<String> = []

		while let target = links[name], visited.insert(name).inserted {
			name = target
		}

		guard files.contains(name) else {
			throw ServiceError(String(format: String(localized: "%@ was not found in %@"), link, archive.lastPathComponent))
		}

		try? FileManager.default.removeItem(at: destination)
		try FileManager.default.moveItem(at: staging.appendingPathComponent(name, isDirectory: false), to: destination)
	}
}
