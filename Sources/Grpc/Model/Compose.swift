//
//  Compose.swift
//  Caker
//
//  Created by Frederic BOLTZ on 26/06/2026.
//
import Foundation

public struct ComposeReplyUp: Codable {
	public var name: String
	public var success: Bool
	public var reason: String

	public init(name: String, success: Bool, reason: String) {
		self.name = name
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_ComposeReply.ComposeReplyUp) {
		self.name = from.name
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_ComposeReply.ComposeReplyUp {
		.with {
			$0.name = self.name
			$0.success = self.success
			$0.reason = self.reason
		}
	}
}

/// What `compose up` is doing, for a client to show while it waits for the result.
public enum ComposeProgress: Codable, Sendable, Equatable {
	case step(String)
	case substep(String)
	/// Fraction completed of the current step, 0...1.
	case fraction(Double)

	/// Nil for the last message of the stream, which carries the result.
	public init?(_ from: Caked_ComposeUpStreamReply) {
		switch from.current {
		case .step(let message):
			self = .step(message)
		case .substep(let message):
			self = .substep(message)
		case .progress(let fraction):
			self = .fraction(fraction)
		default:
			return nil
		}
	}

	public var caked: Caked_ComposeUpStreamReply {
		.with {
			switch self {
			case .step(let message):
				$0.step = message
			case .substep(let message):
				$0.substep = message
			case .fraction(let fraction):
				$0.progress = fraction
			}
		}
	}
}

/// Turns the progress of the builds `compose up` runs into `ComposeProgress`: the end of one build is not the end
/// of `up`, and a download fraction is only passed on when its percentage changes.
public final class ComposeProgressReporter: @unchecked Sendable {
	private let lock = NSLock()
	private let send: (ComposeProgress) -> Void
	private var lastPercent = -1

	public init(_ send: @escaping (ComposeProgress) -> Void) {
		self.send = send
	}

	public func report(_ value: ProgressObserver.ProgressValue) {
		self.lock.lock()
		defer { self.lock.unlock() }

		switch value {
		case .step(let message):
			self.lastPercent = -1
			self.send(.step(message))
		case .substep(let message):
			self.send(.substep(message))
		case .progress(_, let value) where value.isFinite:
			// Limited first: converting a huge value to `Int` traps.
			let fraction = min(max(value, 0), 1)
			let percent = Int(100 * fraction)

			if percent != self.lastPercent {
				self.lastPercent = percent
				self.send(.fraction(fraction))
			}
		default:
			break
		}
	}
}

public struct ComposeReplyDown: Codable {
	public var name: String
	public var success: Bool
	public var reason: String

	public init(name: String, success: Bool, reason: String) {
		self.name = name
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_ComposeReply.ComposeReplyDown) {
		self.name = from.name
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_ComposeReply.ComposeReplyDown {
		.with {
			$0.name = self.name
			$0.success = self.success
			$0.reason = self.reason
		}
	}
}

public struct ComposeReplyDelete: Codable {
	public var name: String
	public var success: Bool
	public var reason: String

	public init(name: String, success: Bool, reason: String) {
		self.name = name
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_ComposeReply.ComposeReplyDelete) {
		self.name = from.name
		self.success = from.success
		self.reason = from.reason
	}

	public var caked: Caked_ComposeReply.ComposeReplyDelete {
		.with {
			$0.name = self.name
			$0.success = self.success
			$0.reason = self.reason
		}
	}
}

public struct ComposeServiceInfo: Codable, Hashable {
	public var name: String
	public var image: String
	public var status: String
	public var running: Bool

	public init(name: String, image: String, status: String, running: Bool) {
		self.name = name
		self.image = image
		self.status = status
		self.running = running
	}

	public init(_ from: Caked_ComposeReply.ComposeServiceInfo) {
		self.name = from.serviceName
		self.image = from.image
		self.status = from.status
		self.running = from.running
	}

	public var caked: Caked_ComposeReply.ComposeServiceInfo {
		.with {
			$0.serviceName = self.name
			$0.image = self.image
			$0.status = self.status
			$0.running = self.running
		}
	}
}

public struct ComposeReplyPs: Codable {
	public var name: String
	public var services: [ComposeServiceInfo]
	public var success: Bool
	public var reason: String

	public init(name: String, services: [ComposeServiceInfo], success: Bool, reason: String) {
		self.name = name
		self.services = services
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_ComposeReply.ComposeReplyPs) {
		self.name = from.composeName
		self.success = from.success
		self.reason = from.reason
		self.services = from.services.map { ComposeServiceInfo($0) }
	}

	public var caked: Caked_ComposeReply.ComposeReplyPs {
		.with {
			$0.composeName = self.name
			$0.success = self.success
			$0.reason = self.reason
			$0.services = self.services.map { $0.caked }
		}
	}
}

/// A row of the project table of `compose ps` and `compose ls`.
public struct ComposeProjectRepresentation: Codable {
	public var name: String
	public var status: String

	public init(_ from: ComposeReplyList.ComposeInfo) {
		self.name = from.name
		self.status = from.statusSummary
	}
}

public struct ComposeReplyList: Codable {
	public struct ComposeInfo: Codable, Hashable, Identifiable {
		public var name: String
		public var services: [ComposeServiceInfo]
		/// YAML of the definition registered for this project (`compose.json`), empty when the
		/// `caked` that answered predates the field.
		public var composeDatas: Data

		public var id: String { self.name }

		public static func == (lhs: ComposeInfo, rhs: ComposeInfo) -> Bool {
			lhs.name == rhs.name
		}

		public func hash(into hasher: inout Hasher) {
			hasher.combine(self.name)
		}

		public var caked: Caked_ComposeReply.ComposeReplyList.ComposeInfo {
			.with {
				$0.composeName = self.name
				$0.services = self.services.map { $0.caked }
				$0.composeDatas = self.composeDatas
			}
		}

		public init(name: String, services: [ComposeServiceInfo], composeDatas: Data = Data()) {
			self.name = name
			self.services = services
			self.composeDatas = composeDatas
		}

		public init(_ from: Caked_ComposeReply.ComposeReplyList.ComposeInfo) {
			self.name = from.composeName
			self.services = from.services.map { ComposeServiceInfo($0) }
			self.composeDatas = from.composeDatas
		}

		/// How many services currently have at least one running instance.
		public var runningServiceCount: Int {
			self.services.filter { $0.running }.count
		}

		/// Total number of services declared for this project.
		public var totalServiceCount: Int {
			self.services.count
		}

		/// Short "n/m running" summary shown in list rows — e.g. `"3/5 running"`.
		public var statusSummary: String {
			String(format: String(localized: "%d/%d running"), self.runningServiceCount, self.totalServiceCount)
		}

		/// The primary toggle action a "nice interface" should offer for this project: `.start` when
		/// nothing is running yet, `.stop` once at least one service is — mirrors how `TasksView`/the
		/// VM mosaic tile pick their icon/primary action from current status rather than a fixed label.
		public enum PrimaryAction: Equatable, Sendable {
			case start
			case stop
		}

		public var primaryAction: PrimaryAction {
			self.runningServiceCount == 0 ? .start : .stop
		}
	}

	public var composeFiles: [ComposeInfo]
	public var success: Bool
	public var reason: String

	public var caked: Caked_ComposeReply.ComposeReplyList {
		.with {
			$0.composeFiles = self.composeFiles.map { $0.caked }
			$0.success = self.success
			$0.reason = self.reason
		}
	}

	public init(composeFiles: [ComposeInfo], success: Bool, reason: String) {
		self.composeFiles = composeFiles
		self.success = success
		self.reason = reason
	}

	public init(_ from: Caked_ComposeReply.ComposeReplyList) {
		self.composeFiles = from.composeFiles.map { ComposeInfo($0) }
		self.success = from.success
		self.reason = from.reason
	}
}
