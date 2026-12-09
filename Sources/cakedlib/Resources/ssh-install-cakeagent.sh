#!/bin/sh
# Installed over SSH by VMLocation.installAgent. This is a String(format:) template: a literal % must be written %%.
trap 'sync; sync' EXIT
set -xe

CONFIGURED_USER="%1$@"
CAKEAGENT_VERSION="%2$@"
LISTEN_PORT="%3$@"
LINUX_MOUNTS="%4$@"
SSH_PUBLIC_KEYS='%5$@'
CA_CERT="%6$@"
SERVER_CERT="%7$@"
SERVER_KEY="%8$@"
# base64 of the SHA-256 of the VM's password: the password itself never enters the guest
MAGIC_HASH="%10$@"

case $(uname -m) in
	x86_64)
		ARCH=amd64
		;;
	aarch64|arm64)
		ARCH=arm64
		;;
esac

case $(uname -s) in
	Darwin)
		OSDISTRO=darwin
		;;
	*)
		OSDISTRO=linux
		;;
esac

if test "${OSDISTRO}" = "darwin"
then
	CERTS="/Library/Application Support/CakeAgent/certs"
	SSHDIR="/Users/${CONFIGURED_USER}/.ssh"
else
	CERTS="/etc/cakeagent/ssl"
	SSHDIR="/home/${CONFIGURED_USER}/.ssh"
fi

mkdir -p "${CERTS}"

CA="${CERTS}/ca.pem"
SERVER="${CERTS}/server.pem"
KEY="${CERTS}/server.key"
MAGIC="${CERTS}/magic.sha256"
UPDATE=0

# The service flags (mounts, seamless windows...) the installed service was registered with. They live in the unit, so a
# same-version agent still has to be registered again when they change (seamless windows turned on after the VM was
# built): without it the agent never runs the compositor nor installs its helper files.
FLAGS_FILE="$(dirname "${CERTS}")/service-flags"
FLAGS_CHANGED=1

if test -f "${FLAGS_FILE}" && test "$(cat "${FLAGS_FILE}")" = "${LINUX_MOUNTS}"
then
	FLAGS_CHANGED=0
fi

# BEGIN certificates check
# The agent's TLS certificates the guest holds must be the ones this host presents: an agent installed with another
# CA (another cake home, regenerated certificates) answers "unknown ca" to every call, and nothing else would notice
# because its version and flags still match. Compare the files with what this install carries (cksum: portable).
# (In this String(format:) template "%%" renders as "%": the entry is cut at its "|" with ${entry%|*}.)
CERTS_CHANGED=0

for entry in "${CA}|${CA_CERT}" "${SERVER}|${SERVER_CERT}" "${KEY}|${SERVER_KEY}" "${MAGIC}|${MAGIC_HASH}"
do
	if test "$(cat "${entry%%|*}" 2>/dev/null | cksum)" != "$(echo "${entry#*|}" | base64 -d 2>/dev/null | cksum)"
	then
		CERTS_CHANGED=1
	fi
done
# END certificates check

mkdir -p /usr/local/bin ${SSHDIR}

# SAME_VERSION: the installed executable already is the requested one, so an update that only changes the certificates or
# the service flags has nothing to download (and must not need the network)
SAME_VERSION=0

if test -f /usr/local/bin/cakeagent
then
	if test -n "$(/usr/local/bin/cakeagent version|grep -F "is: ${CAKEAGENT_VERSION},")"
	then
		SAME_VERSION=1
	fi

	if test ${SAME_VERSION} -eq 1 && test ${FLAGS_CHANGED} -eq 0 && test ${CERTS_CHANGED} -eq 0
	then
		echo "CakeAgent already installed, skipping"
		exit 0
	else
		echo "CakeAgent already installed, updating"
		UPDATE=1
	fi
fi

if test ${SAME_VERSION} -eq 0
then
	# Downloaded before the running agent is stopped: a failed download leaves the agent as it was
	if test ! -f /tmp/cakeagent
	then
		AGENT_URL="https://github.com/Fred78290/cakeagent/releases/download/${CAKEAGENT_VERSION}/cakeagent-${OSDISTRO}-${ARCH}"

		echo "Downloading CakeAgent from ${AGENT_URL}"

		if test -n "$(command -v curl)"; then
			# -f: an HTTP error (a 404 for a missing release) fails instead of saving the error page as the agent
			curl -fL "${AGENT_URL}" -o /tmp/cakeagent || { rm -f /tmp/cakeagent; echo "Failed to download CakeAgent, exiting"; exit 1; }
		elif test -n "$(command -v wget)"
		then
			wget "${AGENT_URL}" -O /tmp/cakeagent || { rm -f /tmp/cakeagent; echo "Failed to download CakeAgent, exiting"; exit 1; }
		else
			echo "No curl or wget found, cannot download CakeAgent"
			exit 1
		fi
	fi

	if test ! -s /tmp/cakeagent
	then
		rm -f /tmp/cakeagent
		echo "Failed to download CakeAgent, exiting"
		exit 1
	fi
fi

if test ${UPDATE} -eq 1
then
	/usr/local/bin/cakeagent service stop || true
fi

if test ${SAME_VERSION} -eq 0
then
	echo "Install CakeAgent, setting permissions"
	mv /tmp/cakeagent /usr/local/bin/cakeagent
fi

touch ${SSHDIR}/authorized_keys

if test -z "$(grep "${SSH_PUBLIC_KEYS}" ${SSHDIR}/authorized_keys)"
then
	echo "${SSH_PUBLIC_KEYS}" >> "${SSHDIR}/authorized_keys"
	chown -R "${CONFIGURED_USER}" "${SSHDIR}"
	chmod 600 "${SSHDIR}/authorized_keys"
fi

echo "Creating CA certificate file at ${CA}"
echo ${CA_CERT} | base64 -d > "${CA}"

echo "Creating server certificate file at ${SERVER}"
echo ${SERVER_CERT} | base64 -d > "${SERVER}"

echo "Creating server key file at ${KEY}"
echo ${SERVER_KEY} | base64 -d > "${KEY}"

echo "Creating password hash file at ${MAGIC}"
echo ${MAGIC_HASH} | base64 -d > "${MAGIC}"

chmod -R 600 "${CERTS}"

if test "${OSDISTRO}" = "darwin"; then
	chown root:wheel /usr/local/bin/cakeagent
	chown -R root:wheel "${CERTS}"
else
	if [ -z "$(grep 'adm:' /etc/group)" ]; then
		chown root:root /usr/local/bin/cakeagent
		chown -R root:root "${CERTS}"
	else
		chown root:adm /usr/local/bin/cakeagent
		chown -R root:adm "${CERTS}"
	fi

	mkdir -p /mnt/shared
	chmod 777 /mnt/shared

	# The Leap Minimal-VM cloud images ship no repository definition (no openSUSE-repos package), so zypper
	# finds no package at all (semanage for the agent): add the official oss
	# repository of the running release before anything is installed.
	if command -v zypper >/dev/null 2>&1 && ! grep -qs '^enabled=1' /etc/zypp/repos.d/*.repo; then
		REPO=$(. /etc/os-release; if [ "$ID" = opensuse-leap ]; then echo "https://download.opensuse.org/distribution/leap/$VERSION_ID/repo/oss/"; elif [ "$ID" = opensuse-tumbleweed ]; then echo "https://download.opensuse.org/tumbleweed/repo/oss/"; fi)
		if [ -n "$REPO" ]; then
			zypper --non-interactive addrepo --refresh "$REPO" repo-oss || :
			zypper --non-interactive --gpg-auto-import-keys refresh || :
		fi
	fi

%9$@

	# SELinux is turned off on every image that has it: permissive right now (setenforce), disabled from
	# the next boot (the config file; the running kernel keeps SELinux until then).
	if [ -f /etc/selinux/config ]; then
		# The agent labels itself with semanage/restorecon whenever the image has an SELinux policy,
		# whatever its mode (CentOS/RHEL are switched to disabled above, the agent still needs semanage),
		# and a minimal cloud image does not always ship it: install it before the agent does its setup.
		# The package name differs between distros and releases, so fall back to the file it provides.
		if ! command -v semanage >/dev/null 2>&1; then
			for attempt in 1 2 3 4 5; do
				if command -v zypper >/dev/null 2>&1; then
					zypper --non-interactive --gpg-auto-import-keys install -y policycoreutils-python-utils || zypper --non-interactive --gpg-auto-import-keys install -y /usr/sbin/semanage || :
				elif command -v dnf >/dev/null 2>&1; then
					dnf install -y policycoreutils-python-utils || dnf install -y /usr/sbin/semanage || dnf install -y /usr/bin/semanage || :
				elif command -v yum >/dev/null 2>&1; then
					yum install -y policycoreutils-python-utils || yum install -y /usr/sbin/semanage || :
				else
					break
				fi

				command -v semanage >/dev/null 2>&1 && break
				sleep 5
			done

			command -v semanage >/dev/null 2>&1 || echo 'semanage could not be installed, the agent cannot label itself for SELinux' >&2
		fi

		echo 'NOTICE: SELinux is disabled on this guest (permissive now, disabled from the next boot): caker turns it off on every distro, cloud image or ISO.'

		if grep -q '^SELINUX=' /etc/selinux/config; then
			sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config
		else
			echo 'SELINUX=disabled' >> /etc/selinux/config
		fi

		if command -v setenforce >/dev/null 2>&1; then
			setenforce 0 || :
		elif [ -w /sys/fs/selinux/enforce ]; then
			echo -n 0 > /sys/fs/selinux/enforce
		fi
	fi

fi

# A seamless-windows guest shows X11 applications through Xwayland (the compositor starts it when one connects).
# Best effort: without the package the guest simply has no X11 support, Wayland applications are not affected.
case "${LINUX_MOUNTS}" in
*--seamless*)
	if ! command -v Xwayland >/dev/null 2>&1 && [ ! -x /usr/bin/Xwayland ]; then
		if command -v apt-get >/dev/null 2>&1; then
			DEBIAN_FRONTEND=noninteractive apt-get install -y xwayland || :
		elif command -v dnf >/dev/null 2>&1; then
			dnf install -y xorg-x11-server-Xwayland || :
		elif command -v yum >/dev/null 2>&1; then
			yum install -y xorg-x11-server-Xwayland || :
		elif command -v zypper >/dev/null 2>&1; then
			zypper --non-interactive --gpg-auto-import-keys install -y xwayland || :
		elif command -v apk >/dev/null 2>&1; then
			apk add --no-cache xwayland || :
		elif command -v pacman >/dev/null 2>&1; then
			pacman -S --noconfirm xorg-xwayland || :
		fi

		command -v Xwayland >/dev/null 2>&1 || [ -x /usr/bin/Xwayland ] || echo 'Xwayland could not be installed: X11 applications will not show up as seamless windows' >&2
	fi
	;;
esac

chmod 755 /usr/local/bin/cakeagent

if [ $UPDATE -eq 1 ] && [ $FLAGS_CHANGED -eq 0 ]; then
	/usr/local/bin/cakeagent service start
elif [ $UPDATE -eq 1 ]; then
	# Registered again with the new flags. Mounts may already be in place, which is not a reason to fail.
	mkdir -p /etc/sysconfig
	echo "EXTRA_FLAGS=" > /etc/sysconfig/cakeagent
	chmod 644 /etc/sysconfig/cakeagent
	# cakeagent's Linux "service install" uninstalls the existing registration itself, registers the new flags and starts the
	# service. The macOS one refuses ("service is already installed") while the launch daemon's plist exists, so that one is
	# removed first with the supported "service remove" (it can report an error when the daemon is already unloaded by the
	# stop above, the plist is removed anyway and the install below says if it is not).
	if test "${OSDISTRO}" = "darwin"; then
		/usr/local/bin/cakeagent service remove || true
	fi
	/usr/local/bin/cakeagent service install \
		--listen="vsock://any:${LISTEN_PORT}" \
		--ca-cert="${CA}" \
		--tls-cert="${SERVER}" \
		--tls-key="${KEY}" ${LINUX_MOUNTS} || { echo "CakeAgent service reinstall reported an error"; exit 1; }
	# The previous flags stay recorded when this fails: the next start tries again.
	# The macOS install already loads the daemon, loading it again would fail.
	if test "${OSDISTRO}" != "darwin"; then
		/usr/local/bin/cakeagent service start || exit 1
	fi
else
	mkdir -p /etc/sysconfig
	echo "EXTRA_FLAGS=" > /etc/sysconfig/cakeagent
	chmod 644 /etc/sysconfig/cakeagent
	/usr/local/bin/cakeagent service install \
		--listen="vsock://any:${LISTEN_PORT}" \
		--ca-cert="${CA}" \
		--tls-cert="${SERVER}" \
		--tls-key="${KEY}" ${LINUX_MOUNTS} || exit 1
fi

printf '%%s' "${LINUX_MOUNTS}" > "${FLAGS_FILE}"

if test "${OSDISTRO}" = "linux"; then
	mount /mnt/shared 2>/dev/null || true
fi

sync
sync
