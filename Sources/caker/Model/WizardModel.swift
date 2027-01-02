//
//  VirtualMachineWizard.swift
//  Caker
//
//  Created by Frederic BOLTZ on 29/10/2025.
//
import SwiftUI

struct WizardModel {
	enum SelectedItem: Int, Hashable, Comparable, Identifiable {
		static func < (lhs: WizardModel.SelectedItem, rhs: WizardModel.SelectedItem) -> Bool {
			return lhs.rawValue < rhs.rawValue
		}

		var id: Int {
			self.rawValue
		}

		case container
		case name
		case os
		case cpuAndRam
		case sharing
		case disk
		case network
		case ports
		case sockets
	}

	struct ItemView: @MainActor ToolbarSettingItem, Hashable {
		var id: SelectedItem
		var title: LocalizedStringKey
		var systemImage: String

		init(_ id: SelectedItem, title: LocalizedStringKey, systemImage: String) {
			self.title = title
			self.systemImage = systemImage
			self.id = id
		}

        static func == (lhs: ItemView, rhs: ItemView) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
	}

	static func currentModel(container: Bool) -> [ItemView] {
		if container {
			return self.containerModel
		}
		
		return virtualMachineModel
	}

	static private let containerModel: [ItemView] = [
		ItemView(.container, title: "Container", systemImage: "shippingbox"),
		ItemView(.cpuAndRam, title: "CPU & Ram", systemImage: "cpu"),
		ItemView(.sharing, title: "Sharing", systemImage: "folder.badge.plus"),
		ItemView(.disk, title: "Disk", systemImage: "externaldrive.badge.plus"),
		ItemView(.network, title: "Network", systemImage: "network"),
		ItemView(.ports, title: "Ports", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath"),
		ItemView(.sockets, title: "Sockets", systemImage: "powerplug"),
	]

	static private let virtualMachineModel: [ItemView] = [
		ItemView(.name, title: "Name", systemImage: "character.cursor.ibeam"),
		ItemView(.os, title: "Choose OS", systemImage: "cloud"),
		ItemView(.cpuAndRam, title: "CPU & Ram", systemImage: "cpu"),
		ItemView(.sharing, title: "Sharing", systemImage: "folder.badge.plus"),
		ItemView(.disk, title: "Disk", systemImage: "externaldrive.badge.plus"),
		ItemView(.network, title: "Network", systemImage: "network"),
		ItemView(.ports, title: "Ports", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath"),
		ItemView(.sockets, title: "Sockets", systemImage: "powerplug"),
	]
}

