//
//  ComposeDNSTests.swift
//  CakerTests
//

import Foundation
import GRPCLib
import NIOPosix
import XCTest
import Yams

@testable import CakedLib
@testable import caked

final class ComposeDNSTests: XCTestCase {

	// MARK: - Naming

	func testParseServiceNameRoundTripsWithFullyQualifiedName() {
		let fqdn = ComposeDNS.fullyQualifiedName(service: "mariadb", project: "myapp")

		XCTAssertEqual(fqdn, "mariadb.myapp.compose.internal")
		XCTAssertEqual(ComposeDNS.parseServiceName(fqdn), ComposeDNS.ServiceName(service: "mariadb", project: "myapp"))
	}

	func testParseServiceNameIsCaseInsensitiveAndAcceptsTrailingDot() {
		XCTAssertEqual(ComposeDNS.parseServiceName("MariaDB.MyApp.Compose.Internal."), ComposeDNS.ServiceName(service: "mariadb", project: "myapp"))
	}

	func testIsInDomainCoversTheWholeZoneEvenForNamesWeNeverOwn() {
		let domain = ComposeDNS.domainSuffix

		XCTAssertTrue(ComposeDNS.isInDomain("web.\(domain)"))
		XCTAssertTrue(ComposeDNS.isInDomain("web.proj.\(domain)."))
		XCTAssertTrue(ComposeDNS.isInDomain("WEB.Proj.\(domain)"))
		// Not something parseQueryName accepts, but still inside the zone: answered NXDOMAIN locally, never forwarded.
		XCTAssertNil(ComposeDNS.parseQueryName("a.b.c.\(domain)"))
		XCTAssertTrue(ComposeDNS.isInDomain("a.b.c.\(domain)"))
		XCTAssertNil(ComposeDNS.parseQueryName("..\(domain)"))
		XCTAssertTrue(ComposeDNS.isInDomain("..\(domain)"))
		XCTAssertTrue(ComposeDNS.isInDomain(domain))
	}

	func testIsInDomainRejectsNamesOutsideTheZone() {
		// The negative cases must not depend on the domain configured on the machine running the tests.
		let original: String? = CakedKeyConfig.composeDnsDomain.get()

		defer {
			if let original {
				CakedKeyConfig.composeDnsDomain.set(original)
			} else {
				CakedKeyConfig.composeDnsDomain.removeObject()
			}
		}

		CakedKeyConfig.composeDnsDomain.set(ComposeDNS.defaultDomainSuffix)

		let domain = ComposeDNS.domainSuffix

		XCTAssertEqual(domain, "compose.internal")
		XCTAssertFalse(ComposeDNS.isInDomain("example.com"))
		XCTAssertFalse(ComposeDNS.isInDomain("web.notcompose.internal"))
		// A longer label ending the same way is a different zone, not a child of this one.
		XCTAssertFalse(ComposeDNS.isInDomain("not\(domain)"))
		XCTAssertFalse(ComposeDNS.isInDomain("\(domain).example.com"))
	}

	func testParseServiceNameRejectsWrongDomain() {
		XCTAssertNil(ComposeDNS.parseServiceName("mariadb.myapp.example.com"))
		XCTAssertNil(ComposeDNS.parseServiceName("mariadb.myapp.compose.internal.evil.com"))
	}

	func testParseServiceNameRejectsWrongLabelCount() {
		XCTAssertNil(ComposeDNS.parseServiceName("compose.internal"))
		// One label resolves as a plain VM name now (see testParseQueryNameResolvesOneLabelAsVM
		// below) rather than being outside the synthetic domain — but it's still not a *service*
		// name, so parseServiceName specifically must still reject it.
		XCTAssertNil(ComposeDNS.parseServiceName("mariadb.compose.internal"))
		XCTAssertNil(ComposeDNS.parseServiceName("a.b.mariadb.myapp.compose.internal"))
		XCTAssertNil(ComposeDNS.parseServiceName("..compose.internal"))
	}

	func testParseQueryNameResolvesTwoLabelsAsService() {
		XCTAssertEqual(ComposeDNS.parseQueryName("mariadb.myapp.compose.internal"), .service(.init(service: "mariadb", project: "myapp")))
	}

	func testParseQueryNameResolvesOneLabelAsVM() {
		XCTAssertEqual(ComposeDNS.parseQueryName("myvm.compose.internal"), .vm("myvm"))
		XCTAssertEqual(ComposeDNS.parseQueryName("MyVM.Compose.Internal."), .vm("myvm"), "case-insensitive and trailing-dot-tolerant, same as the service form")
	}

	func testParseQueryNameRejectsWrongDomainOrLabelCount() {
		XCTAssertNil(ComposeDNS.parseQueryName("compose.internal"))
		XCTAssertNil(ComposeDNS.parseQueryName("myvm.example.com"))
		XCTAssertNil(ComposeDNS.parseQueryName("a.b.mariadb.myapp.compose.internal"))
		XCTAssertNil(ComposeDNS.parseQueryName("..compose.internal"))
	}

	func testFullyQualifiedNameForVMRoundTripsThroughParseQueryName() {
		let fqdn = ComposeDNS.fullyQualifiedName(vmName: "MyVM")

		XCTAssertEqual(fqdn, "myvm.compose.internal")
		XCTAssertEqual(ComposeDNS.parseQueryName(fqdn), .vm("myvm"))
	}

	// MARK: - Configurable domain

	func testNormalizeDomainSuffixTrimsLowercasesAndStripsSurroundingDots() {
		XCTAssertEqual(ComposeDNS.normalizeDomainSuffix("  MyDomain.Test.  "), "mydomain.test")
		XCTAssertEqual(ComposeDNS.normalizeDomainSuffix(".internal."), "internal")
	}

	func testNormalizeDomainSuffixRejectsInvalidCandidates() {
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix(""))
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("   "))
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("."))
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("-leading-hyphen.test"))
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("trailing-hyphen-.test"))
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("has a space.test"))
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("under_score.test"), "underscore is not a valid DNS label character")
		XCTAssertNil(ComposeDNS.normalizeDomainSuffix("..double-dot.test"))
	}

	func testDomainSuffixFallsBackToDefaultWhenUnsetOrInvalid() {
		let original: String? = CakedKeyConfig.composeDnsDomain.get()

		defer {
			if let original {
				CakedKeyConfig.composeDnsDomain.set(original)
			} else {
				CakedKeyConfig.composeDnsDomain.removeObject()
			}
		}

		CakedKeyConfig.composeDnsDomain.removeObject()
		XCTAssertEqual(ComposeDNS.domainSuffix, ComposeDNS.defaultDomainSuffix)

		CakedKeyConfig.composeDnsDomain.set("not a valid domain")
		XCTAssertEqual(ComposeDNS.domainSuffix, ComposeDNS.defaultDomainSuffix, "an invalid stored value must never take the resolver down — it falls back instead")

		CakedKeyConfig.composeDnsDomain.set("Custom.Example")
		XCTAssertEqual(ComposeDNS.domainSuffix, "custom.example")
		XCTAssertEqual(ComposeDNS.parseQueryName("myvm.custom.example"), .vm("myvm"))
		XCTAssertNil(ComposeDNS.parseQueryName("myvm.compose.internal"), "once a custom domain is configured, the old default no longer resolves")
	}

	// MARK: - DNS wire codec

	private func encodeQuery(id: UInt16 = 0x1234, name: String, type: UInt16 = DNSMessage.typeA, qclass: UInt16 = DNSMessage.classIN, recursionDesired: Bool = true) -> [UInt8] {
		var bytes: [UInt8] = []

		bytes.append(UInt8(id >> 8))
		bytes.append(UInt8(id & 0xFF))
		bytes.append(recursionDesired ? 0x01 : 0x00)  // RD only
		bytes.append(0x00)
		bytes.append(contentsOf: [0x00, 0x01])  // QDCOUNT = 1
		bytes.append(contentsOf: [0x00, 0x00])  // ANCOUNT
		bytes.append(contentsOf: [0x00, 0x00])  // NSCOUNT
		bytes.append(contentsOf: [0x00, 0x00])  // ARCOUNT

		for label in name.split(separator: ".") {
			let labelBytes = Array(label.utf8)

			bytes.append(UInt8(labelBytes.count))
			bytes.append(contentsOf: labelBytes)
		}

		bytes.append(0x00)
		bytes.append(contentsOf: [UInt8(type >> 8), UInt8(type & 0xFF)])
		bytes.append(contentsOf: [UInt8(qclass >> 8), UInt8(qclass & 0xFF)])

		return bytes
	}

	func testParseQueryRoundTripsNameTypeAndID() throws {
		let raw = self.encodeQuery(id: 0xBEEF, name: "mariadb.myapp.compose.internal")
		let query = try DNSMessage.parseQuery(raw)

		XCTAssertEqual(query.id, 0xBEEF)
		XCTAssertEqual(query.name, "mariadb.myapp.compose.internal")
		XCTAssertEqual(query.type, DNSMessage.typeA)
		XCTAssertEqual(query.qclass, DNSMessage.classIN)
		XCTAssertTrue(query.recursionDesired)
	}

	func testParseQueryThrowsOnTruncatedHeader() {
		XCTAssertThrowsError(try DNSMessage.parseQuery([0x00, 0x01])) { error in
			XCTAssertEqual(error as? DNSMessage.DNSError, .truncated)
		}
	}

	func testParseQueryThrowsOnMultipleQuestions() {
		var raw = self.encodeQuery(name: "a.b.compose.internal")

		raw[5] = 0x02  // QDCOUNT = 2

		XCTAssertThrowsError(try DNSMessage.parseQuery(raw)) { error in
			XCTAssertEqual(error as? DNSMessage.DNSError, .unsupportedQuestionCount(2))
		}
	}

	func testParseQueryThrowsOnTruncatedLabel() {
		// A length byte claiming more bytes than actually follow.
		var raw = self.encodeQuery(name: "a.compose.internal")
		let firstLabelLength = Int(raw[12])

		raw = Array(raw[0..<(12 + 1 + firstLabelLength - 1)])  // cut the label short

		XCTAssertThrowsError(try DNSMessage.parseQuery(raw)) { error in
			XCTAssertEqual(error as? DNSMessage.DNSError, .truncated)
		}
	}

	func testEncodeResponseWithOneAddress() throws {
		let query = try DNSMessage.parseQuery(self.encodeQuery(name: "mariadb.myapp.compose.internal"))
		let response = DNSMessage.encodeResponse(to: query, addresses: ["192.168.64.5"], ttlSeconds: 5)
		let echoed = try DNSMessage.parseQuery(Array(response))

		// The response's own question section must still parse back to the same query.
		XCTAssertEqual(echoed.name, "mariadb.myapp.compose.internal")

		// QR bit set, RCODE 0 (NOERROR), ANCOUNT 1.
		XCTAssertEqual(response[2] & 0x80, 0x80)
		XCTAssertEqual(response[3] & 0x0F, 0)
		XCTAssertEqual(UInt16(response[7]), 1)

		// The trailing 4 bytes of a single-answer, single-A-record response are the address.
		XCTAssertEqual(Array(response.suffix(4)), [192, 168, 64, 5])
	}

	func testEncodeResponseANCOUNTMatchesActualRecordsWhenAnAddressIsUnparseable() throws {
		let query = try DNSMessage.parseQuery(self.encodeQuery(name: "mariadb.myapp.compose.internal"))
		// Nothing in the registry produces a malformed address, but the codec itself must never
		// let ANCOUNT overstate what it actually appended, so this covers it directly.
		let response = DNSMessage.encodeResponse(to: query, addresses: ["not-an-ip", "192.168.64.5"], ttlSeconds: 5)
		let echoed = try DNSMessage.parseQuery(Array(response))

		XCTAssertEqual(echoed.name, "mariadb.myapp.compose.internal")
		XCTAssertEqual(UInt16(response[7]), 1, "ANCOUNT must equal the one address that actually encoded, not the two passed in")
		XCTAssertEqual(Array(response.suffix(4)), [192, 168, 64, 5])
	}

	func testEncodeResponseWithNoAddressesHasZeroAnswers() throws {
		let query = try DNSMessage.parseQuery(self.encodeQuery(name: "mariadb.myapp.compose.internal"))
		let response = DNSMessage.encodeResponse(to: query, addresses: [])

		XCTAssertEqual(UInt16(response[7]), 0)
	}

	func testEncodeErrorSetsRCodeAndEchoesQuestion() throws {
		let query = try DNSMessage.parseQuery(self.encodeQuery(name: "unknown.compose.internal"))
		let response = DNSMessage.encodeError(to: query, rcode: .refused)
		let echoed = try DNSMessage.parseQuery(Array(response))

		XCTAssertEqual(echoed.name, "unknown.compose.internal")
		XCTAssertEqual(response[3] & 0x0F, DNSMessage.ResponseCode.refused.rawValue)
		XCTAssertEqual(UInt16(response[7]), 0)
	}

	private func UInt16(_ byte: UInt8) -> Swift.UInt16 { Swift.UInt16(byte) }

	// MARK: - Server (gateway-not-present fast path)

	func testStartWithRetryFailsFastWhenGatewayAddressIsNotAssignedToAnInterface() async throws {
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

		defer {
			XCTAssertNoThrow(try group.syncShutdownGracefully())
		}

		// RFC 5737 TEST-NET-3 — reserved for documentation, guaranteed not to be assigned to
		// any real interface on the host running this test.
		let server = ComposeDNSServer(group: group, registry: ComposeDNSRegistry(), bindAddress: "203.0.113.1")
		let start = Date()

		do {
			try await server.startWithRetry()
			XCTFail("startWithRetry should throw when the bind address isn't assigned to any interface")
		} catch let error as ComposeDNSServerError {
			XCTAssertEqual(error, .gatewayNotPresent("203.0.113.1"))
		}

		// The whole point of the fast path is that this does NOT consume startWithRetry's usual
		// ~10s retry budget (maxAttempts * retryDelayNanoseconds) — it must fail on the very
		// first check instead of retrying a condition retrying can't fix.
		XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
	}

	// MARK: - Server (ports)

	/// A UDP port nothing is bound to right now on 127.0.0.1.
	private func freeUDPPort() throws -> Int {
		let fd = socket(AF_INET, SOCK_DGRAM, 0)

		guard fd >= 0 else { throw POSIXError(.EBADF) }
		defer { close(fd) }

		var address = sockaddr_in()
		address.sin_family = sa_family_t(AF_INET)
		address.sin_addr.s_addr = inet_addr("127.0.0.1")
		address.sin_port = 0

		var length = socklen_t(MemoryLayout<sockaddr_in>.size)
		let bound = withUnsafeMutablePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				Darwin.bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
			}
		}

		guard bound else { throw POSIXError(.EADDRINUSE) }

		return Int(Swift.UInt16(bigEndian: address.sin_port))
	}

	/// Sends `query` to 127.0.0.1:`port` and returns the answer, or nil after a second.
	private func ask(_ query: [UInt8], port: Int) -> [UInt8]? {
		let fd = socket(AF_INET, SOCK_DGRAM, 0)

		guard fd >= 0 else { return nil }
		defer { close(fd) }

		var timeout = timeval(tv_sec: 1, tv_usec: 0)
		setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

		var address = sockaddr_in()
		address.sin_family = sa_family_t(AF_INET)
		address.sin_addr.s_addr = inet_addr("127.0.0.1")
		address.sin_port = Swift.UInt16(port).bigEndian

		let sent = withUnsafePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				sendto(fd, query, query.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
			}
		}

		guard sent == query.count else { return nil }

		var buffer = [UInt8](repeating: 0, count: 512)
		let received = recv(fd, &buffer, buffer.count, 0)

		return received > 0 ? Array(buffer[0..<received]) : nil
	}

	/// A guest wired by the App Store build (no caked DHCP server) sends compose names to the gateway on
	/// `ComposeDNS.internalBindPort`. Once the VM runs under the full build, the network's DHCP server advertises
	/// port 53, but the guest keeps its old wiring: the resolver must still answer on the internal port.
	func testServerAnswersOnBothTheInternalAndTheStandardPort() async throws {
		let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

		defer {
			XCTAssertNoThrow(try group.syncShutdownGracefully())
		}

		let registry = ComposeDNSRegistry()
		registry.replaceAll(services: [], vms: [(name: "web", ip: "192.168.64.5")])

		let internalPort = try self.freeUDPPort()
		var standardPort = try self.freeUDPPort()

		while standardPort == internalPort {
			standardPort = try self.freeUDPPort()
		}

		let server = ComposeDNSServer(group: group, registry: registry, bindAddress: "127.0.0.1", internalPort: internalPort, standardPort: standardPort)

		try await server.startWithRetry(maxAttempts: 3, retryDelayNanoseconds: 100_000_000)

		for (port, id) in [(internalPort, Swift.UInt16(0x0101)), (standardPort, Swift.UInt16(0x0202))] {
			let answer = try XCTUnwrap(self.ask(self.encodeQuery(id: id, name: "web." + ComposeDNS.domainSuffix), port: port), "no answer on port \(port)")

			XCTAssertEqual(Int(answer[0]) << 8 | Int(answer[1]), Int(id), "port \(port)")
			XCTAssertEqual(answer[3] & 0x0F, 0, "port \(port) did not answer NOERROR")
			XCTAssertEqual(Int(answer[6]) << 8 | Int(answer[7]), 1, "port \(port) did not return one address")
			XCTAssertEqual(Array(answer.suffix(4)), [192, 168, 64, 5], "port \(port)")
		}

		await server.shutdown()
	}

	// MARK: - Registry

	func testRegistryReturnsRegisteredAddress() {
		let registry = ComposeDNSRegistry()

		registry.register(project: "myapp", service: "mariadb", ip: "192.168.64.5")

		XCTAssertEqual(registry.address(for: .service(.init(service: "mariadb", project: "myapp"))), "192.168.64.5")
		XCTAssertNil(registry.address(for: .service(.init(service: "phpmyadmin", project: "myapp"))))
	}

	func testRegistryScopesByProject() {
		let registry = ComposeDNSRegistry()

		registry.register(project: "myapp", service: "mariadb", ip: "192.168.64.5")
		registry.register(project: "otherapp", service: "mariadb", ip: "192.168.64.9")

		XCTAssertEqual(registry.address(for: .service(.init(service: "mariadb", project: "myapp"))), "192.168.64.5")
		XCTAssertEqual(registry.address(for: .service(.init(service: "mariadb", project: "otherapp"))), "192.168.64.9")
	}

	func testRegistryUnregisterRemovesOnlyThatEntry() {
		let registry = ComposeDNSRegistry()

		registry.register(project: "myapp", service: "mariadb", ip: "192.168.64.5")
		registry.register(project: "myapp", service: "phpmyadmin", ip: "192.168.64.6")

		XCTAssertTrue(registry.unregister(project: "myapp", service: "mariadb"))
		XCTAssertNil(registry.address(for: .service(.init(service: "mariadb", project: "myapp"))))
		XCTAssertEqual(registry.address(for: .service(.init(service: "phpmyadmin", project: "myapp"))), "192.168.64.6")
		XCTAssertFalse(registry.isEmpty)

		XCTAssertTrue(registry.unregister(project: "myapp", service: "phpmyadmin"))
		XCTAssertTrue(registry.isEmpty)
	}

	func testRegistryReplaceAllPopulatesBothServiceAndVMMaps() {
		let registry = ComposeDNSRegistry()

		registry.replaceAll(
			services: [(project: "myapp", service: "mariadb", ip: "192.168.64.5")],
			vms: [(name: "compose-myapp-mariadb", ip: "192.168.64.5"), (name: "standalone-vm", ip: "192.168.64.9")]
		)

		// The compose-tagged VM resolves both ways — by its compose identity and by its plain
		// VM name — while a VM with no compose tags only resolves by name.
		XCTAssertEqual(registry.address(for: .service(.init(service: "mariadb", project: "myapp"))), "192.168.64.5")
		XCTAssertEqual(registry.address(for: .vm("compose-myapp-mariadb")), "192.168.64.5")
		XCTAssertEqual(registry.address(for: .vm("standalone-vm")), "192.168.64.9")
		XCTAssertNil(registry.address(for: .service(.init(service: "standalone-vm", project: "myapp"))))
	}

	func testRegistryReplaceAllLooksUpVMNamesCaseInsensitively() {
		let registry = ComposeDNSRegistry()

		registry.replaceAll(services: [], vms: [(name: "MyVM", ip: "192.168.64.9")])

		XCTAssertEqual(registry.address(for: .vm("myvm")), "192.168.64.9")
		XCTAssertEqual(registry.address(for: .vm("MYVM")), "192.168.64.9")
	}

	func testRegistryReplaceAllFullyReplacesThePreviousSnapshot() {
		let registry = ComposeDNSRegistry()

		registry.replaceAll(services: [], vms: [(name: "stale-vm", ip: "192.168.64.1")])
		registry.replaceAll(services: [], vms: [(name: "fresh-vm", ip: "192.168.64.2")])

		XCTAssertNil(registry.address(for: .vm("stale-vm")), "a full replace must drop entries not present in the new snapshot")
		XCTAssertEqual(registry.address(for: .vm("fresh-vm")), "192.168.64.2")
	}

	// MARK: - Default network name

	func testLegacyNatNamesMapToDefaultNetwork() throws {
		XCTAssertEqual(BridgeAttachement(network: "nat").network, BridgeAttachement.defaultNetworkName)
		XCTAssertTrue(BridgeAttachement(network: "NAT shared network").isNAT())
		XCTAssertEqual(BridgeAttachement(argument: "nat")?.network, BridgeAttachement.defaultNetworkName)
		XCTAssertNil(BridgeAttachement(argument: "nat")?.macAddress)

		let decoded = try JSONDecoder().decode(BridgeAttachement.self, from: Data(#"{"network":"nat","mode":1}"#.utf8))

		XCTAssertTrue(decoded.isNAT())
		XCTAssertEqual(decoded.network, BridgeAttachement.defaultNetworkName)
		XCTAssertFalse(BridgeAttachement(network: "en0").isNAT())
	}

	func testSharedNetworkDoesNotEnableDNSByDefault() {
		let network = VZSharedNetwork(mode: .shared, netmask: "255.255.255.0", dhcpStart: "192.168.50.1", dhcpEnd: "192.168.50.254")

		XCTAssertEqual(network.dns, false)
		XCTAssertEqual(network.gateway, "192.168.50.1")
	}

	// MARK: - Cloud-init injection (ComposeFile.toBuildOptions)

	func testToBuildOptionsKeepsPostCommandsAndInjectsNoResolvectl() throws {
		let yaml = """
			name: myapp
			services:
			  mariadb:
			    image: ubuntu:24.04
			    post_commands:
			      - run_an_user_command
			"""
		let file = try YAMLDecoder().decode(ComposeFile.self, from: yaml)
		let svc = try XCTUnwrap(file.services["mariadb"])
		let built = try svc.toBuildOptions(name: "compose-myapp-mariadb", composeNetworks: nil)
		let path = try XCTUnwrap(built.options.userData)
		let userData = try String(contentsOfFile: path, encoding: .utf8)

		XCTAssertTrue(userData.contains("run_an_user_command"))
		// The split-DNS setup is done inside the guest (agent install script / provisioning
		// templates), never injected into a compose service's own user-data.
		XCTAssertFalse(userData.contains("resolvectl"))
	}
}
