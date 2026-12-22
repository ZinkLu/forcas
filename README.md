# Forcas

Forcas is a native macOS 14+ companion for Orca Desktop and `orca serve`. The companion opens chats, project worktrees and live terminals. Fold it into the camera housing or a floating indicator to follow the latest Bot and Agent, pending requests and pinned usage.

## Build

Use a full Xcode installation with Swift 6 and `swift format`. The scripts set `DEVELOPER_DIR` when necessary. SwiftPM downloads the pinned [libghostty-vt](https://lib.ghostty.org/vt/installing.html) 1.1.0 binary on the first build. The editor bundle and icon fallbacks ship in the repository.

```sh
make app
open dist/Forcas.app
```

`make app` signs the standalone app ad hoc by default and verifies its bundle. Set `CODESIGN_IDENTITY` for a local signing identity. The root [VERSION](VERSION) file supplies the release version. `FORCAS_BUILD_NUMBER` overrides the numeric build number. `make dmg` packages a disk image under `dist/`.

## Controls

| Shortcut | Action |
| --- | --- |
| ⌥Space | Fold the companion into its indicator or bring it back |
| ⌘M | Fold to the indicator |
| ⌘K | Search bots, worktrees, sessions, hosts and active ports |
| ⌃⌘S | Switch between the sidebar and the 56-point icon rail |
| ⌘T | Choose a terminal host |
| ⌘S | Save the open text file if the disk version still matches |
| ⌘W | Dismiss a popover, close the open file or hide the companion |
| ⌘, | Open Settings for pairing, local connections and launch at login |
| ⌘Q | Quit Forcas and leave Orca running |

- **Bots** supports drag-to-reorder. The plus button creates a chat on the bot’s runtime. The composer uses the capabilities reported by that session. Use `@`, `$` or `/` for file references, skills or commands.
- **Projects** groups sessions by worktree. Use the project plus button for a terminal, agent session or worktree. Pin a worktree or host to keep it visible after its final tab closes. Other empty groups remain until the next sidebar action.
- **Term** lists hosts with open terminals and pinned hosts. Selecting a live PTY requests keyboard and resize control. Input changes the shared session. Closing the terminal ends that PTY.
- **Indicator** uses breathing amber for work, solid amber for requests and a neutral mark for unread completions. Select either wing to open that session, or select the count to jump to pending work.
- **Subscriptions** combines supported account usage from connected servers. Pin quotas and enable Show in Pill to rotate them through a single slot.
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
| `make editor` | Rebuild the checked-in editor and license bundle with npm in a temporary directory |
| `make probe` | Opt-in read-only check of a running local Orca runtime |
| `make probe-isolated` | Local and paired PTYs, encrypted port forwarding, Git worktrees and file edits on a disposable loopback-only `orca serve` instance |
| `make probe-paired` | Opt-in read-only catalog, history and reconnection checks on existing paired hosts |

The [Orca chat protocol manifest](Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md) maps journal bodies, blocks, cards, prompts and controls to the independent `ForcasChatUI` library. `OrcaProtocol` holds typed wire models and transports. `ForcasCore` owns runtime state, files, terminal sessions and routing. The `Forcas` executable supplies the macOS panel, event handling and SwiftUI shell.

Offscreen tests use hidden hosting windows. The PDF preview fixture uses PDFKit’s native page thumbnail at the measured page position because a hidden window does not present the tiled PDF layer. The viewer itself uses PDFKit. Hardware display changes, global hotkeys and live desktop focus require interactive verification.

## License

[MIT](LICENSE) · [Third-party notices](Resources/ThirdPartyNotices.txt)
