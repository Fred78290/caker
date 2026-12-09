//
//  AppStoreGuestDNSTests.swift
//  CakerTests
//

import Foundation
import XCTest

@testable import CakedLib

final class AppStoreGuestDNSTests: XCTestCase {
	private func syntaxIsValid(_ script: String) throws -> Bool {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sh")

		defer { try? FileManager.default.removeItem(at: url) }

		try script.write(to: url, atomically: true, encoding: .utf8)

		let process = Process()

		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-n", url.path(percentEncoded: false)]

		try process.run()
		process.waitUntilExit()

		return process.terminationStatus == 0
	}

	func testFragmentsAreEmptyInTheFullBuildAndCompleteInTheAppStoreBuild() throws {
		let cloud = AppStoreGuestDNS.cloudInitFragment(domain: "compose.internal", ip: "192.168.32.1", port: "28053")
		let ssh = AppStoreGuestDNS.sshFragment(domain: "compose.internal", ip: "192.168.32.1", port: "28053")

		if AppStoreGuestDNS.needsGuestWiring {
			for fragment in [cloud, ssh] {
				XCTAssertTrue(fragment.contains("COMPOSEDONS_DOMAIN_SUFFIX=\"compose.internal\""))
				XCTAssertTrue(fragment.contains("COMPOSEDONS_DNS_IP=\"192.168.32.1\""))
				XCTAssertTrue(fragment.contains("COMPOSEDONS_DNS_PORT=\"28053\""))
				XCTAssertTrue(fragment.contains("dnsmasq"))
				XCTAssertTrue(try syntaxIsValid(fragment), fragment)
			}
		} else {
			XCTAssertEqual(cloud, "")
			XCTAssertEqual(ssh, "")
		}
	}

	func testInstallScriptsRenderToValidShellInBothBuilds() throws {
		let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/cakedlib/Resources")
		let fragment = AppStoreGuestDNS.cloudInitFragment(domain: "compose.internal", ip: "192.168.32.1", port: "28053")
		let cloud = String(format: try String(contentsOf: directory.appendingPathComponent("cloudinit-install-cakeagent.sh"), encoding: .utf8), "5000", "", "ca", "key", "pem", "0123abcd", fragment)
		let ssh = String(
			format: try String(contentsOf: directory.appendingPathComponent("ssh-install-cakeagent.sh"), encoding: .utf8), "admin", "snapshot", "5000", "", "ssh-rsa AAAA", "ca", "pem", "key",
			AppStoreGuestDNS.sshFragment(domain: "compose.internal", ip: "192.168.32.1", port: "28053"), "aGFzaA==")

		XCTAssertTrue(try syntaxIsValid(cloud))
		XCTAssertTrue(try syntaxIsValid(ssh))
		XCTAssertEqual(cloud.contains("dnsmasq"), fragment.isEmpty == false)
		XCTAssertEqual(ssh.contains("dnsmasq"), fragment.isEmpty == false)
		XCTAssertFalse(cloud.contains("%@") || ssh.contains("%9$@") || ssh.contains("%10$@"), "every placeholder is filled")
	}

	/// Runs the "certificates check" block of the rendered SSH install script against files in a temporary directory and
	/// returns its `CERTS_CHANGED` verdict.
	private func certificatesChanged(guest: (ca: String?, server: String?, key: String?), installed: (ca: String, server: String, key: String), guestHash: String? = "HASH") throws -> String {
		let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/cakedlib/Resources")
		let rendered = String(
			format: try String(contentsOf: directory.appendingPathComponent("ssh-install-cakeagent.sh"), encoding: .utf8), "admin", "snapshot", "5000", "", "ssh-rsa AAAA", "ca", "pem", "key", "", "aGFzaA==")
		let begin = try XCTUnwrap(rendered.range(of: "# BEGIN certificates check"))
		let end = try XCTUnwrap(rendered.range(of: "# END certificates check"))
		let block = String(rendered[begin.lowerBound..<end.upperBound])

		let certs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

		try FileManager.default.createDirectory(at: certs, withIntermediateDirectories: true)

		defer { try? FileManager.default.removeItem(at: certs) }

		for (name, content) in [("ca.pem", guest.ca), ("server.pem", guest.server), ("server.key", guest.key), ("magic.sha256", guestHash)] {
			if let content {
				try content.write(to: certs.appendingPathComponent(name), atomically: true, encoding: .utf8)
			}
		}

		func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

		let script = """
			CA="\(certs.path(percentEncoded: false))/ca.pem"
			SERVER="\(certs.path(percentEncoded: false))/server.pem"
			KEY="\(certs.path(percentEncoded: false))/server.key"
			CA_CERT="\(b64(installed.ca))"
			SERVER_CERT="\(b64(installed.server))"
			SERVER_KEY="\(b64(installed.key))"
			MAGIC="\(certs.path(percentEncoded: false))/magic.sha256"
			MAGIC_HASH="\(b64("HASH"))"
			set -e
			\(block)
			echo "$CERTS_CHANGED"
			"""
		let process = Process()
		let pipe = Pipe()

		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-c", script]
		process.standardOutput = pipe
		process.standardError = FileHandle.nullDevice

		try process.run()

		let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

		process.waitUntilExit()

		XCTAssertEqual(process.terminationStatus, 0)

		return output.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	/// A certificate-only update (same version, same flags) takes the "updating" branch: all three files are written whatever
	/// they hold, then the stopped agent is started again.
	func testCertificateOnlyUpdateRewritesAllThreeFilesThenStartsTheAgent() throws {
		let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/cakedlib/Resources")
		let script = String(
			format: try String(contentsOf: directory.appendingPathComponent("ssh-install-cakeagent.sh"), encoding: .utf8), "admin", "snapshot", "5000", "", "ssh-rsa AAAA", "ca", "pem", "key", "", "aGFzaA==")

		let skip = try XCTUnwrap(script.range(of: "test ${CERTS_CHANGED} -eq 0"))
		let updating = try XCTUnwrap(script.range(of: "CakeAgent already installed, updating", range: skip.upperBound..<script.endIndex))
		let stop = try XCTUnwrap(script.range(of: "cakeagent service stop", range: updating.upperBound..<script.endIndex))
		let ca = try XCTUnwrap(script.range(of: "base64 -d > \"${CA}\"", range: stop.upperBound..<script.endIndex))
		let server = try XCTUnwrap(script.range(of: "base64 -d > \"${SERVER}\"", range: ca.upperBound..<script.endIndex))
		let key = try XCTUnwrap(script.range(of: "base64 -d > \"${KEY}\"", range: server.upperBound..<script.endIndex))
		let start = try XCTUnwrap(script.range(of: "/usr/local/bin/cakeagent service start", range: key.upperBound..<script.endIndex))

		XCTAssertNotNil(script.range(of: "base64 -d > \"${MAGIC}\"", range: key.upperBound..<start.lowerBound), "the password's hash is written before the agent starts again")
		XCTAssertTrue(skip.lowerBound < updating.lowerBound, "a certificate difference leaves the skip branch")
		XCTAssertTrue(script[key.upperBound..<start.lowerBound].contains("UPDATE -eq 1") && script[key.upperBound..<start.lowerBound].contains("FLAGS_CHANGED -eq 0"), "same flags: the stopped agent is started again once the files are written")
	}

	/// A failed download must not leave the agent stopped, and an update that keeps the same executable needs no download.
	func testUpdateDownloadsBeforeStoppingTheAgentAndOnlyWhenTheVersionChanges() throws {
		let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/cakedlib/Resources")
		let script = String(
			format: try String(contentsOf: directory.appendingPathComponent("ssh-install-cakeagent.sh"), encoding: .utf8), "admin", "snapshot", "5000", "", "ssh-rsa AAAA", "ca", "pem", "key", "", "aGFzaA==")

		let guardEnd = try XCTUnwrap(script.range(of: "CakeAgent already installed, updating"))
		let download = try XCTUnwrap(script.range(of: "Downloading CakeAgent from", range: guardEnd.upperBound..<script.endIndex))
		let failed = try XCTUnwrap(script.range(of: "Failed to download CakeAgent", range: download.upperBound..<script.endIndex))
		let stop = try XCTUnwrap(script.range(of: "cakeagent service stop", range: failed.upperBound..<script.endIndex))
		let move = try XCTUnwrap(script.range(of: "mv /tmp/cakeagent /usr/local/bin/cakeagent", range: stop.upperBound..<script.endIndex))

		XCTAssertNil(script[guardEnd.upperBound..<download.lowerBound].range(of: "service stop"), "the agent keeps running until the new executable is there")
		XCTAssertTrue(script[guardEnd.upperBound..<download.lowerBound].contains("SAME_VERSION} -eq 0"), "the same executable is not downloaded again")
		XCTAssertTrue(script[stop.upperBound..<move.lowerBound].contains("SAME_VERSION} -eq 0"), "the same executable is not replaced")
		XCTAssertTrue(script[download.upperBound..<failed.lowerBound].contains("curl -fL"), "an HTTP error is a failed download, not an agent")
		XCTAssertTrue(script[failed.upperBound..<stop.lowerBound].contains("test ! -s /tmp/cakeagent") || script[download.upperBound..<failed.upperBound].contains("test ! -s /tmp/cakeagent"), "an empty download is a failed download")
		XCTAssertTrue(try syntaxIsValid(script))
	}

	func testInstallScriptReinstallsWhenTheGuestHoldsAnotherCA() throws {
		let same = (ca: "CA PEM\n", server: "SERVER PEM\n", key: "KEY PEM\n")

		// The guest already has exactly what the host presents: nothing to do
		XCTAssertEqual(try certificatesChanged(guest: same, installed: same), "0")

		// Another CA (the guest was installed from another cake home), the same version: it must be reinstalled
		XCTAssertEqual(try certificatesChanged(guest: (ca: "OLD CA\n", server: same.server, key: same.key), installed: same), "1")
		XCTAssertEqual(try certificatesChanged(guest: (ca: same.ca, server: "OLD SERVER\n", key: same.key), installed: same), "1")
		XCTAssertEqual(try certificatesChanged(guest: (ca: same.ca, server: same.server, key: "OLD KEY\n"), installed: same), "1")

		// Certificates missing from the guest
		XCTAssertEqual(try certificatesChanged(guest: (ca: nil, server: nil, key: nil), installed: same), "1")

		// A guest installed before passwords, or holding another one: reinstalled although its certificates match
		XCTAssertEqual(try certificatesChanged(guest: same, installed: same, guestHash: nil), "1")
		XCTAssertEqual(try certificatesChanged(guest: same, installed: same, guestHash: "OTHER"), "1")
	}
}
