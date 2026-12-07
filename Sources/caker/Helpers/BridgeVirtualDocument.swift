import CakedLib
//
//  BridgeVirtualDocument.swift
//  Caker
//
//  Created by Frederic BOLTZ on 01/11/2025.
//
import SwiftUI
import UniformTypeIdentifiers

struct BridgeVirtualDocument: FileDocument {
	static var readableContentTypes: [UTType] { [.virtualMachine] }

	var attachedVirtualDocument: VirtualMachineDocument

	init(configuration: ReadConfiguration) throws {
		let file = configuration.file

		guard file.isDirectory else {
			throw ServiceError(String(localized: "Internal error"))
		}

		guard let fileName = file.filename else {
			throw ServiceError(String(localized: "Internal error"))
		}

		guard let vmURL = file.contentsURL?.absoluteURL else {
			throw ServiceError(String(localized: "Unable to get URL for \(fileName)"))
		}

		if let existingDocument = AppState.shared.findVirtualMachineDocument(AppState.shared.fullQualifiedVMUrl(vmURL)) {
			self.attachedVirtualDocument = existingDocument
		} else {
			self.attachedVirtualDocument = try VirtualMachineDocument.openVirtualMachineDocument(vmURL, connectionManager: ConnectionManager.appConnectionManager)
		}

		func loadVM() throws {
			if self.attachedVirtualDocument.loadVirtualMachine() == nil {
				throw ServiceError(String(localized: "Unable to load virtual machine"))
			}

			AppState.shared.replaceVirtualMachineDocument(self.attachedVirtualDocument.url, with: self.attachedVirtualDocument)
		}

		if Thread.isMainThread {
			try loadVM()
		} else {
			try DispatchQueue.main.sync {
				try loadVM()
			}
		}
	}

	func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
		if self.attachedVirtualDocument.url.isFileURL {
			var cakeConfig: CakeConfig? = nil

			if let config = self.attachedVirtualDocument.virtualMachine?.config {
				cakeConfig = config
			} else {
				cakeConfig = CakeConfig(config: self.attachedVirtualDocument.virtualMachineConfig)
			}

			if let cakeConfig {
				// The agent's password is not part of the document's settings: keep the one the VM has on disk
				if cakeConfig.magicKey == nil, let agent = CakeConfig.agentCredentials(directory: self.attachedVirtualDocument.url) {
					cakeConfig.magicKey = agent.magicKey
					cakeConfig.agentCA = agent.ca
				}

				return try cakeConfig.fileWrapper()
			}
		}

		throw ServiceError(String(localized: "Virtual machine is remote"))
	}
}
