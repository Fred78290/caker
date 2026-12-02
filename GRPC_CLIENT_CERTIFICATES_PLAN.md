# gRPC client certificates (`caked auth` / `cakectl auth`) — design


## Context

gRPC clients (cakectl, Caker.app, the iOS client) could only authenticate to a TLS `caked` service with caked's own single client certificate (`certs/client.pem`) or a pass phrase. The REST/web side already has per-client certificates (`cakectl certificate`). This feature lets an operator issue named, expiring, revocable client certificates for gRPC with `caked auth create <name>` / `cakectl auth create <name>`, and list/delete them.

## Design

- **Issuance**: `ClientCertificateStore` (`Sources/cakedlib/ClientCertificateStore.swift`) creates a P-256 key, signs it with caked's RSA CA (clientAuth EKU, validity from `--days`, default `ClientCertificateStore.defaultValidityDays`). The private key is returned once and never stored.
- **Registry**: `certs/clients.json` holds name, SHA-256 fingerprint, serial, dates. Cached in memory, invalidated by a `FileSignature` (mtime, file number, size). Names are validated; `ca` is reserved (case-insensitive); `IssuedClientCertificate.write` re-validates and refuses to overwrite without `--force`.
- **Verification**: `ClientCertificateVerifier` is a `NIOSSLCustomVerificationCallback`. Because a custom callback replaces BoringSSL's verification, it redoes chain validation with Security.framework (anchor = caked's CA only, no network) and accepts `certs/client.pem` plus registered, unexpired certificates.
- **When it applies** (`ServiceHandler.clientCertificateVerification`): only in mTLS mode (no pass phrase) and only when the service's `--ca-cert` DER set equals caked's own CA exactly (a byte-identical copy counts; a bundle with extra CAs does not). Otherwise normal CA verification applies: any certificate signed by the CA is accepted and `auth delete` revokes nothing. The client's `--ca-cert` only verifies the server.
- **Locking**: `CertificatesLocation.withClientsLock` (`flock` on `certs/clients.lock`, created atomically with `O_EXCL|O_NOFOLLOW`). CA regeneration, registry reset, issuance, and the CA comparison + verifier construction all run under it.
- **RPC**: `Certificate` RPC extended with `authCreate`/`authList`/`authDelete` (`Sources/Grpc/service.proto`, regenerated `service.pb.swift`); server side `Sources/caked/Handlers/CertificateHandler.swift` (an `authDelete` with an empty name is rejected explicitly).
- **CLI**: `caked auth {create,list|ls,delete|rm}` (`Sources/caked/Commands/ClientAuth.swift`), `cakectl auth …` (`Sources/cakectl/Commands/ClientAuth.swift`, registered in `Client.swift`). `caked authorization` lost its `auth` alias. `create` writes `<name>.pem`, `<name>.key`, `ca.pem` to `--output`; if writing fails the just-issued certificate is deleted.
- **TLS config**: `GRPCTLSConfiguration.makeServerConfiguration`/`makeClientConfiguration` now send the whole PEM chain and refuse an empty PEM file (previously `first!`).

## Files

New: `ClientCertificateStore.swift`, both `ClientAuth.swift` commands, `ClientCertificateStoreTests.swift`. Modified: `CertificatesLocation.swift`, `ServiceHandler.swift`, `GRPCTLSConfiguration.swift`, `CertificateHandler.swift`, `service.proto`/`service.pb.swift`, `CakedAliases.swift`, `Root.swift`, `Client.swift`, `AuthorizationCommand.swift`, both `.pbxproj`, `Localizable.xcstrings` (French), `wiki/cheat-sheet.md`, `wiki/command-summary.md` (+ regenerated `docs/`), `CLAUDE.md`.

## Accepted limits (possible follow-ups)

- Deleting a certificate refuses new connections only; open HTTP/2 connections survive.
- Any authenticated client can issue certificates.
- Pass-phrase mode requests no client certificate.
- `certificates generate --force` regenerates the CA and wipes the registry.

## Verification

- `swift build`; `swift test --filter ClientCertificateStoreTests` (20 tests, all passing).
- Not run: strict-flag builds (`BECOME_PARANOID`, `USE_AUTHORIZATION_HELPER`), Xcode scheme builds, a multi-certificate `fullchain.pem` against a real connection.
- Manual end-to-end: `caked service listen` with TLS, `caked auth create test`, connect `cakectl` with the issued files, `caked auth delete test`, confirm a new connection is refused.
