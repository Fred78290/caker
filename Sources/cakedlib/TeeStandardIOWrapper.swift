//
//  TeeStandardIOWrapper.swift
//  Caker
//
//  Created by Frederic BOLTZ on 03/06/2026.
//
import Foundation
import Synchronization
import Combine

/// Takes out of a captured stream the entries Xcode's log redirection writes on it, unreadable outside its console:
/// an empty line, "OSLOG-<id> … {…,lines:N}<tab>message", then the N-1 other lines of the message.
/// A line without that tab is not an entry, whatever it starts with, and stays.
struct OSLogFilter {
	private static let prefix = Array("OSLOG-".utf8)
	private static let newline = UInt8(ascii: "\n")
	private static let tab = UInt8(ascii: "\t")
	private static let headerLimit = 16 * 1024

	private enum State {
		case lineStart  // Nothing of the line yet, but what could be the prefix
		case keeping
		case header  // A line that starts like an entry, before its tab
		case dropping
	}

	private var state = State.lineStart
	private var held: [UInt8] = []  // Start of a line that may still be an entry's
	private var emptyLine = false  // Held back: an entry starts with one
	private var messageLines = 0  // Lines of a dropped message still to come

	mutating func filter(_ data: Data) -> Data {
		var kept = Data()

		kept.reserveCapacity(data.count)

		for byte in data {
			switch state {
			case .lineStart:
				if byte == Self.newline && held.isEmpty {
					if emptyLine {
						kept.append(Self.newline)
					}

					emptyLine = true
				} else if byte == Self.prefix[held.count] {
					held.append(byte)

					if held.count == Self.prefix.count {
						state = .header
					}
				} else {
					kept.append(flush())
					kept.append(byte)
					state = byte == Self.newline ? .lineStart : .keeping
				}

			case .keeping:
				kept.append(byte)

				if byte == Self.newline {
					state = .lineStart
				}

			case .header:
				if byte == Self.tab {
					messageLines = Self.lineCount(held) - 1
					held.removeAll(keepingCapacity: true)
					emptyLine = false
					state = .dropping
				} else if byte == Self.newline || held.count == Self.headerLimit {
					kept.append(flush())
					kept.append(byte)
					state = byte == Self.newline ? .lineStart : .keeping
				} else {
					held.append(byte)
				}

			case .dropping:
				if byte == Self.newline {
					if messageLines > 0 {
						messageLines -= 1
					} else {
						state = .lineStart
					}
				}
			}
		}

		return kept
	}

	/// What is still held back, for when no more is coming.
	mutating func flush() -> Data {
		var rest = Data()

		if emptyLine {
			rest.append(Self.newline)
		}

		rest.append(contentsOf: held)
		held.removeAll(keepingCapacity: true)
		emptyLine = false

		return rest
	}

	private static func lineCount(_ header: [UInt8]) -> Int {
		let text = String(decoding: header, as: UTF8.self)

		guard let key = text.range(of: ",lines:", options: .backwards), let count = Int(text[key.upperBound...].prefix(while: \.isNumber)) else {
			return 1
		}

		return max(count, 1)
	}
}

public final class TeeStandardIOWrapper: Cancellable {
	private let outputPipe = Pipe()
	private let errorPipe = Pipe()
	private let originalOutputHandle: FileHandle
	private let originalErrorHandle: FileHandle
	private let logURL: URL
	private let outputLogHandle: Mutex<FileHandle>
	private let outputFilter = Mutex(OSLogFilter())
	private let errorFilter = Mutex(OSLogFilter())
	private var rotationTimer: DispatchSourceTimer?
	private let ioQueue = DispatchQueue(label: "caker.vmrun.tee")
	private let stdoutFD = FileHandle.standardOutput.fileDescriptor
	private let stderrFD = FileHandle.standardError.fileDescriptor
	private let stopped = Mutex(false)
	private static let rotationInterval: DispatchTimeInterval = .seconds(15)

	/// Where stdout and stderr went before the capture: for a child that must not depend on this process.
	public var originalOutput: FileHandle { originalOutputHandle }
	public var originalError: FileHandle { originalErrorHandle }

	public init(logURL: URL) throws {
		self.logURL = logURL
		_ = try Self.rotateLog(to: logURL)

		let outputLogHandle = try FileHandle(forWritingTo: logURL)
		try outputLogHandle.seekToEnd()

		self.outputLogHandle = .init(outputLogHandle)

		let outputDupFD = dup(stdoutFD)
		let errorDupFD = dup(stderrFD)

		guard outputDupFD != -1, errorDupFD != -1 else {
			if outputDupFD != -1 {
				close(outputDupFD)
			}

			if errorDupFD != -1 {
				close(errorDupFD)
			}

			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}

		self.originalOutputHandle = FileHandle(fileDescriptor: outputDupFD, closeOnDealloc: true)
		self.originalErrorHandle = FileHandle(fileDescriptor: errorDupFD, closeOnDealloc: true)

		// Children inherit stdout and stderr, which are about to become these pipes. One that outlives this process
		// must get EPIPE from a write, not be killed by SIGPIPE. They must not inherit the other ends.
		for pipe in [outputPipe, errorPipe] {
			_ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
			_ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
			_ = fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC)
		}

		_ = fcntl(outputDupFD, F_SETFD, FD_CLOEXEC)
		_ = fcntl(errorDupFD, F_SETFD, FD_CLOEXEC)

		outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handler in
			guard let self else {
				return
			}

			tee(handler, target: self.originalOutputHandle, filter: self.outputFilter)
		}

		errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handler in
			guard let self else {
				return
			}

			self.tee(handler, target: self.originalErrorHandle, filter: self.errorFilter)
		}

		guard dup2(outputPipe.fileHandleForWriting.fileDescriptor, stdoutFD) != -1 else {
			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}

		var setupComplete = false
		defer {
			if !setupComplete { stop() }
		}

		guard dup2(errorPipe.fileHandleForWriting.fileDescriptor, stderrFD) != -1 else {
			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}

		scheduleLogRotation()
		setupComplete = true
	}

	private func tee(_ source: FileHandle, target: FileHandle, filter: borrowing Mutex<OSLogFilter>) {
		let data = source.availableData

		guard data.isEmpty == false else {
			return
		}

		// The original output gets everything: Xcode's console makes its log entries out of the OSLOG lines.
		self.ioQueue.async {
			try? target.write(contentsOf: data)
		}

		log(filter.withLock { $0.filter(data) })
	}

	private func log(_ data: Data) {
		guard data.isEmpty == false else {
			return
		}

		// Under the lock: a rotation can't close the handle between picking it and writing to it.
		self.outputLogHandle.withLock {
			try? $0.write(contentsOf: data)
		}
	}

	private func scheduleLogRotation() {
		let timer = DispatchSource.makeTimerSource(queue: ioQueue)
		timer.schedule(deadline: .now() + Self.rotationInterval, repeating: Self.rotationInterval)
		timer.setEventHandler { [weak self] in
			self?.rotateAndRefreshHandleIfNeeded()
		}
		rotationTimer = timer
		timer.resume()
	}

	private func rotateAndRefreshHandleIfNeeded() {
		guard stopped.withLock({ $0 }) == false else {
			return
		}

		do {
			try self.outputLogHandle.withLock { outputLogHandle in
				let rotated = try Self.rotateLog(to: logURL, currentOutputHandle: outputLogHandle)

				guard rotated else {
					return
				}

				let newHandle = try FileHandle(forWritingTo: logURL)
				try newHandle.seekToEnd()

				outputLogHandle = newHandle
			}

		} catch {
			// Best effort: keep current handle when rotation fails.
		}
	}

	private static func rotateLog(to logURL: URL, currentOutputHandle: FileHandle? = nil) throws -> Bool {
		// Ensure directory exists
		try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)

		// Rotate logs if needed (size-based)
		let maxSize: UInt64 = 5 * 1024 * 1024  // 5 MB
		let maxFiles = 5
		let fm = FileManager.default
		var didRotate = false

		func rotatedURL(_ index: Int) -> URL {
			logURL.appendingPathExtension("\(index)")
		}

		func rotatedGZURL(_ index: Int) -> URL {
			rotatedURL(index).appendingPathExtension("gz")
		}

		if fm.fileExists(atPath: logURL.path(percentEncoded: false)) {
			if let fileSize = try? logURL.fileSize(), fileSize >= maxSize {
				didRotate = true

				if let currentOutputHandle = currentOutputHandle {
					try? currentOutputHandle.synchronize()
					try? currentOutputHandle.close()
				}

				// Delete the oldest rotated generation in either format.
				if fm.fileExists(atPath: rotatedURL(maxFiles).path(percentEncoded: false)) {
					try? fm.removeItem(at: rotatedURL(maxFiles))
				}

				if fm.fileExists(atPath: rotatedGZURL(maxFiles).path(percentEncoded: false)) {
					try? fm.removeItem(at: rotatedGZURL(maxFiles))
				}

				// Shift others
				if maxFiles >= 2 {
					for i in stride(from: maxFiles - 1, through: 1, by: -1) {
						let src = rotatedURL(i)
						let dst = rotatedURL(i + 1)
						let srcGZ = rotatedGZURL(i)
						let dstGZ = rotatedGZURL(i + 1)

						if fm.fileExists(atPath: srcGZ.path(percentEncoded: false)) {
							try? fm.moveItem(at: srcGZ, to: dstGZ)
						}

						if fm.fileExists(atPath: src.path(percentEncoded: false)) {
							try? fm.moveItem(at: src, to: dst)
						}
					}
				}

				// Move current to .1
				try? fm.moveItem(at: logURL, to: rotatedURL(1))

				// Keep rotated files consistently as .N.gz (and clean legacy .N files).
				for i in 1...maxFiles {
					let src = rotatedURL(i)
					let gz = rotatedGZURL(i)

					if fm.fileExists(atPath: src.path(percentEncoded: false)) {
						if fm.fileExists(atPath: gz.path(percentEncoded: false)) {
							try? fm.removeItem(at: src)
						} else if let d = try? Data(contentsOf: src), let gzData = try? d.gzipped() {
							try? gzData.write(to: gz, options: .atomic)
							try? fm.removeItem(at: src)
						}
					}
				}
			}
		}

		// Create file if missing
		if fm.fileExists(atPath: logURL.path(percentEncoded: false)) == false {
			fm.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
		}

		return didRotate
	}

	public func stop() {
		guard stopped.withLock({
			guard !$0 else {
				return false
			}
			$0 = true; return true
		}) else {
			return
		}

		outputPipe.fileHandleForReading.readabilityHandler = nil
		errorPipe.fileHandleForReading.readabilityHandler = nil

		_ = dup2(originalOutputHandle.fileDescriptor, stdoutFD)
		_ = dup2(originalErrorHandle.fileDescriptor, stderrFD)

		ioQueue.sync {
			self.rotationTimer?.setEventHandler {}
			self.rotationTimer?.cancel()
			self.rotationTimer = nil
			try? self.outputPipe.close()
			try? self.errorPipe.close()

			log(outputFilter.withLock { $0.flush() })
			log(errorFilter.withLock { $0.flush() })

			outputLogHandle.withLock { outputLogHandle in
				try? outputLogHandle.synchronize()
				try? outputLogHandle.close()
			}
		}
	}

	public func cancel() {
		self.stop()
	}

	deinit {
		stop()
	}
}

