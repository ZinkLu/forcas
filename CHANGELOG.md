# Changelog

All notable changes to Forcas are documented in this file.

## Unreleased

- Rebuilt the companion with a compact icon rail, draggable magnetic indicator, quick jump and a single rolling subscription slot.
- Added the independent ForcasChatUI library, a native chat protocol manifest and an audit against the Orca sources.
- Added interactive Ghostty VT terminals, SSH host discovery, loopback port forwards and multi-server account usage.
- Added a file drawer with a bundled CodeMirror editor, conditional saves, remote caching and native previews.
- Added strict builds for all four targets and offscreen light and dark rendering tests.
- Gave every Bot one row that opens its Main Chat and folds its other chats. Workers no longer hang below a Bot, and one that waits no longer marks its Bot in the sidebar or the notch.
- Added dragging for Bots, projects, worktrees and terminal hosts. Pins are gone, and what was pinned starts at the top.
- Moved Usage to the bottom of the sidebar and of the 36-point rail, with a tooltip for every account. Subscriptions lists each account once across all hosts.
- Added one panel that starts terminals and Agents, with a mode, a model and an effort, also in a new worktree on any host of the project. Projects, clones and Bots can be created on paired hosts.
- Added the green window button. It centers the window at 1120 × 760 points and brings it back.
- Gave terminals the colors of their host’s theme or of Builtin Tango Light in light mode.
- Added Undo for closed chats. ⌘W closes one thing per press and hides the window last.
- Generated the colors and icons of the app from the Elyx design with `make tokens`.
- Rebuilt the notch. It sits on the camera housing, anywhere in the menu bar, or on the left, right or bottom edge, and can be dragged between them. It shows up to three avatars without names and one slot that a scroll turns between running Workers and up to four usage rings.
- Rebuilt the small panel. It unfolds from the notch's own edge with a 36-point rail, the chat and one line to answer. Terminals in it are view only until a click.
- Drew the messages of the main window in a transparent web view with a bundled React page. The composer, the header and the panels stay native, and `defaults write ai.forcas.app chatCanvas -bool NO` brings the native list back.
- Let every side and corner of the window change its size, and kept the notch above the menu bar so that a click opens it.
- Drew the pictures that a page or a message names by path, and opened links to files in the file drawer.
- Moved the saved pairing from the macOS Keychain to an owner-only `credentials.json` in Application Support, so a rebuilt app no longer asks for the login password. A pairing entered in an earlier build has to be entered once more.

## [0.1.0] - 2026-12-19

### Added
- Standard macOS SwiftUI workspace, Dock and native menu bar, a status item and a toolbar action to fold the same workspace to the island. Restoring it preserves the current selection, draft, reading position and live terminal.
- Merged Bots and Projects outlines with inline source labels, independent disclosure, keyboard navigation and a single GUI or terminal surface for each Orca tab.
- Global saved port inventory with SSH and paired registration matching, separate connection and listener indicators, and visible coverage limits.
- Model and reasoning choices for structured chats, live incremental rendering, grouped tool activity, approval controls and per-session draft recovery.
- Existing Orca PTY attachment with explicit write control, a pinned static libghostty-vt core, and a SwiftUI Canvas grid.
- Pure-Swift + `CryptoKit` Orca E2EE v2 client (`X25519 + HSalsa20 + HKDF-SHA256 + XSalsa20-Poly1305`) with strictly ordered outbound frame serialization, per-call timeouts, and cancellation cleanup.
- Typed `JSONValue` codec eliminating untyped `Any` / `[String: Any]` across RPC transports and wire models.
- Local Unix domain socket discovery (`orca-runtime.json`) and one-click upgrade to live E2EE push streaming (`pairing.createOffer`).
- macOS Keychain credential storage (`Security.framework`) with automatic migration from legacy plaintext pairing files.
- Structured `OSLog` diagnostics (`AppLogger`) with a bounded in-memory ring buffer and clipboard report export in Settings & Menu Bar.
- Deadlock-free `ServeProcessManager` streaming `orca serve` logs to `~/Library/Logs/Forcas/orca-serve.log`. Client shutdown leaves the Orca runtime and its tasks running.
- Capped exponential reconnect backoff with jitter (`ReconnectBackoff`).
- Native macOS integrations: Launch at Login (`SMAppService`), `forcas://pair?code=...` URL scheme handler, hardware Notch detection, 120Hz magnetic edge/notch spring physics, Trackpad haptics, global `⌥Space` hotkey, and single-instance handoff.
- Strict protocol, store, navigation, geometry, rendering and window regressions. Separate probes exercise paired catalogs, disposable loopback Orca, OpenSSH, and a scripted offline ACP provider.
- Engineering tooling: root `VERSION`, `.swift-format`, `make format/lint/check/probe/hooks/app/dmg`, `.githooks/pre-commit`, and GitHub Actions CI.
