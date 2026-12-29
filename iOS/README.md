# Caker for iPhone, iPad and Apple TV

A SwiftUI client that connects to a remote `caked` service (`caked service listen`) over gRPC and lets you:

- find services on the local network (Bonjour, `_caked._tcp`) or add one by address;
- list the virtual machines, with their state, IP address and a picture of their screen (taken over VNC for each running
  VM when the list loads, every 10 seconds while a VM's page is open, and pushed by the service when the screen changes);
- start, stop, force stop, suspend, restart and delete a VM;
- see what the VM's agent reports (system, addresses, uptime, disks) and its CPU/memory activity;
- use the VM's screen live (VNC console), with touch, a trackpad/mouse and the keyboard;
- open a shell in the VM (like `cakectl sh`);
- create a VM: an image from caked's catalog, a URL or the image cache, its resources and account, with live progress
  (unattended install for ISO/IPSW installers);
- compose projects: list, start, stop, delete, edit their `compose.yml`, or start one from the template library (the Mac's
  `compose-library` folder, bundled with the app);
- networks: list, create, start, stop, delete;
- image cache: list, delete an image, create a VM from one;
- running tasks: list and cancel.

A server's VMs, compose projects, networks and image cache are the four sections at the top of its column, like the
categories of Caker.app's home window.

It is a remote control: VMs keep running on the Mac, nothing runs on the iPhone, iPad or Apple TV. The console, shell and
certificate sections below describe the iPhone/iPad app; [Apple TV](#apple-tv) says what differs there.

## Console

Tap the screen of a running VM (or **Open Console**). The console is the VM's VNC server, reached through the caked service
itself (its `VncTunnel` call, like `cakectl vnc`), so it needs no other port than the service's. It works for VMs run by that
service; a VM started in Caker.app's own process has no VNC server the service knows of.

| Input | Sends |
|---|---|
| Tap | left click |
| Two-finger tap, long press, secondary click | right click |
| One-finger drag | left-button drag |
| Two-finger drag | scroll wheel (moves the picture instead while zoomed in) |
| Trackpad / mouse scrolling, pointer hover | scroll wheel, mouse moves |
| Pinch | zoom (up to 5x) |
| Keyboard button | software keyboard, with Esc, Tab, sticky Ctrl and Alt, and arrow keys above it |
| Hardware keyboard | keys, modifiers, F1-F12 and shortcuts (Ctrl-C goes to the VM) |

The menu has Ctrl-Alt-Delete, **Fit VM Display to This Screen** (asks the guest for the screen's size; a guest that can't
follow keeps its size) and Reset Zoom.

On iPhone and iPad, the VM gets what you type **for the layout of the keyboard selected on the device** (the globe key):
pick the one that matches the VM's keyboard layout, for instance English (US) for a VM set to US. This needs a caked that
supports it; restart the VM after updating caked.

## Apple TV

The same app and target (same bundle id), tvOS 18+, with the same sections. It is driven with the remote: rows are
selected with a click, Back goes up, and **holding the click** on a row offers what a swipe offers on iOS (edit, remove,
delete). Sheets take the whole screen.

### Console

| Remote | Sends |
|---|---|
| Swipe | moves the pointer (slow is precise, fast crosses the screen) |
| Click | left click |
| Arrows (click the edge) | arrow keys |
| Play/Pause | menu: close the console, type text, right and double click, Return, Escape, Tab, Delete, Ctrl-C, scroll, Ctrl-Alt-Delete, fit the VM's display, reconnect |
| Back | leaves the console |

A hardware keyboard paired with the Apple TV types into the VM, Escape included.

### Shell

SwiftTerm has no terminal view on tvOS, so the app draws its engine's screen. A hardware keyboard types into it. With the
remote, move down to the buttons: type a line with the on-screen keyboard, Return, Tab, Ctrl-C, Ctrl-D, Esc, the arrows,
**History** (scrolls back through what was printed) and Close.

### Client certificate

Apple TV has no file picker, iCloud Drive or AirDrop, so there are two ways in.

**From iCloud.** `caked auth create` (or `cakectl auth create`, or Caker.app) also keeps a copy of the certificate in iCloud
key-value storage, which an Apple TV signed in to the same iCloud account can read. In the server editor, choose **Import from
iCloud…**, pick the certificate and type the pairing code. One made with `--no-encryption` is copied too and needs no code:
its private key is then readable there, as in its file. The list shows the certificates of this server: those that name its
host, and those signed by the same authority under another name of the Mac. The Mac stores nothing there with `--icloud-dir`
or `CAKER_ICLOUD_AUTH_DIR`, nor when its build isn't signed with the key-value storage entitlement (a plain `swift build`);
the output of `auth create` says when an Apple TV can import the certificate. **Remove from iCloud after import** removes this
copy only: the `.cakerauth` file stays in iCloud Drive until you delete it, or the certificate, on the Mac.

iPhone and iPad list these copies as well as the files, so a certificate shows even while iCloud Drive hasn't sent its file
(with removal on, the file goes when it arrives). They also copy there the files they list. For a certificate that isn't on the Apple TV (made before, or by a Mac
build without the entitlement), open **Import from iCloud…** on the phone, then **Look Again** on the TV. A copy removed on the
TV, or by `auth delete`, is marked as removed in iCloud, and no device puts it back. Importing on the phone with removal on takes the certificate away from the TV too:
make one per device.

**From another device.** **Receive from a Computer or Phone…** shows an
address on the local network (port 5180 when free). Open it in a browser on the device that has the `.cakerauth` file and
choose the file, or send it with `curl`:

```bash
curl --data-binary @<name>.cakerauth http://<address>:5180/upload
```

Then type the pairing code on the Apple TV. Only an encrypted bundle is accepted (it travels over plain HTTP, the code does
not), and only while that screen is open.

### Not on Apple TV

Importing certificate files or a provisioning template, "Open in Caker", sharing the files of a new certificate, and
the search fields.

## Layout

| Path | What |
|---|---|
| `CakerMobileKit/` | Swift package: connection, authentication, models. Builds for iOS, tvOS and macOS, so `swift test` runs on the Mac. |
| `CakerMobileKit/Sources/CakedProtocol/` | Symbolic links to `Sources/Grpc/service.pb.swift` and `service.grpc.swift`: the one generated copy of the protocol. |
| `CakerMobile/` | The app (SwiftUI, iOS/tvOS 18+). `TV*.swift` are the Apple TV views; `Views/PlatformSupport.swift` keeps the others shared. The console uses RoyalVNCKit (`Fred78290/royalvnc`). |
| `project.yml` | XcodeGen spec of `CakerMobile.xcodeproj`. |

## Build

```bash
open iOS/CakerMobile.xcodeproj
```

Pick the `CakerMobile` scheme and an iPhone, iPad or Apple TV simulator or device. Building for a device needs a signing team (`DEVELOPMENT_TEAM` in `project.yml`).

After adding or removing files under `CakerMobile/`, or changing `project.yml`, regenerate the project:

```bash
cd iOS && xcodegen generate
```

`xcodegen generate` runs `scripts/remove-local-package-folder.py` afterwards (`postGenCommand` in `project.yml`). XcodeGen adds the
local `CakerMobileKit` package twice, as a package and as a folder in a "Packages" group; the Xcode app then refuses the package
("already opened from another project or workspace") and the build fails with "Missing package product 'CakerMobileKit'"
(`xcodebuild` doesn't mind). If you see that error, regenerate, then close and reopen the project in Xcode.

## App Store build

```bash
./Scripts/build-signed-ios-appstore.sh
```

```bash
APPSTORE_PLATFORM=tvos ./Scripts/build-signed-ios-appstore.sh
```

iPhone/iPad and Apple TV are two builds of the same target, each archived, uploaded and reviewed on its own. The counterpart of `build-signed-appstore.sh`: archives the Release build (version `1.0.<commit count>`, like the Mac
App Store build) and exports `build/appstore-ios/Caker.ipa` or `build/appstore-tvos/Caker.ipa`. Signing is automatic for the team in `.env` (`TEAM_ID`):
the first run registers the profile of the App ID `com.aldunelabs.caker` (the same bundle id as the Mac app, so the two are one App Store record) and creates its App Store profile. With
`APP_STORE_CONNECT_API_KEY_ID`/`_ISSUER_ID` set and the key in `~/.appstoreconnect/private_keys/`, it signs with that key
(no Xcode account needed, as on CI). The Apple TV build is archived unsigned and signed only at export, so the team needs
no registered Apple TV. `IOS_PROVISIONING_PROFILE=<name>` (`TVOS_PROVISIONING_PROFILE` for Apple TV) signs manually with an installed profile;
`NO_SIGN=1` only checks the archive. An optional argument is the keychain to sign from.

Upload and submit it with the macOS scripts, choosing `ios` or `tvos`:

```bash
APPSTORE_PLATFORM=ios .ci/upload-appstore.sh
```

```bash
APPSTORE_PLATFORM=ios VERSION=<the version> python3 .ci/submit-appstore-review.py
```

The app `com.aldunelabs.caker` needs an iOS platform (and a tvOS one for Apple TV) in App Store Connect first (it shares the record of the Mac app).

On CI, pushing the `appstore-prerelease` tag builds and uploads both (with the Mac app), and the `appstore` tag also submits them for review.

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
| TLS + client certificate | TLS, no password | import the `<name>.cakercert` file `caked auth create <name>` writes (certificate, key and CA in one file), or import it from iCloud (below) |
| No TLS | `--disable-tls` | password if the service has one; it travels in clear |

### Client certificates from iCloud

`caked auth create <name>` (or `cakectl auth create`, which goes through the service) puts `<name>-<fingerprint>.cakerauth` in the app's
iCloud container (`iCloud.com.aldunelabs.caker`, shown as `Caker` in Files and iCloud Drive), else in `iCloud Drive/Caker`, and prints a
**pairing code** such as `4F7K-9QX2-M8TD`. The file holds the CA, the certificate and the private key, encrypted with that code
(by default whenever iCloud is available on the Mac; `--no-icloud` skips iCloud; `--passphrase` to choose your own, `--no-encryption` to leave it readable, not recommended). On the phone: edit the server, choose
*TLS + client certificate*, tap **Import from iCloud…**, pull down to refresh the list, pick the certificate and type the code. The CA,
certificate and key are checked (they must match and the CA must have issued the certificate), the host and port come from the file
when the server has none, and the file is removed from iCloud afterwards unless you turn that off. Without an iCloud container (an app
signed without the entitlement, a Mac that isn't signed in) choose the `Caker` folder of iCloud Drive once from the `…` menu; a
`.cakerauth` file received another way (AirDrop, Files) can be picked there too. Opening a `.cakerauth` file in Caker (AirDrop, Files,
a mail attachment: Share → Caker) shows its name, expiry and service, asks which server it is for (the one with the same CA or host is
preselected, else *New server*) and the pairing code, then opens that server's editor with the certificate filled in. The copy the
system made in the app is deleted afterwards.

The bundle is also copied to iCloud key-value storage for [Apple TV](#apple-tv), by `auth create` and by the iPhone or iPad that
lists it. Removing the file after an import, on iPhone or iPad, removes that copy too.

`auth create` always writes `<name>.cakercert` (in `-o/--output/--dir`, else the current directory), also when the certificate goes to iCloud: the certificate, its private key and the CA in
one PEM file (mode 0600, not encrypted), and the only file it writes besides the iCloud bundle. It opens in Caker the same way (AirDrop, Files, Share → Caker; no pairing code to type) and can be
picked from *Import Certificate File…* in the server editor (there is no per-file import of the certificate, key or CA). `cakectl --connect <address> --cakercert <name>.cakercert <command>` connects with it.

A client certificate that expires within 14 days, or already has, is flagged on the server's row in the list; connecting with an expired one fails at once with the date, and a certificate the service refuses (deleted with `caked auth delete`, or issued by another CA) says so, with **Edit Server** next to **Try Again** to import a new one. A deleted certificate also stops working for a connection that is already open: the service closes it within a few seconds.

### Limits of the service

When it connects, the app asks the service for its limits (`Capabilities` RPC, `cakectl capabilities`): the longest VM and network names, which depend on the length of the service's cake home, the longest unix socket path (103 bytes), and whether it is the sandboxed App Store `caked`, which only creates the Mac side of a socket forward inside its own container. The Create VM form and the network form use them to disable **Create** with the reason (a name counter shows `n/limit`), and the socket rows check the path (with `~` expanded to the service's home). When creating, the app asks the service once more, which also judges the socket paths itself, so the service has the last word. A `caked` that predates the call is not checked beyond the app's own rules.

### Managing client certificates from the app

In a server's **More** menu, **Client Certificates** lists what the service has issued (`caked auth list`): name, expiry and the start of the fingerprint, with **This device** on the one the app connects with. **+** creates a certificate (name, validity) and shows a result sheet: the private key is shown once, so share `<name>.pem`, `<name>.key` and `ca.pem` right away (share sheet, files written to a private temporary directory and removed afterwards) or tap **Use on This Device**. Swipe a row to delete it (after a confirmation). **Renew This Device's Certificate** (only when the server uses *TLS + client certificate*) creates `<name>-<yyyymmdd>`, switches the app to it, waits until the connection works with it and only then offers to delete the old one; if the connection doesn't come up, the old certificate is kept. These are the same calls as `cakectl auth create|list|delete`; no new RPC.

To change a saved server, tap its ⓘ button (in Edit mode too), or swipe it, or long-press it. Pasting the address caked prints (`tcps://:secret@host:5101`) fills the form. A service found with Bonjour comes with the right
security mode already chosen (from its TXT record). Passwords and certificates are kept in the device keychain, never in iCloud.
