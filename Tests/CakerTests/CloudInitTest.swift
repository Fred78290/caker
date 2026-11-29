import CakeAgentLib
import Combine
import NIOCore
import NIOPortForwarding
import NIOPosix
import XCTest
import System

@testable import CakedLib
@testable import GRPCLib

let ubuntuCloudImage = "https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img"
let defaultSimpleStreamsServer = "https://images.linuxcontainers.org/"
let networkConfig =
	"""
	#cloud-config
	network:
	  version: 2
	  ethernets:
	    enp0s1:
	      match:
	        name: enp0s1
	      dhcp4: true
	      dhcp-identifier: mac
	      addresses:
	      - $$Shared_Net_Address$$/24
	      nameservers:
	        addresses:
	        - 8.8.8.8
	        search:
	        - aldunelabs.com
	"""

let userData =
	"""
	#cloud-config
	package_update: false
	package_upgrade: false
	timezone: Europe/Paris
	write_files:
	- content: |
	    apiVersion: kubelet.config.k8s.io/v1
	    kind: CredentialProviderConfig
	    providers:
	      - name: ecr-credential-provider
	        matchImages:
	          - "*.dkr.ecr.*.amazonaws.com"
	          - "*.dkr.ecr.*.amazonaws.cn"
	          - "*.dkr.ecr-fips.*.amazonaws.com"
	          - "*.dkr.ecr.us-iso-east-1.c2s.ic.gov"
	          - "*.dkr.ecr.us-isob-east-1.sc2s.sgov.gov"
	        defaultCacheDuration: "12h"
	        apiVersion: credentialprovider.kubelet.k8s.io/v1
	        args:
	          - get-credentials
	        env:
	          - name: AWS_ACCESS_KEY_ID 
	            value: HIDDEN
	          - name: AWS_SECRET_ACCESS_KEY
	            value: HIDDEN
	  owner: root:root
	  path: /var/lib/rancher/credentialprovider/config.yaml
	  permissions: '0644'
	runcmd:
	- hostnamectl set-hostname openstack-dev-k3s-worker-02
	"""

let uuid = UUID().uuidString.split(separator: "-").last!

struct ImdsHelper {
	static var imdsEnabled: Bool {
		get {
			do {
				let value = try Shell.exec(FilePath(Bundle.main.caked().path(percentEncoded: false)), arguments: ["get", "client.imds-enabled"])
				
				if let value = Int(value) {
					return value != 0
				}
				
				return Bool(value) ?? true
			} catch {
				Logger(self).error("Failed to get client.imds-enabled, \(error)")
				return true
			}
		}
		set {
			IMDSNetworkInterface.imdsEnabled = newValue

			do {
				_ = try Shell.exec(FilePath(Bundle.main.caked().path(percentEncoded: false)), arguments: ["set", "client.imds-enabled=\(newValue)"])
			} catch {
				Logger(self).error("Failed to set client.imds-enabled=\(newValue), \(error)")
			}
		}
	}

}

final class CloudInitTests: XCTestCase {
	let networkConfigPath: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("network-config.yaml").absoluteURL
	let userDataPath: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("user-data.yaml").absoluteURL
	let group: MultiThreadedEventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: System.coreCount)
	let noble_oci_image = "noble-oci-\(uuid)"
	let noble_qcow2_image = "noble-qcow2-\(uuid)"
	let noble_container_image = "noble-container-\(uuid)"
	let noble_lxd_image = "noble-lxd-\(uuid)"
	let noble_cloud_image = "noble-cloud-\(uuid)"
	let noble_must_fail_image = "noble-must-fail"
	static var imdsWasEnabled: Bool = true

	override class func setUp() {
		super.setUp()
		imdsWasEnabled = ImdsHelper.imdsEnabled
		ImdsHelper.imdsEnabled = false
	}

	override class func tearDown() {
		ImdsHelper.imdsEnabled = imdsWasEnabled
		super.tearDown()
	}

	override func setUp() {
		do {
			Logger.setLevel(.debug)
			var networkconfig = networkConfig
			let sharedNetAddress = try CloudInitTests.getSharedNetAddress().split(separator: ".")
			let sharedNetAddressStr = "\(sharedNetAddress[0]).\(sharedNetAddress[1]).\(sharedNetAddress[2]).10"

			networkconfig.replace("$$Shared_Net_Address$$", with: sharedNetAddressStr)

			try networkconfig.data(using: .ascii)?.write(to: networkConfigPath)
			try userData.data(using: .ascii)?.write(to: userDataPath)
		} catch {
			print(error)
			exit(1)
		}
	}

	override func tearDown() {
		let names = [noble_cloud_image, noble_qcow2_image, noble_oci_image, noble_container_image, noble_lxd_image, noble_must_fail_image]
		let storageLocation: StorageLocation = StorageLocation(runMode: .user)


		for name in names {
			if storageLocation.exists(name) {
				if let location: VMLocation = try? storageLocation.find(name) {
					try? location.delete()
				}
			}
		}

		try? group.syncShutdownGracefully()

	}

	/*
	 * Assume sudoer
	 */
	static func getSharedNetAddress() throws -> String {
		do {
			return try Shell.execute(to: "sudo defaults read /Library/Preferences/SystemConfiguration/com.apple.vmnet.plist Shared_Net_Address")
		} catch {
			Logger(self).error(error)
			throw error
		}
	}

	/*
	 * Helper to retrieve the correct finger print
	 */
	static func getFingerPrint(url: URL, product: String) throws -> String {
		do {
			return try Shell.execute(to: "curl -Ls \(url.absoluteString) | jq -r 'last(.products.\"\(product)\".versions|to_entries[]|.value.items.\"disk.qcow2\".sha256)' -r")
		} catch {
			Logger(self).error(error)

			throw error
		}
	}

	func testSimpleStreamsFindImage() async throws {
		if let linuxContainerURL: URL = URL(string: defaultSimpleStreamsServer) {
			let simpleStream: SimpleStreamProtocol = try await SimpleStreamProtocol(baseURL: linuxContainerURL, runMode: .user)
			let arch = Architecture.current().rawValue
			let fingerprint = try CloudInitTests.getFingerPrint(url: try simpleStream.GetImagesIndexURL(), product: "ubuntu:noble:\(arch):cloud")
			let image: LinuxContainerImage = try await simpleStream.GetImageAlias(alias: "ubuntu/noble/cloud", runMode: .user)

			XCTAssertEqual(image.fingerprint, fingerprint)

			let temporaryURL = try Home(runMode: .user).temporaryDirectory.appendingPathComponent("alpine.img").absoluteURL

			defer {
				try? temporaryURL.delete()
			}

			try await image.retrieveSimpleStreamImageAndConvert(to: temporaryURL, runMode: .user, progressHandler: ProgressObserver.progressHandler)

			print("saved to \(temporaryURL.path)")

			XCTAssert(FileManager.default.fileExists(atPath: temporaryURL.path), temporaryURL.path)
		}
	}

	func buildVM(name: String, image: String, imageSource: ImageSource?) async throws {
		let tempVMLocation: VMLocation = try VMLocation.tempDirectory(runMode: .user)
		let options = BuildOptions(
			name: name,
			cpu: 1,
			memory: 512,
			diskSize: 20,
			diskFormat: .raw,
			screenSize: .standard,
			attachedDisks: [],
			user: "admin",
			password: nil,
			mainGroup: "adm",
			otherGroups: ["sudo"],
			clearPassword: true,
			autostart: false,
			nested: true,
			suspendable: true,
			netIfnames: false,
			image: image,
			imageSource: imageSource,
			sshAuthorizedKey: NSString(string: "~/.ssh/id_rsa.pub").expandingTildeInPath,
			vendorData: nil,
			userData: self.userDataPath.path,
			networkConfig: self.networkConfigPath.path,
			displayRefit: true,
			forwardedPorts: [TunnelAttachement(host: 2022, guest: 22, proto: .tcp)],
			mounts: [],
			networks: [],
			sockets: [],
			consoleURL: nil,
			autoinstall: false,
			dynamicPortForwarding: false
		)

		_ = try await VMBuilder.buildVM(vmName: options.name, location: tempVMLocation, options: options, runMode: .user, queue: nil, progressHandler: ProgressObserver.progressHandler)

		XCTAssertNoThrow(try StorageLocation(runMode: .user).relocate(options.name, from: tempVMLocation))
	}

	func testBuildVMWithCloudImage() async throws {
		try await buildVM(name: noble_cloud_image, image: ubuntuCloudImage, imageSource: .qcow2)
	}

	func testBuildVMWithQCow2() async throws {
		let tmpQcow2 = try Home(runMode: .user).temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("qcow2")
		let tempLocation = try await CloudImageConverter.downloadRemoteFile(fromURL: URL(string: ubuntuCloudImage)!, toURL: tmpQcow2, runMode: .user, progressHandler: ProgressObserver.progressHandler)

		defer {
			try? tempLocation.delete()
			try? tmpQcow2.delete()
		}

		try await buildVM(name: noble_qcow2_image, image: "qcow2://\(tempLocation.path)", imageSource: .qcow2)
	}

	func testBuildVMWithOCI() async throws {
		try await buildVM(name: noble_oci_image, image: "ocis://ghcr.io/cirruslabs/ubuntu:latest", imageSource: .oci)
	}

	func testBuildVMWithContainer() async throws {
		try await buildVM(name: noble_container_image, image: "images:ubuntu/noble/cloud", imageSource: .stream)
	}

	func testBuildVMWithLXDContainers() async throws {
		try await buildVM(name: noble_lxd_image, image: "ubuntu:noble", imageSource: .stream)
	}

	func testBuildMustFail() async throws {
		do {
			try await buildVM(name: noble_must_fail_image, image: "zlib://devregistry.aldunelabs.com/ubuntu:latest", imageSource: nil)
			XCTFail("Error needs to be thrown")
		} catch {
		}
	}

	/// A VM needs this home's default network, and a home's default network can't start while another home's (the
	/// host's own `~/.cake`, on a runner that shares the Mac) uses the same subnet: its gateway address is then already
	/// on a host interface. The tests that boot a VM are skipped in that case rather than reported as failures.
	private func skipIfAnotherHomeRunsTheDefaultNetwork() throws {
		let ownHome = try Home(runMode: .user).cakeHomeDirectory.resolvingSymlinksInPath().path(percentEncoded: false)

		guard let otherHome = try Self.otherHomeRunningDefaultNetwork(ownHome: ownHome) else {
			return
		}

		// The CI overrides the default network (CAKED_DEFAULT_NETWORK_UUID/CIDR) so it can run beside the host's: only then,
		// and only when neither the UUID nor the subnet is the one the other home uses, can this home's network start.
		if Self.defaultNetworkConflictsWithOtherHome() == false {
			return
		}

		throw XCTSkip("The default network (\(BridgeAttachement.defaultNetworkGateway)) is already run by the cake home \(otherHome) on this host: this home's default network can't start")
	}

	/// Whether this process's effective default network (UUID and CIDR, after any environment override) would collide with
	/// the one another home runs. The other home is assumed to use the built-in UUID and the CIDR stored in the app group's
	/// own defaults (else the built-in one), as a `caked` started without test overrides does.
	private static func defaultNetworkConflictsWithOtherHome() -> Bool {
		if BridgeAttachement.defaultNetworkUUID.caseInsensitiveCompare(BridgeAttachement.builtinDefaultNetworkUUID) == .orderedSame {
			return true
		}

		let ownCIDR = CakedKeyConfig.defaultNetwork.string() ?? CakedKeyConfig.defaultNatNetwork
		let otherCIDR = UserDefaults(suiteName: "group.\(Utils.cakerSignature)")?.string(forKey: CakedKeyConfig.defaultNetwork.rawValue) ?? CakedKeyConfig.builtinDefaultNatNetwork

		return cidrsOverlap(ownCIDR, otherCIDR)
	}

	/// Two IPv4 CIDR blocks overlap when they agree on the bits of the shorter prefix. An unparsable block counts as overlapping.
	private static func cidrsOverlap(_ lhs: String, _ rhs: String) -> Bool {
		func parse(_ cidr: String) -> (base: UInt32, bits: UInt32)? {
			let parts = cidr.split(separator: "/")

			guard parts.count == 2, let base = VZSharedNetwork.ipv4Value(String(parts[0])), let bits = UInt32(parts[1]), bits <= 32 else {
				return nil
			}

			return (base, bits)
		}

		guard let lhs = parse(lhs), let rhs = parse(rhs) else {
			return true
		}

		let bits = min(lhs.bits, rhs.bits)
		let mask: UInt32 = bits == 0 ? 0 : UInt32.max << (32 - bits)

		return lhs.base & mask == rhs.base & mask
	}

	/// The cake home of a `caked networks start|run default` process of another home, if one runs on this host. vmnet refuses a
	/// second network with the default network's fixed UUID and subnet, and the bridge carrying the gateway address only exists
	/// while a guest is attached, so the process list is the reliable sign.
	private static func otherHomeRunningDefaultNetwork(ownHome: String) throws -> String? {
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(fileURLWithPath: "/bin/ps")
		process.arguments = ["-axww", "-o", "command="]
		process.standardOutput = output
		process.standardError = FileHandle.nullDevice

		try process.run()

		let data = output.fileHandleForReading.readDataToEndOfFile()

		process.waitUntilExit()

		let defaultHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cake").path(percentEncoded: false)

		for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
			let words = line.split(separator: " ").map(String.init)

			guard let command = words.firstIndex(where: { $0.hasSuffix("/caked") }), words.count > command + 2, words[command + 1] == "networks",
				["start", "run"].contains(words[command + 2]), words.contains(BridgeAttachement.defaultNetworkName)
			else {
				continue
			}

			let home = words.first(where: { $0.hasPrefix("--home=") }).map { String($0.dropFirst("--home=".count)) } ?? defaultHome
			let resolved = URL(fileURLWithPath: home).resolvingSymlinksInPath().path(percentEncoded: false)

			if resolved.trimmingCharacters(in: CharacterSet(charactersIn: "/")) != ownHome.trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
				return home
			}
		}

		return nil
	}

	func testLaunchVMWithCloudImage() async throws {
		try skipIfAnotherHomeRunsTheDefaultNetwork()
		try await buildVM(name: noble_cloud_image, image: ubuntuCloudImage, imageSource: .qcow2)
		let location: VMLocation = try StorageLocation(runMode: .user).find(noble_cloud_image)
		let eventLoop = self.group.any()
		let promise = eventLoop.makePromise(of: String.self)

		promise.futureResult.whenComplete { result in
			switch result {
			case .success(let name):
				print("VM Stopped: \(name)")
				break
			case .failure(let err):
				XCTFail(err.localizedDescription)
			}
		}

		// Start VM
		let result = StartHandler.startVM(location: location, screenSize: nil, vncPassword: nil, vncPort: nil, waitIPTimeout: 180, startMode: .background, gcd: false, recoveryMode: false, runMode: .user, promise: promise)

		defer {
			try? location.delete()
		}

		guard result.started else {
			XCTFail("VM \(name) should be started, \(result.reason)")
			return
		}

		print("startVM got running ip: \(result.ip)")

		try location.stopVirtualMachine(force: false, runMode: .user)

		// Wait VM die
		XCTAssertNoThrow(try promise.futureResult.wait())
	}

	func testShouldDeleteVM() async throws {
		let names = [noble_cloud_image, noble_qcow2_image, noble_oci_image, noble_container_image, noble_lxd_image, noble_must_fail_image]
		let storageLocation: StorageLocation = StorageLocation(runMode: .user)

		for name in names {
			if storageLocation.exists(name) {
				let location: VMLocation = try storageLocation.find(name)
				XCTAssertNoThrow(try location.delete())
				XCTAssertFalse(storageLocation.exists(name), "VM \(name) should be deleted")
			}
		}
	}

	func testCurrentStatusUpdate() async throws {
		try skipIfAnotherHomeRunsTheDefaultNetwork()
		try await buildVM(name: noble_cloud_image, image: ubuntuCloudImage, imageSource: .qcow2)
		let location: VMLocation = try StorageLocation(runMode: .user).find(noble_cloud_image)
		let eventLoop = self.group.any()
		let promise = eventLoop.makePromise(of: String.self)

		promise.futureResult.whenComplete { result in
			switch result {
			case .success(let name):
				print("VM stopped: \(name)")
				break
			case .failure(let err):
				XCTFail(err.localizedDescription)
			}
		}

		// Start VM
		let result = StartHandler.startVM(location: location, screenSize: nil, vncPassword: nil, vncPort: nil, waitIPTimeout: 180, startMode: .background, gcd: false, recoveryMode: false, runMode: .user, promise: promise)

		defer {
			try? location.delete()
		}

		guard result.started else {
			try? location.delete()
			XCTFail("VM \(name) should be started, \(result.reason)")
			return
		}

		let (stream, continuation) = AsyncThrowingStream.makeStream(of: CurrentStatusHandler.CurrentStatusReply.self)
		let cancellable = try await CurrentStatusHandler.currentStatus(location: location, frequency: 1, statusStream: continuation, runMode: .user)

		defer {
			continuation.finish()
			cancellable.cancel()
		}

		print("startVM got running ip: \(result.ip)")

		var count = 0

		for try await status in stream {
			print("Current Status[\(count)]: \(status)")
			count += 1

			if count > 9 {
				break
			}
		}

		try location.stopVirtualMachine(force: false, runMode: .user)

		// Wait VM die
		XCTAssertNoThrow(try promise.futureResult.wait())

		XCTAssertNoThrow(try location.delete())
	}
}
