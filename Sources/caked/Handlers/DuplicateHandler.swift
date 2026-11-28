import CakedLib
import Foundation
import GRPCLib
import NIOCore

struct DuplicateHandler: CakedCommandAsync {
	var request: Caked_DuplicateRequest

	func replyError(error: any Error) -> GRPCLib.Caked_Reply {
		return Caked_Reply.with {
			$0.vms = Caked_VirtualMachineReply.with {
				$0.duplicated = .with {
					$0.duplicated = false
					$0.reason = error.reason
				}
			}
		}
	}

	func run(on: EventLoop, runMode: Utils.RunMode) async -> Caked_Reply {
		// The duplicate runs in a child `caked duplicate`, so a crash or hang of the temporary VM can't take the service
		// down (`IsolatedCommand.isAvailable` is a safeguard: otherwise it duplicates in this process).
		guard IsolatedCommand.isAvailable else {
			let reply = await CakedLib.DuplicateHandler.duplicate(from: self.request.from, to: self.request.to, resetMacAddress: self.request.resetMacAddress, runMode: runMode)

			return Caked_Reply.with {
				$0.vms = Caked_VirtualMachineReply.with {
					$0.duplicated = reply.caked
				}
			}
		}

		do {
			var reply: Caked_Reply? = nil
			// Cancelling sends the child its Ctrl-C: it deletes the temporary VM and replies "Cancelled" itself
			let exit = try await IsolatedCommand.run(["duplicate", self.request.from, self.request.to, "--reset-mac-address=\(self.request.resetMacAddress)"], runMode: runMode) { (message: Caked_Reply) in
				reply = message
			}

			return reply ?? self.failure(exit.failureReason(cancelled: Task.isCancelled))
		} catch {
			return self.failure(error.reason)
		}
	}

	private func failure(_ reason: String) -> Caked_Reply {
		Caked_Reply.with {
			$0.vms = Caked_VirtualMachineReply.with {
				$0.duplicated = .with {
					$0.from = self.request.from
					$0.to = self.request.to
					$0.duplicated = false
					$0.reason = reason
				}
			}
		}
	}
}
