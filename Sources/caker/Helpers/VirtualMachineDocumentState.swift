//
//  VirtualMachineDocumentState.swift
//  Caker
//
//  Created by Frederic BOLTZ on 02/05/2026.
//
import Foundation
import GRPCLib
import SwiftUI

typealias VirtualMachineDocumentStates = [URL: VirtualMachineDocumentState]

private let knownOSImageNames = [
	"almalinux",
	"alpine",
	"arch-linux",
	"backtrack",
	"centos",
	"debian",
	"elementary-os",
	"fedora",
	"gentoo",
	"knoppix",
	"kubuntu",
	"linux",
	"lubuntu",
	"mac",
	"mandriva",
	"mint",
	"openwrt",
	"pop-os",
	"red-hat",
	"slackware",
	"suse",
	"syllable",
	"ubuntu",
	"webos",
	"windows",
	"xubuntu",
]

func osImageName(for osname: String) -> String {
	let osname = osname.lowercased()

	if osname == "redhat" {
		return "red-hat"
	}

	if osname == "pop" || osname == "popos" {
		return "pop-os"
	}

	if osname == "darwin" {
		return "mac"
	}

	return knownOSImageNames.first { osname.contains($0) } ?? "linux"
}

func osIconImage(for osname: String) -> some View {
	Image(osImageName(for: osname)).resizable().aspectRatio(contentMode: .fit)
}

@Observable final class VirtualMachineDocumentState: Equatable, Identifiable, Comparable, Hashable {
	var id: String { self.instanceID }
	let url: URL
	let name: String
	let instanceID: String
	var status: VirtualMachineDocument.Status
	var canStart: Bool
	var canStop: Bool
	var canPause: Bool
	var canResume: Bool
	var canRequestStop: Bool
	var suspendable: Bool
	var os: VirtualizedOS
	var osName: String?
	/// A VM built from a container image: listed apart, and without a screen
	var isContainer: Bool
	var cpuCount: UInt16
	var humanReadableDiskSize: String
	var humanReadableMemorySize: String
	var screenshot: Data?
	
	static func == (lhs: VirtualMachineDocumentState, rhs: VirtualMachineDocumentState) -> Bool {
		lhs.instanceID == rhs.instanceID
	}
	
	func hash(into hasher: inout Hasher) {
		hasher.combine(instanceID)
	}
	
	static func < (lhs: VirtualMachineDocumentState, rhs: VirtualMachineDocumentState) -> Bool {
		lhs.name < rhs.name
	}
	
	var lastScreenshot: NSImage? {
		guard let screenshot else {
			return nil
		}
		
		return NSImage(data: screenshot)
	}
	
	init(_ doc: VirtualMachineDocument) {
		self.url = doc.url
		self.name = doc.name
		self.status = doc.status
		self.canStop = doc.canStop
		self.canStart = doc.canStart
		self.canPause = doc.canPause
		self.canResume = doc.canResume
		self.canRequestStop = doc.canRequestStop
		self.suspendable = doc.suspendable
		self.cpuCount = doc.virtualMachineConfig.cpuCount
		self.humanReadableDiskSize = doc.virtualMachineConfig.humanReadableDiskSize
		self.humanReadableMemorySize = doc.virtualMachineConfig.humanReadableMemorySize
		self.os = doc.virtualMachineConfig.os
		self.osName = doc.virtualMachineConfig.osName
		self.isContainer = doc.virtualMachineConfig.isDirectBoot
		self.screenshot = doc.screenshot
		self.instanceID = doc.virtualMachineConfig.instanceID
	}
	
	func sync(with doc: VirtualMachineDocument) {
		self.status = doc.status
		self.canStop = doc.canStop
		self.canStart = doc.canStart
		self.canPause = doc.canPause
		self.canResume = doc.canResume
		self.canRequestStop = doc.canRequestStop
		self.suspendable = doc.suspendable
		self.cpuCount = doc.virtualMachineConfig.cpuCount
		self.humanReadableDiskSize = doc.virtualMachineConfig.humanReadableDiskSize
		self.humanReadableMemorySize = doc.virtualMachineConfig.humanReadableMemorySize
		self.os = doc.virtualMachineConfig.os
		self.osName = doc.virtualMachineConfig.osName
		self.isContainer = doc.virtualMachineConfig.isDirectBoot
		self.screenshot = doc.screenshot
	}
	
	var osImage: some View {
		osIconImage(for: self.os == .darwin ? "darwin" : (self.osName ?? self.os.rawValue))
	}
	
	func issuedNotificationFromDocument<T>(_ notification: Notification) -> T? {
		guard let document = notification.userInfo?["document"] as? URL, document == self.url else {
			return nil
		}
		
		return notification.object as? T
	}
	
	func resumeFromUI() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			vm.resumeFromUI()
		}
	}

	func startFromUI() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			vm.startFromUI()
		}
	}
	
	func stopFromUI(force: Bool) {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			vm.stopFromUI(force: force)
		}
	}
	
	func suspendFromUI() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			vm.suspendFromUI()
		}
	}
	
	func createTemplate() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			AppState.shared.createTemplate(document: vm)
		}
	}
	
	func deleteVirtualMachine() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			AppState.shared.deleteVirtualMachine(document: vm)
		}
	}

	func duplicateVirtualMachine() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			AppState.shared.duplicateVirtualMachine(document: vm)
		}
	}

	func renameVirtualMachine() {
		if let vm = AppState.shared.findVirtualMachineDocument(self.url) {
			AppState.shared.renameVirtualMachine(document: vm)
		}
	}

	/// The single quick-action a status/power-toggle button performs — stop (with a force-stop
	/// shortcut via Option-click, matching every other stop control in this app) while running/
	/// transitioning, start while stopped/paused, a no-op otherwise. Shared by the mosaic tile
	/// (`VirtualMachineView`) and the list-mode detail pane (`VirtualMachineDetailView`), which
	/// otherwise had no reason to duplicate this switch.
	func toggleAction() {
		switch self.status {
		case .running, .starting, .stopping, .pausing:
			self.stopFromUI(force: self.status != .running || NSEvent.modifierFlags.contains(.option))
		case .stopped, .paused:
			self.startFromUI()
		default:
			break
		}
	}
}
