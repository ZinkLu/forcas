# Forcas

Forcas is a native macOS 14+ companion for Orca Desktop and `orca serve`. The companion opens chats, project worktrees and live terminals. Fold it into the notch, on the camera housing or on any edge of a display, to follow Bots, pending requests, running Workers and usage.

## Build

Use a full Xcode installation with Swift 6 and `swift format`. The scripts set `DEVELOPER_DIR` when necessary. SwiftPM downloads the pinned [libghostty-vt](https://lib.ghostty.org/vt/installing.html) 1.1.0 binary on the first build. The editor bundle, the chat page and icon fallbacks ship in the repository.

```sh
make app
open dist/Forcas.app
```

`make app` signs the standalone app ad hoc by default and verifies its bundle. Set `CODESIGN_IDENTITY` for a local signing identity. The root [VERSION](VERSION) file supplies the release version. `FORCAS_BUILD_NUMBER` overrides the numeric build number. `make dmg` packages a disk image under `dist/`.

## Controls

| Shortcut | Action |
| --- | --- |
| ⌥Space | Fold the companion into the notch or bring it back. The small panel grows into the window |
| ⌘M | Fold to the notch |
| ⌘O | Expand the notch or the small panel to the window |
| ⌘K | Search bots, worktrees, sessions, hosts and active ports |
| ⌃⌘S | Switch between the sidebar and the 36-point icon rail |
| ⌘T | Choose a terminal host |
| ⌘S | Save the open text file if the disk version still matches |
| ⌘W | Close one thing per press: a menu or panel, the file, the Worker view, then the chat or terminal. With none left, hide the companion. The small panel folds |
| ⌘, | Open Settings for pairing, local connections and launch at login |
| ⌘Q | Quit Forcas and leave Orca running |

- **Window** has the three macOS buttons. Red hides it and yellow folds it to the notch. Green centers it at 1120 × 760 points and brings it back. It never opens a full screen Space.
- **Bots** open their Main Chat with a click. A second click folds the Bot’s other chats. The plus button starts a chat with the Bot, or another Agent or a terminal in the Bot’s folder. The composer uses the capabilities reported by that session. Use `@`, `$` or `/` for file references, skills or commands.
- **Projects** groups sessions by worktree. The plus button of a project or worktree opens one panel for terminals and Agents. An Agent opens as a chat or in a terminal, with a model and an effort. A project can start it in a new worktree on any host that has the project. Empty groups remain until the next sidebar action.
- **New** at the top of the sidebar adds a folder, clones a repository or creates a Bot on this Mac or on any paired host.
- **Dragging** a row arranges Bots, projects, worktrees and hosts. The order is saved on this Mac.
- **Term** lists hosts with open terminals. Selecting a live PTY requests keyboard and resize control. Input changes the shared session. Closing the terminal ends that PTY. A terminal has the colors of its host’s theme for the same appearance, or built-in ones.
- **Notch** sits on the camera housing, anywhere in the menu bar, or on the left, right or bottom edge. Drag it along an edge or to another one, or use View > Notch Position. Pulled further out, it opens the window. It shows up to three avatars and never a name. Breathing amber means work, solid amber a request. Chats in projects appear only while they need you. Scroll on it to turn between running Workers and usage.
- **Small panel** unfolds from the notch with a click and folds with a click outside, ⌘W or Escape. It has the rail, the chat and one line to answer. A terminal in it is view only until you click into it, and folding the panel releases it. Expand opens the window on the same chat with the same draft.
- **Subscriptions** lists every account once with all hosts it is signed in on. Drag the cards to arrange them. The eye chooses what the sidebar shows. Show in Notch adds a ring for up to four accounts to the notch. An account further down that is at 80% or more takes the fourth place, unless the one there is fuller.
- **Undo** stays for six seconds after a chat is closed and brings it back with its draft.
- **Ports** lists active forwards. Forcas binds its tunnels to IPv4 loopback. Close these forwards in Forcas and manage existing Orca listeners in Orca.
- **Files** opens a tree alongside Projects or Term. Text uses an offline CodeMirror 6 editor with line markers. Images, documents and media use native macOS viewers. A conflicting external change prevents an overwrite.

## Connections

Local discovery uses Orca’s Unix socket. A live terminal upgrades the local connection to an encrypted WebSocket. A pairing entered through Settings is stored in `~/Library/Application Support/Forcas/credentials.json`, which only your macOS account can read. An Orca-managed SSH host needs an existing Orca workspace or a matching local OpenSSH alias. Forcas verifies the alias, hostname, user and port before using that fallback. Direct SSH sessions use OpenSSH and local aliases from `~/.ssh/config`, including `Include` files. File access for direct SSH sessions requires noninteractive authentication and Python 3 on the host.

## Development

| Command | Checks or output |
| --- | --- |
| `make format` | Format Swift sources and tests |
| `make check` | Strict lint, warnings-as-errors build and all four test targets |
| `make render` | Offscreen light and dark PNGs under `/tmp/forcas-v2-verify/` |
| `make audit-chat ORCA_REPO=../orca-repo` | Read-only comparison of the renderer registry with Orca’s native chat types |
| `make canvas` | Rebuild the checked-in chat page and its license list with npm in a temporary directory |
| `make check-canvas` | Compare the chat page with its sources and run its browser tests |
| `make editor` | Rebuild the checked-in editor and license bundle with npm in a temporary directory |
| `make tokens` | Generate the colors and icons of Swift and of the web page from `design/elyx` |
| `make probe` | Opt-in read-only check of a running local Orca runtime |
| `make probe-isolated` | Local and paired PTYs, encrypted port forwarding, Git worktrees and file edits on a disposable loopback-only `orca serve` instance |
| `make probe-paired` | Opt-in read-only catalog, history and reconnection checks on existing paired hosts |

The [Orca chat protocol manifest](Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md) maps journal bodies, blocks, cards, prompts and controls to the independent `ForcasChatUI` library. `OrcaProtocol` holds typed wire models and transports. `ForcasCore` owns runtime state, files, terminal sessions and routing. The `Forcas` executable supplies the macOS panel, event handling and SwiftUI shell.

Offscreen tests use hidden hosting windows. The PDF preview fixture uses PDFKit’s native page thumbnail at the measured page position because a hidden window does not present the tiled PDF layer. The viewer itself uses PDFKit. Hardware display changes, global hotkeys and live desktop focus require interactive verification.

## License

[MIT](LICENSE) · [Third-party notices](Resources/ThirdPartyNotices.txt)
