# Forcas Contributor & Agent Guide

## Architecture Boundaries

Forcas enforces a strict three-layer Swift 6 architecture (zero third-party SPM dependencies):

1. **`Sources/OrcaProtocol/`** — Pure protocol library (`Foundation`, `CryptoKit`, `Darwin`, `OSLog` only; **no `AppKit`, `SwiftUI`, `Security`, or `ServiceManagement`**). All RPC payloads must use typed `JSONValue` — never introduce `Any`, `[String: Any]`, or `@unchecked Sendable`.
2. **`Sources/ForcasCore/`** — UI-framework-independent domain & infrastructure library (`ForcasStore`, `BotStatusReducer`, `KeychainCredentialStore`, `ServeProcessManager`, `ReconnectBackoff`, `MagneticSnapEngine`, `AppLogger`, `LaunchAtLoginService`). Depend on protocols (`OrcaUnaryRpcTransport`, `OrcaStreamingRpcTransport`, `CredentialStoring`, `LocalRuntimeDiscovering`, `ServeProcessManaging`, `PreferencesStoring`) so every behavior stays unit-testable.
3. **`Sources/Forcas/`** — Thin native `AppKit` + `SwiftUI` shell (`ForcasApp`, `IslandPanel`, `IslandWindowController`, `GlobalHotKey`, Views). Keep business logic and RPC orchestration out of Views.

## Quality Gates & Conventions

- Single version source of truth: root `VERSION` file.
- Run `make format` to format all Swift code per `.swift-format`.
- Run `make check` before pushing: enforces `swift format lint --strict`, Swift 6 strict concurrency with `-warnings-as-errors`, `OrcaProtocolTests`, `ForcasCoreTests`, and `ForcasVerify`.
- Run `make probe` to verify live local Orca Unix RPC discovery against a running Orca / `orca serve` instance.
- Run `make app` (or `make dmg`) to verify release packaging, `Info.plist` stamping, and `codesign --verify --deep --strict`.
- Never log, commit, or print `authToken`, `deviceToken`, or Keychain contents.
- Never attach unread `Pipe()` instances to spawned child processes (`ServeProcessManager` streams to a rotated log file or `/dev/null`).

## Window & Animation Rules

- Expand the transparent `IslandPanel` canvas *before* triggering SwiftUI spring expansion so elastic overshoot never clips; shrink the canvas *after* collapse springs settle.
- Never paint an opaque background or full-canvas hit-test shape outside the visible `DynamicIslandShape`, so macOS WindowServer passes clicks through transparent padding to underlying apps.
- Track drags in global AppKit screen coordinates (`NSEvent.mouseLocation`) to avoid window-move feedback jitter.
