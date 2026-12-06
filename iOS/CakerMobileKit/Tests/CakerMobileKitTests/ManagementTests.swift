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


final class VirtualMachineDraftOptionsTests: XCTestCase {
	func testAlwaysSendsIfnamesAndDynamicPortForwarding() {
		let request = VirtualMachineDraft(name: "vm", image: "https://x/y.img").request

		// caked turns ifnames off when the request doesn't carry it.
		XCTAssertTrue(request.hasIfnames)
		XCTAssertTrue(request.ifnames)
		XCTAssertTrue(request.hasDynamicPortForwarding)
		XCTAssertFalse(request.dynamicPortForwarding)
		XCTAssertFalse(VirtualMachineDraft(name: "vm", image: "https://x/y.img", ifnames: false).request.ifnames)
	}

	func testSeamlessIsForLinuxGuestsOnly() {
		var linux = VirtualMachineDraft(name: "vm", image: "https://x/ubuntu.img", seamless: true)

		XCTAssertTrue(linux.supportsSeamless)
		XCTAssertTrue(linux.request.seamless)

		linux.imageSource = .ipsw
		XCTAssertFalse(linux.supportsSeamless)
		XCTAssertFalse(linux.request.hasSeamless)

		let windows = VirtualMachineDraft(name: "vm", image: "https://x/Win11_25H2_English_Arm64_v2.iso", imageSource: .iso, seamless: true)

		XCTAssertTrue(windows.isWindows)
		XCTAssertFalse(windows.supportsSeamless)
		XCTAssertFalse(windows.request.hasSeamless)
	}

	func testSuspendableIsForMacOSGuestsOnly() {
		XCTAssertTrue(VirtualMachineDraft(name: "mac", image: "https://x/m.ipsw", imageSource: .ipsw, suspendable: true).request.suspendable)
		XCTAssertFalse(VirtualMachineDraft(name: "vm", image: "https://x/y.img", suspendable: true).request.hasSuspendable)
	}

	func testTemplateAndVariablesAreSentForAnUnattendedIso() throws {
		let draft = VirtualMachineDraft(
			name: "deb", image: "https://x/debian.iso", imageSource: .iso, user: "fred", password: "pw", sshPasswordAuthentication: true,
			provisionTemplate: "boot_command: []\n", provisionVariables: [ProvisionVariable(key: "a", value: "1"), ProvisionVariable(key: "redhat_password", value: "x")])

		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.request.provisionTemplate, Data("boot_command: []\n".utf8))
		XCTAssertEqual(draft.request.provisionVars, "a=1|redhat_password=x")
	}

	func testTemplateAndVariablesAreNotSentWithoutUnattendedInstall() {
		var draft = VirtualMachineDraft(
			name: "deb", image: "https://x/debian.iso", imageSource: .iso, user: "fred", autoinstall: false, provisionTemplate: "x: 1", provisionVariables: [ProvisionVariable(key: "a", value: "1")])

		XCTAssertFalse(draft.request.hasProvisionTemplate)
		XCTAssertFalse(draft.request.hasProvisionVars)

		draft = VirtualMachineDraft(name: "vm", image: "https://x/y.img", provisionTemplate: "x: 1", provisionVariables: [ProvisionVariable(key: "a", value: "1")])
		XCTAssertFalse(draft.request.hasProvisionTemplate)
		XCTAssertFalse(draft.request.hasProvisionVars)
	}

	func testMacOSInstallsTakeVariablesButNoTemplate() {
		let draft = VirtualMachineDraft(
			name: "mac", image: "https://x/m.ipsw", imageSource: .ipsw, password: "p", sshPasswordAuthentication: true, provisionTemplate: "x: 1",
			provisionVariables: [ProvisionVariable(key: "a", value: "1")])

		XCTAssertFalse(draft.request.hasProvisionTemplate)
		XCTAssertEqual(draft.request.provisionVars, "a=1")
	}

	func testVariableRules() {
		XCTAssertNil(ProvisionVariable(key: "a", value: "b c").problem)
		XCTAssertNotNil(ProvisionVariable(key: "", value: "x").problem)
		XCTAssertNotNil(ProvisionVariable(key: "a=b", value: "x").problem)
		XCTAssertNotNil(ProvisionVariable(key: "a", value: "x|y").problem)
		XCTAssertNotNil(ProvisionVariable(key: "a b", value: "x").problem)
		XCTAssertTrue(ProvisionVariable(key: "Redhat_Password", value: "x").isSecret)

		var draft = VirtualMachineDraft(name: "deb", image: "https://x/debian.iso", imageSource: .iso, user: "fred", password: "pw", sshPasswordAuthentication: true)

		draft.provisionVariables = [ProvisionVariable(key: "a", value: "1"), ProvisionVariable(key: "a", value: "2")]
		XCTAssertNotNil(draft.problem)
		draft.provisionVariables = [ProvisionVariable(key: "a=", value: "1")]
		XCTAssertNotNil(draft.problem)
		draft.provisionVariables = []
		draft.provisionTemplate = String(repeating: "x", count: VirtualMachineDraft.maximumTemplateBytes + 1)
		XCTAssertNotNil(draft.problem)
	}

	func testBlankVariableRowsAreIgnored() {
		let draft = VirtualMachineDraft(
			name: "deb", image: "https://x/debian.iso", imageSource: .iso, user: "fred", password: "pw", sshPasswordAuthentication: true,
			provisionVariables: [ProvisionVariable(), ProvisionVariable(key: "a", value: "1"), ProvisionVariable()])

		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.request.provisionVars, "a=1")
		XCTAssertEqual(draft.usedProvisionVariables.count, 1)
	}

	func testStoreKeepsVariables() throws {
		let suite = try XCTUnwrap(UserDefaults(suiteName: "ProvisionVariableStoreTests-\(UUID().uuidString)"))
		let store = ProvisionVariableStore(defaults: suite)

		XCTAssertEqual(store.load(), [])

		let variables = [ProvisionVariable(key: "a", value: "1"), ProvisionVariable(key: "b", value: "2")]

		store.save(variables)
		XCTAssertEqual(store.load(), variables)
	}
}


final class VirtualMachineDraftHardwareTests: XCTestCase {
	func testForwardedPortsAndMountsGoOnTheWire() {
		let draft = VirtualMachineDraft(
			name: "vm", image: "https://x/y.img",
			portForwards: [PortForward(host: "8080", guest: "80"), PortForward(host: "5353", guest: "", proto: .udp), PortForward()],
			directoryShares: [DirectoryShare(source: "~/Projects", destination: "/mnt/p", readOnly: true), DirectoryShare(source: "/Users/me/data"), DirectoryShare()])

		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.request.forwardedPort, "8080:80/tcp|5353:5353/udp")
		XCTAssertEqual(draft.request.mounts, "~/Projects:/mnt/p,ro|/Users/me/data")
	}

	func testNothingIsSentWhenNothingIsSet() {
		let request = VirtualMachineDraft(name: "vm", image: "https://x/y.img").request

		XCTAssertFalse(request.hasForwardedPort)
		XCTAssertFalse(request.hasMounts)
		XCTAssertFalse(request.hasScreenSize)
		XCTAssertFalse(request.hasDiskFormat)
	}

	func testDisplaySizeIsSentAndChecked() {
		var draft = VirtualMachineDraft(name: "vm", image: "https://x/y.img", displaySize: DisplaySize(width: 1920, height: 1080))

		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.request.screenSize.width, 1920)
		XCTAssertEqual(draft.request.screenSize.height, 1080)

		draft.displaySize = DisplaySize(width: 100, height: 1080)
		XCTAssertNotNil(draft.problem)
	}

	func testDiskFormatIsForInstallersOnly() {
		XCTAssertEqual(VirtualMachineDraft(name: "vm", image: "https://x/d.iso", imageSource: .iso, autoinstall: false, diskFormat: .asifDisk).request.diskFormat, .asifDisk)
		XCTAssertEqual(VirtualMachineDraft(name: "mac", image: "https://x/m.ipsw", imageSource: .ipsw, autoinstall: false, diskFormat: .rawDisk).request.diskFormat, .rawDisk)
		XCTAssertFalse(VirtualMachineDraft(name: "vm", image: "https://x/y.img", diskFormat: .asifDisk).request.hasDiskFormat)
		XCTAssertFalse(VirtualMachineDraft(name: "vm", image: "https://x/d.iso", imageSource: .iso, autoinstall: false).request.hasDiskFormat)
	}

	func testPortRules() {
		XCTAssertNil(PortForward(host: "80").problem)
		XCTAssertNil(PortForward(host: "65535", guest: "1", proto: .both).problem)
		XCTAssertNotNil(PortForward(host: "0").problem)
		XCTAssertNotNil(PortForward(host: "65536").problem)
		XCTAssertNotNil(PortForward(host: "80", guest: "x").problem)
		XCTAssertNotNil(PortForward(host: "", guest: "80").problem)
		XCTAssertNil(PortForward().problem)

		let twice = VirtualMachineDraft(name: "vm", image: "https://x/y.img", portForwards: [PortForward(host: "80"), PortForward(host: "80", guest: "8080")])

		XCTAssertNotNil(twice.problem)
	}

	func testMountRules() {
		XCTAssertNil(DirectoryShare(source: "~").problem)
		XCTAssertNil(DirectoryShare(source: "/Users/me", destination: "/mnt/x").problem)
		XCTAssertNotNil(DirectoryShare(source: "relative/path").problem)
		XCTAssertNotNil(DirectoryShare(source: "", destination: "/mnt").problem)
		XCTAssertNotNil(DirectoryShare(source: "/a:b").problem)
		XCTAssertNotNil(DirectoryShare(source: "/a,b").problem)
		XCTAssertNil(DirectoryShare().problem)
	}
}


final class KnownServiceTests: XCTestCase {
	func testEveryServiceMakesAValidForward() {
		XCTAssertFalse(KnownService.all.isEmpty)

		for service in KnownService.all {
			let forward = PortForward(service: service, avoiding: [])

			XCTAssertNil(forward.problem, service.name)
			XCTAssertEqual(forward.proto, service.proto)

			if service.isSocket {
				XCTAssertEqual(forward.kind, .socket, service.name)
			} else {
				XCTAssertEqual(forward.guest, String(service.guestPort))
			}
		}
	}

	func testIdsAreUniqueAndEveryCategoryHasServices() {
		XCTAssertEqual(Set(KnownService.all.map(\.id)).count, KnownService.all.count)

		for category in KnownService.Category.allCases {
			XCTAssertFalse(KnownService.services(in: category).isEmpty, "\(category)")
		}
	}

	func testPrivilegedPortsAreMovedOnTheMac() {
		for service in KnownService.all where service.isSocket == false && service.guestPort < 1024 {
			XCTAssertGreaterThanOrEqual(service.suggestedHostPort, 1024, service.name)
		}

		XCTAssertEqual(KnownService.all.first { $0.name == "SSH" }?.suggestedHostPort, 2222)
		XCTAssertEqual(KnownService.all.first { $0.name == "HTTP" }?.suggestedHostPort, 8080)
		XCTAssertEqual(KnownService.all.first { $0.name == "PostgreSQL" }?.suggestedHostPort, 5432)
	}

	func testATakenPortOfTheMacIsSkipped() throws {
		let ssh = try XCTUnwrap(KnownService.all.first { $0.name == "SSH" })

		XCTAssertEqual(PortForward(service: ssh, avoiding: [2222]).host, "2223")
		XCTAssertEqual(PortForward(service: ssh, avoiding: [2222, 2223]).host, "2224")
	}

	func testForwardedServicesDoNotCollideWithEachOther() {
		var forwards: [PortForward] = []

		for service in KnownService.all {
			forwards.append(PortForward(service: service, avoiding: Set(forwards.compactMap { Int($0.host) })))
		}

		let draft = VirtualMachineDraft(name: "vm", image: "https://x/y.img", portForwards: forwards)

		XCTAssertNil(draft.problem)
	}
}


final class SocketForwardTests: XCTestCase {
	func testSocketGoesOnTheWireLikeTheCLIWritesIt() {
		let draft = VirtualMachineDraft(
			name: "vm", image: "https://x/y.img",
			portForwards: [PortForward(host: "8080", guest: "80"), PortForward(hostPath: "~/.docker/run/docker.sock", guestPath: "/var/run/docker.sock"), PortForward(hostPath: "/tmp/dns.sock", guestPath: "/run/dns.sock", proto: .udp)])

		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.request.forwardedPort, "8080:80/tcp|tcp:~/.docker/run/docker.sock:/var/run/docker.sock|udp:/tmp/dns.sock:/run/dns.sock")
	}

	func testSocketRules() {
		XCTAssertNil(PortForward(hostPath: "~/a.sock", guestPath: "/run/a.sock").problem)
		XCTAssertNotNil(PortForward(hostPath: "", guestPath: "/run/a.sock").problem)
		XCTAssertNotNil(PortForward(hostPath: "/a.sock", guestPath: "").problem)
		XCTAssertNotNil(PortForward(hostPath: "a.sock", guestPath: "/run/a.sock").problem)
		XCTAssertNotNil(PortForward(hostPath: "/a.sock", guestPath: "run/a.sock").problem)
		XCTAssertNotNil(PortForward(hostPath: "/a:b.sock", guestPath: "/run/a.sock").problem)
		XCTAssertNotNil(PortForward(hostPath: "/a.sock", guestPath: "/run/a.sock", proto: .both).problem)
		XCTAssertNotNil(PortForward(hostPath: "/" + String(repeating: "a", count: PortForward.maximumPathBytes), guestPath: "/run/a.sock").problem)
		XCTAssertNil(PortForward(hostPath: "", guestPath: "").problem)
		XCTAssertTrue(PortForward(hostPath: "", guestPath: "").isBlank)
	}

	func testTheSameSocketOfTheMacTwiceIsRefused() {
		let draft = VirtualMachineDraft(
			name: "vm", image: "https://x/y.img",
			portForwards: [PortForward(hostPath: "/tmp/a.sock", guestPath: "/run/a.sock"), PortForward(hostPath: "/tmp/a.sock", guestPath: "/run/b.sock")])

		XCTAssertNotNil(draft.problem)
	}
}


final class CreateRequirementsTests: XCTestCase {
	private func draft(_ change: (inout VirtualMachineDraft) -> Void = { _ in }) -> VirtualMachineDraft {
		var draft = VirtualMachineDraft(name: "vm", image: "https://x/y.img")

		change(&draft)

		return draft
	}

	func testAValidDraftCanBeCreated() {
		XCTAssertNil(draft().problem(existingNames: ["other"]))
	}

	func testAnExistingNameBlocks() {
		XCTAssertNotNil(draft().problem(existingNames: ["vm"]))
	}

	func testTheUserMustBeValid() {
		XCTAssertNotNil(draft { $0.user = "" }.problem)
		XCTAssertNotNil(draft { $0.user = "1fred" }.problem)
		XCTAssertNotNil(draft { $0.user = "fr ed" }.problem)
		XCTAssertNotNil(draft { $0.user = String(repeating: "a", count: 33) }.problem)
		XCTAssertNil(draft { $0.user = "fred_2" }.problem)
	}

	func testThePublicKeyMustLookLikeOne() {
		XCTAssertNil(draft { $0.sshAuthorizedKey = "" }.problem)
		XCTAssertNil(draft { $0.sshAuthorizedKey = "ssh-ed25519 AAAAC3Nza me@mac" }.problem)
		XCTAssertNil(draft { $0.sshAuthorizedKey = "ssh-ed25519 AAAA a\necdsa-sha2-nistp256 BBBB b\n" }.problem)
		XCTAssertNotNil(draft { $0.sshAuthorizedKey = "~/.ssh/id_ed25519.pub" }.problem)
		XCTAssertNotNil(draft { $0.sshAuthorizedKey = "ssh-ed25519" }.problem)
		XCTAssertNotNil(draft { $0.sshAuthorizedKey = "ssh-ed25519 AAAA a\nnot a key" }.problem)
	}

	func testAnImageIsRequired() {
		XCTAssertNotNil(draft { $0.image = "" }.problem)
		XCTAssertNil(draft { $0.image = ""; $0.catalogID = "ubuntu2604" }.problem)
	}
}
