import XCTest

@testable import CakerMobileKit

final class BundleReceiverTests: XCTestCase {
	private let contents = ClientAuthBundle.Contents(caCertificatePEM: "ca", clientCertificatePEM: "certificate", clientKeyPEM: "key")

	private func start() async throws -> (BundleReceiver, AsyncStream<BundleReceiver.Event>.Iterator, URL) {
		let receiver = BundleReceiver(port: 0)
		var events = receiver.events.makeAsyncIterator()

		receiver.start()

		guard case .listening(let port) = await events.next() else {
			throw XCTSkip("Can't listen on this host")
		}

		return (receiver, events, try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/")))
	}

	private func upload(_ data: Data, to url: URL) async throws -> (Int, String) {
		var request = URLRequest(url: url.appending(path: "upload"))

		request.httpMethod = "POST"

		let (body, response) = try await URLSession.shared.upload(for: request, from: data)

		return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: body, as: UTF8.self))
	}

	func testServesThePageAndReceivesAnEncryptedBundle() async throws {
		let (receiver, iterator, url) = try await start()
		var events = iterator

		defer { receiver.stop() }

		let (page, _) = try await URLSession.shared.data(from: url)

		XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("accept=\".cakerauth\""))

		let bundle = try ClientAuthBundle.seal(contents, name: "tv", code: "ABCD-EFGH-JKLM", iterations: 1_000)
		let (status, _) = try await upload(try bundle.encoded(), to: url)

		XCTAssertEqual(status, 200)

		guard case .received(let received) = await events.next() else {
			return XCTFail("No bundle")
		}

		XCTAssertEqual(try received.open(code: "ABCD-EFGH-JKLM"), contents)
	}

	func testRefusesWhatIsNotAnEncryptedBundle() async throws {
		let (receiver, _, url) = try await start()

		defer { receiver.stop() }

		let unencrypted = try ClientAuthBundle.seal(contents, name: "tv", code: nil)
		let refused = try await upload(try unencrypted.encoded(), to: url)
		let garbage = try await upload(Data("not a bundle".utf8), to: url)
		let large = try await upload(Data(repeating: 0x20, count: BundleReceiver.maximumSize + 1), to: url)

		XCTAssertEqual(refused.0, 400)
		XCTAssertEqual(refused.1, BundleReceiver.Page().notEncrypted)
		XCTAssertEqual(garbage.0, 400)
		XCTAssertEqual(large.0, 413)

		let (_, response) = try await URLSession.shared.data(from: url.appending(path: "other"))

		XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
	}
}
