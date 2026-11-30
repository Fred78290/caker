# Caker for iPhone and iPad

A SwiftUI client that connects to a remote `caked` service (`caked service listen`) over gRPC and lets you:

- find services on the local network (Bonjour, `_caked._tcp`) or add one by address;
- list the virtual machines, with their state, IP address and a live screenshot pushed by the service;
- start, stop, force stop, suspend, restart and delete a VM;
- see what the VM's agent reports (system, addresses, uptime, disks) and its CPU/memory activity;
- open a shell in the VM (like `cakectl sh`);
- look at the service's networks and running tasks, and cancel a task.

It is a remote control: VMs keep running on the Mac, nothing runs on the iPhone/iPad. There is no live console yet: the screen
shown is the screenshot the service sends every few seconds.

## Layout

| Path | What |
|---|---|
| `CakerMobileKit/` | Swift package: connection, authentication, models. Builds for iOS and macOS, so `swift test` runs on the Mac. |
| `CakerMobileKit/Sources/CakedProtocol/` | Symbolic links to `Sources/Grpc/service.pb.swift` and `service.grpc.swift`: the one generated copy of the protocol. |
| `CakerMobile/` | The app (SwiftUI, iOS 18+, iPhone and iPad). |
| `project.yml` | XcodeGen spec of `CakerMobile.xcodeproj`. |

## Build

```bash
open iOS/CakerMobile.xcodeproj
```

Pick the `CakerMobile` scheme and a simulator or a device. Building for a device needs a signing team (`DEVELOPMENT_TEAM` in `project.yml`).

After adding or removing files under `CakerMobile/`, or changing `project.yml`, regenerate the project:

```bash
cd iOS && xcodegen generate
```

`xcodegen generate` runs `scripts/remove-local-package-folder.py` afterwards (`postGenCommand` in `project.yml`). XcodeGen adds the
local `CakerMobileKit` package twice, as a package and as a folder in a "Packages" group; the Xcode app then refuses the package
("already opened from another project or workspace") and the build fails with "Missing package product 'CakerMobileKit'"
(`xcodebuild` doesn't mind). If you see that error, regenerate, then close and reopen the project in Xcode.

## Tests

```bash
cd iOS/CakerMobileKit && swift test
```

`LiveServiceTests` runs against a real service only when `CAKER_MOBILE_TEST_SERVER` is set. A throwaway one, with its own empty home:

```bash
CAKE_HOME=$(mktemp -d) caked service listen --address tcp://127.0.0.1:6101 --pass-phrase test123 --disable-tls
```

```bash
cd iOS/CakerMobileKit && CAKER_MOBILE_TEST_SERVER=tcp://:test123@127.0.0.1:6101 swift test --filter LiveServiceTests
```

For TLS, `CAKER_MOBILE_TEST_CA`, `CAKER_MOBILE_TEST_CLIENT_CERT` and `CAKER_MOBILE_TEST_CLIENT_KEY` name PEM files. A service serves the
certificates of its own home (`$CAKE_HOME/certs`), so use those.

## Connecting to a service

The service must listen on TCP, e.g. `caked service listen --address tcp://0.0.0.0:5101 --pass-phrase <secret>`. The app supports the
three ways caked can be reached:

| Security | Service | App |
|---|---|---|
| TLS + password | TLS, `--pass-phrase` | password; the server certificate is checked only if you import its CA (`ca.pem`) |
| TLS + client certificate | TLS, no password | import `client.pem`, `client.key` and `ca.pem` from the service's `certs` folder |
| No TLS | `--disable-tls` | password if the service has one; it travels in clear |

Pasting the address caked prints (`tcps://:secret@host:5101`) fills the form. A service found with Bonjour comes with the right
security mode already chosen (from its TXT record). Passwords and certificates are kept in the device keychain, never in iCloud.
