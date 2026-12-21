# Copilot instructions for Caker

Caker is a macOS-only (15+) toolchain for building and running VMs with Apple's Virtualization framework. Swift Package Manager targets: `caked` (daemon: gRPC server, optional LXD REST API), `cakectl` (gRPC CLI client), `caker` (SwiftUI app), `CakedLib` (`Sources/cakedlib/`, shared logic), `GRPCLib` (`Sources/Grpc/`, gRPC contract). `iOS/` is a separate package. `webui/` is a React/Vite UI.

## Review priorities

Flag only real problems: bugs, races, retain cycles, crashes, security issues, missing error handling, and breakage of the rules below. Skip style nits; formatting is enforced by `.swift-format` and `.swiftformat` (tabs).

## Rules to enforce

- **Generated code**: never edit `Sources/Grpc/service.pb.swift` or `service.grpc.swift`. Change `service.proto` and regenerate. A new or changed RPC also needs matching interceptor factory stubs on every client and server conformer.
- **Shared logic** goes in `CakedLib`, not in the executables. A new command is mirrored in `Sources/caked/Commands/` and `Sources/cakectl/Commands/` where applicable, and **must be registered** in `Root.swift` (`caked`) or `Client.swift` (`cakectl`) `subcommands:`. A missing registration compiles and silently does nothing.
- **Localization**: use `String(localized: "…")` with no interpolation inside the key. Use `String(format: String(localized: "… %@"), value)` instead. New strings belong in `Resources/Localizable.xcstrings`.
- **Sheets** in `caker` use `.glassedSheet(...)`, never `.sheet`. Dismiss with `@Environment(\.dismissGlassedSheet)`.
- **AppKit and alerts**: `NSAlert`/`NSGlassEffectAlert` and `runModal()` run on the main thread only.
- **Retain cycles**: do not pass a bound method (`self.foo`) or a closure that captures `self` strongly to something the object also owns. Use `[weak self]`.
- **Continuations**: a `CheckedContinuation` must be resumed exactly once. Check for races between completion paths.
- **Resources**: a new bundled resource must be registered in `Package.swift`, in both `Caker/Caker.xcodeproj` and `Caker/CakerAppStore.xcodeproj`, and in the `cp` lines of `Scripts/build.inc.sh`. New Swift files must be added to both `.pbxproj` files.
- **Unknown YAML/JSON keys are dropped silently** by `Codable`. Check that `CodingKeys` match the documented snake_case names (for example in `ComposeService`).
- **Privileged code** (`Sources/helper`, `Sudo.swift`, `ClientCertificateStore`): validate against an allowlist, never a denylist. Never log secrets, passwords or command contents. Check path handling for symlink and TOCTOU issues.
- **Platform guards**: IPSW/macOS-guest code is behind `#if arch(arm64)`. Use `ImageSource.isMacOS` or `supportProvisionning` instead of comparing with `.ipsw`. Sandbox-only differences are behind `APPSTORE`. Optional features use compile flags (`SPARKLE`, `USE_AUTHORIZATION_HELPER`, `USE_DHCP_SERVER`, `BECOME_PARANOID`).
- **PackerLite templates** (`Sources/cakedlib/PackerLite/Resources/*.packerlite.yaml`) are YAML: indentation must be spaces, never tabs. Prefer OCR `<locate>` anchors over fixed waits. Account credentials come from `${var.username}`/`${var.password}` and must never be hardcoded.
- **Tests that change `CAKE_HOME`** must call `Utils.resetHomeCache()` after setting and after restoring it.

## Workflows

CI workflows run only on `push` and `workflow_dispatch`, never on `pull_request`. Do not add `pull_request` triggers.

## Documentation

Edit `wiki/`, not `docs/` (generated). A new wiki page also needs a line in `Scripts/sync-docs-from-wiki.sh`.

## Do not use `CLAUDE.md` or `CLAUDE-full.md`

`CLAUDE.md` and the file it imports, `CLAUDE-full.md` (about 430 KB), are written for Claude Code, not for Copilot. Do not load, read, quote or follow them, for code review or for any other task: this file is the complete set of instructions for Copilot, and `CLAUDE-full.md` is far larger than the prompt allows. If a rule seems to be missing here, do not look for it in those files; report the doubt in the review instead.
