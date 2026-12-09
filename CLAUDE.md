# CLAUDE.md

This file intentionally stays short to keep Copilot/agent custom instructions within size limits.

## What is Caker?

Caker is a macOS-only (15+) toolchain for managing VMs with Apple Virtualization:
- `caked` daemon (gRPC server, optional REST API)
- `cakectl` CLI client
- `caker` SwiftUI app
- `CakedLib` shared logic
- `GRPCLib` gRPC contract
- `iOS/` separate package
- `webui/` React/Vite UI

## Core commands

```bash
swift build -Xswiftc -D -Xswiftc SPARKLE
swift test
```

Web UI:
```bash
cd webui && npm install
npm run dev
npm run build
```

## Contributor rules

Use `.github/copilot-instructions.md` as the authoritative compact rules for:
- generated protobuf files
- command registration (`Root.swift` / `Client.swift`)
- localization (`String(localized:)` + `String(format:)`)
- `.glassedSheet` usage
- resource registration in `Package.swift`, both `.pbxproj`, and `Scripts/build.inc.sh`
- platform guards / compile flags
- workflow trigger policy
- wiki/docs sync policy

## Additional docs

- `README.md` and `wiki/` for user-facing docs
- `SEAMLESS_WINDOWS_PLAN.md` for seamless windows design notes
