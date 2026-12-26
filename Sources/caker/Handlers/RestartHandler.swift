//
//  RestartHandler.swift
//  Caker
//
//  Created by Frederic BOLTZ on 12/02/2026.
//
import Foundation
import CakedLib
import GRPCLib

extension RestartHandler {
	public static func restart(client: CakedServiceClient?, vmURL: URL, force: Bool, waitIPTimeout: Int, runMode: Utils.RunMode) throws -> RestartReply {
		guard let client, vmURL.isFileURL == false else {
			// A VM that has to be stopped is started again as the app starts any VM: sandboxed, it can't run `caked` as a child process
			let restarted = self.restart(vmURL: vmURL, startMode: .background, gcd: false, force: force, waitIPTimeout: waitIPTimeout, runMode: runMode) { location in
				try StartHandler.startVM(
					client: nil, vmURL: location.rootURL, screenSize: nil, vncPassword: nil, vncPort: nil, waitIPTimeout: waitIPTimeout, startMode: .background, recoveryMode: false, runMode: runMode)
			}

			return RestartReply(objects: [restarted], success: restarted.restarted, reason: restarted.reason)
		}

		return try RestartReply(client.restart(.with {
			$0.force = force
			$0.names = [vmURL.vmName]
			$0.waitIptimeout = Int32(waitIPTimeout)
		}).response.wait().vms.restarted)
	}
}
