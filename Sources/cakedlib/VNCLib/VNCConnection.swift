import CommonCrypto
import AppKit
import Compression
import CryptoKit
import Foundation
import Network
import Semaphore
import Synchronization
import System
import CakeAgentLib

extension [UInt8] {
	mutating func rfbSetBit(_ position: Int) {
		self[(position & 0xFF) / 8] |= (1 << (position % 8))
	}
}

private let kNotEnoughDataError = NSError(domain: "VNCConnectionError", code: 1004, userInfo: [NSLocalizedDescriptionKey: "Not enough data"])

protocol VNCConnectionDelegate: AnyObject {
	func vncConnectionResizeDesktop(_ connection: VNCConnection, screens: [VNCScreenDesktop])
	func vncConnectionDidDisconnect(_ connection: VNCConnection, clientAddress: String)
	func vncConnection(_ connection: VNCConnection, didReceiveError error: Error)
}

protocol VNCInputDelegate: AnyObject {
	func vncConnection(_ connection: VNCConnection, didReceiveKeyEvent key: UInt32, isDown: Bool)
	func vncConnection(_ connection: VNCConnection, didReceiveMouseEvent x: Int, y: Int, buttonMask: UInt8)
}

struct SetEncoding {
	var preferredEncoding: VNCSetEncoding.Encoding = .rfbEncodingNone
	var useCopyRect: Bool = false
	var useNewFBSize: Bool = false
	var useExtDesktopSize: Bool = false
	var cursorWasChanged: Bool = false
	var cursorWasMoved: Bool = false
	var useRichCursorEncoding: Bool = false
	var enableCursorPosUpdates: Bool = false
	var enableCursorShapeUpdates: Bool = false
	var enableLastRectEncoding: Bool = false
	var enableKeyboardLedState: Bool = false
	var enableSupportedMessages: Bool = false
	var enableSupportedEncodings: Bool = false
	var enableServerIdentity: Bool = false
	var enableContinousUpdate: Bool = false
	var appleVNCEncoding: Bool = false
}

final class VNCConnection: @unchecked Sendable {
	private enum PixelTranslationIndex: Int {
		case eightBit = 0
		case sixteenBit = 1
		case thirtyTwoBit = 2
	}

	private static let cursorLumaRedCoefficient: Int64 = 299
	private static let cursorLumaGreenCoefficient: Int64 = 587
	private static let cursorLumaBlueCoefficient: Int64 = 114

	weak var delegate: VNCConnectionDelegate?
	weak var inputDelegate: VNCInputDelegate?
	var sendFramebufferContinous: Bool = false

	/// Forwarded straight to `inputHandler.actionRecorder` — see `VNCInputHandler.actionRecorder`
	/// and `VNCServer.actionRecorder` for the rest of the wiring down from a running `caked record`
	/// session.
	var actionRecorder: RecordedActionHandler? {
		didSet {
			// inputHandler.actionRecorder is read from handleKeyEvent/handlePointerEvent, which
			// this file always dispatches onto DispatchQueue.main (see receiveKeyEvent/
			// receivePointerEvent below) — assign it on the same queue to avoid a cross-thread
			// read/write race on the closure reference when this setter is called from elsewhere
			// (e.g. VNCServer.connectionQueue).
			DispatchQueue.main.async {
				self.inputHandler.actionRecorder = self.actionRecorder
			}
		}
	}

	internal var connectionState: NWConnection.State {
		self.connection.state
	}

	private let connection: NWConnection
	private let framebuffer: VNCFramebuffer
	private let inputHandler: VNCInputHandler
	private var isAuthenticated = false
	private var clientAddress: String = String.empty
	private let connectionQueue = DispatchQueue(label: "vnc.connection")
	private var authChallenge: Data!
	private let vncPassword: String?
	private var majorVersion: Int = 3
	private var minorVersion: Int = 8
	private let logger = Logger("VNCConnection")
	private let name: String
	private var clientPixelFormat: VNCPixelFormat
	private var encodings = SetEncoding()
	private var translatePixelFormat: ClientTranslatePixelFormat = rfbTranslateNone
	private var translateLookupTable: [[any FixedWidthInteger]] = [[]]
	private var messageClientStream: AsyncStream<VNCClientMessageType>!
	private var messageClientContinuation: AsyncStream<VNCClientMessageType>.Continuation!
	private let sharedZStream: ZlibDeflateStream

	/// What this client knows about the desktop size. `announcedSize` is the last size sent to it
	/// (nil until the first update), `requestedSize` the size it asked for with SetDesktopSize and
	/// that hasn't been answered yet: the answer carries reason 1 instead of 0.
	private struct DesktopState {
		var announcedSize: VNCSize? = nil
		var requestedSize: VNCSize? = nil
		/// Incremented by every resize request, so a timeout only expires the request that armed it,
		/// not a newer one for the same dimensions.
		var requestGeneration: UInt64 = 0
	}

	private let desktopState = Mutex<DesktopState>(.init())

	/// Every server message is made of several writes: two messages written by two tasks at the same time
	/// (a reply to a request and a pushed frame) must never interleave on the wire.
	private let sendGate = AsyncSemaphore(value: 1)

	/// Bounds of a desktop a client may ask for. Anything inside is accepted.
	static let minimumDesktopSize = VNCSize(width: 160, height: 120)
	static let maximumDesktopSize = VNCSize(width: 8192, height: 4320)

	// VNC Auth constants
	private static let VNC_AUTH_NONE: UInt32 = 1
	private static let VNC_AUTH_VNC: UInt32 = 2
	private static let VNC_AUTH_OK: UInt32 = 0
	private static let VNC_AUTH_FAILED: UInt32 = 1

	init(_ name: String, connection: NWConnection, framebuffer: VNCFramebuffer, password: String? = nil) {
		self.name = name
		self.connection = connection
		self.framebuffer = framebuffer
		self.inputHandler = VNCInputHandler(targetView: framebuffer.sourceView)
		self.vncPassword = password
		self.clientPixelFormat = framebuffer.pixelFormat
		self.sharedZStream = try! ZlibDeflateStream()

		if case .hostPort(let host, _) = connection.endpoint {
			self.clientAddress = "\(host)"
		}
	}

	func start() {
		self.messageClientStream = AsyncStream { continuation in
			self.messageClientContinuation = continuation
		}

		connection.stateUpdateHandler = { [weak self] state in
			#if DEBUG
				self?.logger.debug("Connection state: \(state)")
			#endif

			switch state {
			case .ready:
				Task {
					do {
						try await self?.handleInitialHandshake()
					} catch {
						self?.logger.error("Failed to complete initial handshake: \(error)")
						self?.didReceiveError(error)
						self?.disconnect()

						return
					}

					do {
						try await self?.pollClientMessage()
					} catch {
						self?.logger.error("Failed to handle client messages: \(error)")
						self?.didReceiveError(error)
						self?.disconnect()
					}
				}

			case .cancelled, .failed:
				self?.handleDisconnection()
			default:
				break
			}
		}

		connection.start(queue: connectionQueue)
	}

	func disconnect() {
		connection.cancel()
	}

	private func transformPixel(_ pixelData: Data, width: Int, height: Int) -> Data {
		return self.translatePixelFormat(self.translateLookupTable, self.framebuffer.pixelFormat, pixelData, width * 4, width, height)
	}

	private func pixelTranslationIndex(for pixelFormat: VNCPixelFormat) -> Int {
		switch pixelFormat.bitsPerPixel {
		case 8:
			return PixelTranslationIndex.eightBit.rawValue
		case 16:
			return PixelTranslationIndex.sixteenBit.rawValue
		case 32:
			return PixelTranslationIndex.thirtyTwoBit.rawValue
		default:
			return PixelTranslationIndex.eightBit.rawValue
		}
	}

	private func singleTableLookup(source: VNCPixelFormat, target: VNCPixelFormat) -> [[any FixedWidthInteger]] {
		rfbInitTrueColourSingleTableFns[self.pixelTranslationIndex(for: target)](source, target)
	}

	private func rgbTableLookup(source: VNCPixelFormat, target: VNCPixelFormat) -> [[any FixedWidthInteger]] {
		rfbInitTrueColourRGBTablesFns[self.pixelTranslationIndex(for: target)](source, target)
	}

	private func singleTableTransform(source: VNCPixelFormat, target: VNCPixelFormat) -> ClientTranslatePixelFormat {
		rfbTranslateWithSingleTableFns[self.pixelTranslationIndex(for: source)][self.pixelTranslationIndex(for: target)]
	}

	private func rgbTableTransform(source: VNCPixelFormat, target: VNCPixelFormat) -> ClientTranslatePixelFormat {
		rfbTranslateWithRGBTablesFns[self.pixelTranslationIndex(for: source)][self.pixelTranslationIndex(for: target)]
	}

	private func translationConfiguration(source: VNCPixelFormat, target: VNCPixelFormat) -> (transform: ClientTranslatePixelFormat, lookupTable: [[any FixedWidthInteger]]) {
		if source.bitsPerPixel <= 16 {
			return (
				transform: self.singleTableTransform(source: source, target: target),
				lookupTable: self.singleTableLookup(source: source, target: target)
			)
		}

		return (
			transform: self.rgbTableTransform(source: source, target: target),
			lookupTable: self.rgbTableLookup(source: source, target: target)
		)
	}

	private func colorDistance(r: Int, g: Int, b: Int, to referenceColor: (r: UInt8, g: UInt8, b: UInt8)) -> Int {
		let deltaR = r - Int(referenceColor.r)
		let deltaG = g - Int(referenceColor.g)
		let deltaB = b - Int(referenceColor.b)

		return (deltaR * deltaR) + (deltaG * deltaG) + (deltaB * deltaB)
	}

	private func transformCursorPixels(_ pixelData: Data, width: Int, height: Int) -> Data {
		let cursorPixelFormat = VNCPixelFormat(
			bitsPerPixel: 32,
			depth: 24,
			bigEndianFlag: 0,
			trueColorFlag: 1,
			redMax: 255,
			greenMax: 255,
			blueMax: 255,
			redShift: 0,
			greenShift: 8,
			blueShift: 16
		)

		guard self.clientPixelFormat != cursorPixelFormat else {
			return pixelData
		}

		let configuration = self.translationConfiguration(source: cursorPixelFormat, target: self.clientPixelFormat)

		return configuration.transform(configuration.lookupTable, cursorPixelFormat, pixelData, width * 4, width, height)
	}

	private func buildXCursorPayload(cursor: VNCCursor) -> Data {
		let width = Int(cursor.header.width)
		let height = Int(cursor.header.height)

		guard width > 0, height > 0 else {
			return Data()
		}

		let bytesPerRow = (width + 7) / 8
		var primary = (r: UInt8(255), g: UInt8(255), b: UInt8(255))
		var secondary = (r: UInt8(0), g: UInt8(0), b: UInt8(0))
		var visiblePixels: [(r: Int, g: Int, b: Int, luma: Int64)] = []
		var totalLuma: Int64 = 0

		for row in 0..<height {
			for col in 0..<width {
				let maskIndex = row * bytesPerRow + col / 8
				guard maskIndex < cursor.mask.count else {
					continue
				}

				let bit = UInt8(1 << (7 - (col % 8)))
				guard (cursor.mask[maskIndex] & bit) != 0 else {
					continue
				}

				let pixelIndex = (row * width + col) * 4
				guard pixelIndex + 2 < cursor.data.count else {
					continue
				}

				let r = Int(cursor.data[pixelIndex])
				let g = Int(cursor.data[pixelIndex + 1])
				let b = Int(cursor.data[pixelIndex + 2])
				// ITU-R BT.601 luma coefficients approximate perceived brightness.
				// The coefficients are intentionally kept scaled by 1000 so the relative
				// brightness comparison retains precision without floating-point math.
				let luma = (
					(Self.cursorLumaRedCoefficient * Int64(r))
					+ (Self.cursorLumaGreenCoefficient * Int64(g))
					+ (Self.cursorLumaBlueCoefficient * Int64(b))
				)

				totalLuma += luma
				visiblePixels.append((r, g, b, luma))
			}
		}

		if !visiblePixels.isEmpty {
			let averageLuma = totalLuma / Int64(visiblePixels.count)
			var primarySum = (r: 0, g: 0, b: 0, count: 0)
			var secondarySum = (r: 0, g: 0, b: 0, count: 0)

			for pixel in visiblePixels {
				if pixel.luma >= averageLuma {
					primarySum.r += pixel.r
					primarySum.g += pixel.g
					primarySum.b += pixel.b
					primarySum.count += 1
				} else {
					secondarySum.r += pixel.r
					secondarySum.g += pixel.g
					secondarySum.b += pixel.b
					secondarySum.count += 1
				}
			}

			if primarySum.count > 0 {
				primary = (
					r: UInt8(primarySum.r / primarySum.count),
					g: UInt8(primarySum.g / primarySum.count),
					b: UInt8(primarySum.b / primarySum.count)
				)
			}

			if secondarySum.count > 0 {
				secondary = (
					r: UInt8(secondarySum.r / secondarySum.count),
					g: UInt8(secondarySum.g / secondarySum.count),
					b: UInt8(secondarySum.b / secondarySum.count)
				)
			} else {
				secondary = primary
			}
		}

		var bitmap = Data(count: bytesPerRow * height)

		for row in 0..<height {
			for col in 0..<width {
				let maskIndex = row * bytesPerRow + col / 8
				guard maskIndex < cursor.mask.count else {
					continue
				}

				let bit = UInt8(1 << (7 - (col % 8)))
				guard (cursor.mask[maskIndex] & bit) != 0 else {
					continue
				}

				let pixelIndex = (row * width + col) * 4
				guard pixelIndex + 2 < cursor.data.count else {
					continue
				}

				let r = Int(cursor.data[pixelIndex])
				let g = Int(cursor.data[pixelIndex + 1])
				let b = Int(cursor.data[pixelIndex + 2])
				let primaryDistance = self.colorDistance(r: r, g: g, b: b, to: primary)
				let secondaryDistance = self.colorDistance(r: r, g: g, b: b, to: secondary)

				if primaryDistance <= secondaryDistance {
					bitmap[maskIndex] |= bit
				}
			}
		}

		var payload = Data([primary.r, primary.g, primary.b, secondary.r, secondary.g, secondary.b])
		payload.append(bitmap)
		payload.append(cursor.mask)

		return payload
	}

	private func rfbSendRectEncodingRaw(_ pixelData: Data, width: Int, height: Int) async throws {
		var payload = VNCFramebufferUpdatePayload()

		payload.message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		payload.message.padding = 0
		payload.message.numberOfRectangles = UInt16(1).bigEndian

		payload.rectangle.x = 0
		payload.rectangle.y = 0
		payload.rectangle.width = UInt16(width).bigEndian
		payload.rectangle.height = UInt16(height).bigEndian
		payload.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingRaw.rawValue.bigEndian

		try await self.sendDatas(payload)
		try await self.sendDatas(pixelData)
	}

	private func rfbSendRectEncodingZlib(_ pixelData: Data, width: Int, height: Int) async throws {
		var payload = VNCFramebufferUpdatePayloadZLib()
		let lineWidthBytes = width * (Int(self.clientPixelFormat.bitsPerPixel) / 8)
		let compressed = try self.sharedZStream.compressedData(data: pixelData, offset: 0, length: height * lineWidthBytes, flush: .syncFlush)

		payload.compressedSize = UInt32(compressed.count).bigEndian
		payload.buffer.message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		payload.buffer.message.padding = 0
		payload.buffer.message.numberOfRectangles = UInt16(1).bigEndian

		payload.buffer.rectangle.x = 0
		payload.buffer.rectangle.y = 0
		payload.buffer.rectangle.width = UInt16(width).bigEndian
		payload.buffer.rectangle.height = UInt16(height).bigEndian
		payload.buffer.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingZlib.rawValue.bigEndian

		try await self.sendDatas(payload)
		try await self.sendDatas(compressed)
	}

	private func setClientColourMapBGR233() async throws {
		var data = Data(count: MemoryLayout<VNCSetColourMapEntries>.size + (256 * 3 * 2))

		data.withUnsafeMutableBytes { ptr in
			guard let message = ptr.bindMemory(to: VNCSetColourMapEntries.self).baseAddress else {
				return
			}

			message.pointee = VNCSetColourMapEntries()

			guard var ptr = ptr.bindMemory(to: UInt16.self).baseAddress else {
				return
			}

			ptr = ptr.advanced(by: MemoryLayout<VNCSetColourMapEntries>.size / 2)

			for b in 0..<4 {
				for g in 0..<8 {
					for r in 0..<8 {
						ptr.initialize(to: UInt16(r * 65535 / 7).bigEndian)
						ptr.initialize(to: UInt16(g * 65535 / 7).bigEndian)
						ptr.initialize(to: UInt16(b * 65535 / 7).bigEndian)
						ptr = ptr.advanced(by: 3)
					}
				}
			}
		}

		try await self.sendDatas(data)
		try await self.receiveAuthenticationChoice()
	}

	private func setClientPixelFormat(_ pixelFormat: VNCPixelFormat) async throws {
		var pixelFormat = pixelFormat

		guard pixelFormat.bitsPerPixel == 32 || pixelFormat.bitsPerPixel == 16 || pixelFormat.bitsPerPixel == 8 else {
			throw ServiceError(String(localized: "Unsupported pixel format"))
		}

		if pixelFormat.trueColorFlag == 0 {
			guard pixelFormat.bitsPerPixel == 8 else {
				throw ServiceError(String(localized: "Unsupported pixel format"))
			}

			try await setClientColourMapBGR233()

			pixelFormat = VNCPixelFormat(bitsPerPixel: 8, depth: 8, bigEndianFlag: 0, trueColorFlag: 1, redMax: 7, greenMax: 7, blueMax: 3, redShift: 0, greenShift: 3, blueShift: 6)
		}

		let serverPixelFormat = framebuffer.pixelFormat

		guard pixelFormat == serverPixelFormat else {
			let configuration = self.translationConfiguration(source: serverPixelFormat, target: pixelFormat)

			self.translatePixelFormat = configuration.transform
			self.translateLookupTable = configuration.lookupTable

			self.clientPixelFormat = pixelFormat
			return
		}

		self.clientPixelFormat = pixelFormat
		self.translatePixelFormat = rfbTranslateNone
	}

	private func handleInitialHandshake() async throws {
		// Send RFB protocol version
		try await self.sendDatas("RFB 003.008\n".data(using: .ascii)!)
		try await self.receiveClientVersion()
	}

	@discardableResult
	private func handleError(_ error: NWError?) -> Bool {
		if let error = error {
			self.logger.error(error)
			self.didReceiveError(error)
			self.disconnect()
			return false
		}

		return true
	}

	private func validateVNCAuthResponse(_ response: Data) -> Bool {
		guard let password = vncPassword, let challenge = self.authChallenge else {
			return false
		}

		// Prepare password (pad with zeros to 8 bytes, truncate if longer)
		var passwordBytes = Array(password.utf8)
		passwordBytes = Array(passwordBytes.prefix(8))
		while passwordBytes.count < 8 {
			passwordBytes.append(0)
		}

		// VNC uses DES with bit-reversed key
		let reversedKey = passwordBytes.map { reverseBits($0) }

		// Encrypt challenge with DES
		let expectedResponse = desEncrypt(data: challenge, key: Data(reversedKey))

		#if DEBUG
			self.logger.debug("Validating VNC authentication received response: \(response.toHexString())")
			self.logger.debug("Validating VNC authentication expected response: \(expectedResponse.toHexString())")
		#endif

		return expectedResponse == response
	}

	private func reverseBits(_ byte: UInt8) -> UInt8 {
		var result: UInt8 = 0
		var input = byte
		for _ in 0..<8 {
			result = (result << 1) | (input & 1)
			input >>= 1
		}
		return result
	}

	private func desEncrypt(data: Data, key: Data) -> Data {
		let keyBytes = [UInt8](key)
		let dataBytes = [UInt8](data)
		var outputBytes = [UInt8](repeating: 0, count: data.count)

		let keyLength = kCCKeySizeDES
		let algorithm = CCAlgorithm(kCCAlgorithmDES)
		let options = CCOptions(kCCOptionECBMode)

		var numBytesEncrypted = 0

		let cryptStatus = CCCrypt(
			CCOperation(kCCEncrypt),
			algorithm,
			options,
			keyBytes, keyLength,
			nil,  // IV
			dataBytes, data.count,
			&outputBytes, data.count,
			&numBytesEncrypted
		)

		guard cryptStatus == kCCSuccess else {
			return Data()
		}

		return Data(outputBytes.prefix(numBytesEncrypted))
	}

	private func didReceiveError(_ error: Error) {
		if let delegate = self.delegate {
			DispatchQueue.main.async {
				delegate.vncConnection(self, didReceiveError: error)
			}
		}
	}

	private func handleDisconnection() {
		if let delegate = self.delegate {
			DispatchQueue.main.async {
				delegate.vncConnectionDidDisconnect(self, clientAddress: self.clientAddress)
			}
		}
	}

	private func setDesktopSize(_ screens: [VNCScreenDesktop]) {
		if let delegate = self.delegate {
			DispatchQueue.main.async {
				delegate.vncConnectionResizeDesktop(self, screens: screens)
			}
		}
	}
}

// MARK: - Client auth negotation
extension VNCConnection {
	private func receiveClientVersion() async throws {
		let value = try await self.receiveDatas(ofType: UInt8.self, countOf: 12)

		if let versionString = String(bytes: value, encoding: .ascii) {
			// Parse client version (format: "RFB MMM.mmm\n")
			let trimmedVersion = versionString.trimmingCharacters(in: .whitespacesAndNewlines)

			if trimmedVersion.hasPrefix("RFB ") {
				let versionPart = String(trimmedVersion.dropFirst(4))  // Remove "RFB "
				let components = versionPart.components(separatedBy: ".")

				if components.count == 2, let majorVersion = Int(components[0]), let minorVersion = Int(components[1]) {
					self.majorVersion = majorVersion
					self.minorVersion = minorVersion

					#if DEBUG
						self.logger.debug("VNC Client version: \(self.majorVersion).\(self.minorVersion)")
					#endif

					// Check if we support this version (we support 3.3, 3.7, 3.8)
					if self.majorVersion == 3 && (self.minorVersion == 3 || self.minorVersion == 7 || self.minorVersion == 8) {
						// Version is supported, proceed with authentication
						try await self.sendAuthenticationMethods()
					} else {
						// Unsupported version
						throw NSError(domain: "VNCConnectionError", code: 1002, userInfo: [NSLocalizedDescriptionKey: "Unsupported VNC version: \(majorVersion).\(minorVersion)"])
					}
				} else {
					// Invalid version format
					throw NSError(domain: "VNCConnectionError", code: 1003, userInfo: [NSLocalizedDescriptionKey: "Invalid version format: \(versionPart)"])
				}
			} else {
				// Not a valid RFB protocol string
				throw NSError(domain: "VNCConnectionError", code: 1004, userInfo: [NSLocalizedDescriptionKey: "Invalid RFB protocol string: \(trimmedVersion)"])
			}
		} else {
			throw NSError(domain: "VNCConnectionError", code: 1001, userInfo: [NSLocalizedDescriptionKey: "Invalid client version format"])
		}
	}

	private func sendAuthenticationMethods() async throws {
		#if DEBUG
			self.logger.debug("Sending authentication methods for VNC \(majorVersion).\(minorVersion)")
		#endif

		// VNC 3.3 uses a different authentication protocol format
		if majorVersion == 3 && minorVersion == 3 {
			try await sendAuthenticationForVersion33()
		} else {
			// VNC 3.7+ uses the standard authentication list format
			try await sendAuthenticationForVersion37Plus()
		}
	}

	private func sendAuthenticationForVersion33() async throws {
		// VNC 3.3: Server decides authentication type, no list sent
		if vncPassword == nil {
			// Send AUTH_NONE directly (4 bytes, big endian)
			let authType: UInt32 = Self.VNC_AUTH_NONE.bigEndian

			try await self.sendDatas(authType)
			try await self.receiveClientInit()
		} else {
			// Send AUTH_VNC directly (4 bytes, big endian)
			let authType: UInt32 = Self.VNC_AUTH_VNC.bigEndian

			try await self.sendDatas(authType)
			try await self.sendVNCAuthChallenge()
		}
	}

	private func sendAuthenticationForVersion37Plus() async throws {
		// Send authentication type list
		let authData: [UInt8] = [1, vncPassword == nil ? UInt8(Self.VNC_AUTH_NONE) : UInt8(Self.VNC_AUTH_VNC)]

		try await self.sendDatas(authData)
		try await self.receiveAuthenticationChoice()
	}

	private func receiveClientInit() async throws {
		// Receive ClientInit message (1 byte: shared flag)
		let sharedFlag = try await self.receiveDatas(ofType: UInt8.self)

		#if DEBUG
			self.logger.debug("ClientInit received \(sharedFlag) starting VNC session")
		#endif

		// Send ServerInit and start receiving client messages
		try await self.sendServerInit()
	}

	private func receiveAuthenticationChoice() async throws {
		// Only used for VNC 3.7+ where client chooses from authentication list
		let authType = try await self.receiveDatas(ofType: UInt8.self)

		#if DEBUG
			self.logger.debug("Client chose authentication type: \(authType)")
		#endif

		if authType == UInt8(Self.VNC_AUTH_NONE) {
			// No authentication - proceed to authentication result
			try await self.sendAuthenticationResult(success: true)
		} else if authType == UInt8(Self.VNC_AUTH_VNC) {
			// VNC authentication - send challenge
			try await self.sendVNCAuthChallenge()
		} else {
			// Unsupported authentication type
			self.logger.error("Client requested unsupported authentication type: \(authType)")
			try await self.sendAuthenticationResult(success: false)
		}
	}

	private func sendVNCAuthChallenge() async throws {
		// Generate 16-byte random challenge
		self.authChallenge = Data((0..<16).map { _ in UInt8.random(in: 0...255) })

		#if DEBUG
			self.logger.debug("Sending VNC authentication challenge: \(authChallenge.toHexString())")
		#endif

		try await self.sendDatas(self.authChallenge!)
		try await self.receiveVNCAuthResponse()
	}

	private func receiveVNCAuthResponse() async throws {
		let value = try await self.receiveDatas(ofType: UInt8.self, countOf: 16)

		try await self.sendAuthenticationResult(success: self.validateVNCAuthResponse(Data(value)))
	}

	private func sendAuthenticationResult(success: Bool) async throws {
		#if DEBUG
			self.logger.debug("Sending authentication result: \(success ? "SUCCESS" : "FAILED")")
		#endif

		// VNC 3.3+: Always send authentication result
		let result: UInt32 = success ? Self.VNC_AUTH_OK.bigEndian : Self.VNC_AUTH_FAILED.bigEndian

		try await self.sendDatas(result)
		if success {
			try await self.receiveClientInit()
		} else {
			if self.majorVersion == 3 && self.minorVersion < 8 {
				self.disconnect()
			} else {
				// Send failure reason (mandatory in 3.7+)
				let reasonData = String(localized: "Authentication failed - invalid credentials").data(using: .utf8)!
				let reasonLength = UInt32(reasonData.count).bigEndian

				try await self.sendDatas(reasonLength)
				try await self.sendDatas(reasonData)

				self.disconnect()
			}
		}
	}

	private func sendServerInit() async throws {
		var serverInit = VNCServerInit()
		let nameData = self.name.data(using: .utf8)!
		let nameLength = UInt32(nameData.count).bigEndian

		serverInit.framebufferWidth = framebuffer.viewSize.width.bigEndian
		serverInit.framebufferHeight = framebuffer.viewSize.height.bigEndian
		serverInit.pixelFormat = self.clientPixelFormat.bigEndian

		try await self.sendDatas(serverInit)
		try await self.sendDatas(nameLength)
		try await self.sendDatas(nameData)

		self.isAuthenticated = true
		self.receiveClientMessages()

		#if DEBUG
			self.logger.debug("Send server init")
		#endif
	}
}

// MARK: - Receive client message
extension VNCConnection {
	private func receiveClientMessages() {
		#if DEBUG
			self.logger.trace("Poll client message")
		#endif

		self.receiveDatas(ofType: UInt8.self) { result in
			if case .success(let type) = result {
				self.messageClientContinuation.yield(VNCClientMessageType(rawValue: type))
			} else if case .failure(let error) = result {
				self.logger.error("Failed to receive client message type: \(error)")
				self.messageClientContinuation.finish()
			}
		}
	}

	private func pollClientMessage() async throws {
		#if DEBUG
			self.logger.trace("Poll client message")
		#endif

		if let messageClientStream {
			do {
				for await message in messageClientStream {
					try await self.handleClientMessage(message)
				}
			} catch {
				self.logger.error("Failed to handle client message: \(error)")
				self.didReceiveError(error)
				self.disconnect()
			}
		}
	}

	private func handleClientMessage(_ messageType: VNCClientMessageType) async throws {
		#if DEBUG
			if Logger.Level() >= .debug {
				if messageType != .keyEvent && messageType != .pointerEvent && messageType != .framebufferUpdateRequest && messageType != .clientCutText {
					self.logger.debug("Handle client message: \(messageType.debugDescription )")
				} else if Logger.Level() >= .trace {
					self.logger.trace("Handle client message: \(messageType.debugDescription )")
				}
			}
		#endif

		switch messageType {
		case .setPixelFormat:
			try await self.receiveSetPixelFormat()
		case .setEncodings:
			try await self.receiveSetEncodings()
		case .framebufferUpdateRequest:
			try await self.receiveFramebufferUpdateRequest()
		case .keyEvent:
			try await self.receiveKeyEvent()
		case .pointerEvent:
			try await self.receivePointerEvent()
		case .clientCutText:
			try await self.receiveClientCutText()
		case .framebufferUpdateContinue:
			try await self.receiveFramebufferUpdateContinue()
		case .clientFence:
			try await self.receiveClientFence()
		case .xvpServerMessage:
			try await self.receiveXVPServerMessage()
		case .setDesktopSize:
			try await self.receiveSetDesktopSize()
		case .giiClientVersion:
			try await self.receiveGIIClientVersion()
		case .qemuClientMessage:
			try await self.receiveQemuClientMessage()
		default:
			break
		}

		self.receiveClientMessages()
	}

	private func receiveSetPixelFormat() async throws {
		let value = try await self.receiveDatas(ofType: VNCSetPixelFormat.self, dataLength: 19)

		#if DEBUG
			self.logger.debug("Client set pixel format: \(value)")
		#endif

		try await self.setClientPixelFormat(value.pixelFormat)
	}

	private func receiveSetEncodings() async throws {
		let value = try await self.receiveDatas(ofType: VNCSetEncoding.self, dataLength: 3)
		let values = try await self.receiveDatas(ofType: Int32.self, countOf: Int(value.numberOfEncodings))
		var setEncoding = SetEncoding()

		#if DEBUG
			self.logger.debug("Client set encoding: \(values)")
		#endif

		values.forEach {
			if let encoding = VNCSetEncoding.Encoding(rawValue: Int32($0)) {
				#if DEBUG
					self.logger.debug("Client encoding: \(encoding)")
				#endif

				switch encoding {
				case .rfbEncodingCopyRect:
					setEncoding.useCopyRect = true
					break
				case .rfbEncodingZlib:
					if setEncoding.preferredEncoding == .rfbEncodingNone {
						setEncoding.preferredEncoding = encoding
					}
				// Only select framebuffer encodings that are actually implemented by sendUpdateBuffer.
				case .rfbEncodingRaw:
					if setEncoding.preferredEncoding == .rfbEncodingNone {
						setEncoding.preferredEncoding = encoding
					}
				case .rfbEncodingRRE, .rfbEncodingCoRRE, .rfbEncodingHextile, .rfbEncodingUltra, .rfbEncodingZRLE, .rfbEncodingZYWRLE, .rfbEncodingTight, .rfbEncodingTightPng, .rfbEncodingZlibHex:
					break
				case .rfbEncodingXCursor:
					setEncoding.enableCursorShapeUpdates = true
					setEncoding.cursorWasChanged = true
				case .rfbEncodingRichCursor:
					setEncoding.enableCursorShapeUpdates = true
					setEncoding.useRichCursorEncoding = true
					setEncoding.cursorWasChanged = true
				case .rfbEncodingPointerPos:
					setEncoding.enableCursorPosUpdates = true
					setEncoding.cursorWasMoved = true
				case .rfbEncodingLastRect:
					setEncoding.enableLastRectEncoding = true
				case .rfbEncodingNewFBSize:
					setEncoding.useNewFBSize = true
				case .rfbEncodingExtDesktopSize:
					setEncoding.useNewFBSize = true
					setEncoding.useExtDesktopSize = true
				case .rfbEncodingKeyboardLedState:
					setEncoding.enableKeyboardLedState = true
				case .rfbEncodingSupportedMessages:
					setEncoding.enableSupportedMessages = true
				case .rfbEncodingSupportedEncodings:
					setEncoding.enableSupportedEncodings = true
				case .rfbEncodingServerIdentity:
					setEncoding.enableServerIdentity = true
				case .rfbEncodingEnableContinousUpdate:
					setEncoding.enableContinousUpdate = true
				//default: break
				case .rfbEncodingNone:
					break
				case .rfbEncodingXvp:
					break
				case .appleEncoding1000:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1001:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1002:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1011:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1100:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1101:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1102:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1103:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1104:
					setEncoding.appleVNCEncoding = true
				case .appleEncoding1105:
					setEncoding.appleVNCEncoding = true
				}
			}
		}

		#if DEBUG
			if setEncoding.enableContinousUpdate || setEncoding.appleVNCEncoding {
				self.logger.debug("enable continous frame update")
			}
		#endif

		if setEncoding.enableCursorPosUpdates && setEncoding.enableCursorShapeUpdates == false {
			setEncoding.enableCursorPosUpdates = false
		}

		if setEncoding.preferredEncoding == .rfbEncodingNone {
			setEncoding.preferredEncoding = .rfbEncodingRaw
		}

		self.encodings = setEncoding

		if setEncoding.enableContinousUpdate {
			try await self.gated { try await self.sendDatas(Data(repeating: 150, count: 1)) }
		}
	}

	private func receiveFramebufferUpdateRequest() async throws {
		let value = try await self.receiveDatas(ofType: VNCFramebufferUpdateRequest.self, dataLength: 9)
		#if DEBUG
			self.logger.trace("Client request update: \(value)")
		#endif

		// Whether the size must be announced is decided by sendFramebufferUpdateThrowing, once per size
		let tile = self.fullFramebufferTile()
		let size = VNCSize(width: UInt16(tile.bounds.width), height: UInt16(tile.bounds.height))
		var cursorPosition: VNCPoint? = nil

		if let position = self.framebuffer.cursorPosition {
			cursorPosition = .init(position)
		}

		try await self.sendFramebufferUpdateThrowing(tiles: [tile], size: size, cursorPosition: cursorPosition, newSizePending: false)
	}

	private func receiveFramebufferUpdateContinue() async throws {
		let value = try await self.receiveDatas(ofType: VNCFramebufferUpdateContinue.self, dataLength: 9)

		self.sendFramebufferContinous = value.active != 0

		#if DEBUG
			self.logger.debug("Client request update continue: \(value)")
		#endif

		if value.active == 0 {
			try await self.gated { try await self.sendDatas(Data(repeating: 150, count: 1)) }
		}
	}

	private func receiveKeyEvent() async throws {
		let value = try await self.receiveDatas(ofType: VNCKeyEvent.self, dataLength: 7)

		#if DEBUG
			self.logger.debug("Client send key event: \(value.description)")
		#endif

		let down = value.downFlag != 0

		DispatchQueue.main.async {
			self.inputHandler.handleKeyEvent(key: value.key, isDown: down)
			self.inputDelegate?.vncConnection(self, didReceiveKeyEvent: value.key, isDown: value.downFlag != 0)
		}
	}

	private func receivePointerEvent() async throws {
		let value = try await self.receiveDatas(ofType: VNCPointerEvent.self, dataLength: 5)

		#if DEBUG
			self.logger.trace("Client send pointer event: \(value)")
		#endif

		DispatchQueue.main.async {
			self.inputHandler.handlePointerEvent(x: Int(value.xPosition), y: Int(value.yPosition), buttonMask: value.buttonMask)
			self.inputDelegate?.vncConnection(self, didReceiveMouseEvent: Int(value.xPosition), y: Int(value.yPosition), buttonMask: value.buttonMask)

			if self.encodings.enableCursorPosUpdates {
				self.encodings.cursorWasMoved = false
			}
		}
	}

	private func receiveClientCutText() async throws {
		let value = try await self.receiveDatas(ofType: VNCClientCutText.self, dataLength: 7)
		let values = try await self.receiveDatas(ofType: UInt8.self, countOf: Int(value.textLength))
		let text = String(decoding: values, as: Unicode.UTF8.self)

		#if DEBUG
			self.logger.trace("Client send cut text: \(text)")
		#endif

		DispatchQueue.main.async {
			self.inputHandler.handleClipboardText(text)
		}
	}

	private func receiveClientFence() async throws {
		#if DEBUG
			let value = try await self.receiveDatas(ofType: VNCFenceClient.self, dataLength: 9)
			let values = try await self.receiveDatas(ofType: UInt8.self, countOf: Int(value.payloadLength))

			self.logger.debug("Client send fence: \(value)")
			self.logger.debug("fences: \(values)")
		#else
			let value = try await self.receiveDatas(ofType: VNCFenceClient.self, dataLength: 9)
			_ = try await self.receiveDatas(ofType: UInt8.self, countOf: Int(value.payloadLength))
		#endif
	}

	private func receiveXVPServerMessage() async throws {
		#if DEBUG
			let value = try await self.receiveDatas(ofType: UInt8.self, countOf: 3)

			self.logger.debug("XVP server message: \(value)")
		#else
			_ = try await self.receiveDatas(ofType: UInt8.self, countOf: 3)
		#endif
	}

	private func receiveSetDesktopSize() async throws {
		let value = try await self.receiveDatas(ofType: VNCSetDesktopSize.self, dataLength: 7)

		#if DEBUG
			self.logger.debug("Client set desktop size: \(value)")
		#endif

		var screens = try await self.receiveDatas(ofType: VNCScreenDesktop.self, countOf: Int(value.numberOfScreen))

		#if DEBUG
			self.logger.debug("desktops: \(screens)")
		#endif

		guard screens.isEmpty == false else {
			return
		}

		// Everything is accepted, the size is only kept inside sane bounds
		let requested = VNCSize(
			width: min(max(value.width, Self.minimumDesktopSize.width), Self.maximumDesktopSize.width),
			height: min(max(value.height, Self.minimumDesktopSize.height), Self.maximumDesktopSize.height))
		let current = self.framebuffer.viewSize

		guard requested != current else {
			// Nothing to do, but the client waits for an answer: tell it the size it already has
			self.desktopState.withLock { $0.requestedSize = nil }

			await self.sendResizeAnswer(size: current, status: .noError)
			return
		}

		let generation = self.desktopState.withLock { state -> UInt64 in
			state.requestGeneration &+= 1
			state.requestedSize = requested

			return state.requestGeneration
		}

		screens[0].width = requested.width
		screens[0].height = requested.height

		self.setDesktopSize(screens)

		// The answer is the next size announce. If the guest never changes its display (provisioning,
		// refit disabled...) the client still gets one, with the size it really has.
		Task { [weak self] in
			try? await Task.sleep(for: .seconds(1.5))

			await self?.expireResizeRequest(requested, generation: generation)
		}
	}

	private func expireResizeRequest(_ requested: VNCSize, generation: UInt64) async {
		let expired = self.desktopState.withLock { state -> Bool in
			guard state.requestGeneration == generation, state.requestedSize == requested else {
				return false
			}

			state.requestedSize = nil

			return true
		}

		if expired {
			self.logger.debug("Resize to \(requested) not applied, keep \(self.framebuffer.viewSize)")

			await self.sendResizeAnswer(size: self.framebuffer.viewSize, status: .outOfResources)
		}
	}

	private func receiveGIIClientVersion() async throws {
		#if DEBUG
			let version = try await self.receiveDatas(ofType: VNCGiiVersion.self, dataLength: 3)
			let values = try await self.receiveDatas(ofType: UInt8.self, countOf: Int(version.length))

			self.logger.debug("Gii payload: \(values)")
		#else
			let version = try await self.receiveDatas(ofType: VNCGiiVersion.self, dataLength: 3)
			_ = try await self.receiveDatas(ofType: UInt8.self, countOf: Int(version.length))
		#endif
	}

	private func receiveQemuClientMessage() async throws {
		let value = try await self.receiveDatas(ofType: UInt8.self)

		#if DEBUG
			self.logger.debug("Client qemu message: \(value)")

			if value == 0 {
				let values = try await self.receiveDatas(ofType: VNCQemuKeyEvent.self)

				self.logger.debug("Client qemu key event: \(values)")
			} else if try await self.receiveDatas(ofType: UInt16.self) == 2 {
				let audio = try await self.receiveDatas(ofType: VNCQemuAudioFormat.self)

				self.logger.debug("Client qemu audio format: \(audio)")
			}
		#else
			if value == 0 {
				_ = try await self.receiveDatas(ofType: VNCQemuKeyEvent.self)
			} else if try await self.receiveDatas(ofType: UInt16.self) == 2 {
				_ = try await self.receiveDatas(ofType: VNCQemuAudioFormat.self)
			}
		#endif
	}

}

// MARK: - Send server message
extension VNCConnection {
	/// Status codes of an ExtendedDesktopSize rectangle (RFB, "ExtendedDesktopSize pseudo-encoding").
	enum ResizeStatus: UInt16 {
		case noError = 0
		case prohibited = 1
		case outOfResources = 2
		case invalidLayout = 3
	}

	/// Full framebuffer as one tile. The size is read under the same lock the producer holds while it swaps pixels and size.
	func fullFramebufferTile() -> VNCFramebuffer.VNCFramebufferTile {
		self.framebuffer.pixelData.withLock {
			VNCFramebuffer.VNCFramebufferTile(bounds: .init(x: 0, y: 0, width: Int(self.framebuffer.viewSize.width), height: Int(self.framebuffer.viewSize.height)), pixels: $0, sha256: nil)
		}
	}

	private func gated<T>(_ body: () async throws -> T) async rethrows -> T {
		await self.sendGate.wait()

		defer {
			self.sendGate.signal()
		}

		return try await body()
	}

	/// One rectangle telling the client the desktop size: ExtendedDesktopSize (reason in x, status in y) or, for
	/// a client that only knows NewFBSize, a plain size change. Part of a FramebufferUpdate message, never alone.
	private func sendSizeRectangle(size: VNCSize, reason: UInt16, status: ResizeStatus) async throws {
		var rectangle = VNCRectangle()

		rectangle.width = size.width.bigEndian
		rectangle.height = size.height.bigEndian

		#if DEBUG
			self.logger.debug("sendSizeRectangle: \(size), reason: \(reason), status: \(status), ext: \(self.encodings.useExtDesktopSize)")
		#endif

		if self.encodings.useExtDesktopSize {
			var message = VNCExtDesktopSizeMessage()

			rectangle.x = reason.bigEndian
			rectangle.y = status.rawValue.bigEndian
			rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingExtDesktopSize.rawValue.bigEndian

			message.numOfScreens = 1
			message.screen.width = size.width.bigEndian
			message.screen.height = size.height.bigEndian

			try await self.sendDatas(rectangle)
			try await self.sendDatas(message)
		} else {
			rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingNewFBSize.rawValue.bigEndian

			try await self.sendDatas(rectangle)
		}
	}

	/// The size travels in a FramebufferUpdate of its own, before the pixels. The client reads a whole message against
	/// the framebuffer it had when the message began: the pixels of a new size in the same message are drawn into the
	/// old framebuffer ("Invalid region") and the client stays black, with only the later differences showing.
	private func sendSizeMessage(size: VNCSize, reason: UInt16, status: ResizeStatus) async throws {
		var message = VNCFramebufferUpdateMsg()

		message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		message.numberOfRectangles = UInt16(1).bigEndian

		try await self.sendDatas(message)
		try await self.sendSizeRectangle(size: size, reason: reason, status: status)
	}

	/// Answer to a SetDesktopSize that changes nothing, or that the guest did not follow.
	func sendResizeAnswer(size: VNCSize, status: ResizeStatus) async {
		guard self.isAuthenticated && self.connection.state == .ready && self.encodings.useNewFBSize else {
			return
		}

		do {
			try await self.gated {
				// The client may rebuild its framebuffer on an answer (a different screen layout): repaint it
				let tile = self.fullFramebufferTile()
				let tileSize = VNCSize(width: UInt16(tile.bounds.width), height: UInt16(tile.bounds.height))

				self.desktopState.withLock { $0.announcedSize = tileSize }

				try await self.sendSizeMessage(size: tileSize, reason: 1, status: status)
				try await self.sendUpdateBuffer([tile])
			}
		} catch {
			self.logger.error("send resize answer failed: \(error)")
			self.didReceiveError(error)
		}
	}

	private func sendUpdateBuffer(_ tiles: [VNCFramebuffer.VNCFramebufferTile]) async throws {
		let transformedTiles = tiles.compactMap { tile in
			VNCFramebuffer.VNCFramebufferTile(bounds: tile.bounds, pixels: transformPixel(tile.pixels, width: Int(tile.bounds.width), height: Int(tile.bounds.height)), sha256: nil)
		}

		var message: VNCFramebufferUpdateMsg = VNCFramebufferUpdateMsg()
		var rectangle: VNCRectangleZLib = VNCRectangleZLib()
		let preferredEncoding: VNCSetEncoding.Encoding = self.encodings.preferredEncoding
		//let preferredEncoding: VNCSetEncoding.Encoding = VNCSetEncoding.Encoding.rfbEncodingRaw

		message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		message.padding = 0
		message.numberOfRectangles = UInt16(tiles.count).bigEndian

		try await self.sendDatas(message)

#if DEBUGVNC
		var index = 0
		self.logger.debug("Send tiles: \(transformedTiles.count)")
#endif

		for tile in transformedTiles {
			rectangle.rectangle.x = UInt16(tile.bounds.origin.x).bigEndian
			rectangle.rectangle.y = UInt16(tile.bounds.origin.y).bigEndian
			rectangle.rectangle.width = UInt16(tile.bounds.width).bigEndian
			rectangle.rectangle.height = UInt16(tile.bounds.height).bigEndian

			#if DEBUGVNC
			self.logger.debug("Send tile[\(index)]: \(tile.bounds)")
			index += 1
			#endif

			if preferredEncoding == .rfbEncodingZlib {
				rectangle.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingZlib.rawValue.bigEndian
				let compressed = try self.sharedZStream.compressedData(data: tile.pixels, offset: 0, length: tile.pixels.count, flush: .syncFlush)

				rectangle.compressedSize = UInt32(compressed.count).bigEndian

				try await self.sendDatas(rectangle)
				try await self.sendDatas(compressed)
			} else {
				rectangle.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingRaw.rawValue.bigEndian
				try await self.sendDatas(rectangle.rectangle)
				try await self.sendDatas(tile.pixels)
			}
		}

		if self.encodings.enableContinousUpdate && self.sendFramebufferContinous == false {
			self.sendFramebufferContinous = true
		}
	}

	func sendFramebufferUpdateThrowing(tiles: [VNCFramebuffer.VNCFramebufferTile], size: VNCSize, cursorPosition: VNCPoint?, newSizePending: Bool) async throws {
		guard isAuthenticated && self.connection.state == .ready else {
			return
		}

		try await self.gated {
			var sendSupportedMessages = false
			var sendSupportedEncodings = false
			var tiles = tiles
			var size = size
			var sizeAnnounce: (size: VNCSize, reason: UInt16)? = nil

			if self.encodings.enableSupportedEncodings {
				sendSupportedEncodings = true
				self.encodings.enableSupportedEncodings = false
			}

			if self.encodings.enableSupportedMessages {
				sendSupportedMessages = true
				self.encodings.enableSupportedMessages = false
			}

			if self.encodings.useNewFBSize {
				// A client is told a size once. Without a size change in between it must not be told again:
				// a client that sees the same size twice has nothing to do, but one that is told a different
				// one gets a new framebuffer, and answers by asking for its own size.
				let announce = self.desktopState.withLock { state -> (previous: VNCSize?, reason: UInt16)? in
					if state.announcedSize == size && newSizePending == false {
						return nil
					}

					let previous = state.announcedSize
					let reason: UInt16 = state.requestedSize == nil ? 0 : 1

					state.announcedSize = size
					state.requestedSize = nil

					return (previous, reason)
				}

				if let announce {
					if let previous = announce.previous, previous != size {
						// This client skipped the frame the size changed on: it needs the whole picture, not a difference
						let tile = self.fullFramebufferTile()

						tiles = [tile]
						size = VNCSize(width: UInt16(tile.bounds.width), height: UInt16(tile.bounds.height))

						self.desktopState.withLock { $0.announcedSize = size }
					}

					sizeAnnounce = (size, announce.reason)
				}
			}

			#if TRACE
				self.logger.debug("sendFramebufferUpdateThrowing: \(tiles.count) tiles, size: \(size), announce: \(String(describing: sizeAnnounce)), cursorPosition: \(String(describing: cursorPosition))")
			#endif

			if let sizeAnnounce {
				try await self.sendSizeMessage(size: sizeAnnounce.size, reason: sizeAnnounce.reason, status: .noError)
			}

			try await self.sendUpdateBuffer(tiles)

			if let cursorPosition, self.encodings.cursorWasMoved && self.encodings.enableCursorPosUpdates {
				self.encodings.cursorWasMoved = false
				try await self.sendCursorPositionUpdate(cursorPosition: cursorPosition)
			}

			if self.encodings.cursorWasChanged && self.encodings.enableCursorShapeUpdates {
				self.encodings.cursorWasChanged = false
				if let cursor = self.framebuffer.cursor?.vncCursor {
					try await self.sendCursorShapeUpdate(cursor: cursor)
				}
			}

			if sendSupportedMessages {
				try await self.sendSupportedMessages()
			}

			if sendSupportedEncodings {
				try await self.sendSupportedEncodings()
			}
		}
	}

	func sendCursorUpdate(cursor: VNCCursor) async {
		if isAuthenticated && self.connection.state == .ready {
			do {
				// Check if cursor shape updates are enabled
				if self.encodings.enableCursorShapeUpdates {
					try await self.gated {
						try await self.sendCursorShapeUpdate(cursor: cursor)
					}
				}
			} catch {
				self.logger.error("send cursor update failed: \(error)")
				self.didReceiveError(error)
			}
		}
	}

	func sendCursorPosition(cursorPosition: VNCPoint) async {
		if isAuthenticated && self.connection.state == .ready {
			do {
				// Check if cursor position updates are enabled
				if self.encodings.enableCursorPosUpdates {
					try await self.gated {
						try await self.sendCursorPositionUpdate(cursorPosition: cursorPosition)
					}
				}
			} catch {
				self.logger.error("send cursor update failed: \(error)")
				self.didReceiveError(error)
			}
		}
	}

	func sendCursorPositionUpdate(cursorPosition: VNCPoint) async throws {
		var payload = VNCFramebufferUpdatePayload()

		payload.message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		payload.message.padding = 0
		payload.message.numberOfRectangles = UInt16(1).bigEndian

		payload.rectangle.x = cursorPosition.x.bigEndian
		payload.rectangle.y = cursorPosition.y.bigEndian
		payload.rectangle.width = 0
		payload.rectangle.height = 0
		payload.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingPointerPos.rawValue.bigEndian

		try await self.sendDatas(payload)
	}


	private func sendCursorShapeUpdate(cursor: VNCCursor) async throws {
		// Send framebuffer update header
		var payload = VNCFramebufferUpdatePayload()

		payload.message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		payload.message.padding = 0
		payload.message.numberOfRectangles = UInt16(1).bigEndian

		// Rectangle header with cursor encoding
		payload.rectangle.x = cursor.header.hotX.bigEndian
		payload.rectangle.y = cursor.header.hotY.bigEndian
		payload.rectangle.width = cursor.header.width.bigEndian
		payload.rectangle.height = cursor.header.height.bigEndian

		// Use RichCursor encoding if configured, otherwise XCursor
		let encodingValue = self.encodings.useRichCursorEncoding 
			? VNCSetEncoding.Encoding.rfbEncodingRichCursor.rawValue
			: VNCSetEncoding.Encoding.rfbEncodingXCursor.rawValue
		payload.rectangle.encoding = encodingValue.bigEndian

		try await self.sendDatas(payload)

		if self.encodings.useRichCursorEncoding {
			try await self.sendDatas(transformCursorPixels(cursor.data, width: Int(cursor.header.width), height: Int(cursor.header.height)))
			try await self.sendDatas(cursor.mask)
		} else {
			try await self.sendDatas(buildXCursorPayload(cursor: cursor))
		}

		// Clear the cursor update flag
		self.encodings.cursorWasChanged = false
	}

	func sendFramebufferUpdate(tiles: [VNCFramebuffer.VNCFramebufferTile], size: VNCSize, cursorPosition: VNCPoint?, newSizePending: Bool) async {
		if isAuthenticated && self.connection.state == .ready {
			do {
				try await self.sendFramebufferUpdateThrowing(tiles: tiles, size: size, cursorPosition: cursorPosition, newSizePending: newSizePending)
			} catch {
				self.logger.error("send framebuffer failed error: \(error)")
				self.didReceiveError(error)
				self.disconnect()
			}
		}
	}

	func sendSupportedMessages() async throws {
		#if DEBUG
			self.logger.debug("sendSupportedMessages")
		#endif

		var payload = VNCFramebufferUpdatePayload()
		var client2server: [UInt8] = Array(repeating: 0, count: 32) /* maximum of 256 message types (256/8)=32 */
		var server2client: [UInt8] = Array(repeating: 0, count: 32) /* maximum of 256 message types (256/8)=32 */

		payload.message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		payload.message.padding = 0
		payload.message.numberOfRectangles = UInt16(1).bigEndian

		payload.rectangle.x = 0
		payload.rectangle.y = 0
		payload.rectangle.width = UInt16(64).bigEndian
		payload.rectangle.height = 0
		payload.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingSupportedMessages.rawValue.bigEndian

		client2server.rfbSetBit(Int(VNCClientMessageType.setPixelFormat.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.setEncodings.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.framebufferUpdateRequest.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.keyEvent.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.pointerEvent.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.clientCutText.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.setDesktopSize.rawValue))
		client2server.rfbSetBit(Int(VNCClientMessageType.framebufferUpdateContinue.rawValue))

		server2client.rfbSetBit(Int(VNCServerMessageType.rfbFramebufferUpdate.rawValue))
		server2client.rfbSetBit(Int(VNCServerMessageType.rfbResizeFrameBuffer.rawValue))

		try await self.sendDatas(payload)
		try await self.sendDatas(client2server)
		try await self.sendDatas(server2client)
	}

	func sendSupportedEncodings() async throws {
		#if DEBUG
			self.logger.debug("sendSupportedEncodings")
		#endif

		var payload = VNCFramebufferUpdatePayload()
		let supportedEncoding: [Int32] = [
			VNCSetEncoding.Encoding.rfbEncodingRaw.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingZlib.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingNewFBSize.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingExtDesktopSize.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingSupportedMessages.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingSupportedEncodings.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingXCursor.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingRichCursor.rawValue.bigEndian,
			VNCSetEncoding.Encoding.rfbEncodingPointerPos.rawValue.bigEndian,
		]

		payload.message.messageType = 0  // VNC_MSG_FRAMEBUFFER_UPDATE
		payload.message.padding = 0
		payload.message.numberOfRectangles = UInt16(1).bigEndian

		payload.rectangle.x = 0
		payload.rectangle.y = 0
		payload.rectangle.width = UInt16(supportedEncoding.count * 4).bigEndian
		payload.rectangle.height = UInt16(supportedEncoding.count).bigEndian
		payload.rectangle.encoding = VNCSetEncoding.Encoding.rfbEncodingSupportedEncodings.rawValue.bigEndian

		try await self.sendDatas(payload)
		try await self.sendDatas(supportedEncoding)
	}
}

// MARK: - Sync Network data Handlers
extension VNCConnection {
	private func sendDatas<T>(_ data: [T], completion: @escaping (_ error: NWError?) -> Void) {
		var msg = Data(count: MemoryLayout<T>.size * data.count)

		msg.withUnsafeMutableBytes { rawBuffer in
			guard let base = rawBuffer.bindMemory(to: T.self).baseAddress else {
				return
			}
			let buffer = UnsafeMutableBufferPointer(start: base, count: data.count)
			_ = buffer.initialize(from: data)
		}

		self.sendDatas(msg, completion: completion)
	}

	func sendDatas<T>(_ data: T, completion: @escaping (_ error: NWError?) -> Void) {
		var msg = Data(count: MemoryLayout<T>.size)

		msg.withUnsafeMutableBytes { ptr in
			ptr.bindMemory(to: T.self).baseAddress!.pointee = data
		}

		self.sendDatas(msg, completion: completion)
	}

	func sendDatas(_ data: Data, completion: @escaping (_ error: NWError?) -> Void) {
		if self.connection.state == .ready {
			self.connection.send(content: data, completion: .contentProcessed { completion($0) })
		} else {
			completion(NWError.posix(.EADDRNOTAVAIL))
		}
	}

	private func receiveDatas<T: VNCLoadMessage>(ofType: T.Type, countOf: Int, dataLength: Int = MemoryLayout<T>.size, _ completion: @escaping (Result<[T], Error>) -> Void) {
		self.connection.receive(minimumIncompleteLength: countOf * dataLength, maximumLength: countOf * dataLength) { [weak self] data, _, _, error in
			guard let self = self else { return }

			if self.handleError(error) {
				// The whole run is needed: a client that sends less and closes (a port probe) would otherwise index past the buffer
				if let data = data, data.count >= countOf * dataLength {
					var values: [T] = []
					values.reserveCapacity(countOf)

					data.withUnsafeBytes { ptr in
						for offset in 0..<countOf {
							let start = offset * dataLength
							let end = start + dataLength

							values.append(T.load(from: UnsafeRawBufferPointer(rebasing: ptr[start..<end])))
						}
					}

					completion(.success(values))
				} else {
					self.didReceiveError(kNotEnoughDataError)
					self.disconnect()
					completion(.failure(kNotEnoughDataError))
				}
			} else {
				completion(.failure(error!))
			}
		}
	}

	private func receiveDatas<T: VNCLoadMessage>(ofType: T.Type, dataLength: Int = MemoryLayout<T>.size, _ completion: @escaping (Result<T, Error>) -> Void) {
		self.connection.receive(minimumIncompleteLength: dataLength, maximumLength: dataLength) { [weak self] data, _, _, error in
			guard let self = self else { return }

			if self.handleError(error) {
				if let data = data, data.count >= dataLength {
					let value = data.withUnsafeBytes { ptr in
						T.load(from: ptr)
					}

					completion(.success(value))
				} else {
					self.didReceiveError(kNotEnoughDataError)
					self.disconnect()
					completion(.failure(kNotEnoughDataError))
				}
			} else {
				completion(.failure(error!))
			}
		}
	}

}

// MARK: - Async Network data Handlers
extension VNCConnection {
	private func sendDatas<T>(_ data: [T]) async throws {
		var msg = Data(count: MemoryLayout<T>.size * data.count)

		msg.withUnsafeMutableBytes { rawBuffer in
			guard let base = rawBuffer.bindMemory(to: T.self).baseAddress else {
				return
			}
			let buffer = UnsafeMutableBufferPointer(start: base, count: data.count)
			_ = buffer.initialize(from: data)
		}

		try await sendDatas(msg)
	}

	private func sendDatas<T>(_ data: T) async throws {
		var msg = Data(count: MemoryLayout<T>.size)

		msg.withUnsafeMutableBytes { ptr in
			ptr.bindMemory(to: T.self).baseAddress!.pointee = data
		}

		try await sendDatas(msg)
	}

	private func sendDatas(_ data: Data) async throws {
		if self.connection.state == .ready {
			// Use an AsyncStream to await completion of the send
			let stream = AsyncStream<NWError?> { continuation in
				self.connection.send(
					content: data,
					completion: .contentProcessed { error in
						continuation.yield(error)
						continuation.finish()
					})
			}

			// Await the first (and only) event signaling send completion
			for await error in stream {
				if let error {
					throw error
				}

				break
			}
		} else {
			throw NWError.posix(.EADDRNOTAVAIL)
		}
	}

	private func receiveDatas<T: VNCLoadMessage>(ofType: T.Type, countOf: Int, dataLength: Int = MemoryLayout<T>.size) async throws -> [T] {
		let stream = AsyncStream<Result<[T], Error>> { continuation in
			self.connection.receive(minimumIncompleteLength: countOf * dataLength, maximumLength: countOf * dataLength) { [weak self] data, _, _, error in
				guard let self = self else { return }
				var result: Result<[T], Error>

				if self.handleError(error) {
					// The whole run is needed: a client that sends less and closes would otherwise index past the buffer
					if let data = data, data.count >= countOf * dataLength {
						var values: [T] = []
						values.reserveCapacity(countOf)

						data.withUnsafeBytes { ptr in
							for offset in 0..<countOf {
								let start = offset * dataLength
								let end = start + dataLength

								values.append(T.load(from: UnsafeRawBufferPointer(rebasing: ptr[start..<end])))
							}
						}

						result = .success(values)
					} else {
						result = .failure(kNotEnoughDataError)
					}
				} else {
					result = .failure(error!)
				}

				continuation.yield(result)
				continuation.finish()
			}
		}

		for await result in stream {
			if case .success(let result) = result {
				return result
			} else if case .failure(let error) = result {
				throw error
			}
		}

		throw kNotEnoughDataError
	}

	private func receiveDatas<T: VNCLoadMessage>(ofType: T.Type, dataLength: Int = MemoryLayout<T>.size) async throws -> T {
		let stream = AsyncStream<Result<T, Error>> { continuation in
			self.connection.receive(minimumIncompleteLength: dataLength, maximumLength: dataLength) { [weak self] data, _, _, error in
				guard let self = self else { return }
				var result: Result<T, Error>

				if self.handleError(error) {
					if let data = data, data.count >= dataLength {
						let value = data.withUnsafeBytes { ptr in
							T.load(from: ptr)
						}

						result = .success(value)
					} else {
						result = .failure(kNotEnoughDataError)
					}
				} else {
					result = .failure(error!)
				}

				continuation.yield(result)
				continuation.finish()
			}
		}

		for await result in stream {
			if case .success(let result) = result {
				return result
			} else if case .failure(let error) = result {
				throw error
			}
		}

		throw kNotEnoughDataError
	}
}
