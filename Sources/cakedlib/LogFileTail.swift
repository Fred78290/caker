//
//  LogFileTail.swift
//  Caker
//

import Foundation

/// Reads what is appended to a log file, following rotations (a new file under the same name) and truncations.
public final class LogFileTail {
	private static let fingerprintLength = 64

	public let url: URL
	private let maximumBytes: UInt64
	private var handle: FileHandle?
	/// The last bytes read, just before the position of `handle`.
	private var lastBytes = Data()

	/// `maximumBytes` bounds one read: the first one returns the end of the file, a later one that is far behind skips ahead.
	public init(url: URL, maximumBytes: UInt64 = 512 * 1024) {
		self.url = url
		self.maximumBytes = maximumBytes
	}

	deinit {
		try? handle?.close()
	}

	/// The bytes written since the previous call, empty when there are none or no file yet.
	public func read() -> Data {
		var data = Data()

		if let handle {
			data.append(readAvailable(handle))

			// The file was rotated: the old one is read to its end above, go on with the new one.
			guard let pathNumber = Self.fileNumber(path: url.path(percentEncoded: false)), pathNumber != Self.fileNumber(descriptor: handle.fileDescriptor) else {
				return data
			}

			try? handle.close()
			self.handle = nil
			lastBytes = Data()
		}

		if let newHandle = try? FileHandle(forReadingFrom: url) {
			self.handle = newHandle
			data.append(readAvailable(newHandle))
		}

		return data
	}

	private func readAvailable(_ handle: FileHandle) -> Data {
		var info = stat()

		guard fstat(handle.fileDescriptor, &info) == 0, var offset = try? handle.offset() else {
			return Data()
		}

		let size = UInt64(max(info.st_size, 0))
		var skipPartialLine = false

		// Shorter than what was read, or other bytes where the last ones were: written again from the start
		if size < offset || isRewritten(handle, before: offset) {
			offset = 0
			lastBytes = Data()
		}

		if size - offset > maximumBytes {
			offset = size - maximumBytes
			skipPartialLine = true
			lastBytes = Data()
		}

		guard (try? handle.seek(toOffset: offset)) != nil, var data = try? handle.readToEnd() else {
			return Data()
		}

		lastBytes = Data((lastBytes + data.suffix(Self.fingerprintLength)).suffix(Self.fingerprintLength))

		if skipPartialLine, let newLine = data.firstIndex(of: 0x0A) {
			data = Data(data[data.index(after: newLine)...])
		}

		return data
	}

	private func isRewritten(_ handle: FileHandle, before offset: UInt64) -> Bool {
		guard lastBytes.isEmpty == false, offset >= UInt64(lastBytes.count), (try? handle.seek(toOffset: offset - UInt64(lastBytes.count))) != nil else {
			return false
		}

		return (try? handle.read(upToCount: lastBytes.count)) != lastBytes
	}

	private static func fileNumber(path: String) -> ino_t? {
		var info = stat()

		return stat(path, &info) == 0 ? info.st_ino : nil
	}

	private static func fileNumber(descriptor: Int32) -> ino_t? {
		var info = stat()

		return fstat(descriptor, &info) == 0 ? info.st_ino : nil
	}
}

/// Turns log bytes into text for a terminal: whole lines only, without the escape sequences and control characters
/// they hold, with warnings and errors in color.
public struct LogTerminalFormatter {
	private static let maximumPendingBytes = 16 * 1024
	private var pending = Data()

	public init() {}

	public mutating func append(_ data: Data) -> String {
		pending.append(data)

		var complete = Data()

		if let lastNewLine = pending.lastIndex(of: 0x0A) {
			complete = Data(pending[..<lastNewLine])
			pending = Data(pending[pending.index(after: lastNewLine)...])
		} else if pending.count > Self.maximumPendingBytes {
			complete = pending
			pending = Data()
		} else {
			return ""
		}

		return complete.split(separator: 0x0A, omittingEmptySubsequences: false).map {
			Self.colorized(Self.plainText(String(decoding: $0, as: UTF8.self))) + "\r\n"
		}.joined()
	}

	static func plainText(_ line: String) -> String {
		var result = String.UnicodeScalarView()
		var scalars = line.unicodeScalars.makeIterator()

		while var scalar = scalars.next() {
			if scalar == "\u{1B}" {
				guard let kind = scalars.next() else {
					break
				}

				// ESC and a byte of 0x40...0x5F is another way to write the control character 0x40 above that byte
				if (0x40...0x5F).contains(kind.value), let control = Unicode.Scalar(kind.value + 0x40) {
					scalar = control
				} else {
					if (0x20...0x2F).contains(kind.value) {
						while let next = scalars.next(), (0x20...0x2F).contains(next.value) {}
					}

					continue
				}
			}

			switch scalar {
			case "\u{9B}":
				// Control sequence: parameters up to a final byte
				while let next = scalars.next(), (0x40...0x7E).contains(next.value) == false {}
			case "\u{90}", "\u{98}", "\u{9D}", "\u{9E}", "\u{9F}":
				// A string with its payload (DCS, SOS, OSC, PM, APC): up to ESC \ or ST, an OSC also up to BEL
				while let next = scalars.next(), next != "\u{9C}", (scalar == "\u{9D}" && next == "\u{07}") == false {
					if next == "\u{1B}" {
						_ = scalars.next()
						break
					}
				}
			default:
				if scalar == "\t" || (scalar.value >= 0x20 && (0x7F...0x9F).contains(scalar.value) == false) {
					result.append(scalar)
				}
			}
		}

		return String(result)
	}

	/// Lines written by swift-log are `<ISO date> <level> <label>: <message>`.
	private static func colorized(_ line: String) -> String {
		let words = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)

		guard words.count > 1, words[0].first?.isNumber == true, words[0].contains("T") else {
			return line
		}

		let style: String

		// RGB colors readable on a light and on a dark background (SwiftTerm adapts the palette ones to the theme)
		switch words[1] {
		case "error", "critical":
			style = "38;2;230;70;60"
		case "warning":
			style = "38;2;205;125;0"
		case "debug", "trace":
			style = "2"
		default:
			return line
		}

		return "\u{1B}[\(style)m\(line)\u{1B}[0m"
	}
}
