# Forcas v2 — Elyx Design System & Prototype

This Elyx project defines the visual language, component library, interactive states, motion specifications, and screen flows for **Forcas v2**: a native macOS lightweight Agent & Live Terminal companion window connected to local and remote Orca runtimes.

## Visual Language — Restrained macOS 26 Liquid Glass

- **Strict 4px Grid, Concentric Liquid Glass & Apple HIG Integer Typography**:
  - Outer translucent shell (`24px` continuous squircle, `0.5px` luminous specular inner rim) cradling a frosted inset sheet (`16px` concentric radius = `24 - 8` inset), full-pill (`999px`) controls, and `filter: {type: .background-blur, radius: 22px, saturation: 1.15}` overlays.
  - Strict 4px spacing/sizing grid everywhere (`864×632` standard / `720×632` minimal / `1080×632` with `208px` file drawer, `240px` sidebar, `56px` icon rail, `44px` sheet header horizontally level with sidebar traffic lights & `+` pill at `y = 30px`, `32px` Level-1 rows, `28px` Level-2 rows & header pills, `4/8/12/16/20/24/32` spacing/radii).
  - Integer Apple HIG typography scale (`10/11/12/13/14/16`, zero fractional sizes). In SwiftUI, use native `.system(...)` (SF Pro) and `.monospaced` (SF Mono).
  - **100% English Static UI Chrome**: Every static button, tab, header label, popover title, status/action word, and placeholder MUST be concise English (only dynamic user data such as chat titles/messages may be non-English).
- **Restraint & Zero Filler Copy**: Every component, icon, motion, and divider stays deliberately understated. All borders and dividers (`border.hairline` 4–4.5%, `border.subtle` 5.5–6.5%), including colored worktree optical rails (`wt-rail-1/2/3` desaturated at 52% alpha; inline hairlines `wt-rail-*-line` at 20% alpha), read grayish, pale, and translucent so they never distract eyes from prose or code. **Never add "helpful-looking" explanatory filler text inside the UI** (no "已清空", "最后一个标签已关闭", or onboarding/hint paragraphs) — show only the quiet structure and direct controls.
- **Zero Hand-Drawn SVGs**: All icons MUST come from authentic external sources — official ACP Registry SVGs (`https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json`) for Agents, Simple Icons for CLI brand marks (`swift`, `docker`, `vite`, etc.), and Lucide / SF Symbols for UI chrome — never hand-coded bespoke paths.
- **Single-Hue Status System (Amber Only), Scheme A Unread & Zero Terminal Dots**:
  - **Terminals**: Never carry colored status dots — title shows the running command (e.g. `swift test`, `htop · gpu check`) or current working directory when idle (e.g. `~/scratch`). Leading icon dynamically maps well-known foreground commands to restrained monochrome SVGs tinted `ink.agent-icon` (iTerm2 style: `swift`/`xcodebuild` → Swift, `docker`/`kubectl` → Docker, `vite`/`node`/`pnpm` → Vite/Node, `htop`/`nvidia-smi` → Activity, `tail`/`less` → File, `git`/`gh` → Branch), falling back cleanly to `>_` on idle shell or unrecognized commands.
  - **Agents / Bots**: Strictly ONE live semantic hue — **Warm Amber (`accent.needs-you`)**: **Breathing Amber dot (soft pulsing halo)** = working / streaming; **Steady Solid Amber dot (stops breathing)** = needs you (approval / question).
  - **Unread / Settled (Scheme A)**: Lifted `Medium` `ink.primary` title + a quiet `4.5px` neutral monochrome ink dot (`ink.secondary`) aligned on the right rail (`x = 199px`), disappearing on open — never green or blue.
- **Avatars & Official ACP Registry Agent Icons**:
  - **Bot & Project Avatars**: Read directly from Orca's native Bot and Project/Repo avatar metadata (custom images / icons / org avatars; monochrome glyph fallback only when unset).
  - **Agent Icons**: Source directly from the official monochrome SVGs in the ACP Registry (`https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json`), tinted with the crisp cool-slate `ink.agent-icon` token (`#585F6E` Light / `#B9C0CE` Dark) so silhouettes remain sharp and restrained without turning into muddy grey blobs.

## Motion, Streaming & Collapsible Components (`screens/motion-streaming-kit.elyx`)

- **Streaming Text — "Liquid Ink Reveal" (墨迹柔焦显影)**: Avoids harsh blinking cursors or flashy shimmers. Incoming token spans settle with subtle optical focus (`opacity: 0 → 1`, `blur(1.8px) → 0`, `translateY(1.5px) → 0` over `180ms cubic-bezier(0.22, 1, 0.36, 1)`) led by a quiet `2px × 13px` breathing capillary ink bead that dissolves cleanly on completion.
- **Collapsible Thinking & Execution Summary**:
  - **Thinking**: During reasoning, shows a whisper-quiet hairline strip with a slow breathing halo dot (zero frantic spinning gears) and a 2-line rolling translucent preview; settles into a single collapsed row (`已思考 3.4s · 3 个推理步骤 ▸`) expandable via spring (`220ms`).
  - **Execution Summary**: Rolls up read/edit/test steps into one quiet collapsed row (`执行总结 · 读 4 · 改 2 · 测试全部通过 ▸`) with `0.5px` hairline internal dividers when expanded.
- **Restrained Interaction Zone**: Composer focus uses a subtle `0.75px` border + specular top rim (`inner-shadow`) rather than thick bright rings; Send ↔ Stop morphs cleanly (`scale 0.94 ↔ 1`, `180ms`) with a quiet concentric ring during generation; interactive options slide with a translucent glass lens and settle into a single-line receipt.

## Product Architecture

- **Form A — Minimal Indicator (macOS Notch Dynamic Island & Floating Pill)**:
  - Default core stays ultra-clean: **Latest updated Bot status** (left) + **Latest updated Agent status, not terminal** (right) + **single priority count badge** (solid Amber `Needs you` count takes precedence over calm Green `✓ Done` count; collapses to quiet icons when idle).
  - **Optional Single-Slot Rolling Pinned Subscriptions on Pill / Notch**: Users can optionally pin multiple subscriptions to the floating indicator (`notchIslandPinnedQuota` / `ambientPillPinnedQuota`). Instead of sprawling horizontally, it occupies **one fixed slot**: a circular progress arc (`17–18px`) with the **Provider icon centered inside the ring** (Claude / Codex / Antigravity — never cryptic `C`/`X` initials) + mono percentage (`84%` / `68%`) right beside it, gently rolling vertically every ~3.8s across pinned items (hover pauses & previews, click opens the full multi-server popover).
- **Form B — Dual-Density Companion Window**:
  1. **Standard Companion (`864 × 632`, expands to `1080 × 632` with `208px` Right File Tree)**:
     - **Left Frosted Sidebar (`240px`)**: macOS traffic lights + sidebar collapse button + pinned top-right container creation pill (`+ Bot` / `+ Project` / `+ Host`) centered at `y = 30px` level with the right sheet header, followed by a 3-segment switcher (`Bots` / `Projects` / `Term`), all 100% isomorphic 2-level hierarchies sharing exact `24×24` avatar (`x = 32px` rail) and `20×20` right-rail (`x = 210px`) axes.
     - **`Bots` (Primary)**: Flat drag-to-reorder Bot list (no `Pinned` section) + single-level sub-chats.
     - **`Projects`**: Level 1 `Project` (`⎇ N` + `+`) → Level 2 direct Agent (real detected icon: `Claude`, `Codex`, etc.) & Terminal (`>_` / iTerm2 command SVG) tasks, with Worktrees decoupled onto `1px` dusty translucent left rails capped by a single `20px` line (`branch ─── host`). Hovering a worktree divider reveals inline `📌` + `+`; clicking Project `+` opens `projectNewTaskSheet` (Terminal default + side-by-side Existing Worktree & Create Worktree).
     - **`Term`**: Host-grouped 2-level list showing ONLY pinned hosts + hosts with open terminals (zero explanatory labels); `+ Host` opens fuzzy-searchable `sshHostPickerPopover` across 50+ SSH config hosts.
     - **Group Pinning & Deferred Empty-Group Reclamation (applies to BOTH Worktrees in `Projects` AND Hosts in `Term`)**: Closing the last tab in an unpinned group quietly retains the group header/cap until the user performs any other action on the left sidebar (zero `"Empty"` filler boxes); pinned groups stay permanently at top and never auto-reclaim.
  2. **Ultra-Minimal "清凉" Mode (`720 × 632` — `screens/companion-minimal.elyx`)**:
     - Collapses the left sidebar down to a **`56px` Level-1 Icon Rail** + pure floating center sheet (`656px`).
     - The rail shows ONLY Level-1 icons (`Bots` = Bot icons, `Projects` = Project icons, `Term` = Host icons) with tiny corner status pips and zero text.
     - **100% Pop-up Navigation**: Hovering any Level-1 icon floats a frosted Liquid Glass Level-1 Pop-up (`blur-radius: 28px`, no layout shift) with its chats / worktree-grouped tasks / open terminals; hovering a worktree `+` or item cascades a compact Level-2 action Pop-up right beside it.
- **Global Multi-Server Subscriptions & Quota Center (`blocks/subscriptions-popover.elyx`, `screens/companion-subscriptions.elyx`)**:
  - Anchored to a quiet global `[◔ 84%]` pill next to `ports` in EVERY sheet header (`Bots`, `Projects`, `Term`, both Standard & Minimal modes).
  - **Aggregated Across ALL Registered Orca Servers**: Unifies every model/agent subscription across local Mac and ALL paired remote Orca servers (`本机`, `rzbox`, `gpu-01`, `jump`) in one place — deduplicating shared credentials with compact node tags while also displaying remote-only node subscriptions without switching servers. Every entry has a 1-click `📌` pin toggle + global floating-pill visibility switch.
- **Right Floating Inset Sheet Capabilities**:
  - **Unified Single-Tier Header (`44px`)** across ALL tabs — zero horizontal tab bars.
  - **Complete Standalone Orca Native Chat UI Component Library (`ForcasChatUI`)** (`screens/chat-protocol-kit.elyx`) + **Pure Interactive Terminals** (`blocks/terminal-follow.elyx`).
  - **Collapsible Right File-List Drawer & Center Preview (`screens/companion-files.elyx`)**: On-demand `[◨]` drawer in `Projects` & `Term` (`864px → 1080px`), pure file tree showing Git `A`/`M` status only (no Git panel); center text editor ALWAYS displays the clean **latest file state** via `WKWebView + CodeMirror 6` (or Monaco) — zero diff backgrounds or header status badges, at most a quiet `2px` line-number gutter bar; rich media routes to native macOS viewers (`PDFKit`/`AVKit`/`QLPreviewView`), including remote SSH `list_dir` + local LRU cache.
  - **Minimal `Ports` Popover**: Zero explanatory labels or auto-discovery bloat — only active `:local ← target` rows (Open / Copy / Close) + 1-line inline add forward.

## Structure

- `tokens/` — Design tokens (`colors.elyx`, `colors-dark.elyx`, `lengths.elyx`, `numbers.elyx`, `fonts.elyx`).
- `resources/assets/` — Restrained monochrome `16×16` SVG icons tinted via `asset { fill: ... }`.
- `controls/` — Reusable primitives (`traffic-lights`, `status-dot`, `icon-button`, `badge`, `action-button`, `sidebar-row`, `sidebar-subrow`).
- `blocks/` — Composite regions (`ambient-pill`, `sidebar`, `icon-rail`, `sheet-header`, `composer`, `message-cards`, `command-palette`, `ports-popover`, `subscriptions-popover`, `terminal-follow`, `new-task-panel`, `file-drawer`).
- `screens/` — One focused screen group per file (`ambient-pills`, `companion-main`, `companion-projects`, `companion-new-task`, `companion-minimal`, `companion-subscriptions`, `companion-files`, `companion-terminal`, `companion-needs-you`, `companion-drag-pin`, `companion-command-k`, `chat-protocol-kit`, `motion-streaming-kit`).
- `flows/` — Connected full overview (`overview.elyx`) with Light & Dark previews.
