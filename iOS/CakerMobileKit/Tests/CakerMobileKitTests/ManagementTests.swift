import CakedProtocol
import Foundation
import XCTest

@testable import CakerMobileKit

final class ImageReferenceTests: XCTestCase {
	func testSourcesLikeCakectlRemoteValidation() throws {
		XCTAssertEqual(try ImageReference.source(of: "https://cloud-images.ubuntu.com/x/ubuntu-arm64.img"), .cloud)
		XCTAssertEqual(try ImageReference.source(of: "https://mirror.example/debian-13-arm64-netinst.iso"), .iso)
		XCTAssertEqual(try ImageReference.source(of: "https://updates.cdn-apple.com/UniversalMac_26.0_Restore.ipsw"), .ipsw)
		XCTAssertEqual(try ImageReference.source(of: "oci://ghcr.io/cirruslabs/ubuntu:latest"), .oci)
		XCTAssertEqual(try ImageReference.source(of: "template://my-template"), .template)
		XCTAssertEqual(try ImageReference.source(of: "images:alpine/3.21"), .stream)
		XCTAssertEqual(try ImageReference.source(of: "qcow2://cloud-images.ubuntu.com/noble.img"), .cloud)
	}

	func testRefusesLocalFilesAndGarbage() {
		XCTAssertThrowsError(try ImageReference.source(of: "")) { XCTAssertEqual($0 as? ImageReferenceError, .empty) }
		XCTAssertThrowsError(try ImageReference.source(of: "/Users/me/disk.img")) { XCTAssertEqual($0 as? ImageReferenceError, .local) }
		XCTAssertThrowsError(try ImageReference.source(of: "file:///tmp/x.iso")) { XCTAssertEqual($0 as? ImageReferenceError, .local) }
		XCTAssertThrowsError(try ImageReference.source(of: "not an image")) { XCTAssertEqual($0 as? ImageReferenceError, .malformed) }
	}
}

final class VirtualMachineDraftTests: XCTestCase {
	func testNameAndImageAreRequired() {
		XCTAssertNotNil(VirtualMachineDraft(name: "", image: "https://x/y.img").problem)
		XCTAssertNotNil(VirtualMachineDraft(name: "bad/name", image: "https://x/y.img").problem)
		XCTAssertNotNil(VirtualMachineDraft(name: "vm", image: " ").problem)
		XCTAssertNil(VirtualMachineDraft(name: "vm-1", image: "https://x/y.img").problem)
		XCTAssertNil(VirtualMachineDraft(name: "vm", catalogID: "ubuntu2604").problem)
	}

	func testInstallerNeedsPasswordAndSSHPassword() {
		var draft = VirtualMachineDraft(name: "deb", image: "https://x/debian.iso", imageSource: .iso, user: "fred")

		XCTAssertNotNil(draft.problem)
		draft.password = "secret"
		XCTAssertNotNil(draft.problem)
		draft.sshPasswordAuthentication = true
		XCTAssertNil(draft.problem)
		draft.user = "admin"
		XCTAssertNotNil(draft.problem, "Debian refuses the admin user")
		draft.autoinstall = false
		XCTAssertNil(draft.problem, "no unattended install, no SSH login")
	}

	func testRequestMapping() {
		let draft = VirtualMachineDraft(name: "mac", image: "https://x/m.ipsw", catalogID: "macos26", imageSource: .ipsw, cpuCount: 4, memoryMiB: 8192, diskGiB: 20, password: "p", sshPasswordAuthentication: true)
		let request = draft.request

		XCTAssertEqual(request.name, "mac")
		XCTAssertEqual(request.cpu, 4)
		XCTAssertEqual(request.memory, 8192)
		XCTAssertEqual(request.diskSize, 40, "macOS needs at least 40 GiB")
		XCTAssertEqual(request.imageSource, .ipsw)
		XCTAssertEqual(request.imageID, "macos26")
		XCTAssertTrue(request.autoinstall)
		XCTAssertEqual(request.password, "p")
		XCTAssertFalse(request.hasSshAuthorizedKey)

		let cloud = VirtualMachineDraft(name: "u", image: "https://x/u.img").request

		XCTAssertFalse(cloud.autoinstall, "only installers are installed unattended")
		XCTAssertFalse(cloud.hasPassword)
		XCTAssertFalse(cloud.hasImageID)
	}
}

final class NetworkDraftTests: XCTestCase {
	func testValidation() {
		XCTAssertNil(NetworkDraft(name: "lab").problem)
		XCTAssertNotNil(NetworkDraft(name: "").problem)
		XCTAssertNotNil(NetworkDraft(name: "default").problem)
		XCTAssertNotNil(NetworkDraft(name: "lab", gateway: "192.168.1").problem)
		XCTAssertNotNil(NetworkDraft(name: "lab", netmask: "255.255.255.256").problem)
	}

	func testRequest() {
		let request = NetworkDraft(name: "lab", mode: .host, dhcpLease: 600, dns: false).request

		XCTAssertEqual(request.command, .new)
		XCTAssertEqual(request.create.name, "lab")
		XCTAssertEqual(request.create.mode, .host)
		XCTAssertEqual(request.create.dhcpLease, 600)
		XCTAssertFalse(request.create.dns)
	}
}

final class CachedImageTests: XCTestCase {
	func testBuildSources() {
		XCTAssertEqual(CachedImage(type: "cloud-images", name: "n", fqn: ["qcow2://h/n.img"]).buildSource, .cloud)
		XCTAssertEqual(CachedImage(type: "iso", name: "n", fqn: ["iso://h/n.iso"]).buildSource, .iso)
		XCTAssertEqual(CachedImage(type: "oci", name: "n", fqn: ["oci://n"]).buildSource, .oci)
		XCTAssertEqual(CachedImage(type: "simplestream", name: "n", fqn: ["remote://f"]).buildSource, .stream)
		XCTAssertNil(CachedImage(type: "raw-images", name: "n", fqn: []).buildSource)
		XCTAssertNil(CachedImage(type: "OCIs", name: "n", fqn: []).buildSource)
		XCTAssertEqual(CachedImage(type: "iso", name: "n", fqn: ["a", "b"]).id, "a")
	}
}

final class ComposeLibraryTests: XCTestCase {
	/// The Mac app's bundled library, the folder the iOS app bundles too.
	private var libraryURL: URL {
		URL(fileURLWithPath: #filePath)
			.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
			.appendingPathComponent("Sources/cakedlib/Resources/compose-library")
	}

	func testEveryBundledTemplateParses() throws {
		let files = try FileManager.default.contentsOfDirectory(at: libraryURL, includingPropertiesForKeys: nil).filter { $0.pathExtension == "yml" }
		let templates = ComposeLibrary.load(from: libraryURL)

		XCTAssertFalse(files.isEmpty)
		XCTAssertEqual(templates.count, files.count, "a template didn't parse")

		for template in templates {
			XCTAssertTrue(ComposeTemplate.isValidProjectName(template.projectName), "\(template.id): project name \(template.projectName)")
			XCTAssertFalse(template.compose.contains("# library-"), "\(template.id): the header must be stripped")
			XCTAssertTrue(template.compose.contains("services:"), template.id)
		}
	}

	func testRenameRewritesSelfReferences() throws {
		let template = try ComposeTemplate.parse("""
			# library-id: web
			# library-name: Web
			# library-category: Test
			# library-summary: s
			# library-tags: a, b
			name: web
			services:
			  app:
			    environment:
			      DB: db.web.compose.internal
			    post_commands:
			      - ping compose-web-db
			""")

		XCTAssertEqual(template.tags, ["a", "b"])

		let text = try template.composeText(projectName: "shop")

		XCTAssertTrue(text.hasPrefix("name: shop\n"))
		XCTAssertTrue(text.contains("db.shop.compose.internal"))
		XCTAssertTrue(text.contains("compose-shop-db"))
		XCTAssertEqual(try template.composeText(projectName: nil), template.compose)
		XCTAssertThrowsError(try template.composeText(projectName: "Bad_Name"))
	}

	func testMissingHeaderIsRefused() {
		XCTAssertThrowsError(try ComposeTemplate.parse("name: x\nservices: {}\n"))
	}
}

final class NetworkSettingsTests: XCTestCase {
	private let network = NetworkSummary(name: "lab", mode: "shared", gateway: "192.168.105.1/24", dhcpEnd: "192.168.105.254/24", dns: true)

	func testReadsTheNetworkCakedReports() {
		let settings = NetworkSettings(network)

		XCTAssertEqual(settings.gateway, "192.168.105.1")
		XCTAssertEqual(settings.netmask, "255.255.255.0")
		XCTAssertEqual(settings.dhcpEnd, "192.168.105.254")
		XCTAssertNil(settings.dhcpLease)
		XCTAssertTrue(settings.dns)
		XCTAssertNil(settings.problem)
	}

	func testRequestCarriesOnlyWhatChanged() throws {
		let previous = NetworkSettings(network)
		var settings = previous

		XCTAssertNil(settings.request(name: "lab", previous: previous))

		settings.dhcpEnd = "192.168.105.200"
		settings.dns = false

		let request = try XCTUnwrap(settings.request(name: "lab", previous: previous))

		XCTAssertEqual(request.command, .set)
		XCTAssertEqual(request.configure.name, "lab")
		XCTAssertEqual(request.configure.dhcpEnd, "192.168.105.200")
		XCTAssertTrue(request.configure.hasDns)
		XCTAssertFalse(request.configure.dns)
		XCTAssertFalse(request.configure.hasGateway)
		XCTAssertFalse(request.configure.hasNetmask)
		XCTAssertFalse(request.configure.hasDhcpLease)
	}

	func testProblems() {
		var settings = NetworkSettings(network)

		settings.dhcpEnd = "192.168.105.1"
		XCTAssertNotNil(settings.problem, "end before the start")

		settings.dhcpEnd = "192.168.106.20"
		XCTAssertNotNil(settings.problem, "end outside the network")

		settings.dhcpEnd = "192.168.105.20"
		settings.netmask = "255.0.255.0"
		XCTAssertNotNil(settings.problem, "not a mask")

		settings.netmask = "255.255.255.0"
		settings.dhcpLease = 0
		XCTAssertNotNil(settings.problem, "lease")

		settings.dhcpLease = 3600
		XCTAssertNil(settings.problem)
	}

	func testDefaultDhcpEndIsTheLastUsableAddress() {
		XCTAssertEqual(NetworkSettings.defaultDhcpEnd(gateway: "10.0.4.1", netmask: "255.255.255.0"), "10.0.4.254")
		XCTAssertEqual(NetworkSettings.defaultDhcpEnd(gateway: "172.16.0.1", netmask: "255.255.0.0"), "172.16.255.254")
		XCTAssertNil(NetworkSettings.defaultDhcpEnd(gateway: "10.0.4.1", netmask: "255.255.255.255"))
	}

	func testWhichNetworksCanBeEdited() {
		XCTAssertTrue(network.canBeEdited)
		XCTAssertFalse(NetworkSummary(name: "default", mode: "shared").canBeEdited)
		XCTAssertFalse(NetworkSummary(name: "en0", mode: "bridged", managed: false).canBeEdited)
		XCTAssertFalse(NetworkSummary(name: "lab", mode: "host", activeUsers: 1).canBeEdited)
		XCTAssertNotNil(NetworkSummary(name: "lab", mode: "host", activeUsers: 1).editBlocker)
		XCTAssertEqual(NetworkSummary(name: "default", mode: "nat").editBlocker, NetworkSummary(name: "default", mode: "shared").editBlocker, "the default network says why, whatever its mode")
		XCTAssertNil(network.editBlocker)
	}
}
