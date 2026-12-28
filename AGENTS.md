# Forcas Contributor & Agent Guide

This handbook defines module boundaries, engineering invariants, build/verification commands, and specification links for developers and coding agents working on Forcas. For user-facing product documentation, see [README.md](README.md) ([简体中文](README.zh-CN.md)).

## Architecture Boundaries

Forcas enforces a strict four-target Swift 6 architecture with zero third-party SwiftPM dependencies (`GhosttyVt` 1.1.0 is the sole pinned static binary target):

1. **`Sources/OrcaProtocol/`** — Pure protocol library (`Foundation`, `CryptoKit`, `Darwin`, `OSLog` only; **no `AppKit`, `SwiftUI`, `WebKit`, `Security`, `ServiceManagement`, or `Network`**). All RPC payloads must use typed `JSONValue` — never introduce `Any`, `[String: Any]`, `@unchecked Sendable`, or `nonisolated(unsafe)`.
2. **`Sources/ForcasCore/`** — UI-framework-independent domain & infrastructure library (`ForcasStore`, `CompanionStore`, `BotStatusReducer`, `FileCredentialStore`, `ServeProcessManager`, `ReconnectBackoff`, `MagneticSnapEngine`, `AppLogger`, `LaunchAtLoginControlling`, `SystemLaunchAtLoginService`, `WorkspaceExplorer`, `TerminalSession`, `CompanionColumnSizing`, `PortForwardCenter`; **no `AppKit`, `SwiftUI`, or `WebKit`**; never hardcode `Forcas_Forcas.bundle`). Depend on protocols (`OrcaUnaryRpcTransport`, `OrcaStreamingRpcTransport`, `CredentialStoring`, `LocalRuntimeDiscovering`, `ServeProcessManaging`, `PreferencesStoring`) so every behavior stays unit-testable.
3. **`Sources/ForcasChatUI/`** — Independent chat renderer (`OrcaProtocol`, `Foundation`, `SwiftUI`, `AppKit`, `ImageIO`, `WebKit`, `QuartzCore`, `UniformTypeIdentifiers`, `CoreTransferable`, `os` only; **never depends on `ForcasCore`**). All host interactions cross explicit callbacks (`ChatCallbacks`, `ChatComposerActions`, `QueueActions`). Hosts the shared `WebHost/` configuration helpers, the transparent WebView chat canvas (`Resources/Canvas/`), and offline KaTeX/Mermaid bundles (`Resources/Render/`).
4. **`Sources/Forcas/`** — Thin native `AppKit` + `SwiftUI` shell (`ForcasApp`, `IslandPanel`, `IslandWindowController`, `GlobalHotKey`, Views, CodeMirror editor host, Ghostty terminal canvas). Keep business logic, direct `URLSession` calls, child `Process` launches, and RPC orchestration out of Views. Do not link `QuickLookUI` (`Scripts/build-app.sh` enforces this).
5. **`Web/` (`Web/canvas/`, `Web/editor/`, `Web/shared/`)** — npm workspace for offline web assets built via Vite 8 into `Sources/ForcasChatUI/Resources/Canvas/` and `Sources/Forcas/Resources/Editor/` (with shared syntax highlighting in `Web/shared/syntax.ts`, bundle-graph license collection in `Web/shared/licenses.mjs`, Biome formatting/linting in `Web/biome.json`, and dead-code auditing via `Web/knip.json`). Commit built artifacts; never commit `node_modules/`. The chat page receives structured rows and sends actions back to Swift — tokens, host addresses, credentials, and filesystem paths stay in Swift.

## Engineering Invariants

- **Swift 6 strict concurrency & zero third-party SwiftPM packages**: Every Swift target compiles with Swift 6 strict concurrency, `-warnings-as-errors`, and `ExistentialAny`. Never add `@unchecked Sendable`, `nonisolated(unsafe)`, or third-party SwiftPM package dependencies (`GhosttyVt` is the only pinned binary target).
- **Single version & platform source of truth**: Root `VERSION` supplies the default app version (`FORCAS_VERSION` overrides it for packaging, `FORCAS_BUILD_NUMBER` overrides the numeric build number). `Package.swift` (`.macOS(.v14)`) is the single source of truth for minimum macOS version; `Config/Info.plist.template` derives `LSMinimumSystemVersion` via `__MIN_MACOS__`.
- **Owner-only file credentials (no macOS Keychain)**: Never use macOS Keychain (`Security.framework`). `FileCredentialStore` persists pairings to `~/Library/Application Support/Forcas/credentials.json` with `0600` POSIX permissions so ad-hoc or rebuilt apps never trigger macOS login keychain prompts.
- **Secret & telemetry hygiene**: Never log, commit, or print `authToken`, `deviceToken`, or the contents of `credentials.json`. Never place user content, paths, session titles, or parameters into `OSSignposter` messages.
- **Static UI copy in English**: Keep all static controls, titles, status labels, menus, and placeholders in concise English; always preserve user content in its original language.
- **Native macOS glass only**: Render all glass and frosted chrome (`IslandPanel`, sidebar, header capsules, popovers, composer) natively in SwiftUI/AppKit. Never introduce web liquid-glass CSS/JS libraries into `Web/`.
- **Official SVG iconography**: Source Agent marks from the [ACP Registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json), command brands from Simple Icons, file-type icons from Material Icon Theme, and controls from Lucide or SF Symbols. Never hand-draw replacement SVGs.
- **Elyx design system & CLI workflow**: Visual tokens, icons, and layout specs live in `design/elyx/`. Never reason about `.elyx` files from raw source text alone — always inspect, validate, and render through the `elyx` CLI (`elyx tree`, `elyx find`, `elyx render`, `elyx diagnostics`, `elyx normalize`). After edits in `design/elyx/`, run `make tokens` and commit what it generates (`DesignTokens.swift`, `DesignGlyphs.swift`, `tokens.css`, `glyphs.tsx`). Never edit generated token or glyph files by hand.
- **Chat canvas & editor bundles**: After editing `Web/canvas/`, run `make canvas` then `make check-canvas` and commit `Sources/ForcasChatUI/Resources/Canvas/`. After editing `Web/editor/`, run `make editor` then `make check-editor` and commit `Sources/Forcas/Resources/Editor/`. Never edit compiled bundle outputs by hand.
- **Deadlock-free child processes**: Never attach unread `Pipe()` instances to spawned child processes (`ServeProcessManager` streams to a rotated log file or `/dev/null`).

## Window & Animation Rules

- Expand the transparent `IslandPanel` canvas *before* triggering SwiftUI spring expansion so elastic overshoot never clips; shrink the canvas *after* collapse springs settle.
- Never paint an opaque background or full-canvas hit-test shape outside the visible `DynamicIslandShape`, so macOS WindowServer passes clicks through transparent padding to underlying apps.
- Track drags in global AppKit screen coordinates (`NSEvent.mouseLocation`) to avoid window-move feedback jitter.

## Development, Build & Verification Commands

All Swift scripts resolve a full Xcode installation via `Scripts/resolve-developer-dir.sh`.

| Command | Purpose |
| --- | --- |
| `make dev` | Hot-reload dev supervisor: Vite HMR for `Web/canvas/`, auto-rebuild for `Web/editor/`, and incremental Debug Swift rebuild with state-preserving hot-restart into `.build/dev/Forcas.app` |
| `make format` | Format all Swift sources and tests per `.swift-format` |
| `make lint` | Run `swift format lint --strict` and `Scripts/check-architecture.sh` |
| `make build` | Build all targets with Swift 6 `-warnings-as-errors` |
| `make test` | Run `OrcaProtocolTests`, `ForcasCoreTests`, `ForcasChatUITests`, and `ForcasTests` |
| `make check` | Pre-push gate: `audit-chat`, strict `lint` + architecture/hygiene check, `-warnings-as-errors` build, and all four test targets |
| `make perf` | Execute release-mode XCTest benchmarks (`ForcasPerformanceTests`) |
| `make canvas` | Rebuild `Sources/ForcasChatUI/Resources/Canvas/` and its license notice from `Web/canvas/` in a temp dir |
| `make check-canvas` | Verify checked-in canvas matches `Web/canvas/` and run its browser/contract tests |
| `make editor` | Rebuild offline CodeMirror 6 bundle from `Web/editor/` into `Sources/Forcas/Resources/Editor/` |
| `make check-editor` | Verify checked-in editor bundle matches `Web/editor/` in a temp dir |
| `make tokens` | Regenerate Swift and web colors/icons from `design/elyx/` via `design/tools/tokens.mjs` (requires npm + `elyx`) |
| `make check-tokens` | Verify generated Swift and web tokens/glyphs match `design/elyx/` in a temp dir |
| `cd Web && npm run lint` | Run Biome formatting and lint checks across `Web/` and `design/tools/` |
| `cd Web && npm run types` | Run strict TypeScript checks across `Web/canvas`, `Web/editor`, and `Web/shared` |
| `cd Web && npm run deadcode` | Run `knip` dead-code and unused-export audit across the `Web/` workspace |
| `make audit-chat ORCA_REPO=../orca-repo` | Compare chat unions, RPC calls, and renderer registry against upstream Orca |
| `make render` | Render offscreen light and dark verification PNGs under `/tmp/forcas-v2-verify/` |
| `make probe` | Opt-in read-only local Orca Unix socket discovery check |
| `make probe-isolated` | Disposable loopback-only `orca serve` probe for PTYs, encrypted port forwards, worktrees, and file edits |
| `make probe-paired` | Opt-in read-only catalog, history, and reconnect probe on existing paired hosts |
| `make app` | Build release `dist/Forcas.app`, generate `AppIcon.icns`, stamp `Info.plist`, and run `codesign --verify --deep --strict` (`CODESIGN_IDENTITY` overrides ad-hoc signing) |
| `make dmg` | Package `dist/Forcas.app` into a disk image under `dist/` |
| `make release VERSION=0.1.0` | Verify the checkout, build the DMG and publish it with `SHA256SUMS.txt` to GitHub Releases |
| `make hooks` | Install staged-only `.githooks/pre-commit` (Swift format + arch, Biome, `shellcheck`) into local git config |
| `Scripts/check-architecture.sh` | Run import-boundary, concurrency-bypass, `Info.plist`, `AGENTS.md`, sensitive-file, and canvas-artifact checks standalone |

### Publishing a macOS release

- On a Mac with full Xcode, Node 22 and authenticated `gh`, push the intended commit and run `make release VERSION=0.1.0` from a clean checkout. Use `DRY_RUN=1` for a local build and verification without publishing. The default version comes from `VERSION`. A matching `TAG=v0.1.0` can also supply the version. `TARGET=<branch-or-commit>` must resolve to HEAD. Existing remote tags must point there too.
- Use `DRAFT=1` or `PRERELEASE=1` as needed. Repeating a release replaces the matching DMG, checksums, notes and release flags. The app and DMG use `FORCAS_BUILD_NUMBER` and `SIGN_IDENTITY` (alias for `CODESIGN_IDENTITY`). Without an identity the app is signed ad hoc.
- For cloud builds, push a tag on a commit containing `.github/workflows/release.yml` (e.g. `git push origin HEAD:refs/tags/v0.1.1`). The macOS 26 runner skips a tag push if the matching DMG exists. Once the workflow is on the default branch, use **Actions → Release → Run workflow** or `gh workflow run release.yml -f tag=v0.1.1 -f prerelease=false -f draft=false` to force a rebuild. Dispatch uses the existing tag or creates it from the selected ref.
- No Apple secrets are required. For Developer ID, set all three repository secrets `APPLE_CERTIFICATE_P12_BASE64`, `APPLE_CERTIFICATE_PASSWORD` and `APPLE_SIGNING_IDENTITY` (Developer ID Application). To notarize and staple the DMG before hashing, also set `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_SPECIFIC_PASSWORD`. The workflow imports the signing identity and optional notary credentials into a temporary runner keychain and removes it after the job. This is separate from app credential storage.

### Testing Notes

- Offscreen rendering tests (`make render`) use hidden hosting windows. The PDF preview fixture reads PDFKit's native page thumbnail at the measured page position because a hidden window does not present the tiled PDF layer (the live viewer uses PDFKit directly).
- Hardware display/notch geometry changes, global hotkeys (`⌥Space`), and live desktop focus transitions require interactive verification on macOS hardware.

## Documentation & Specification Index

- [Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md](Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md) — Mapping of Orca journal items, native chat blocks, Bot cards, prompts, and worker controls.
- [design/elyx/AGENTS.md](design/elyx/AGENTS.md) — Elyx design system measurements, glass materials, status indicators, and visual acceptance rules.
- [design/Agent.md](design/Agent.md) — How to add, reuse, remove and check parts of the Elyx project.
- [docs/middle-pane-design-and-impl-spec.md](docs/middle-pane-design-and-impl-spec.md) — Header, transcript, composer, terminal, code editor, preview window, and shared protocol contracts.
- [docs/notch-and-edge-dock-spec.md](docs/notch-and-edge-dock-spec.md) — Camera notch, menu bar, and four-edge docking, monitor slots (Workers / Usage), drag gestures, and compact floating panel.
- [docs/right-drawer-design-and-impl-spec.md](docs/right-drawer-design-and-impl-spec.md) — Right drawer file tree, Finder actions, remote file upload/download transfers, Bot directory, and Bot Items.
