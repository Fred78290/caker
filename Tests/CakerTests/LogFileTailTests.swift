import AppKit
import SwiftTerm
import XCTest

@testable import CakedLib

final class LogFileTailTests: XCTestCase {
	private var directory: URL!
	private var logURL: URL!

	override func setUpWithError() throws {
		directory = FileManager.default.temporaryDirectory.appendingPathComponent("log-tail-\(UUID().uuidString)", isDirectory: true)
		logURL = directory.appendingPathComponent("test.log")

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: directory)
	}

	private func write(_ text: String) throws {
		if FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)) == false {
			FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
		}

		let handle = try FileHandle(forWritingTo: logURL)

		defer { try? handle.close() }

		try handle.seekToEnd()
		try handle.write(contentsOf: Data(text.utf8))
	}

	private func read(_ tail: LogFileTail) -> String {
		String(decoding: tail.read(), as: UTF8.self)
	}

	func testReadsWhatIsAppended() throws {
		let tail = LogFileTail(url: logURL)

		XCTAssertEqual(read(tail), "")

		try write("one\n")
		XCTAssertEqual(read(tail), "one\n")
		XCTAssertEqual(read(tail), "")

		try write("two\n")
		XCTAssertEqual(read(tail), "two\n")
	}

	func testFollowsARotationWithoutLosingTheEndOfTheOldFile() throws {
		let tail = LogFileTail(url: logURL)

		try write("one\n")
		XCTAssertEqual(read(tail), "one\n")

		try write("two\n")
		try FileManager.default.moveItem(at: logURL, to: logURL.appendingPathExtension("1"))
		try write("three\n")

		XCTAssertEqual(read(tail), "two\nthree\n")
	}

	func testStartsAgainAfterATruncation() throws {
		let tail = LogFileTail(url: logURL)

		try write("a long first line\n")
		XCTAssertEqual(read(tail), "a long first line\n")

		let handle = try FileHandle(forWritingTo: logURL)
		try handle.truncate(atOffset: 0)
		try handle.close()
		try write("new\n")

		XCTAssertEqual(read(tail), "new\n")
	}

	/// Emptied and written again before the next read, to the same size or more: the size alone doesn't tell.
	func testStartsAgainAfterARewriteThatIsNotShorter() throws {
		let tail = LogFileTail(url: logURL)

		func rewrite(_ text: String) throws {
			let handle = try FileHandle(forWritingTo: logURL)

			try handle.truncate(atOffset: 0)
			try handle.close()
			try write(text)
		}

		try write("old\n")
		XCTAssertEqual(read(tail), "old\n")

		try rewrite("new\n")
		XCTAssertEqual(read(tail), "new\n")

		try rewrite("a much longer replacement\n")
		XCTAssertEqual(read(tail), "a much longer replacement\n")

		// Appending is still not taken for a rewrite
		try write("and more\n")
		XCTAssertEqual(read(tail), "and more\n")
		XCTAssertEqual(read(tail), "")
	}

	func testStartsAtALineNearTheEndOfABigFile() throws {
		try write("first line\nsecond line\nthird line\n")

		XCTAssertEqual(read(LogFileTail(url: logURL, maximumBytes: 15)), "third line\n")
	}

	func testFormatterKeepsAnUnfinishedLineForLater() {
		var formatter = LogTerminalFormatter()

		XCTAssertEqual(formatter.append(Data("hel".utf8)), "")
		XCTAssertEqual(formatter.append(Data("lo\nwor".utf8)), "hello\r\n")
		XCTAssertEqual(formatter.append(Data("ld\n\n".utf8)), "world\r\n\r\n")
	}

	func testFormatterRemovesEscapeSequencesAndControlCharacters() {
		XCTAssertEqual(LogTerminalFormatter.plainText("\u{1B}[0;31m\u{1B}[1mred\u{1B}[0m"), "red")
		XCTAssertEqual(LogTerminalFormatter.plainText("a\u{1B}]0;title\u{07}b\u{1B}]8;;url\u{1B}\\c"), "abc")
		XCTAssertEqual(LogTerminalFormatter.plainText("\u{1B}(Bx\u{1B}cy\u{07}z\r\u{9B}"), "xyz")
		XCTAssertEqual(LogTerminalFormatter.plainText("é\t✓"), "é\t✓")
	}

	func testFormatterRemovesStringSequencesWithTheirPayload() {
		// DCS, SOS, PM and APC end at ESC \ and not at BEL
		for introducer in ["P", "X", "^", "_"] {
			XCTAssertEqual(LogTerminalFormatter.plainText("a\u{1B}\(introducer)q#0;1\u{07}2\u{1B}\\b"), "ab", introducer)
			XCTAssertEqual(LogTerminalFormatter.plainText("a\u{1B}\(introducer)never ends"), "a", introducer)
		}

		// The one character (C1) forms
		XCTAssertEqual(LogTerminalFormatter.plainText("a\u{9B}31mb\u{9B}0mc"), "abc")
		XCTAssertEqual(LogTerminalFormatter.plainText("a\u{9D}0;title\u{07}b\u{9D}8;;url\u{9C}c"), "abc")

		for introducer in ["\u{90}", "\u{98}", "\u{9E}", "\u{9F}"] {
			XCTAssertEqual(LogTerminalFormatter.plainText("a\(introducer)payload\u{9C}b"), "ab")
		}
	}

	func testFormatterColorsWarningsAndErrors() {
		var formatter = LogTerminalFormatter()
		let text = formatter.append(Data("""
			2026-12-27T10:00:00+0100 error Caker: [caker] failed
			2026-12-27T10:00:00+0100 warning Caker: [caker] careful
			2026-12-27T10:00:00+0100 info Caker: [caker] fine
			an error in plain output

			""".utf8))

		XCTAssertEqual(
			text,
			"\u{1B}[38;2;230;70;60m2026-12-27T10:00:00+0100 error Caker: [caker] failed\u{1B}[0m\r\n"
				+ "\u{1B}[38;2;205;125;0m2026-12-27T10:00:00+0100 warning Caker: [caker] careful\u{1B}[0m\r\n"
				+ "2026-12-27T10:00:00+0100 info Caker: [caker] fine\r\n"
				+ "an error in plain output\r\n")
	}

	@MainActor
	func testTerminalViewShowsTheLogAndCanBeCleared() throws {
		let view = LogTerminalView(logURL: logURL, font: .monospacedSystemFont(ofSize: 12, weight: .regular))

		func screen() -> String {
			let terminal = view.getTerminal()

			return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }.joined(separator: "\n")
		}

		try write("first\nsecond\n")
		view.readLog()

		XCTAssertTrue(screen().hasPrefix("first\nsecond\n"), screen())

		view.clear()

		XCTAssertEqual(screen().trimmingCharacters(in: .whitespacesAndNewlines), "")
	}

	@MainActor
	func testTerminalViewKeepsTheLogWhenTheFontChanges() throws {
		let small = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
		let large = NSFont.monospacedSystemFont(ofSize: 18, weight: .regular)
		let frame = CGRect(x: 0, y: 0, width: 800, height: 500)
		let line = "a line of the log which is long enough to be wrapped once the font gets large, up to its very END"

		try write(line + "\n")

		let view = LogTerminalView(logURL: logURL, font: small, frame: frame)

		view.readLog()
		view.changeLogFont(large)

		// Same size as a view made with that font: the scroller keeps its room
		let reference = LogTerminalView(logURL: logURL, font: large, frame: frame)

		reference.setFrameSize(frame.size)

		XCTAssertEqual(view.font.pointSize, 18)
		XCTAssertEqual(view.getTerminal().cols, reference.getTerminal().cols)
		XCTAssertLessThan(view.getTerminal().cols, line.count)

		let shown = String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).replacingOccurrences(of: "\n", with: "")

		XCTAssertTrue(shown.contains("very END"), shown)
	}

	/// A child that inherited the redirected output and outlives the capture must not be killed by its next write.
	func testAChildSurvivesTheEndOfTheCapture() throws {
		let marker = directory.appendingPathComponent("survived")
		let tee = try TeeStandardIOWrapper(logURL: logURL)
		let child = Process()

		child.executableURL = URL(fileURLWithPath: "/bin/sh")
		child.arguments = ["-c", "sleep 1; echo late; echo yes > \"$0\"", marker.path(percentEncoded: false)]
		child.standardOutput = FileHandle.standardOutput
		child.standardError = FileHandle.standardError

		do {
			try child.run()
		} catch {
			tee.stop()
			throw error
		}

		_ = Data("captured\n".utf8).withUnsafeBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
		usleep(200_000)
		tee.stop()
		child.waitUntilExit()

		XCTAssertEqual(child.terminationReason, .exit)
		XCTAssertEqual(child.terminationStatus, 0)
		XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
		XCTAssertTrue(try String(contentsOf: logURL, encoding: .utf8).contains("captured\n"))
	}

	private static let entry = "\nOSLOG-1234ABCD 7 0 L 0 {t:1.5,type:\"Error\"}\tone line message\n"
	private static let longEntry = "\nOSLOG-1234ABCD 7 0 L 1 {t:1.6,offset:0x116c,lines:3}\tfirst\twith a tab\n\nthird\n"

	func testOSLogEntriesAreLeftOutOfTheLog() {
		let written = "before\n" + Self.entry + Self.longEntry + "between\n\n" + Self.entry + "OSLOG without a dash\nOSL\n\n\nsay OSLOG-x\n"
		let expected = "before\nbetween\n\nOSLOG without a dash\nOSL\n\n\nsay OSLOG-x\n"
		var whole = OSLogFilter()
		var split = OSLogFilter()
		var pieces = Data()

		XCTAssertEqual(String(decoding: whole.filter(Data(written.utf8)) + whole.flush(), as: UTF8.self), expected)

		// The pipe can cut anywhere
		for byte in written.utf8 {
			pieces.append(split.filter(Data([byte])))
		}

		pieces.append(split.flush())

		XCTAssertEqual(String(decoding: pieces, as: UTF8.self), expected)
	}

	/// A real entry always has a tab after its header.
	func testOSLogFilterKeepsALineThatOnlyStartsLikeAnEntry() {
		let written = "OSLOG-progress 50%\n\nOSLOG-\n" + "OSLOG-" + String(repeating: "x", count: 20_000) + "\tend\n" + Self.entry + "after\n"
		let expected = "OSLOG-progress 50%\n\nOSLOG-\n" + "OSLOG-" + String(repeating: "x", count: 20_000) + "\tend\nafter\n"
		var filter = OSLogFilter()

		XCTAssertEqual(String(decoding: filter.filter(Data(written.utf8)) + filter.flush(), as: UTF8.self), expected)
	}

	func testOSLogFilterGivesWhatItHeldAtTheEnd() {
		var filter = OSLogFilter()

		XCTAssertEqual(filter.filter(Data("prompt\n\nOSL".utf8)), Data("prompt\n".utf8))
		XCTAssertEqual(filter.flush(), Data("\nOSL".utf8))

		var cut = OSLogFilter()

		XCTAssertEqual(cut.filter(Data("\nOSLOG-1234".utf8)), Data())
		XCTAssertEqual(cut.flush(), Data("\nOSLOG-1234".utf8))
	}

	/// The log goes without the entries, the original output keeps them for Xcode.
	func testTheCaptureLeavesOSLogEntriesOutOfTheLogOnly() throws {
		let original = Pipe()
		let saved = dup(STDERR_FILENO)

		dup2(original.fileHandleForWriting.fileDescriptor, STDERR_FILENO)

		defer {
			dup2(saved, STDERR_FILENO)
			close(saved)
		}

		let tee = try TeeStandardIOWrapper(logURL: logURL)

		_ = Data((Self.entry + "kept\n").utf8).withUnsafeBytes { Darwin.write(STDERR_FILENO, $0.baseAddress, $0.count) }
		usleep(200_000)
		tee.stop()

		let logged = try String(contentsOf: logURL, encoding: .utf8)

		XCTAssertTrue(logged.contains("kept\n"), logged)
		XCTAssertFalse(logged.contains("OSLOG-"), logged)
		XCTAssertTrue(String(decoding: original.fileHandleForReading.availableData, as: UTF8.self).contains("OSLOG-1234ABCD"))
	}
}
