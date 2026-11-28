import ArgumentParser
import CakedLib
import Cocoa
import Foundation
import GRPCLib
import NIO
import Shout

struct TemplateHandler: CakedCommandAsync {
	let request: Caked_TemplateRequest

	func replyError(error: any Error) -> GRPCLib.Caked_Reply {
		let reply: Caked_TemplateReply

		switch request.command {
		case .add:
			reply = Caked_TemplateReply.with {
				$0.create = .with {
					$0.created = false
					$0.reason = error.reason
				}
			}

		case .delete:
			reply = Caked_TemplateReply.with {
				$0.delete = .with {
					$0.deleted = false
					$0.reason = error.reason
				}
			}

		case .duplicate:
			reply = Caked_TemplateReply.with {
				$0.duplicate = .with {
					$0.name = request.duplicateRequest.templateName
					$0.duplicated = false
					$0.reason = error.reason
				}
			}

		case .infos:
			reply = Caked_TemplateReply.with {
				$0.infos = .with {
					$0.success = false
					$0.reason = error.reason
				}
			}

		case .list:
			reply = .with {
				$0.list = .with {
					$0.success = false
					$0.reason = error.reason
				}
			}

		default:
			fatalError("Unknown command \(request.command)")
		}

		return Caked_Reply.with {
			$0.templates = reply
		}
	}

	/// Creates the template in a child `caked template create`, so a crash or hang of the temporary VM can't take the service
	/// down (`IsolatedCommand.isAvailable` is a safeguard: otherwise it creates it in this process). Cancelling the calling task kills
	/// and deletes the temporary VM (the child gets its Ctrl-C and replies "Cancelled" itself).
	private func createTemplate(runMode: Utils.RunMode) async -> Caked_Reply {
		let sourceName = self.request.createRequest.sourceName
		let templateName = self.request.createRequest.templateName

		func failure(_ reason: String) -> Caked_Reply {
			Caked_Reply.with {
				$0.templates = Caked_TemplateReply.with {
					$0.create = .with {
						$0.name = templateName
						$0.created = false
						$0.reason = reason
					}
				}
			}
		}

		guard IsolatedCommand.isAvailable else {
			let result = await CakedLib.TemplateHandler.createTemplate(sourceName: sourceName, templateName: templateName, runMode: runMode)

			return Caked_Reply.with {
				$0.templates = Caked_TemplateReply.with {
					$0.create = result.caked
				}
			}
		}

		do {
			var reply: Caked_Reply? = nil
			let exit = try await IsolatedCommand.run(["template", "create", sourceName, templateName], runMode: runMode) { (message: Caked_Reply) in
				reply = message
			}

			return reply ?? failure(exit.failureReason(cancelled: Task.isCancelled))
		} catch {
			return failure(error.reason)
		}
	}

	func run(on: EventLoop, runMode: Utils.RunMode) async -> Caked_Reply {
		let reply: Caked_TemplateReply

		switch request.command {
		case .add:
			return await self.createTemplate(runMode: runMode)

		case .delete:
			reply = Caked_TemplateReply.with {
				$0.delete = CakedLib.TemplateHandler.deleteTemplate(templateName: request.deleteRequest, runMode: runMode).caked
			}

		case .duplicate:
			let sourceName = request.duplicateRequest.sourceName
			let templateName = request.duplicateRequest.templateName
			let result = await Task.detached(priority: .utility) {
				CakedLib.TemplateHandler.duplicateTemplate(sourceName: sourceName, templateName: templateName, runMode: runMode)
			}.value

			reply = Caked_TemplateReply.with {
				$0.duplicate = result.caked
			}

		case .infos:
			reply = Caked_TemplateReply.with {
				$0.infos = CakedLib.TemplateHandler.infos(templateName: request.infoRequest, runMode: runMode).caked
			}

		case .list:
			reply = Caked_TemplateReply.with {
				$0.list = CakedLib.TemplateHandler.listTemplate(runMode: runMode).caked
			}

		default:
			fatalError("Unknown command \(request.command)")
		}

		return Caked_Reply.with {
			$0.templates = reply
		}
	}
}
