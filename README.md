<div align="center">

<img src="docs/assets/forcas-icon.png" width="112" height="112" alt="Forcas App Icon" />

# Forcas

**Use Orca with more focus.**

English · [简体中文](README.zh-CN.md)

<br />

<img src="docs/assets/hero-companion.png" width="840" alt="Forcas companion window showing Bots, live streaming chat, activity strip, worker reports, and account usage" />

</div>

Forcas is **not** a fork or distribution of Orca. It is a lightweight, native macOS client built 100% on the **Orca Server RPC API** — deliberately stripped of heavy configuration and workspace clutter so your attention stays on your Agents, Bots, and running services.

---

## Download (`.dmg`)

[Download the latest DMG](https://github.com/ZinkLu/forcas/releases/latest) for Apple silicon (macOS 14 or later). Open it and drag **Forcas** to **Applications**.

**First launch** — If macOS blocks the ad-hoc build, verify the DMG against `SHA256SUMS.txt`. If you trust the download, run `xattr -cr /Applications/Forcas.app` in Terminal and reopen Forcas.

## Why Forcas

Built around four everyday pain points of heavy Orca use across local and remote dev machines:

### 1. Agents & Sessions First, Not Worktree Noise

When you work on the same repository across multiple remote machines, worktree lists grow long fast and bury the Agents you actually want to reach.

In Forcas, worktrees step down from first-class clutter to lightweight grouping rails for Agents and terminals. Empty worktrees collapse automatically, leaving active sessions across Local and paired hosts one click away — with in-place answers for permissions and `Needs You` questions.

<div align="center">
<img src="docs/assets/projects-agents.png" width="820" alt="Projects mode grouping local and remote worktrees lightly while keeping Agent sessions and in-place decisions front and center" />
</div>

### 2. Collapsible Sidebar & Floating Notch / Menu Bar Panel

Keeping an eye on Bots and Workers should not take over half your screen. Resize the left sidebar freely, or collapse it (via toggle, `⌃⌘S`, or dragging it narrow) into a 36-point icon rail with hover popovers that float cleanly over your conversation.

When you want even less on screen, fold the entire window into your MacBook's physical camera notch, the menu bar, or any screen edge (`⌥Space` / `⌘M`). Click it anytime to unfold a compact floating panel and reply without breaking your current reading or coding flow; scroll directly on the notch to switch between running Workers and account Usage rings.

<div align="center">
<img src="docs/assets/minimal-rail.png" width="760" alt="Collapsed 36-point icon rail in light appearance with floating project popover and inline launch panel" />
</div>

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/notch-dock.png" alt="Floating panel unfolding from the MacBook camera notch in dark appearance" /><br />
      <sub><b>Camera Notch Dock (Dark)</b> — folds into the hardware notch; one click opens a compact panel with <code>Expand</code></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/menubar-dock.png" alt="Menu bar pill with Bot avatars and worker count dropping a floating panel in light appearance" /><br />
      <sub><b>Menu Bar Dock (Light)</b> — borrows menu bar material; shows live Bot status and running Worker count</sub>
    </td>
  </tr>
</table>

### 3. Unified Port Forward

No more finding a host, opening a worktree, and hunting through nested menus just to inspect a remote dev server.

Forcas puts all active loopback forwards into one header popover. Spin up a new forward for any local, paired Orca, or `~/.ssh/config` host inline — and open in your browser, copy the endpoint, or close Forcas-managed tunnels in one click.

<div align="center">
<img src="docs/assets/port-forward.png" width="820" alt="Unified Port Forward popover in the header showing active tunnels and inline host/port creation" />
</div>

### 4. Standalone ("Floating") Terminals

Sometimes you just want to check `nvidia-smi`, tail a log, or run a quick command on a remote server — without tying a terminal to any Bot or Project.

Switch to **Term** (`⌘T`) to open a native Ghostty-powered (`libghostty-vt`) terminal directly against this Mac, any paired Orca server, or any alias in `~/.ssh/config` (including `Include` files). No need to switch out to another terminal app.

<div align="center">
<img src="docs/assets/standalone-terminal.png" width="820" alt="Standalone Ghostty-powered terminal connected directly to a remote host without a Bot or Project" />
</div>

---

## Everyday Details & Shortcuts

- **Quick Jump (`⌘K`)** — search across Bots, projects, worktrees, sessions, SSH hosts, and active ports from anywhere.
- **Merged Usage & Subscriptions** — deduplicates accounts across Local and paired hosts, tucked into the sidebar footer and optional notch rings.
- **Right Drawer & Offline Editor** — inspect local or remote files with an offline CodeMirror 6 editor, native PDF/image/video previews, drag-and-drop remote transfers, and Bot Items.
- **Local & Paired Connections** — discovers local Orca automatically over its Unix socket; paired server credentials are stored in owner-only (`0600`) `~/Library/Application Support/Forcas/credentials.json`.

| Shortcut | Action |
| --- | --- |
| `⌥Space` | Fold Forcas into the notch or bring the window back |
| `⌘M` / `⌘O` | Minimize to the notch / Expand back to the full window |
| `⌘K` | Quick Jump across Bots, projects, sessions, hosts, and ports |
| `⌃⌘S` | Toggle between the full sidebar and the 36-point icon rail |
| `⌘T` | Open a standalone terminal host picker |
| `⌘S` | Save the open text file in the editor |
| `⌘W` | Step-close the current popover, file, worker view, or tab (then hide) |
| `⌘,` / `⌘Q` | Open Settings / Quit Forcas (leaves Orca running) |

---

## Requirements

- **macOS 14 (Sonoma) or later**
- A running **Orca Desktop** or **`orca serve`** instance (local Unix socket discovery works out of the box; remote servers can be paired in Settings `⌘,`)
- **To build from source**: a full **Xcode** installation with **Swift 6** (SwiftPM downloads the pinned `libghostty-vt` 1.1.0 binary on first build; the chat canvas, editor bundle, and icon assets ship in the repository)

## Build from Source

Build and launch the standalone macOS app bundle:

```sh
make app
open dist/Forcas.app
```

- `make app` signs `dist/Forcas.app` ad hoc by default and verifies the bundle. Set `CODESIGN_IDENTITY` to sign with your local certificate, or `FORCAS_BUILD_NUMBER` to override the build number (release version comes from [VERSION](VERSION)).
- Run `make dmg` to package a distributable disk image under `dist/`.
- Contributors developing locally can run `make dev` for Vite HMR on `Web/canvas/`, automatic rebuilds for `Web/editor/`, and incremental Swift hot-restart. Verify offline web bundles and Elyx design tokens with `make check-canvas`, `make check-editor`, and `make check-tokens` (plus Biome / TypeScript / Knip under `Web/`).

## Architecture at a Glance

Forcas combines a thin native **SwiftUI / AppKit** macOS shell and system glass controls with a lightweight transparent **WebView** chat canvas, a pinned native **`libghostty-vt`** terminal renderer, and a pure-Swift client speaking **100% Orca Server RPC** over local Unix sockets and E2EE WebSockets.

For module boundaries, engineering guidelines, verification commands, and design specifications, see **[AGENTS.md](AGENTS.md)**.

## License & Acknowledgments

Forcas is released under the **[MIT License](LICENSE)**. Bundled component licenses and attributions are listed in **[Resources/ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt)**.

Built with gratitude on top of:
- **[Orca](Resources/ThirdPartyNotices.txt)** (MIT) — the server runtime, RPC protocol, and Bot ecosystem Forcas connects to.
- **[Ghostty (`libghostty-vt`)](https://lib.ghostty.org/vt/installing.html)** (MIT) — the native VT emulation engine powering Forcas terminals.
- **[CodeMirror 6](https://codemirror.net/)**, **[Lucide](https://lucide.dev/)**, **[Material Icon Theme](https://github.com/material-extensions/vscode-material-icon-theme)**, **[Simple Icons](https://simpleicons.org/)**, and the **[Agent Client Protocol Registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json)**.
