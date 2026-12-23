# Forcas Contributor & Agent Guide

## Architecture Boundaries

Forcas enforces a strict four-target Swift 6 architecture (zero third-party SPM dependencies; `GhosttyVt` is the sole pinned static binary target):

1. **`Sources/OrcaProtocol/`** — Pure protocol library (`Foundation`, `CryptoKit`, `Darwin`, `OSLog` only; **no `AppKit`, `SwiftUI`, `WebKit`, `Security`, `ServiceManagement`, or `Network`**). All RPC payloads must use typed `JSONValue` — never introduce `Any`, `[String: Any]`, `@unchecked Sendable`, or `nonisolated(unsafe)`.
2. **`Sources/ForcasCore/`** — UI-framework-independent domain & infrastructure library (`ForcasStore`, `CompanionStore`, `BotStatusReducer`, `FileCredentialStore`, `ServeProcessManager`, `ReconnectBackoff`, `MagneticSnapEngine`, `AppLogger`, `LaunchAtLoginControlling`, `SystemLaunchAtLoginService`, `WorkspaceExplorer`, `TerminalSession`; **no `AppKit`, `SwiftUI`, or `WebKit`**). Depend on protocols (`OrcaUnaryRpcTransport`, `OrcaStreamingRpcTransport`, `CredentialStoring`, `LocalRuntimeDiscovering`, `ServeProcessManaging`, `PreferencesStoring`) so every behavior stays unit-testable.
3. **`Sources/ForcasChatUI/`** — Independent native chat renderer (`OrcaProtocol`, `SwiftUI`, `AppKit`, `ImageIO`, `WebKit` only; **never depends on `ForcasCore`**). All host interactions cross explicit callbacks (`ChatCallbacks`, `ChatComposerActions`, `QueueActions`).
4. **`Sources/Forcas/`** — Thin native `AppKit` + `SwiftUI` shell (`ForcasApp`, `IslandPanel`, `IslandWindowController`, `GlobalHotKey`, Views). Keep business logic, direct `URLSession` calls, child `Process` launches, and RPC orchestration out of Views.

## Quality Gates & Conventions

- Single version source of truth: root `VERSION` file (and `Package.swift` for minimum macOS version).
- Run `make format` to format all Swift code per `.swift-format`.
- Colors and icons come from `design/elyx`. After a change there, run `make tokens` and commit what it writes (`DesignTokens.swift`, `DesignGlyphs.swift`, `tokens.css`, `glyphs.tsx`). Never edit those files by hand.
- The chat page lives in `Scripts/Canvas`. After a change there, run `make canvas`, then `make check-canvas`, and commit `Sources/ForcasChatUI/Resources/Canvas`. Never edit those files by hand. The page gets rows and sends actions. Tokens, host addresses and paths stay in Swift.
- Run `make check` before pushing: enforces `swift format lint --strict`, automated architecture import & sensitive-file checks (`Scripts/check-architecture.sh`), Swift 6 strict concurrency with `-warnings-as-errors`, `OrcaProtocolTests`, `ForcasCoreTests`, `ForcasChatUITests`, and `ForcasTests`.
- Run `make perf` to execute release-mode XCTest benchmarks in `ForcasPerformanceTests`.
- Run `make probe` to verify live local Orca Unix RPC discovery against a running Orca / `orca serve` instance.
- Run `make app` (or `make dmg`) to verify release packaging, `Info.plist` stamping, and `codesign --verify --deep --strict`.
- Never log, commit, or print `authToken`, `deviceToken`, or the contents of `credentials.json`. Never put user content, paths, session titles, or parameters into `OSSignposter` messages.
- Never attach unread `Pipe()` instances to spawned child processes (`ServeProcessManager` streams to a rotated log file or `/dev/null`).

## Window & Animation Rules

- Expand the transparent `IslandPanel` canvas *before* triggering SwiftUI spring expansion so elastic overshoot never clips; shrink the canvas *after* collapse springs settle.
- Never paint an opaque background or full-canvas hit-test shape outside the visible `DynamicIslandShape`, so macOS WindowServer passes clicks through transparent padding to underlying apps.
- Track drags in global AppKit screen coordinates (`NSEvent.mouseLocation`) to avoid window-move feedback jitter.
