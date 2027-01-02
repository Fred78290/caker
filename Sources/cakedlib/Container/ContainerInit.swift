//
//  ContainerInit.swift
//  Caker
//
//  The guest side of a VM built from a container image: a container image carries no kernel and usually no init system, so
//  the VM boots a separate kernel (see `ContainerKernel`) with this script as PID 1. It is run by a static busybox, which
//  also provides the DHCP client, so it works in any image, distroless ones included.
//
import Foundation

/// Everything here is pure text generation, so that it can be tested without a VM.
enum ContainerInit {
	/// Where the files Caker adds to the image live.
	static let directory = "/.caker"
	static let busyboxPath = "\(directory)/busybox"
	static let initPath = "\(directory)/init"
	static let udhcpcPath = "\(directory)/udhcpc.sh"
	static let entrypointPath = "\(directory)/entrypoint.sh"
	static let stopSignalPath = "\(directory)/stopsignal"
	/// The image's variables, for the shells the agent opens (`docker exec` has them too).
	static let environmentPath = "\(directory)/environment.sh"
	static let agentPath = "\(directory)/cakeagent"
	/// Comes first in the agent's `PATH`: what stops the guest must reach the init.
	static let overridePath = "\(directory)/override"
	static let entrypointLogPath = "/var/log/caker-entrypoint.log"

	/// Docker's default `PATH`, used when the image sets none.
	static let defaultPath = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

	/// `sh` single quoting: the value is taken literally whatever it holds.
	static func quote(_ value: String) -> String {
		"'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
	}

	static let initScript = #"""
		#!/.caker/busybox sh
		# PID 1 of a VM built from a container image. Written by Caker.
		BB=/.caker/busybox
		export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

		$BB mkdir -p /proc /sys /dev /run /tmp /var/log /etc /root /bin /.caker/bin /.caker/override
		$BB mount -o remount,rw / 2>/dev/null
		[ -c /dev/console ] || $BB mount -t devtmpfs dev /dev 2>/dev/null

		# Starts over with the console as controlling terminal, which job control needs (see `set -m` below)
		if [ -c /dev/hvc0 ] && [ "$1" != --caker-session ]; then
			exec $BB setsid -c $BB sh /.caker/init --caker-session < /dev/hvc0 > /dev/hvc0 2>&1
		fi

		$BB mount -t proc proc /proc 2>/dev/null
		$BB mount -t sysfs sys /sys 2>/dev/null
		$BB mkdir -p /dev/pts /dev/shm
		$BB mount -t devpts devpts /dev/pts 2>/dev/null
		$BB mount -t tmpfs shm /dev/shm 2>/dev/null
		$BB mount -t tmpfs -o mode=755 run /run 2>/dev/null
		$BB mount -t cgroup2 cgroup2 /sys/fs/cgroup 2>/dev/null
		$BB chmod 1777 /tmp /dev/shm 2>/dev/null
		[ -e /dev/fd ] || $BB ln -s /proc/self/fd /dev/fd
		[ -e /dev/stdin ] || $BB ln -s /proc/self/fd/0 /dev/stdin
		[ -e /dev/stdout ] || $BB ln -s /proc/self/fd/1 /dev/stdout
		[ -e /dev/stderr ] || $BB ln -s /proc/self/fd/2 /dev/stderr
		# The agent reads the hardware clock there, to catch up after the host has slept
		[ -e /dev/rtc0 ] && [ ! -e /dev/rtc ] && $BB ln -s rtc0 /dev/rtc

		# Fallback tools for images that lack them, after the image's own in PATH; `sh` is needed by the agent
		$BB --install -s /.caker/bin 2>/dev/null
		[ -e /bin/sh ] || $BB ln -s /.caker/busybox /bin/sh

		for name in poweroff shutdown halt; do
			printf '#!/.caker/busybox sh\n/.caker/busybox sync\nexec /.caker/busybox kill -USR2 1\n' > /.caker/override/$name
		done
		printf '#!/.caker/busybox sh\n/.caker/busybox sync\nexec /.caker/busybox kill -TERM 1\n' > /.caker/override/reboot
		$BB chmod 755 /.caker/override/*

		param() { $BB tr ' ' '\n' < /proc/cmdline | $BB sed -n "s/^$1=//p" | $BB tail -n 1; }

		HOST=$(param caker.hostname)
		HOST=${HOST:-caker}
		$BB hostname "$HOST"
		echo "$HOST" > /etc/hostname 2>/dev/null
		if ! $BB grep -qsw "$HOST" /etc/hosts; then
			printf '127.0.0.1\tlocalhost %s\n::1\tlocalhost ip6-localhost\n' "$HOST" >> /etc/hosts
		fi

		# The guest clock can start in the past, and TLS certificates are checked against it
		NOW=$(param caker.time)
		if [ -n "$NOW" ] && [ "$($BB date +%s)" -lt "$NOW" ]; then
			$BB date -u -s "@$NOW" >/dev/null 2>&1
		fi

		# Scratch and distroless images may have no account files, and the agent looks its users up in them
		[ -e /etc/passwd ] || echo 'root:x:0:0:root:/root:/bin/sh' > /etc/passwd
		[ -e /etc/group ] || echo 'root:x:0:' > /etc/group

		echo 1 > /proc/sys/net/ipv4/conf/all/arp_notify 2>/dev/null
		$BB ip link set lo up
		lease() {
			$BB udhcpc -i "$1" -b -t 10 -p /run/udhcpc.$1.pid -s /.caker/udhcpc.sh -x hostname:"$HOST"
		}
		for device in /sys/class/net/eth*; do
			[ -e "$device" ] || continue
			interface=${device##*/}
			$BB ip link set "$interface" up
			# The first interface is the one the boot waits for; the others must not delay it
			if [ "$interface" = eth0 ]; then
				lease "$interface"
			else
				lease "$interface" &
			fi
		done

		# Mounts a shared folder, given as `name:target[,ro,…]`
		mount_share() {
			share=${1%%,*}
			name=${share%%:*}
			target=${share#*:}
			mode=rw
			case ",${1#"$share"}," in *,ro,*) mode=ro ;; esac
			$BB mkdir -p "$target"
			$BB mount -t virtiofs -o "$mode" "$name" "$target" || echo "caker: can't mount $name on $target"
		}

		# The shared folders are mounted here: `cakeagent serve` takes no `--mount`, only the other flags
		FLAGS=
		for flag in $(param caker.flags | $BB base64 -d 2>/dev/null); do
			case "$flag" in
			--mount=*) mount_share "${flag#--mount=}" ;;
			*) FLAGS="$FLAGS $flag" ;;
			esac
		done

		# Without job control `sh` starts a background command with SIGINT and SIGQUIT ignored, for good: the image's
		# command would not hear `STOPSIGNAL SIGINT`, and Ctrl-C would not work in the agent's shells
		set -m

		if [ -x /.caker/cakeagent ]; then
			(
				# Kept apart from the image's variables, which may have the same names
				set -- $FLAGS
				[ -r /.caker/environment.sh ] && . /.caker/environment.sh
				while :; do
					PATH="/.caker/override:$PATH:/.caker/bin" HOME=/root /.caker/cakeagent serve \
						--listen=vsock://any:5000 \
						--ca-cert=/etc/cakeagent/ssl/ca.pem \
						--tls-cert=/etc/cakeagent/ssl/server.pem \
						--tls-key=/etc/cakeagent/ssl/server.key \
						"$@" >> /var/log/cakeagent.log 2>&1
					/.caker/busybox sleep 2
				done
			) &
		fi

		ENTRYPOINT_PID=
		if [ -x /.caker/entrypoint.sh ]; then
			/.caker/entrypoint.sh < /dev/null >> /var/log/caker-entrypoint.log 2>&1 &
			ENTRYPOINT_PID=$!
		fi

		set +m

		stop_guest() {
			trap '' TERM INT USR1 USR2
			echo "caker: $1"
			# Let the agent answer the request that brought us here
			$BB sleep 1
			if [ -n "$ENTRYPOINT_PID" ]; then
				STOP=$($BB cat /.caker/stopsignal 2>/dev/null)
				$BB kill -s "${STOP:-TERM}" "$ENTRYPOINT_PID" 2>/dev/null
				waited=0
				while [ $waited -lt 10 ] && $BB kill -0 "$ENTRYPOINT_PID" 2>/dev/null; do
					$BB sleep 1
					waited=$((waited + 1))
				done
			fi
			$BB kill -TERM -1
			$BB sleep 1
			$BB kill -KILL -1
			$BB sync
			$BB umount -a -r 2>/dev/null
			$BB mount -o remount,ro / 2>/dev/null
			$BB "$1" -f
		}

		trap 'stop_guest poweroff' USR1 USR2
		trap 'stop_guest reboot' TERM INT

		# Reap children for ever: the guest stays up after the image's command has ended
		while :; do
			wait
			$BB sleep 1
		done

		"""#

	static let udhcpcScript = #"""
		#!/.caker/busybox sh
		# Applies the lease udhcpc got. Only the first interface provides the default route and the DNS.
		BB=/.caker/busybox

		case "$1" in
		deconfig)
			$BB ifconfig "$interface" 0.0.0.0
			;;
		bound | renew)
			$BB ifconfig "$interface" "$ip" netmask "${subnet:-255.255.255.0}"
			if [ "$interface" = eth0 ]; then
				for gateway in $router; do
					$BB route add default gw "$gateway" dev "$interface" 2>/dev/null
					break
				done
				if [ -n "$dns" ]; then
					[ -L /etc/resolv.conf ] && $BB rm -f /etc/resolv.conf
					: > /etc/resolv.conf
					[ -n "$domain" ] && echo "search $domain" >> /etc/resolv.conf
					for server in $dns; do
						echo "nameserver $server" >> /etc/resolv.conf
					done
				fi
			fi
			;;
		esac

		"""#

	/// Said by `agentUpdateScript` when it stops the agent for the init to start the new one.
	static let agentRestartMarker = "caker: restarting the agent"

	/// Updates the agent through itself, run as one of its commands: the agent is then the script's parent. There is no
	/// service manager to restart it, so the script stops it and the loop of `initScript` starts the new file.
	/// The root certificates of the Mac come on stdin, for the images that have none.
	static let agentUpdateScript = #"""
		BB=/.caker/busybox
		AGENT=/.caker/cakeagent
		ROOTS=/run/caker-roots.pem
		$BB cat > $ROOTS
		# Debian and Ubuntu images, among others, ship no root certificates: the download would be refused
		found=
		for file in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem /etc/pki/tls/cacert.pem /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/ssl/cert.pem; do
			[ -s "$file" ] && found=$file
		done
		[ -n "$found" ] || export SSL_CERT_FILE=$ROOTS
		$AGENT update 2>&1
		status=$?
		$BB rm -f $ROOTS $AGENT.old-*
		$AGENT version
		# A replaced file: this command's agent is still the old one. It is stopped once the command has answered
		case "$($BB readlink /proc/$PPID/exe)" in
		$AGENT) ;;
		$AGENT*)
			echo "caker: restarting the agent"
			$BB setsid $BB sh -c "$BB sleep 1; $BB kill $PPID" < /dev/null > /dev/null 2>&1 &
			;;
		esac
		exit $status

		"""#

	/// The release `cakeagent version` reports ("The current version is: v1.0.365, build at: …").
	static func agentVersion(reportedBy output: String) -> String? {
		guard let start = output.range(of: "version is: ") else {
			return nil
		}

		let version = output[start.upperBound...].prefix { $0 != "," && $0.isWhitespace == false }

		return version.isEmpty ? nil : String(version)
	}

	/// The image's variables, each name once (the last value wins, as with `docker run -e`), with Docker's `PATH`
	/// when the image sets none.
	static func environment(of metadata: ContainerImageMetadata) -> [(name: String, value: String)] {
		var environment: [(name: String, value: String)] = []
		var names: Set<String> = []

		for entry in metadata.environment.reversed() {
			guard let separator = entry.firstIndex(of: "="), separator != entry.startIndex else {
				continue
			}

			let name = String(entry[..<separator])

			if names.insert(name).inserted {
				environment.insert((name, String(entry[entry.index(after: separator)...])), at: 0)
			}
		}

		if names.contains("PATH") == false {
			environment.insert(("PATH", defaultPath), at: 0)
		}

		return environment
	}

	/// `export` lines for `environmentPath`. A name `sh` can't assign to is left out.
	static func environmentScript(metadata: ContainerImageMetadata) -> String {
		let lines = environment(of: metadata).filter { $0.name.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil }

		return lines.map { "export \($0.name)=\(quote($0.value))\n" }.joined()
	}

	/// The script running the image's `ENTRYPOINT`/`CMD` the way `docker run` does, nil when the image has neither.
	static func entrypointScript(metadata: ContainerImageMetadata) -> String? {
		let arguments = metadata.entrypoint + metadata.command

		guard arguments.isEmpty == false else {
			return nil
		}

		let user = metadata.user.isEmpty ? "root" : metadata.user
		var lines = [
			"#!\(busyboxPath) sh",
			"# The command of the image \(metadata.reference.filter { $0.isNewline == false })",
		]

		lines.append("HOME=$(\(busyboxPath) awk -F: -v u=\(quote(String(user.prefix { $0 != ":" }))) '$1 == u || $3 == u { print $6; exit }' /etc/passwd 2>/dev/null)")
		lines.append("export HOME=\"${HOME:-/}\"")
		lines.append("cd \(quote(metadata.workingDirectory.isEmpty ? "/" : metadata.workingDirectory)) || cd /")

		if user != "root" && user != "0" {
			// The log its output goes to is root's: the user must be able to open it again, as `/dev/stdout`
			lines.append("\(busyboxPath) chown \(quote(user)) \(entrypointLogPath) 2>/dev/null")
		}

		var command = ["exec", busyboxPath, "env"] + environment(of: metadata).map { quote("\($0.name)=\($0.value)") }

		if user != "root" && user != "0" {
			command += [busyboxPath, "chpst", "-u", quote(user)]
		}

		command += arguments.map { quote($0) }
		lines.append(command.joined(separator: " "))

		return lines.joined(separator: "\n") + "\n"
	}

	/// The signal name `kill -s` takes, from the image's `STOPSIGNAL` (`SIGQUIT`, `QUIT` or a number). Anything else is `TERM`.
	static func stopSignal(_ value: String?) -> String {
		guard var signal = value?.uppercased(), signal.isEmpty == false else {
			return "TERM"
		}

		if signal.hasPrefix("SIG") {
			signal.removeFirst(3)
		}

		let isSignal = signal.range(of: "^([0-9]{1,2}|[A-Z][A-Z0-9]{1,5}(\\+[0-9]{1,2})?)$", options: .regularExpression) != nil

		return isSignal ? signal : "TERM"
	}

	/// A host name `hostname` accepts, made from the VM's name.
	static func hostName(from name: String) -> String {
		let allowed = name.map { character -> Character in
			character.isASCII && (character.isLetter || character.isNumber || character == "-") ? character : "-"
		}
		let trimmed = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(63)

		return trimmed.isEmpty ? "caker" : String(trimmed)
	}

	/// The kernel command line. The values the host owns are read from `/proc/cmdline` by the init at each start, so a
	/// renamed VM or changed mounts apply without touching the disk. `extra` comes last: it wins over what precedes it.
	static func commandLine(hostName: String, agentFlags: String, time: Date, extra: String?) -> String {
		var parameters = [
			"console=hvc0",
			"root=/dev/vda",
			"rw",
			"rootfstype=ext4",
			"init=\(initPath)",
			"panic=10",
			"caker.hostname=\(hostName)",
			"caker.time=\(Int(time.timeIntervalSince1970))",
		]

		if agentFlags.isEmpty == false {
			parameters.append("caker.flags=\(Data(agentFlags.utf8).base64EncodedString())")
		}

		if let extra = extra?.trimmingCharacters(in: .whitespacesAndNewlines), extra.isEmpty == false {
			parameters.append(extra)
		}

		return parameters.joined(separator: " ")
	}
}
