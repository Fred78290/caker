# iOS client: mutual TLS with `caked auth` client certificates — plan

Repo copy: `IOS_CLIENT_CERTIFICATES_PLAN.md` (repo root, next to `GRPC_CLIENT_CERTIFICATES_PLAN.md` and
`SEAMLESS_WINDOWS_PLAN.md`). Status: phases 0, 1, 2, 2b, 2c and 3 are done, plus the server-side work of phase 6 (password-or-certificate, revocation of open connections); see the **Verification matrix** and the **TODO** list below for what is left. Work happens on branch `feat/ios-client-certificates`
(worktree `.claude/worktrees/ios-client-certificates`), cut from `origin/feat/ios-client` — the iOS client is **not in
`main` yet** (PR #203 is open); that branch already contains `main` with PR #205. Retarget the PR to `main` once #203 merges.

## TODO — what is left (updated 2026-12-03)

Done: phases 0, 1, 2, 2b, 2c, 3, 6. Pull request: **#203** (`feat/ios-client`, which now contains this work).

**Code**
- [ ] **TODO-1** Open-in for `.pem` / `.key` / `.crt` (only `.cakerauth` is declared in `Info.plist` / `project.yml` today).
- [x] **TODO-2** "Import from iCloud…" from the failure view — closed 2026-12-03 as covered by **Edit Server** (`VirtualMachineListView`), which opens the editor where "Import from iCloud…" lives. Checked on a real device: delete the certificate with `auth delete`, the failure view shows Try Again / Edit Server, Edit Server, import a new certificate, it works. There is no dedicated import button in the failure view itself.
- [x] **TODO-3** Phase 4 (optional): manage client certificates from the app (list, create, delete, renew via the `Certificate` RPC).
- [x] **TODO-4** Localize the new iOS strings — done 2026-12-03: `iOS/CakerMobile/Resources/Localizable.xcstrings` (French) added in `c8ff44de`.

**Tests / verification**
- [x] **TODO-5** Run `cakectl auth create` (default iCloud delivery) against a live service: the address hint comes from `Client.Options.address`.
- [x] **TODO-6** Dropped 2026-12-03: tests run through SwiftPM only (`swift test`), not through the Xcode test target `CakerTests`, which no longer builds anyway (missing module dependencies, deleted test plan). Nothing was added to the `.pbxproj` files.
- [x] **TODO-7** Check the iPad Pro 13" simulator layout (import sheet, failure view, badge) — done 2026-12-03 (user).
- [x] **TODO-8** Fix the 2 pre-existing `OSIconTests` failures (`darwin` vs `mac`), unrelated to this work.

**Needs a physical device or the account owner**
- [x] **TODO-9** Real iCloud container sync from a signed `caked` / `cakectl` (portal capability + provisioning profiles).
- [ ] **TODO-10** Folder / file pickers, AirDrop and Files hand-over, device keychain, iCloud sync delay across two devices.
- [ ] **TODO-11** App Store Connect: iOS platform on the `com.aldunelabs.caker` record before the first upload.

**Delivery**
- [ ] **TODO-12** Open the PR for `feat/ios-client-certificates`; retarget to `main` once #203 merges.

## Context

PR #205 added per-client gRPC certificates: `caked auth create <name> [--days N]`, `list`, `delete`, with a registry in
`certs/clients.json` and a verifier that only accepts caked's own `client.pem` plus registered, unexpired certificates
(only when the service runs in mTLS mode and its `--ca-cert` is exactly caked's own CA). `auth create` writes
`<name>.pem`, `<name>.key` and `ca.pem`; the private key is never kept by caked.

The iOS client (`CakerMobile`) already speaks mTLS: `ServerSecrets` holds `caCertificatePEM`, `clientCertificatePEM`,
`clientKeyPEM` in the keychain, `CakedConnection.tlsConfiguration` builds the NIOSSL config, and `ServerEditorView`
imports the three PEM files one by one. It was written for the single shared `client.pem`. What it lacks for the new
per-client certificates:

1. Importing is clumsy: three separate file pickers, no check that the key matches the certificate or that the CA signed it.
2. Certificates now **expire and can be revoked**, and the app shows neither. A revoked or expired certificate gives a
   generic "TLS handshake failed" error (`ErrorText.describeTLS`).
3. Nothing in the app can create, list or delete certificates, although the `Certificate` RPC (`authCreate`, `authList`,
   `authDelete`) is reachable through the existing `Caked_ServiceAsyncClient`.

Goal: make `caked auth create` → phone a short, checked, self-explanatory flow, show certificate state in the app, and let
the Mac hand a certificate to the phone through **iCloud**:

```
cakectl auth create my-auth [--dir <cert dir>]   # iCloud is used when available; prints a pairing code
cakectl auth create my-auth --no-icloud           # the three PEM files only, as before
# on the phone: select the service → "Import from iCloud" → pick my-auth → type the code → connected
```

## Out of scope

- Secure Enclave / non-exportable keys: NIOSSL needs PEM bytes, so the key stays in a keychain item
  (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, already the case).
- QR code transfer: key + certificate + RSA CA are about 3 KB of PEM, over the practical QR capacity.
- iCloud Keychain (synchronizable keychain items) as the transport: needs keychain access groups shared between a Mac
  command-line tool and the iOS app and gives no pick-a-certificate step. A document in iCloud is simpler and inspectable.
- CloudKit: a file in an iCloud container is enough.
- Any server-side change. Everything needed is in PR #205. (One optional server addition is listed under phase 4.)

## Phase 0 — Spike: can a Mac command-line tool write into the app's iCloud container? (before any iCloud code)

Decision taken: **own container `iCloud.com.aldunelabs.caker` + iCloud Drive fallback**. Prove it on this machine first:

- Developer-portal side (needs the account owner): add the iCloud (iCloud Documents) capability and the container
  `iCloud.com.aldunelabs.caker` to the App ID `com.aldunelabs.caker` (iOS app, automatic signing with
  `-allowProvisioningUpdates` may do it), and to the App IDs/provisioning profiles of `caked` and `cakectl`
  (`caked.provisionprofile`; `Resources/{debug,release}/caked.entitlements` and `cakectl.entitlements` get
  `com.apple.developer.icloud-container-identifiers`, `com.apple.developer.icloud-services` = `CloudDocuments`,
  `com.apple.developer.ubiquity-container-identifiers`). Today none of them has any iCloud entitlement.
- Spike 1: a signed `caked` calls `FileManager.default.url(forUbiquityContainerIdentifier:)`, writes a file in
  `Documents/Auth/`, and the iOS simulator/device sees it (simulators sync iCloud only when signed in; a real device is the
  reliable check).
- Spike 2 (fallback): plain file write to `~/Library/Mobile Documents/com~apple~CloudDocs/Caker/` from an unsigned binary,
  read on iOS through a folder picker + security-scoped bookmark.
- Outcome decides the default: container when entitled and reachable, otherwise Drive folder. The code (phase 2b) keeps
  both behind one `ICloudAuthLocation` type, so the spike only changes which one is tried first.

### Phase 0 results (2026-12-02, this Mac, iCloud Drive signed in)

- **Drive folder works with no entitlement and no signing.** An unsigned binary wrote a file into
  `~/Library/Mobile Documents/com~apple~CloudDocs/<folder>/`; one second later `URLResourceValues` reported
  `isUbiquitousItem` true and `ubiquitousItemIsUploaded` true. The test file and folder were removed afterwards.
- **The app container is not reachable without the entitlement.** From an unsigned binary
  `url(forUbiquityContainerIdentifier: "iCloud.com.aldunelabs.caker")` returns nil, and creating
  `~/Library/Mobile Documents/iCloud~com~aldunelabs~caker` directly fails with "Permission denied". So the Mac side of
  the container mode needs the signed entitlement; a plain write cannot stand in for it.
- **Existing profiles carry no iCloud entitlement**: `Resources/caked.provisionprofile` and `cakectl.provisionprofile`
  (Developer ID, valid to 2044) list no `icloud-*` or `ubiquity-*` keys. The container needs new profiles from the portal.
- Not tested yet (needs the portal setup above): a signed `caked` writing into the container, and the iOS app seeing the
  file on a real device. The iOS simulator was not tried for iCloud sync.
- **Consequence for the build order**: implement the Drive-folder mode first (works today, `--icloud` writes into
  `iCloud Drive/Caker/`, the app reads the folder through a one-time folder picker), and add the container mode as soon
  as the profiles exist. `ICloudAuthLocation` hides the difference; the bundle format is the same.

### Phase 0 results, part 2 (2026-12-02, after the portal setup)

- The regenerated `caked`/`cakectl`/`caker` Developer ID profiles now carry `icloud-container-identifiers`,
  `ubiquity-container-identifiers` (both `iCloud.com.aldunelabs.caker`), `icloud-container-environment` = `Production`
  and `icloud-services` = `*`.
- **The entitlement files committed with them had the wrong shape** and were corrected: `icloud-container-identifiers`
  must be an array, `icloud-services` must be `[CloudDocuments]` (it held the container ID), `ubiquity-container-identifiers`
  was missing, and `icloud-container-environment` = `Production` is needed for Developer ID. The iOS file had a stray key
  `ubiquity-kvstore-identifier - 2`. Fixed for `Resources/{debug,release}/{caked,cakectl,caker}.entitlements` and
  `iOS/CakerMobile/CakerMobile.entitlements`. The `Caker/Caker/AppStore/**` files were not touched (they still have the
  container ID as a string; check them before an App Store build).
- **Spike 1 passed on this Mac**: a minimal `.app` with the bundle ID `com.aldunelabs.caker.caked`, the real
  `caked.provisionprofile` embedded, signed with the Developer ID certificate and exactly those entitlements, got
  `url(forUbiquityContainerIdentifier:)` = `~/Library/Mobile Documents/iCloud~com~aldunelabs~caker`, wrote
  `Documents/Auth/spike.txt` there and `isUbiquitousItem` was true. The test file was removed afterwards.
- The iOS bundle ID is now `com.aldunelabs.caker` (shared with the macOS app); `iOS/project.yml` was updated to match so
  `xcodegen generate` no longer reverts it, and it sets `CODE_SIGN_ENTITLEMENTS`.
- Still not tested: the iOS app seeing the file (needs a real device or a signed-in simulator), and `cakectl` (same
  profile type, expected to behave the same).

### Phase 2b results (2026-12-02)

- **Mac commands done** (`ClientAuthDelivery.swift`, `auth create --icloud [--icloud-dir] [--passphrase] [--no-encryption]`, `-o/--output/--dir`):
  10 unit tests with a plain directory, and a real `caked auth create/list/delete` run against a throwaway home. The real
  container was not written from `caked` yet.
- **iOS side done** (`ICloudAuthLibrary` in the kit, `ICloudImportView` in the app, "Import from iCloud…" in the server editor,
  `NSUbiquitousContainers` and the `com.aldunelabs.caker.auth` UTType in `project.yml`/`Info.plist`): the library has 8 kit tests; the
  flow was exercised on the iPhone 16e simulator through the debug-only `CAKER_ICLOUD_AUTH_DIR` override (a directory instead of the
  container): the list with expiry and service hint, a wrong code re-asking with the error, a pass-phrase bundle importing, the
  three PEM parts, the name/host/port filled from the hint, the certificate validated (name and expiry), and the file removed.
  Found and fixed on the way: the code field capitalized what was typed, which breaks a pass phrase of your own (case sensitive).
- **Not verified**: the real container and `NSMetadataQuery` on a device or a signed-in simulator (sync timing, placeholders of files
  still in the cloud), the Drive-folder picker and the file picker, an iPad layout.
- **Open-in done** (`CFBundleDocumentTypes`, `AppModel.receive`, `IncomingBundleView`): opened on the simulator with
  `simctl openurl file://…`: the sheet shows the header, a pass-phrase bundle unlocked and the editor opened prefilled (name, host,
  port, three PEM parts), and the Inbox copy was gone after both Cancel and Import. Not tried: a real AirDrop/Files hand-over, an
  existing server preselected by CA/host, a wrong code in this sheet (same error path as the iCloud list).

## Phase 1 — Kit: parse, classify and check credentials (CakerMobileKit, unit-testable on the Mac)

New file `iOS/CakerMobileKit/Sources/CakerMobileKit/ClientCredentials.swift`:

- `PEMBlock` splitter: cut a text or a file into `-----BEGIN X-----…-----END X-----` blocks (a bundle or a `fullchain.pem`
  can hold several).
- `ClientCredentials.classify(_ blocks:)` → assigns each block to CA / client certificate / key:
  - a `PRIVATE KEY` block is the key (PKCS#8 or `EC PRIVATE KEY`);
  - among certificate blocks, the CA is the one whose subject equals its issuer (self-signed) or that signed the other
    one; the file name `ca.pem` is only a hint. Several leaf certificates or two keys → return an ambiguity error the UI
    can show, never guess.
- `ClientCredentials.validate(_:)` using NIOSSL (already a dependency, 2.37.0):
  - certificate parses (`NIOSSLCertificate.fromPEMBytes`), key parses (`NIOSSLPrivateKey(bytes:format:.pem)`);
  - **key matches certificate**: compare the certificate's public key with the key's (`NIOSSLCertificate.extractPublicKey()`
    vs `NIOSSLPrivateKey.extractPublicKey()` and compare `toSPKIBytes()`);
  - `notValidBefore`/`notValidAfter` (both exist in swift-nio-ssl 2.37.0 `SSLCertificate.swift`) → expiry date, state
    `valid` / `expiresSoon` (< 14 days) / `expired` / `notYetValid`;
  - CA consistency: the client certificate verifies against the CA (a throwaway `NIOSSLContext` with the CA as trust
    root and `.noHostnameVerification`, or a Security.framework `SecTrust` evaluation with the CA as sole anchor —
    pick the one that works on the Mac test host and iOS).
  - display name: `commonName()` of the certificate (caked puts the `<name>` there — confirm in `ClientCertificateStore`).
- `ServerSecrets` gets a computed `clientCredentialsInfo` (name, expiry, state); the stored JSON shape is unchanged, so
  existing keychain items keep working.

Tests (`CakerMobileKitTests`): generate fixtures with `caked auth create` in a throwaway `CAKE_HOME` once and commit
the small PEM files as test resources (an expired one issued with a short validity cannot be committed reliably —
build expired/not-yet-valid cases at test time with NIOSSL's certificate generation helpers, or inject a fake "now").
Cover: split a bundle, classify all orderings, key/certificate mismatch, wrong CA, expiry states, ambiguity.

## Phase 2 — Import and editor UX (`ServerEditorView`)

- One **"Import credentials…"** action next to the three single-slot rows: `fileImporter` with
  `allowsMultipleSelection: true`; feed every selected file through `ClientCredentials.classify` and fill CA, certificate
  and key in one go; the single-slot buttons stay for odd cases.
- **"Paste PEM…"**: read the clipboard (`UIPasteboard`) and run the same path, for text sent through Messages / Notes /
  AirDrop-as-text.
- **Open in Caker**: declare the `.pem` / `.key` / `.crt` document types in `iOS/project.yml` (and `Info.plist` through
  XcodeGen) and handle `onOpenURL` in `CakerMobileApp`, so AirDrop from the Mac or "Share → Caker" in Files lands in the
  editor of the server being edited (or asks which server). Optional, can ship after the rest.
- Show what was imported under the rows: certificate name, expiry date, state badge (green / orange "expires in N days" /
  red "expired"), and a mismatch message from `validate`. `canSave` stays strict: no save in mutual-TLS mode while the key
  does not match the certificate; an expired certificate is a warning, not a block (the user may renew right after).
- Footer text updated: `caked auth create <name>` on the Mac writes the three files to import; say that deleting the
  certificate on the Mac stops new connections with it.
- Localization: new strings go through `String(localized:)`; French entries added to the iOS string catalog if one exists
  (check first — the iOS target currently has none besides the Mac `Localizable.xcstrings`).

## Phase 2b — iCloud sharing (`--icloud`)

**Bundle format** `<name>.cakerauth` (UTI `com.aldunelabs.caker.auth`, conforms to `public.json`), one file so iCloud
syncs it atomically and one document type covers it:

```
{ "version": 1, "name": "my-auth", "createdAt": …, "expiresAt": …,
  "service": { "host": "mac.local", "port": 5101, "caFingerprint": "sha256:…" },   // hint, optional
  "encryption": { "kdf": "pbkdf2-sha256", "iterations": 600000, "salt": "<b64>", "nonce": "<b64>" } | null,
  "payload": "<b64 AES-GCM(JSON {ca, certificate, key}) | plain JSON when encryption is null>" }
```

- Encryption (decision taken): AES-256-GCM, key from PBKDF2-HMAC-SHA256 of a **pairing code**. The code is generated by
  `auth create` (e.g. `4F7K-9QX2-M8TD`, ~60 bits), printed once, never stored. `--passphrase <value>` uses your own;
  `--no-encryption` writes the payload in clear and warns that the private key is then readable in iCloud. The header
  (name, expiry, service hint) stays readable so the app can list bundles before asking for the code.
- One source file, `ClientAuthBundle.swift` (Foundation + CryptoKit + CommonCrypto only, no other dependency), written once
  in `Sources/Grpc/` and symlinked into `iOS/CakerMobileKit/Sources/CakerMobileKit/` like `CakedProtocol` does for the
  generated protocol files, so both sides use the very same codec. Round-trip, wrong code, tampered payload, version
  mismatch and unknown-field tests live in the root package tests and in the kit tests.
  **Done** (codec, tests, registered in both `.pbxproj` as part of `GRPCLib`). Decisions taken while writing it:
  the payload is always base64 of the `{ca, certificate, key}` JSON (encrypted or not); the header (version, name, dates,
  rounds) is the AES-GCM additional data, so an expiry or name can't be edited without breaking the file; dates are whole
  seconds since 1970; a generated pairing code is `XXXX-XXXX-XXXX` of Crockford base32 (no `I L O U`), normalized (case, dashes,
  `O`→`0`, `I`/`L`→`1`) before it is used as a key, while a pass phrase of your own is used as typed (a typed code that
  looks like a pairing code is tried normalized first, then as typed); `open` refuses a file asking for fewer than 1,000
  or more than 10,000,000 PBKDF2 rounds before computing anything.
- Service hint: `cakectl` knows the address it connected to (`Client.Options`), so it fills host/port; local `caked` fills
  the machine's Bonjour host name and the default port. The CA fingerprint is computed from the CA in the bundle. The app
  uses the hint to pre-select the matching server profile (same CA fingerprint, else same host); the user can still choose.

**Mac side** (`caked auth create` and `cakectl auth create`, one shared implementation in CakedLib):

- New flags: `--icloud`, `--icloud-dir <path>` (override the destination, used by tests and the Drive fallback),
  `--passphrase`, `--no-encryption`; `--dir` accepted as an alias of the existing `-o/--output` (the user-facing name in
  this request), `--output` kept.
- `ICloudAuthLocation.resolve()`: ubiquity container first (`url(forUbiquityContainerIdentifier:)`), else
  `~/Library/Mobile Documents/com~apple~CloudDocs/Caker/`, else a clear error ("iCloud Drive is not available").
  File is written atomically, mode 0600 is meaningless in iCloud so the encryption is the protection; print where it went.
- With `--icloud`, the three PEM files are only written when `--dir`/`-o` is given explicitly (today the default is the
  current directory); without it the key exists only inside the encrypted bundle.
- Failure rollback stays: if writing the iCloud file fails, the just-issued certificate is deleted, like the PEM write path.
- `auth delete <name>` also removes `<name>.cakerauth` from the iCloud location when it exists, and says so; `--icloud`
  on `delete` is not needed. `auth list` marks certificates that have a pending iCloud bundle.
- Docs: `wiki/cheat-sheet.md`, `wiki/command-summary.md` (+ regenerated `docs/`), `CLAUDE.md`, French strings for every new
  message in `Resources/Localizable.xcstrings`.

**iOS side**:

- `iOS/project.yml`: entitlements file with the same container, `NSUbiquitousContainers` in `Info.plist` (so the folder
  shows in Files and in Finder's iCloud Drive as "Caker"), exported/imported UTType for `.cakerauth`.
- `CakerMobileKit/ICloudAuthLibrary.swift`: lists bundles with `NSMetadataQuery` (ubiquitous documents scope) in the
  container's `Documents/Auth/`, starts downloading items still in the cloud (`startDownloadingUbiquitousItem`), exposes
  header information (name, expiry, hint, encrypted or not) without decrypting. Fallback: a folder picker once, remembered
  as a security-scoped bookmark, reading the same files with `NSFileCoordinator`.
- UI in `ServerEditorView` (and the failure view): **"Import from iCloud…"** opens a list of the available certificates
  with the pull-to-refresh the request asks for, an "expires in N days" badge, and the service hint; choosing one asks for
  the pairing code (unless not encrypted), decrypts, runs `ClientCredentials.validate` (phase 1), fills CA, certificate
  and key, switches the profile to mutual TLS, and offers **"Remove from iCloud after import"** (default on: once the key
  is in the keychain it should not stay in the cloud). Wrong code → retry, no lockout (the code has 60 bits and PBKDF2 cost).
- A `.cakerauth` file opened from Files or AirDrop (open-in, same handler as the PEM files) goes through the same sheet.

## Phase 2c — iCloud by default, `--no-icloud` to opt out (decided 2026-12-02)

`auth create` delivers through iCloud **by default** when iCloud is available on this Mac; `--icloud` is replaced by
`--no-icloud`. Applies to `caked auth create` and `cakectl auth create` (one shared implementation).

- **Available** means `ICloudAuthLocation.resolve` succeeds: `--icloud-dir`/`CAKER_ICLOUD_AUTH_DIR`, else the ubiquity
  container, else `iCloud Drive/Caker`. A probe that does not create folders (`create: false`) decides; the same probe is used by
  `auth delete`/`auth list` so they no longer create `iCloud Drive/Caker` as a side effect.
- **Not available** (not signed in, iCloud Drive off, no entitlement and no Drive): silently fall back to the previous behaviour,
  the three PEM files in the output directory (current directory by default). No error: `auth create` keeps working on a Mac
  without iCloud.
- **Explicit iCloud options force it**: `--icloud-dir`, `--passphrase` and `--no-encryption` mean the user wants an iCloud
  bundle, so they never fall back; if iCloud is unavailable the command fails with the existing "iCloud is not available" error.
- **`--no-icloud`** turns it off: PEM files only, current directory by default. It cannot be combined with `--icloud-dir`,
  `--passphrase` or `--no-encryption` (validation error).
- **Default output changes**: with iCloud used, the PEM files are still only written when `-o/--output/--dir` is given (the key then
  exists only inside the encrypted bundle). A Mac client of the service that needs the PEM files now passes `-o .` or
  `--no-icloud`. This is a deliberate behaviour change of the default `auth create`; documented in the wiki and the help text.
- No `--icloud` alias is kept (the branch is not released).
- Tests (`ClientAuthDeliveryTests`): the decision is a pure function (`ClientAuthDeliveryOptions.delivers(iCloudAvailable:)`) so the tests
  do not depend on the host's iCloud: default follows availability, `--no-icloud` always wins, explicit iCloud options never fall back;
  `--icloud-dir` alone delivers, `--no-icloud` writes only PEM, the availability probe creates nothing, option conflicts are refused.
- Status: done and checked with a real `caked auth create` (default, `--no-icloud`, conflict, old `--icloud` rejected, `auth list`
  creating nothing).
- Docs: wiki cheat-sheet and command-summary (+ regenerated `docs/`), `CLAUDE.md`, iOS README and the iOS hints that name the
  command (`cakectl auth create <name>` without `--icloud`), French strings.

## Phase 3 — Show certificate state and fail clearly

- `CakedConnection.tlsConfiguration`: before building the NIOSSL config, check the client certificate dates and throw a
  `CakedClientError.configuration` with the date ("The client certificate expired on …") instead of attempting a doomed
  handshake. A not-yet-valid certificate gets its own message (clock skew on the device).
- `ErrorText.describeTLS`: split the generic client-certificate message. With TLS 1.3 the client finishes the handshake
  before the server rejects its certificate, so a revoked or unregistered certificate shows up on the first call as
  `unavailable` with an alert such as `certificate_unknown` / `bad_certificate` / `certificate_revoked`; map those to
  "the service refused this client certificate (deleted, expired or issued by another CA): create a new one with
  `caked auth create`". Verify the exact error text against a real service before writing the strings (phase 5).
- `ServerListView` / server page: a small badge when the stored client certificate expires in < 14 days or has expired
  (computed from the keychain secrets when the list loads; no network).
- `ServerSession` failure state keeps `Try Again`; add a "Edit server" shortcut when the failure is a certificate error.

### Phase 3 results (2026-12-02)

Done as designed, checked against a throwaway mutual-TLS `caked service listen` and on the iPhone 16e simulator.

- Real refusal texts (TLS 1.3, `caked auth delete` then a **new** connection): the call fails with gRPC `unavailable` and the
  `TransportErrorRecorder` holds a `BoringSSLError` whose text contains `CERTIFICATE_UNKNOWN` (deleted or unregistered
  certificate), `CERTIFICATE_REQUIRED` (none sent) or `CERTIFICATE_VERIFY_FAILED` (the service's certificate is not signed by
  the imported CA). `ErrorText.describeTLS` maps those to three distinct messages; `TLSFailureTests` pins the mapping.
- `tlsConfiguration` refuses an expired or not-yet-valid client certificate before any handshake, with the date.
- Server list rows show "Certificate expires in N days" (orange, under 14 days), "Certificate expired" or "Certificate not
  valid yet" (red), computed from the keychain secrets (`AppModel.certificates`, refreshed on init, save, remove and resume).
- A failed connection offers "Try Again" and "Edit Server" (`VirtualMachineListView`), which opens the server editor.
- ~~An open connection is not closed when its certificate is deleted~~ — **fixed in phase 6**: the service now closes it within
  about 2 seconds, so the refusal no longer waits for the next connection.
- End to end with a per-client certificate: import from `.cakerauth` with a pairing code, save, "Live" with the VM list
  stream; a wrong pairing code re-asks with "Wrong pairing code, or the file was modified".
- Simulator build note: a build with `CODE_SIGNING_ALLOWED=NO` while `CODE_SIGN_ENTITLEMENTS` is set can make the keychain
  fail with "A required entitlement isn't present" after the entitlements file was wired; build with
  `CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM=<team>` instead.

## Phase 4 — Optional: manage certificates from the app

Only useful when the app is connected through an accepted client certificate (an mTLS service, or a service with a pass phrase
since phase 6: it accepts a certificate or the password).

- `CakerMobileKit/Management.swift`: `listClientCertificates()`, `createClientCertificate(name:days:)`,
  `deleteClientCertificate(_:)` over `Caked_CertificateRequest` (`authList` / `authCreate` / `authDelete`), mirroring how
  `cakectl auth` calls them (`Sources/cakectl/Commands/ClientAuth.swift`) and reusing `CertificateReply` handling.
  Reject an `authCreated` reply without a certificate ("caked may be too old for `auth create`") like cakectl does.
- New `ClientCertificatesView` in the server's More menu: list (name, expiry, fingerprint prefix), swipe to delete with a
  confirmation ("connections with it are refused, and open ones are closed within a few seconds"), "New certificate…" with name + days (default
  from the server), and a result sheet that offers `ShareLink` for the three files (`<name>.pem`, `<name>.key`, `ca.pem`
  written to a temporary directory with mode 0600, removed after sharing) — the private key is shown once, as on the Mac.
- "Renew this device's certificate": create `<name>-<yyyymmdd>`, replace the keychain secrets, reconnect, then offer to
  delete the old one. Keep the old certificate until the new connection succeeded.
- Optional server tweak, only if the app needs it: none required today; do not add RPCs for this phase.

## Phase 5 — Verification

Unit (Mac, no device): `cd iOS/CakerMobileKit && swift test` — existing 27 tests plus the new credential tests.

Live, with a throwaway service (pattern already used by `LiveServiceTests`):
1. `CAKE_HOME=$(mktemp -d) caked service listen --address tcp://127.0.0.1:<port> …` with TLS and **no** pass phrase.
2. `CAKE_HOME=… caked auth create phone --days 1 -o <dir>`; run the live tests with `CAKER_MOBILE_TEST_CA`,
   `CAKER_MOBILE_TEST_CLIENT_CERT=<dir>/phone.pem`, `CAKER_MOBILE_TEST_CLIENT_KEY=<dir>/phone.key`
   (a service serves the certificates of its own home, so use that home's `certs`).
3. `caked auth delete phone`, open a **new** connection: expect refusal, and capture the exact NIOSSL/gRPC error text to
   finalize the strings of phase 3.
4. Expired certificate: issue with `--days 1` and move the device/test clock, or unit-test the date check only.
5. Revocation does not apply when the service's `--ca-cert` is a bundle with other CAs (documented in PR #205): confirm
   the app's message does not claim a revocation in that case.

App (iPhone 16e simulator and the iPad Pro 13" simulator, build command in the iOS README):
- Create the server with TLS + client certificate, import the three files in one go, see the name and expiry, Test
  Connection succeeds; swap the key for another one: save is blocked with the mismatch message.
- Delete the certificate on the Mac, reopen the server: the refused-certificate message appears with the edit shortcut.
- Phase 4: create a second certificate from the app, share the files, import them on the other simulator.

iCloud (phase 2b), after the phase 0 spike:
- `cakectl auth create test --icloud --days 1` against a throwaway service; the code is printed; the bundle appears in the
  container; the simulator/device lists it after pull-to-refresh; import with a wrong code fails, with the right code the
  server connects; the iCloud file is removed afterwards; `auth delete` of a still-pending bundle removes the file.
- Without iCloud signed in (no ubiquity container): clear message on both sides, Drive-folder fallback path works.
- Unit tests only prove the codec and the policies; the real sync delay and the device keychain are manual checks.

Not verifiable here: AirDrop / Open-in from a real Mac to a real device, a physical device keychain, iCloud sync timing
across two real devices, the portal-side capability setup.

## Phase 6 — Password or certificate, and revocation of open connections (2026-12-03)

Found on a real device: a service started with a pass phrase (a stored `CakedKeyConfig.passphrase` counts) never asked for a client
certificate, so an imported certificate got "The password was refused". And a connection opened before `auth delete` kept working
until the client left. Both fixed on the service (`Sources/cakedlib/Handlers/ServiceHandler.swift`,
`Sources/caked/CakedPasswordAuthServerInterceptor.swift`); the iOS app needed no change.

- **Password or certificate.** With a pass phrase **and** caked's own CA the handshake asks for a client certificate without
  requiring one (`.optionalVerification`, same verifier). A connection that presents a valid one is recorded by
  `ClientCertificateTracker` (`ClientCertificateConnections.shared`, keyed by peer address and port) and its calls skip the
  password check; every other connection must send the password. A presented-but-refused certificate fails the handshake, it does
  not fall back to the password. No CA, or `--no-pass-phrase`: unchanged.
- **Revocation closes open connections.** The tracker keeps the fingerprint of the connection's certificate and asks the registry
  again every 2 seconds (`revocationCheckInterval`, off the event loop); once it is deleted or expired the channel is closed. It
  runs in password-less mutual TLS and in the password-or-certificate mode; with another CA there is no registry, so nothing is closed.
- Tests: live, against throwaway services (certificate alone, password alone, wrong password, deleted certificate, and a connection
  open across `auth delete` in both modes) via `LiveServiceTests`, including the opt-in
  `testOpenConnectionIsClosedWhenTheCertificateIsDeleted` (`CAKER_MOBILE_TEST_REVOKE_COMMAND`). No unit test of the tracker itself.
- Commits: `2e5cffa7` (password or certificate), `d6747319` (revocation).

## Verification matrix (updated 2026-12-03)

Legend: **Done** = built and checked as described; **Partly** = checked, with a stated gap; **Open** = not done (TODO number).

| Item | Status | Evidence / gap |
|---|---|---|
| 0 Spike: signed `caked` writes in the container, Drive fallback | Done | Results above. Entitlement shapes fixed in `Caker/Caker/AppStore/**` and the stale `.mobile` bundle id replaced (the keychain service string `…mobile.servers` is kept on purpose). |
| 1 PEM splitter, classify, validate (key match, CA signed, expiry) | Done | `ClientCredentials.swift`, 18 tests. |
| 2 One "Import…", Paste PEM, status badges, strict `canSave` | Done | `ServerEditorView`. |
| 2 Open-in for `.pem` / `.key` / `.crt` | Open | TODO-1 (only `.cakerauth` is declared). |
| 2 Localization of the new iOS strings | Done | TODO-4: French String Catalog `iOS/CakerMobile/Resources/Localizable.xcstrings` (`c8ff44de`). |
| 2b `.cakerauth` codec, AES-GCM + PBKDF2 pairing code | Done | `Sources/Grpc/ClientAuthBundle.swift`, shared with the kit. |
| 2b Mac side: flags, PEM only with an explicit dir, rollback, delete removes the bundle | Done | `ClientAuthDelivery.swift`; written through `NSFileCoordinator` (`997cd6c8`) so the upload starts. |
| 2b iOS library, import UI, remove after import, open-in `.cakerauth` | Done | Simulator, and a real device (below). |
| 2b Import from iCloud from the failure view | Done | Through Edit Server, which opens the editor with "Import from iCloud…" (TODO-2). Real device, user, 2026-12-03: deleted certificate, Edit Server, new certificate, works. No dedicated button in the failure view. |
| 2c iCloud by default, `--no-icloud` | Done | Tests + a real `caked auth create`; `cakectl auth create` against a live service checked (TODO-5, user, 2026-12-03). |
| 3 Expired / not-yet-valid certificate refused with its date | Done | `tlsConfiguration`, `TLSFailureTests`. Works on a real device (user, 2026-12-03). |
| 3 Refusal messages (unknown, required, verify failed) | Done | Texts captured from a live service. Works on a real device (user, 2026-12-03). |
| 3 Expiry badge on the server list, Edit Server shortcut | Done | Simulator. Works on a real device (user, 2026-12-03). |
| 4 Manage certificates from the app | Done (simulator) | List, delete, renew (reconnect, sheet survives, "Delete the old certificate?" offered, old one removed from `caked auth list`) checked on the iPhone 17 simulator against a throwaway mTLS service; create call covered by `LiveServiceTests.testClientCertificateLifecycle`; the create form could not be typed into by the simulator tool, and ShareLink was not exercised. French strings added. Real device not checked. |
| 5 Kit unit tests | Done | 51 tests, 5 live ones skipped, 0 failures; the two `OSIconTests` assertions now expect `darwin` (TODO-8, 2026-12-03). |
| 5 Live mTLS with a certificate from `auth create`, then `auth delete` | Done | Throwaway services, both modes. Works on a real device (user, 2026-12-03). |
| 6 Password **or** certificate on one service | Done | Live: certificate alone, password alone, wrong password, deleted certificate. Real device confirmed by the user (2026-12-03). |
| 6 Deleted certificate closes the open connection | Done | Live in both modes (`testOpenConnectionIsClosedWhenTheCertificateIsDeleted`). Real device: the user reported the hole, the fix itself is not re-checked on the phone yet. |
| Real iCloud container, signed `caked`/`cakectl`, device import | Partly | Sync from a signed `caked` / `cakectl` to a real device, import and connection work (TODO-9, user, 2026-12-03). Not checked: the pickers, AirDrop / Files, two devices and the sync delay, the device keychain after a reinstall (TODO-10). |
| iPad layout | Done | TODO-7: import sheet, failure view and badge checked on the iPad Pro 13" simulator (user, 2026-12-03). |
| `ClientAuthDeliveryTests` in the Xcode test target | Dropped | TODO-6: no tests through Xcode, SwiftPM only (`swift test`). The Xcode `CakerTests` target does not build before or after (`VirtualInstallSPI`, `CVaporBcrypt`) and the `Caker` scheme refers to a deleted test plan; left as is. |
| App Store Connect iOS platform on `com.aldunelabs.caker` | Open | TODO-11. |

Known limits: a client behind NAT or a proxy is identified by address and port in the password-or-certificate mode; any
authenticated client can issue certificates (as with `cakectl certificate add`); a service that falls back to a stored pass
phrase is in the password case even when started without `--pass-phrase`.

## Files

New: `CakerMobileKit/Sources/CakerMobileKit/ClientCredentials.swift`, `ICloudAuthLibrary.swift`, the symlink to
`Sources/Grpc/ClientAuthBundle.swift`, `Sources/cakedlib/ICloudAuthLocation.swift`, tests under `CakerMobileKit/Tests` and
`Tests/CakerTests`, an iOS entitlements file, (phase 4) `CakerMobile/Views/ClientCertificatesView.swift`.
Modified: `ServerProfile.swift` (info accessors), `CakedConnection.swift` (date check, error mapping),
`Management.swift` (phase 4), `ServerEditorView.swift`, `ServerListView.swift`, `ServerSession.swift`,
`CakerMobileApp.swift` + `project.yml` (open-in, iCloud entitlement), both `ClientAuth.swift` commands,
`Resources/{debug,release}/caked.entitlements` and `cakectl.entitlements`, both `.pbxproj` for new CakedLib/GRPCLib files, `iOS/README.md` (flow and security table), `CLAUDE.md` iOS section.
After adding app files run `cd iOS && xcodegen generate` (its post-gen script removes the local-package folder
reference; check the scheme churn in `git status` before committing).

## Order of work and commits

0. Phase 0 spike — throwaway, results recorded in this file (needs the portal-side capability from the account owner).
1. Phase 1 (kit + tests) — one commit.
2. Phase 2 import UX — one commit.
2b. Phase 2b iCloud: bundle codec + tests (commit), Mac commands + docs (commit), iOS library + UI (commit).
3. Phase 3 errors and badges — one commit, after the live refusal text is captured.
4. Phase 4 only if wanted — separate commit (or PR), it is independent.
5. Docs (`iOS/README.md`, `CLAUDE.md`, the repo plan file updated with what was actually verified).
