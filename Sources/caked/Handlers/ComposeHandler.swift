//
//  ComposeHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 26/06/2026.
//
import Foundation
import GRPCLib
import NIO
import CakedLib
import Yams

struct ComposeHandler {
	struct Down: CakedCommand {
		let request: Caked_ComposeRequest.ComposeRequestDown

		init(request: Caked_ComposeRequest.ComposeRequestDown) {
			self.request = request
		}

		mutating func run(on: any EventLoop, runMode: Utils.RunMode) -> Caked_Reply {
			do {
				let composeFileDatabase = try Home(runMode: runMode).composeFileDatabase()
				guard let compose = composeFileDatabase.get(request.name) else {
					return replyError(error: ServiceError(String(format: String(localized: "compose %@ not found"), request.name)))
				}

				return .with {
					$0.compose = .with {
						$0.down = CakedLib.ComposeHandler.down(compose: compose, services: request.services, force: request.force, runMode: runMode).caked
					}
				}
			} catch {
				return replyError(error: error)
			}
		}

		func replyError(error: any Error) -> Caked_Reply {
			.with {
				$0.compose = .with {
					$0.down = .with {
						$0.success = false
						$0.reason = error.reason
					}
				}
			}
		}
	}

	struct Up: CakedCommandAsync {
		let request: Caked_ComposeRequest.ComposeRequestUp

		let progressHandler: ProgressObserver.BuildProgressHandler

		init(request: Caked_ComposeRequest.ComposeRequestUp, progressHandler: @escaping ProgressObserver.BuildProgressHandler = ProgressObserver.progressHandler) {
			self.request = request
			self.progressHandler = progressHandler
		}

		/// The project `up` is asked for, empty when its definition can't be read: `run` reports that.
		var projectName: String {
			if case .appName(let appName) = request.compose {
				return appName
			}

			return (try? YAMLDecoder().decode(ComposeFile.self, from: request.datas))?.name ?? String.empty
		}

		mutating func run(on: any EventLoop, runMode: Utils.RunMode) async -> Caked_Reply {
			do {
				let composeFileDatabase = try Home(runMode: runMode).composeFileDatabase()

				if case .appName(let appName) = request.compose {
					let reply = try await CakedLib.ComposeHandler.up(
						database: composeFileDatabase,
						name: appName,
						services: request.services,
						waitIPTimeout: Int(request.waitIptimeout),
						runMode: runMode,
						progressHandler: progressHandler
					).caked

					return .with {
						$0.compose = .with {
							$0.up = reply
						}
					}
				} else {
					let compose = try YAMLDecoder().decode(ComposeFile.self, from: request.datas)
					
					guard compose.name.isEmpty == false else {
						return replyError(error: ServiceError(String(localized: "compose name must not be empty")))
					}
					
					// `replaceDefinition` is false for a client that predates the field, which keeps the old
					// behaviour (the registered definition wins) rather than silently changing it under them.
					let reply = try await CakedLib.ComposeHandler.up(
						database: composeFileDatabase,
						compose: compose,
						replaceDefinition: request.replaceDefinition,
						services: request.services,
						waitIPTimeout: Int(request.waitIptimeout),
						runMode: runMode,
						progressHandler: progressHandler
					).caked
					
					return .with {
						$0.compose = .with {
							$0.up = reply
						}
					}
				}
			} catch {
				return replyError(error: error)
			}
		}

		func replyError(error: any Error) -> GRPCLib.Caked_Reply {
			.with {
				$0.compose = .with {
					$0.up = .with {
						$0.success = false
						$0.reason = error.reason
					}
				}
			}
		}
	}

	struct Ps: CakedCommand {
		let request: Caked_ComposeRequest.ComposeRequestPs

		init(request: Caked_ComposeRequest.ComposeRequestPs) {
			self.request = request
		}

		mutating func run(on: any EventLoop, runMode: Utils.RunMode) -> Caked_Reply {
			do {
				let composeFileDatabase = try Home(runMode: runMode).composeFileDatabase()

				guard request.name.isEmpty == false else {
					return replyError(error: ServiceError(String(localized: "compose name must not be empty")))
				}

				guard let compose = composeFileDatabase.get(request.name) else {
					return replyError(error: ServiceError(String(format: String(localized: "compose %@ not found"), request.name)))
				}
				
				return .with {
					$0.compose = .with {
						$0.ps = CakedLib.ComposeHandler.ps(compose: compose.composeFile, services: request.services, runMode: runMode).caked
					}
				}
			} catch {
				return replyError(error: error)
			}
		}

		func replyError(error: any Error) -> GRPCLib.Caked_Reply {
			.with {
				$0.compose = .with {
					$0.ps = .with {
						$0.success = false
						$0.reason = error.reason
					}
				}
			}
		}

	}

	struct List: CakedCommand {
		let request: Caked_ComposeRequest.ComposeRequestList

		init(request: Caked_ComposeRequest.ComposeRequestList) {
			self.request = request
		}

		mutating func run(on: any EventLoop, runMode: Utils.RunMode) -> Caked_Reply {
			do {
				let composeFileDatabase = try Home(runMode: runMode).composeFileDatabase()
				
				return .with {
					$0.compose = .with {
						$0.ls = CakedLib.ComposeHandler.list(database: composeFileDatabase, runMode: runMode).caked
					}
				}
			} catch {
				return replyError(error: error)
			}
		}

		func replyError(error: any Error) -> Caked_Reply {
			.with {
				$0.compose = .with {
					$0.ls = .with {
						$0.success = false
						$0.reason = error.reason
					}
				}
			}
		}
	}

	struct Delete: CakedCommand {
		let request: Caked_ComposeRequest.ComposeRequestDelete

		init(request: Caked_ComposeRequest.ComposeRequestDelete) {
			self.request = request
		}

		mutating func run(on: any EventLoop, runMode: Utils.RunMode) -> Caked_Reply {
			do {
				let composeFileDatabase = try Home(runMode: runMode).composeFileDatabase()
				guard request.name.isEmpty == false else {
					return replyError(error: ServiceError(String(localized: "compose name must not be empty")))
				}

				guard var compose = composeFileDatabase.get(request.name) else {
					return replyError(error: ServiceError(String(format: String(localized: "compose %@ not found"), request.name)))
				}

				let reply = CakedLib.ComposeHandler.rm(compose: &compose, services: request.services, stop: request.stop, force: request.force, runMode: runMode)

				// Persist whatever was successfully removed, even on partial failure.
				// If all tracked services are gone, remove the app entry entirely.
				if compose.installed.isEmpty {
					try composeFileDatabase.remove(request.name)
				} else {
					try composeFileDatabase.upsert(request.name, compose)
				}

				return .with {
					$0.compose = .with {
						$0.delete = reply.caked
					}
				}
			} catch {
				return replyError(error: error)
			}
		}

		func replyError(error: any Error) -> GRPCLib.Caked_Reply {
			.with {
				$0.compose = .with {
					$0.delete = .with {
						$0.success = false
						$0.reason = error.reason
					}
				}
			}
		}
	}
}
