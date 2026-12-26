import ArgumentParser
import Foundation

public struct ConsoleAttachment: CustomStringConvertible, ExpressibleByArgument, Codable {
	let consoleURL: String

	enum CodingKeys: String, CodingKey {
		case consoleURL = "console"
	}

	public var defaultValueDescription: String {
		"[file|unix|fd]://[path|fd[,fd]]"
	}

	public var description: String {
		consoleURL
	}

	public init?(_ argument: String?) {
		if let argument, !argument.isEmpty {
			self.consoleURL = argument
		} else {
			return nil
		}
	}

	public init(argument: String) {
		self.consoleURL = argument
	}

	public func validate() throws {
		if consoleURL != "file" && consoleURL != "unix" {
			guard let u: URL = URL(string: consoleURL) else {
				throw ValidationError(String(localized: "Invalid serial console URL"))
			}

			if u.scheme != "unix" && u.scheme != "fd" && u.isFileURL == false {
				throw ValidationError(String(localized: "Invalid serial console URL scheme: must be unix, fd or file"))
			}

			if u.scheme == "fd" {
				let host = u.host?.split(separator: ",")

				if host == nil || host!.count == 0 {
					throw ValidationError(String(localized: "Invalid console URL: file descriptor is not specified"))
				}

				for fd in host! {
					guard let fd = Int32(fd) else {
						throw ValidationError(String(localized: "Invalid console URL: file descriptor \(fd) is not a number"))
					}

					if fcntl(fd, F_GETFD) == -1 {
						throw ValidationError(String(localized: "Invalid console URL: file descriptor \(fd) is not valid. error: \(String(cString:strerror(errno)))"))
					}
				}
			} else {
				if u.path(percentEncoded: false) == String.empty {
					throw ValidationError(String(localized: "Invalid console URL"))
				}

				if u.scheme == "unix" && u.path(percentEncoded: false).utf8.count > URL.maxSocketPathLength {
					throw ValidationError(String(localized: "The unix socket is too long"))
				}
			}
		}
	}

	public func consoleURL(vmDir: URL, shortenedName: String? = nil) throws -> URL? {
		return try self.consoleURL.consoleURL(vmDir: vmDir, shortenedName: shortenedName)
	}
}

extension String {
	public func consoleURL(vmDir: URL, shortenedName: String? = nil) throws -> URL? {
		if self == "file" {
			return vmDir.appendingPathComponent("console.log")
		} else if self == "unix" {
			return vmDir.socketPath(name: "console", shortenedName: shortenedName)
		} else {
			return URL(string: self)
		}
	}
}
