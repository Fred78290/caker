//
//  ContainerImageTests.swift
//  CakerTests
//
//  VMs built from container (Docker) images. Everything here runs on temporary folders: no VM, no network beyond this Mac,
//  no cake home of the user.
//

import CakeAgentLib
import ContainerizationArchive
import ContainerizationEXT4
import ContainerizationError
import ContainerizationOCI
import CryptoKit
import Foundation
import Network
import SystemPackage
import XCTest

@testable import CakedLib
@testable import GRPCLib

final class ContainerImageTests: XCTestCase {
	private var folder: URL!

	override func setUpWithError() throws {
		self.folder = FileManager.default.temporaryDirectory.appendingPathComponent("container-\(UUID().uuidString.prefix(8))", isDirectory: true)

		try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try? FileManager.default.removeItem(at: self.folder)
	}

	// MARK: - Helpers

	@discardableResult
	private func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
		let process = Process()
		let pipe = Pipe()

		process.executableURL = URL(fileURLWithPath: executable)
		process.arguments = arguments
		process.environment = ["PATH": "/usr/bin:/bin", "COPYFILE_DISABLE": "1"].merging(environment) { _, new in new }
		process.standardOutput = pipe
		process.standardError = pipe
		// A script that reads its input must not wait for the terminal running the tests
		process.standardInput = FileHandle.nullDevice

		try process.run()

		let data = pipe.fileHandleForReading.readDataToEndOfFile()

		process.waitUntilExit()

		return (process.terminationStatus, String(decoding: data, as: UTF8.self))
	}

	private func write(_ contents: String, _ path: String, in root: URL) throws {
		let url = root.appendingPathComponent(path)

		try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data(contents.utf8).write(to: url)
	}

	/// A tar of what is in `root`, as a registry serves a layer.
	private func archive(_ root: URL, name: String, flag: String) throws -> URL {
		let archive = self.folder.appendingPathComponent(name)
		let entries = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
		let result = try run("/usr/bin/tar", [flag, archive.path, "-C", root.path] + entries)

		XCTAssertEqual(result.status, 0, result.output)

		return archive
	}

	private func fakeKernel() -> Data {
		var data = Data(count: 4096)

		if Architecture.current() == .arm64 {
			data.replaceSubrange(56..<60, with: Data("ARMd".utf8))
		} else {
			data.replaceSubrange(0x202..<0x206, with: Data("HdrS".utf8))
		}

		return data
	}

	// MARK: - References and options

	func testDockerReferencesAreReadAsDockerDoes() {
		XCTAssertEqual(ImageSource.dockerReference("docker://ubuntu"), "docker.io/library/ubuntu")
		XCTAssertEqual(ImageSource.dockerReference("docker://ubuntu:24.04"), "docker.io/library/ubuntu:24.04")
		XCTAssertEqual(ImageSource.dockerReference("docker://bitnami/redis:7"), "docker.io/bitnami/redis:7")
		XCTAssertEqual(ImageSource.dockerReference("docker://docker.io/nginx"), "docker.io/library/nginx")
		XCTAssertEqual(ImageSource.dockerReference("docker://ghcr.io/owner/image:v1"), "ghcr.io/owner/image:v1")
		XCTAssertEqual(ImageSource.dockerReference("docker://localhost:5000/image"), "localhost:5000/image")
		XCTAssertEqual(ImageSource.dockerReference("docker://REGISTRY/image"), "REGISTRY/image")
		XCTAssertNil(ImageSource.dockerReference("docker://"))
		XCTAssertNil(ImageSource.dockerReference("ocis://ghcr.io/owner/image"))
	}

	/// The wizard gives the name of an image alone, the source being chosen apart.
	func testAnOCIImageNameNeedsNoScheme() {
		XCTAssertEqual(ImageSource.ociURL("nginx:alpine"), "ocis://docker.io/library/nginx:alpine")
		XCTAssertEqual(ImageSource.ociURL(" quay.io/owner/image:v1 "), "ocis://quay.io/owner/image:v1")
		XCTAssertEqual(ImageSource.ociURL("docker://nginx"), "ocis://docker.io/library/nginx")
		XCTAssertEqual(ImageSource.ociURL("oci://registry.local/image:v1"), "oci://registry.local/image:v1")
		XCTAssertEqual(ImageSource.ociURL("ocis://ghcr.io/owner/image"), "ocis://ghcr.io/owner/image")
	}

	func testARegistryErrorSaysWhatWentWrong() {
		let error: any Error = ContainerizationError(.invalidArgument, message: "No host specified in image reference")

		XCTAssertEqual(error.localizedDescription, "No host specified in image reference")
	}

	func testADebianContainerIsNotHeldToTheInstallerRule() throws {
		for image in ["docker://debian:bookworm", "ocis://ghcr.io/owner/debian:latest"] {
			for remote in [false, true] {
				var options = try BuildOptions.parse(["vm", image])

				XCTAssertEqual(options.user, "admin")
				XCTAssertNoThrow(try options.validateImageSource(remote: remote), "\(image), remote: \(remote)")
			}
		}
	}

	func testDockerImagesBuildAsOCIOnes() throws {
		var options = try BuildOptions.parse(["vm", "docker://nginx:1.27-alpine", "-e", "A=1", "--env", "B=two words", "--kernel-cmdline", "quiet"])

		try options.validate(remote: false)

		XCTAssertEqual(options.imageSource, .oci)
		XCTAssertEqual(options.image, "https://docker.io/library/nginx:1.27-alpine")
		XCTAssertEqual(options.env, ["A=1", "B=two words"])
		XCTAssertEqual(options.kernelCommandLine, "quiet")
	}

	func testVariablesWithoutValueAreRefused() throws {
		var options = try BuildOptions.parse(["vm", "docker://nginx", "--env", "NOVALUE"])

		XCTAssertThrowsError(try options.validate(remote: false))
	}

	func testKernelAndVariablesCrossTheWire() throws {
		var options = try BuildOptions.parse(["vm", "docker://nginx", "--kernel", "kernels/Image", "--initrd", "~/initrd", "-e", "A=a|b"])

		try options.validate(remote: true)

		let request = try Caked_CommonBuildRequest(buildOptions: options)
		let decoded = try BuildOptions(request: Caked_CommonBuildRequest(serializedBytes: request.serializedData()), identifier: UUID())

		// Relative to where the command is typed; `~` is the service host's
		XCTAssertEqual(decoded.kernel, URL(fileURLWithPath: "kernels/Image").path(percentEncoded: false))
		XCTAssertEqual(decoded.initrd, "~/initrd")
		XCTAssertEqual(decoded.env, ["A=a|b"])
		XCTAssertNil(decoded.kernelCommandLine)
	}

	// MARK: - Only a container will do

	/// A Tart image, a Caker one (listed in an index, here of macOS) and a Docker one.
	private func registry() throws -> ManifestRegistry {
		func manifest(_ layers: [String]) -> Data {
			let descriptors = layers.map { #"{"mediaType":"\#($0)","digest":"sha256:\#(String(repeating: "1", count: 64))","size":1}"# }

			return Data(#"{"schemaVersion":2,"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{"mediaType":"application/vnd.oci.image.config.v1+json","digest":"sha256:\#(String(repeating: "0", count: 64))","size":2},"layers":[\#(descriptors.joined(separator: ","))]}"#.utf8)
		}

		let manifestType = "application/vnd.oci.image.manifest.v1+json"
		let indexType = "application/vnd.oci.image.index.v1+json"
		let caker = manifest([MediaTypes.tartConfigLayer, MediaTypes.cakedConfigLayer, MediaTypes.tartDiskV2Layer])
		let index = Data(#"{"schemaVersion":2,"mediaType":"\#(indexType)","manifests":[{"mediaType":"\#(manifestType)","digest":"\#(ManifestRegistry.digest(caker))","size":\#(caker.count),"platform":{"os":"darwin","architecture":"arm64"}}]}"#.utf8)

		return try ManifestRegistry([
			"/v2/tart/manifests/latest": (manifestType, manifest([MediaTypes.tartConfigLayer, MediaTypes.tartDiskV2Layer])),
			"/v2/caker/manifests/latest": (indexType, index),
			"/v2/caker/manifests/\(ManifestRegistry.digest(caker))": (manifestType, caker),
			"/v2/docker/manifests/latest": (manifestType, manifest([ContainerizationOCI.MediaTypes.imageLayerGzip])),
		])
	}

	func testTheManifestTellsAVirtualMachineImageFromAContainerOne() async throws {
		let registry = try registry()
		let port = try registry.start()

		defer { registry.stop() }

		func imageType(_ name: String) async -> Manifest.ImageType? {
			await PullHandler.remoteImageType(of: "127.0.0.1:\(port)/\(name):latest", insecure: true, auth: nil)
		}

		let tart = await imageType("tart")
		let caker = await imageType("caker")
		let docker = await imageType("docker")
		let missing = await imageType("missing")

		XCTAssertEqual(tart, .tart)
		XCTAssertEqual(caker, .tart)
		XCTAssertEqual(docker, .docker)
		XCTAssertNil(missing)
	}

	/// The registry has no layer to give: a pull that went on after the manifest would fail in another way.
	func testAVirtualMachineImageIsRefusedBeforeItIsPulled() async throws {
		let previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]

		setenv("CAKE_HOME", self.folder.appendingPathComponent("home").path(percentEncoded: false), 1)
		Utils.resetHomeCache()

		defer {
			if let previousHome {
				setenv("CAKE_HOME", previousHome, 1)
			} else {
				unsetenv("CAKE_HOME")
			}

			Utils.resetHomeCache()
		}

		let registry = try registry()
		let port = try registry.start()

		defer {
			registry.stop()
		}

		let location = VMLocation(rootURL: self.folder.appendingPathComponent("vm.cakedvm", isDirectory: true))

		for name in ["tart", "caker"] {
			do {
				_ = try await PullHandler.pull(
					location: location, image: "127.0.0.1:\(port)/\(name):latest", insecure: true, runMode: .user, container: ContainerBuildOptions(containerOnly: true), progressHandler: { _ in })

				XCTFail("\(name) was accepted as a container")
			} catch let error as ServiceError {
				XCTAssertTrue(error.description.contains("127.0.0.1:\(port)/\(name):latest"), error.description)
			}
		}
	}

	func testContainerOnlyCrossesTheWire() throws {
		var options = try BuildOptions.parse(["vm", "docker://nginx"])

		XCTAssertFalse(options.containerOnly)
		XCTAssertFalse(ContainerBuildOptions(options).containerOnly)

		options.containerOnly = true

		let request = try Caked_CommonBuildRequest(buildOptions: options)
		let decoded = try BuildOptions(request: Caked_CommonBuildRequest(serializedBytes: request.serializedData()), identifier: UUID())

		XCTAssertTrue(decoded.containerOnly)
		XCTAssertTrue(ContainerBuildOptions(decoded).containerOnly)
	}

	// MARK: - Init

	func testScriptsHaveValidShellSyntax() throws {
		let metadata = ContainerImageMetadata(reference: "image", user: "web", entrypoint: ["/entry"], command: ["a b", "it's"], environment: ["A=$(id)"])
		let scripts = [ContainerInit.initScript, ContainerInit.udhcpcScript, ContainerInit.environmentScript(metadata: metadata), try XCTUnwrap(ContainerInit.entrypointScript(metadata: metadata)), ContainerInit.agentUpdateScript]

		for (index, script) in scripts.enumerated() {
			let url = self.folder.appendingPathComponent("script-\(index).sh")

			try Data(script.utf8).write(to: url)

			let result = try run("/bin/sh", ["-n", url.path])

			XCTAssertEqual(result.status, 0, result.output)
		}
	}

	/// `cakeagent serve` refuses `--mount`: the init mounts the shares itself and hands on the other flags only.
	func testInitMountsTheSharesAndKeepsTheOtherFlags() throws {
		let script = ContainerInit.initScript
		let start = try XCTUnwrap(script.range(of: "# Mounts a shared folder"))
		let end = try XCTUnwrap(script.range(of: "# Without job control"))
		let flags = "--mount=data:/mnt/data --mount=docs:/srv/docs,uid=1000,ro --seamless-user=web"
		let fakes = """
			param() { printf '%s' \(ContainerInit.quote(Data(flags.utf8).base64EncodedString())); }
			busybox() {
				case "$1" in
				base64) shift; /usr/bin/base64 "$@" ;;
				mount) echo "$*" ;;
				mkdir) : ;;
				esac
			}
			BB=busybox

			"""
		let url = self.folder.appendingPathComponent("mounts.sh")

		try Data((fakes + script[start.lowerBound..<end.lowerBound] + "echo \"flags:$FLAGS\"\n").utf8).write(to: url)

		let result = try run("/bin/sh", [url.path])

		XCTAssertEqual(result.status, 0, result.output)
		XCTAssertEqual(result.output, "mount -t virtiofs -o rw data /mnt/data\nmount -t virtiofs -o ro docs /srv/docs\nflags: --seamless-user=web\n")
	}

	/// The image's command gets the arguments and the variables as they are, whatever they hold.
	func testEntrypointScriptKeepsArgumentsAndVariables() throws {
		let busybox = self.folder.appendingPathComponent("busybox")

		try Data("#!/bin/sh\nexec \"$@\"\n".utf8).write(to: busybox)
		try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: busybox.path)

		let metadata = ContainerImageMetadata(
			reference: "image",
			entrypoint: ["/bin/sh", "-c", "printf '[%s]' \"$A\" \"$0\" \"$1\"; pwd"],
			command: ["$(echo no) `no`", "it's"],
			environment: ["A=first", "A=last \"one\" ; $HOME"],
			workingDirectory: "/usr")
		let script = try XCTUnwrap(ContainerInit.entrypointScript(metadata: metadata)).replacingOccurrences(of: ContainerInit.busyboxPath, with: busybox.path)
		let url = self.folder.appendingPathComponent("entrypoint.sh")

		try Data(script.utf8).write(to: url)

		let result = try run("/bin/sh", [url.path])

		XCTAssertEqual(result.status, 0, result.output)
		XCTAssertEqual(result.output, "[last \"one\" ; $HOME][$(echo no) `no`][it's]/usr\n")
	}

	/// Run by the Mac's `sh`, with fakes for busybox and the agent.
	private func updateAgent(running: String, certificates: Bool) throws -> (status: Int32, output: String) {
		let guest = self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)

		// `setsid` is only noted: nothing is killed
		try write(
			"""
			#!/bin/sh
			command=$1
			shift
			case $command in
			readlink) echo '\(guest.path)\(running)' ;;
			setsid) : ;;
			*) exec $command "$@" ;;
			esac

			""", "busybox", in: guest)
		// As in a container: the file is replaced, then the service restart fails
		try write(
			"""
			#!/bin/sh
			if [ "$1" = update ]; then
				echo "roots=${SSL_CERT_FILE:-own}"
				echo "Installed cakeagent v1.0.400 in $0"
				exit 1
			fi
			echo "The current version is: v1.0.400, build at: now"

			""", "cakeagent", in: guest)

		if certificates {
			try write("roots", "etc/ssl/certs/ca-certificates.crt", in: guest)
		}

		for file in ["busybox", "cakeagent"] {
			try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: guest.appendingPathComponent(file).path)
		}

		let script = ContainerInit.agentUpdateScript
			.replacingOccurrences(of: "/.caker/", with: "\(guest.path)/")
			.replacingOccurrences(of: "/etc/", with: "\(guest.path)/etc/")
			.replacingOccurrences(of: "/run/", with: "\(guest.path)/")
		try write(script, "update.sh", in: guest)

		return try run("/bin/sh", [guest.appendingPathComponent("update.sh").path])
	}

	func testAgentUpdateRestartsAReplacedAgent() throws {
		for running in ["/cakeagent.old-12", "/cakeagent (deleted)"] {
			let result = try updateAgent(running: running, certificates: true)

			XCTAssertEqual(result.status, 1, result.output)
			XCTAssertTrue(result.output.contains("roots=own\n"), result.output)
			XCTAssertTrue(result.output.contains(ContainerInit.agentRestartMarker), result.output)
			XCTAssertEqual(ContainerInit.agentVersion(reportedBy: result.output), "v1.0.400")
		}
	}

	func testAgentUpdateLeavesTheRunningFileAlone() throws {
		// The agent already runs the file on disk, and something else is never stopped
		for running in ["/cakeagent", "/busybox"] {
			let result = try updateAgent(running: running, certificates: true)

			XCTAssertFalse(result.output.contains(ContainerInit.agentRestartMarker), "\(running): \(result.output)")
		}
	}

	func testAgentUpdateBringsRootCertificatesToImagesWithout() throws {
		let result = try updateAgent(running: "/cakeagent", certificates: false)

		XCTAssertTrue(result.output.contains("/caker-roots.pem\n"), result.output)
		XCTAssertFalse(result.output.contains("roots=own"), result.output)
	}

	func testEntrypointRunsAsTheImageUser() throws {
		let script = try XCTUnwrap(ContainerInit.entrypointScript(metadata: ContainerImageMetadata(reference: "image", user: "101:101", command: ["nginx"])))

		XCTAssertTrue(script.contains("chpst -u '101:101' 'nginx'"), script)
		XCTAssertTrue(script.contains("chown '101:101' /var/log/caker-entrypoint.log"), script)
		XCTAssertNil(ContainerInit.entrypointScript(metadata: ContainerImageMetadata(reference: "scratch")))
	}

	func testEnvironmentScript() {
		let metadata = ContainerImageMetadata(reference: "image", environment: ["PATH=/opt/bin", "dotted.name=1", "B=it's"])

		XCTAssertEqual(ContainerInit.environmentScript(metadata: metadata), "export PATH='/opt/bin'\nexport B='it'\\''s'\n")
	}

	/// The image's variables are given to the agent, but can't replace what starts it.
	func testImageVariablesDontChangeHowTheAgentStarts() throws {
		let script = ContainerInit.initScript
		let start = try XCTUnwrap(script.range(of: "if [ -x /.caker/cakeagent ]; then"))
		let end = try XCTUnwrap(script.range(of: "ENTRYPOINT_PID="))
		let guest = self.folder.appendingPathComponent("guest", isDirectory: true)

		// The pause after the agent ends the loop; the agent ends it too, should the pause not be reached
		try write("#!/bin/sh\nkill $PPID\n", "busybox", in: guest)
		try write(
			"""
			#!/bin/sh
			printf '%s\\n' "$@" "image: $FLAGS $BB"
			echo run >> '\(guest.path)/runs'
			[ $(wc -l < '\(guest.path)/runs') -lt 3 ] || kill $PPID

			""", "cakeagent", in: guest)
		try write("export FLAGS='--from-image'\nexport BB='/nowhere'\n", "environment.sh", in: guest)

		for file in ["busybox", "cakeagent"] {
			try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: guest.appendingPathComponent(file).path)
		}

		let block = script[start.lowerBound..<end.lowerBound]
			.replacingOccurrences(of: "/.caker/", with: "\(guest.path)/")
			.replacingOccurrences(of: "/var/log/", with: "\(guest.path)/")

		try write("FLAGS=' --seamless-user=web'\nBB='\(guest.path)/busybox'\n\(block)wait\n", "agent.sh", in: guest)

		let result = try run("/bin/sh", [guest.appendingPathComponent("agent.sh").path])

		XCTAssertEqual(result.status, 0, result.output)

		let log = try String(contentsOf: guest.appendingPathComponent("cakeagent.log"), encoding: .utf8)

		XCTAssertTrue(log.contains("--seamless-user=web\nimage: --from-image /nowhere\n"), log)
		XCTAssertEqual(try String(contentsOf: guest.appendingPathComponent("runs"), encoding: .utf8), "run\n")
	}

	func testTheDescriptionIsReplacedAndStaysPrivate() throws {
		let directory = self.folder.appendingPathComponent("description", isDirectory: true)

		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		try ContainerImageMetadata(reference: "first").save(to: directory)
		try ContainerImageMetadata(reference: "second").save(to: directory)

		XCTAssertEqual(try ContainerImageMetadata.load(from: directory)?.reference, "second")

		let path = ContainerImageMetadata.url(in: directory).path(percentEncoded: false)

		XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
		XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)), ["container.json"])
	}

	func testStopSignalAndHostName() {
		XCTAssertEqual(ContainerInit.stopSignal("SIGQUIT"), "QUIT")
		XCTAssertEqual(ContainerInit.stopSignal("sigrtmin+3"), "RTMIN+3")
		XCTAssertEqual(ContainerInit.stopSignal("9"), "9")
		XCTAssertEqual(ContainerInit.stopSignal("TERM; reboot"), "TERM")
		XCTAssertEqual(ContainerInit.stopSignal(nil), "TERM")
		XCTAssertEqual(ContainerInit.hostName(from: "my_vm.test"), "my-vm-test")
		XCTAssertEqual(ContainerInit.hostName(from: "___"), "caker")
	}

	func testKernelCommandLine() {
		let line = ContainerInit.commandLine(hostName: "vm", agentFlags: "--mount=a:/mnt/a", time: Date(timeIntervalSince1970: 100), extra: " quiet ")

		XCTAssertEqual(
			line,
			"console=hvc0 root=/dev/vda rw rootfstype=ext4 init=/.caker/init panic=10 caker.hostname=vm caker.time=100 caker.flags=\(Data("--mount=a:/mnt/a".utf8).base64EncodedString()) quiet")
		XCTAssertFalse(ContainerInit.commandLine(hostName: "vm", agentFlags: "", time: Date(), extra: nil).contains("caker.flags"))
	}

	// MARK: - Kernel

	func testKernelIsReadFromAFileCompressedOrNot() async throws {
		let kernel = fakeKernel()
		let plain = self.folder.appendingPathComponent("Image")
		let destination = self.folder.appendingPathComponent("vmlinux")

		try kernel.write(to: plain)
		XCTAssertEqual(try run("/usr/bin/gzip", ["-k", plain.path]).status, 0)

		for source in [plain.path, plain.path + ".gz"] {
			try await ContainerKernel.install(from: source, to: destination, runMode: .user) { _ in }

			XCTAssertEqual(try Data(contentsOf: destination), kernel)
		}
	}

	func testAFileThatIsNoKernelIsRefused() async throws {
		let file = self.folder.appendingPathComponent("not-a-kernel")

		try Data(count: 4096).write(to: file)

		do {
			try await ContainerKernel.install(from: file.path, to: self.folder.appendingPathComponent("vmlinux"), runMode: .user) { _ in }
			XCTFail("A file of zeros was accepted as a kernel")
		} catch {
			XCTAssertTrue(error is ServiceError, "\(error)")
		}
	}

	/// The Kata release is an xz tar, and its kernel is reached through a link.
	func testKernelIsExtractedThroughItsLink() throws {
		let root = self.folder.appendingPathComponent("kata", isDirectory: true)
		let directory = "opt/kata/share/kata-containers/"

		try write("the kernel", directory + "vmlinux-1.0", in: root)
		try write("another one", directory + "vmlinux-1.0-debug", in: root)
		try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(directory + "vmlinux.container").path, withDestinationPath: "vmlinux-1.0")

		let destination = self.folder.appendingPathComponent("vmlinux")

		try ContainerKernel.extractFile(named: "vmlinux.container", in: directory, prefix: "vmlinu", from: archive(root, name: "kata.tar.xz", flag: "-cJf"), to: destination)

		XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "the kernel")
	}

	/// In the busybox image every applet is a hard link to one file.
	func testFileIsExtractedThroughAHardLink() throws {
		let root = self.folder.appendingPathComponent("busybox-layer", isDirectory: true)

		try write("the binary", "bin/[", in: root)
		try FileManager.default.linkItem(at: root.appendingPathComponent("bin/["), to: root.appendingPathComponent("bin/busybox"))

		let destination = self.folder.appendingPathComponent("busybox")

		try ContainerKernel.extractFile(named: "busybox", in: "bin/", prefix: "", from: archive(root, name: "layer.tar.gz", flag: "-czf"), to: destination)

		XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "the binary")
	}

	// MARK: - Root disk

	func testRootDiskHoldsTheLayersAndTheGuestFiles() throws {
		let first = self.folder.appendingPathComponent("first", isDirectory: true)
		let second = self.folder.appendingPathComponent("second", isDirectory: true)

		try write("kept", "app/kept", in: first)
		try write("removed", "app/removed", in: first)
		try write("root:x:0:0:root:/root:/bin/sh\n", "etc/passwd", in: first)
		// A later layer removes a file with a whiteout
		try write("", "app/.wh.removed", in: second)
		try write("added", "app/added", in: second)

		let busybox = self.folder.appendingPathComponent("busybox")
		let agentBinary = self.folder.appendingPathComponent("cakeagent")
		let disk = self.folder.appendingPathComponent("disk.img")

		try Data("busybox".utf8).write(to: busybox)
		try Data("agent".utf8).write(to: agentBinary)

		let metadata = ContainerImageMetadata(reference: "image", command: ["app"], environment: ["A=1"], stopSignal: "QUIT")
		let agent = ContainerRootfs.Agent(binary: agentBinary, caCert: "ca", serverCert: "cert", serverKey: "key", magicKey: "secret")

		try ContainerRootfs.build(
			layers: [
				.init(url: archive(first, name: "first.tar.gz", flag: "-czf"), compression: .gzip),
				.init(url: archive(second, name: "second.tar", flag: "-cf"), compression: .none),
			],
			disk: disk, diskSize: 256 * MoB, metadata: metadata, busybox: busybox, agent: agent
		) { _ in }

		let reader = try EXT4.EXT4Reader(blockDevice: FilePath(disk.path))

		func content(_ path: String) throws -> String {
			String(decoding: try reader.readFile(at: FilePath(path)), as: UTF8.self)
		}

		XCTAssertEqual(try content("/app/kept"), "kept")
		XCTAssertEqual(try content("/app/added"), "added")
		XCTAssertFalse(reader.exists(FilePath("/app/removed")))
		XCTAssertEqual(try content("/etc/passwd"), "root:x:0:0:root:/root:/bin/sh\n")

		XCTAssertEqual(try content("/.caker/init"), ContainerInit.initScript)
		XCTAssertEqual(try content("/.caker/busybox"), "busybox")
		XCTAssertEqual(try content("/.caker/cakeagent"), "agent")
		XCTAssertEqual(try content("/.caker/stopsignal"), "QUIT\n")
		XCTAssertTrue(reader.exists(FilePath("/.caker/entrypoint.sh")))
		XCTAssertTrue(reader.exists(FilePath("/proc")))
		XCTAssertTrue(reader.exists(FilePath("/dev")))

		// The guest holds the hash of the password, never the password
		XCTAssertEqual(try content("/etc/cakeagent/ssl/magic.sha256"), CakeConfig.magicKeyHash("secret"))
		// The permissions, as an archive of the file system gives them
		let export = self.folder.appendingPathComponent("export.tar")
		var permissions: [String: UInt16] = [:]

		try reader.export(archive: FilePath(export.path))

		for (entry, _) in try ArchiveReader(file: export).makeStreamingIterator() {
			if let path = entry.path {
				permissions[String(path.drop { $0 == "." || $0 == "/" })] = UInt16(entry.permissions & 0o777)
			}
		}

		XCTAssertEqual(permissions["etc/cakeagent/ssl/server.key"], 0o600)
		XCTAssertEqual(permissions["caker/init"], 0o755)
		XCTAssertEqual(permissions["caker/entrypoint.sh"], 0o700)
		XCTAssertEqual(permissions["caker/environment.sh"], 0o600)

		let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: disk.path)[.size] as? UInt64)

		XCTAssertGreaterThanOrEqual(size, 256 * MoB)
	}

	func testZstdLayersAreRefused() {
		XCTAssertThrowsError(try ContainerRootfs.compression(of: "application/vnd.oci.image.layer.v1.tar+zstd"))
	}

	// MARK: - Configuration

	private func containerVM(magicKey: String?) throws -> (VMLocation, CakeConfig) {
		let location = VMLocation(rootURL: self.folder.appendingPathComponent("vm", isDirectory: true), template: false)

		try FileManager.default.createDirectory(at: location.rootURL, withIntermediateDirectories: true)

		for file in [location.diskURL, location.nvramURL, location.kernelURL] {
			try Data("x".utf8).write(to: file)
		}

		var metadata = ContainerImageMetadata(reference: "docker.io/library/win10-tools:latest")

		metadata.kernelCommandLine = "quiet"
		metadata.magicKey = magicKey
		metadata.agentCA = magicKey == nil ? nil : "ca"

		try metadata.save(to: location.rootURL)

		let options = BuildOptions(name: "vm", diskFormat: .raw, user: "someone", password: "password", image: "https://docker.io/library/win10-tools:latest")

		return (location, ContainerVM.newConfiguration(location: location, options: options))
	}

	func testContainerVMBootsItsKernel() throws {
		let (location, config) = try containerVM(magicKey: "secret")

		XCTAssertTrue(try ContainerVM.configure(config, location: location))

		config.source = .oci
		try config.save()

		let saved = try CakeConfig(location: location.rootURL)

		XCTAssertTrue(saved.isDirectBoot)
		XCTAssertEqual(saved.kernel, "vmlinux")
		XCTAssertNil(saved.initrd)
		XCTAssertEqual(saved.kernelCommandLine, "quiet")
		XCTAssertEqual(saved.configuredUser, "root")
		XCTAssertNil(saved.configuredPassword)
		XCTAssertTrue(saved.agent)
		XCTAssertEqual(saved.magicKey, "secret")
		XCTAssertFalse(saved.useCloudInit)
		XCTAssertFalse(saved.installAgent)
		XCTAssertFalse(saved.agentServiceNeedsUpdate)
		// A name inside the reference doesn't make it a Windows guest
		XCTAssertFalse(saved.isWindowsGuest)

		// The credentials moved to cake.json
		let metadata = try XCTUnwrap(ContainerImageMetadata.load(from: location.rootURL))

		XCTAssertNil(metadata.magicKey)
		XCTAssertNil(metadata.agentCA)

		let permissions = try FileManager.default.attributesOfItem(atPath: ContainerImageMetadata.url(in: location.rootURL).path)[.posixPermissions] as? Int

		XCTAssertEqual(permissions, 0o600)
	}

	func testACopyKeepsItsKernel() throws {
		let (location, config) = try containerVM(magicKey: nil)

		try ContainerVM.configure(config, location: location)
		try config.save()

		let target = VMLocation(rootURL: self.folder.appendingPathComponent("copy", isDirectory: true), template: false)

		try FileManager.default.createDirectory(at: target.rootURL, withIntermediateDirectories: true)
		try location.copyTo(target)

		XCTAssertEqual(try Data(contentsOf: target.kernelURL), Data("x".utf8))
		XCTAssertNotNil(try ContainerImageMetadata.load(from: target.rootURL))
		XCTAssertTrue(try CakeConfig(location: target.rootURL).isDirectBoot)
	}

	func testOtherVMsAreUntouched() throws {
		let location = VMLocation(rootURL: self.folder, template: false)

		try Data(#"{"os":"linux"}"#.utf8).write(to: location.configURL)

		let config = try CakeConfig(location: self.folder, options: BuildOptions(name: "vm", diskFormat: .raw, user: "someone"))

		XCTAssertFalse(ContainerVM.holdsImage(location))
		XCTAssertFalse(try ContainerVM.configure(config, location: location))
		XCTAssertFalse(config.isDirectBoot)
		XCTAssertEqual(config.configuredUser, "someone")
	}

	// MARK: - No screen, listed apart

	func testContainerGetsNoScreen() throws {
		let (location, config) = try containerVM(magicKey: nil)

		for mode in VMRunHandler.DisplayMode.allCases {
			XCTAssertEqual(mode.limited(to: config), mode, "not a container yet")
		}

		try ContainerVM.configure(config, location: location)

		for mode in VMRunHandler.DisplayMode.allCases {
			XCTAssertEqual(mode.limited(to: config), VMRunHandler.DisplayMode.none)
		}
	}

	/// What a client of caked receives, and the app keeps
	func testConfigurationSaysItIsAContainer() throws {
		let (location, config) = try containerVM(magicKey: nil)

		XCTAssertFalse(CakedConfiguration(CakedConfiguration(config).caked).isDirectBoot)

		try ContainerVM.configure(config, location: location)
		config.source = .oci

		XCTAssertTrue(CakedConfiguration(config).isDirectBoot)
		XCTAssertTrue(CakedConfiguration(CakedConfiguration(config).caked).isDirectBoot)
	}

	func testListReportsContainersAsSuch() throws {
		let previousHome = ProcessInfo.processInfo.environment["CAKE_HOME"]
		let home = self.folder.appendingPathComponent("home", isDirectory: true)

		setenv("CAKE_HOME", home.path(percentEncoded: false), 1)
		Utils.resetHomeCache()

		defer {
			if let previousHome {
				setenv("CAKE_HOME", previousHome, 1)
			} else {
				unsetenv("CAKE_HOME")
			}

			Utils.resetHomeCache()
		}

		// Never the user's VMs
		XCTAssertTrue(try Utils.getHome(runMode: .user).path(percentEncoded: false).hasPrefix(self.folder.path(percentEncoded: false)))

		let storage = StorageLocation(runMode: .user)

		for name in ["box", "machine"] {
			let location = storage.location(name)

			try FileManager.default.createDirectory(at: location.rootURL, withIntermediateDirectories: true)

			for file in [location.diskURL, location.nvramURL, location.kernelURL] {
				try Data("x".utf8).write(to: file)
			}

			// `configure` only changes a VM whose folder holds a container image
			if name == "box" {
				try ContainerImageMetadata(reference: "docker.io/library/alpine:latest").save(to: location.rootURL)
			}

			let config = ContainerVM.newConfiguration(location: location, options: BuildOptions(name: name, diskFormat: .raw, user: "admin", image: "docker://alpine"))

			XCTAssertEqual(try ContainerVM.configure(config, location: location), name == "box")
			config.source = .oci
			try config.save()
		}

		let reply = ListHandler.list(vmonly: true, includeConfig: true, runMode: .user)

		XCTAssertTrue(reply.success, reply.reason)

		let infos = Dictionary(uniqueKeysWithValues: reply.infos.map { ($0.name, $0) })

		XCTAssertEqual(infos["box"]?.type, VirtualMachineInfo.containerType)
		XCTAssertEqual(infos["machine"]?.type, VirtualMachineInfo.virtualMachineType)
		XCTAssertEqual(infos["box"]?.config?.isDirectBoot, true)
		XCTAssertEqual(infos["machine"]?.config?.isDirectBoot, false)
		// Both are VMs, not cache entries
		XCTAssertTrue(reply.infos.allSatisfy { $0.isVirtualMachine })
	}
}

/// A registry on this Mac, in plain HTTP, that serves the manifests given by path and nothing else.
private final class ManifestRegistry: Sendable {
	private let listener: NWListener
	private let manifests: [String: (type: String, body: Data)]
	private let queue = DispatchQueue(label: "manifest-registry")

	init(_ manifests: [String: (type: String, body: Data)]) throws {
		var served = manifests

		// A registry also gives a manifest by its digest, which is how it is fetched once resolved
		for (path, manifest) in manifests where path.hasSuffix("/latest") {
			served[path.dropLast("latest".count) + Self.digest(manifest.body)] = manifest
		}

		self.manifests = served
		self.listener = try NWListener(using: .tcp, on: .any)
	}

	static func digest(_ data: Data) -> String {
		"sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
	}

	/// The port it listens on.
	func start() throws -> UInt16 {
		let ready = DispatchSemaphore(value: 0)

		self.listener.stateUpdateHandler = { state in
			if case .ready = state {
				ready.signal()
			}
		}

		self.listener.newConnectionHandler = { [manifests, queue] connection in
			connection.start(queue: queue)
			connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
				let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ", maxSplits: 2).map(String.init)
				let found = words.count > 1 ? manifests[words[1]] : nil
				var head = "HTTP/1.1 \(found == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(found?.body.count ?? 0)\r\nConnection: close\r\n"

				if let found {
					head += "Content-Type: \(found.type)\r\nDocker-Content-Digest: \(Self.digest(found.body))\r\n"
				}

				var reply = Data((head + "\r\n").utf8)

				if words.first == "GET", let found {
					reply += found.body
				}

				connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
			}
		}

		self.listener.start(queue: self.queue)

		guard ready.wait(timeout: .now() + 10) == .success, let port = self.listener.port else {
			throw CocoaError(.featureUnsupported)
		}

		return port.rawValue
	}

	func stop() {
		self.listener.cancel()
	}
}
