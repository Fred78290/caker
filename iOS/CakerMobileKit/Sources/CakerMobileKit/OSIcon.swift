//
//  OSIcon.swift
//  CakerMobileKit
//
//  Which picture of `Resources/icons` stands for a VM's system, the same choice as Caker.app's `osImageName(for:)`.
//
import Foundation

public enum OSIcon {
	/// The icons of `Resources/icons`, without `.png`. Keep in step with `knownOSImageNames` in Caker.app.
	public static let knownNames = [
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

	/// The icon for a system name as caked reports it (`osName` of the configuration, or the agent's `osname`).
	public static func name(for osName: String) -> String {
		let osName = osName.lowercased()

		if osName == "redhat" {
			return "red-hat"
		}

		if osName == "pop" || osName == "popos" {
			return "pop-os"
		}

		if osName == "darwin" {
			return "mac"
		}

		return knownNames.first { osName.contains($0) } ?? "linux"
	}

	/// The icon of a VM: macOS for a macOS guest, else its configured system, else the generic Linux one.
	public static func name(for vm: VirtualMachineSummary) -> String {
		vm.isMacOS ? "mac" : name(for: vm.osName ?? "linux")
	}
}
