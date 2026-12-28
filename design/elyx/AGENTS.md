# Forcas — Elyx Design System & Flow Reference

Forcas is a native macOS companion for Bot and Agent conversations and live terminals on local and paired Orca runtimes. Start in `flows/overview.elyx`, which shows the main entries and names the flow behind each one. Every area and every tool has its own flow (see Project structure). Open individual `screens/*.elyx` files for alternate states. Inspect Dark appearance with `--context appearance=dark` rather than duplicating `*Dark` boards (the sole intentional dark mirror set is `screens/terminal-contrast.elyx`).

**Before you add, reuse, move or remove anything here, read [`design/Agent.md`](../Agent.md).** It says where new work goes, when to use a variant, how to remove a part safely, what Elyx ignores without a message, and what to check before a commit. This file holds the measurements, the list of flows and the shared parts. `docs/middle-pane-design-and-impl-spec.md`, `docs/notch-and-edge-dock-spec.md` and `docs/right-drawer-design-and-impl-spec.md` hold the full protocol and behavior.

## Layout, column resizing and materials

Use a 4 pt grid for layout. Elyx lengths written in px map to points in the app. Keep the 44 pt header aligned with the top of the navigation area. Level 1 rows are 32 pt high, Level 2 rows and header capsules are 28 pt high, and the sidebar footer is a 44 pt band carrying 28 pt floating Liquid Glass controls (`8 pt` top/bottom inset).

| Window | Frame | Sidebar or rail | Full-bleed content | Right drawer |
| --- | --- | --- | --- | --- |
| Standard | 864 × 632 | 240 (resizable 180–360) | 624 (min 360) | — |
| Centered by the green light | 1120 × 760 | 240 (resizable 180–360) | 880 | — |
| Minimal | 720 × 632 | 36 | 684 | — |
| Standard with files | 1080 × 632 | 240 | 632 | 208 (resizable 200–560) |
| Minimal with files | 936 × 632 | 36 | 692 | 208 (resizable 200–560) |

- **Column drag-resize and auto-collapse** (`CompanionColumnSizing`, `screens/companion-window.elyx#sidebarResize`, `#drawerResize`):
  - **Left sidebar**: default `240 pt`, drag-resizable across `180–360 pt`. Below `212 pt`, `ModeStrip` switches to compact spacing (`3 pt` padding, `2 pt` gap). Dragging past `≤ 136 pt` shows amber collapse anticipation on the 2 pt seam highlight and snaps to the `36 pt` minimal rail without overwriting the persisted expanded width.
  - **Right drawer**: default `208 pt`, drag-resizable across `200–560 pt`. Dragging past `≤ 156 pt` shows amber collapse anticipation and auto-closes the drawer while preserving its last valid width.
  - **Center pane**: always preserves at least `360 pt` (`centerMin`) whenever total window width permits.
- **Native macOS 26 floating Liquid Glass hierarchy**:
  - The sidebar body (`sidebarLens`) uses a restrained native `.sidebar` backdrop blur, clipped once at the window's continuous 24 pt radius (only the left corners rounded). The content beside it is one `paper` layer with zero inset, no second radius and no shadow. Use a `border.sheet-edge` hairline at the seam. The sheet is white at 94% in light appearance and opaque in dark appearance.
  - Floating toolbar and footer controls carry native macOS 26 Liquid Glass above the calm `.sidebar` backdrop: `+ Bot` (`26 pt` capsule), `ModeStrip` (`216 × 32` horizontal capsule or unified `28 × 84` vertical 3-mode rail capsule with flat active segment highlight inside—never double-sampling glass), header title/action capsules (`28 pt`), bottom-left `sidebarToggle` + `search` (`28 × 28` circular Liquid Glass buttons, `8 pt` gap), and `UsageStrip` (`28 pt` Liquid Glass capsule).
  - Full-bleed chat removes the hard hairline divider below `SheetHeader` and uses bidirectional `20 px` top and bottom soft scroll fades (`screens/motion-streaming-kit.elyx#composerScrollEdges`). Terminals keep a bottom `terminal.header-line` hairline below `SheetHeader`.
- Use `16 pt` horizontal padding for chat content (`592`, `652` and `848 pt` inner widths). Inside chat transcripts, reserve a **28 px right avatar column** (`20 px` avatar + `8 px` gap), giving Agent reading widths of `564`, `624` and `820 pt` (`332 pt` in StickyChat) so Agent rows, Activity Stacks, tethered cards and Needs You cards align cleanly with user/callback bubble bodies.
- Use `controls/glass.elyx` and compare `screens/glass-states.elyx` in both appearances across `liquid`, `frost` and `solid`. Keep `.glass` on childless backing layers, never around text or icons. Every floating popover (`panelLens`, `hoverLens`, launch/creation panels, host picker, Subscriptions) backs its text on `surface.popover` at 94% with a 0.5 pt edge and soft shadow, holding ≥ 4.5:1 contrast over both white Tango Light and `#07080B` dark terminals (`screens/terminal-contrast.elyx`).
- Increase Contrast strengthens type, selection, focus and 1 pt edges. Reduce Transparency selects solid surfaces. A non-key window drops to `frost` and keeps pending decisions readable.
- Use integer type sizes `10, 11, 12, 13, 14, 16` with SF Pro and SF Mono, plus dedicated terminal tokens `typeSize.terminal` (`13`) and `lineHeight.terminal` (`1.2308` → `16 pt` row height) without changing global `typeSize.caption` (`11`). Every text layer is an instance of a style in `controls/text.elyx`, named after `CompanionType` in the app. `f.family.ui` stops at Semibold because PingFang SC has no Bold; only `f.family.mono` may use Bold. Reserve SF Mono for code, commands, paths, file names, branches, hosts, diffs and terminal output. Use tabular figures for counts, percentages, durations and times.
- Keep static controls, titles, status words and placeholders in concise English; preserve user content in its original language.
- Use native Orca avatar metadata for Bots and projects with a monochrome fallback. Source Agent marks from the [ACP Registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json), command brands from Simple Icons, file-type icons from Material Icon Theme and controls/chat event glyphs from Lucide or SF Symbols. Never hand-draw replacement SVGs. Tint Agent and CLI glyphs with `ink.agent-icon`.
- **Intentional SVG differences (`design/elyx/resources/assets/` vs `Sources/Forcas/Resources/Assets/`)**: 8 shared filenames intentionally differ between design specs and runtime app assets: 7 Agent marks (`antigravity.svg`, `claude.svg`, `codex.svg`, `cursor.svg`, `gemini.svg`, `goose.svg`, `opencode.svg`) are normalized in `Assets/` to a `24×24` viewBox with optical centering transforms and `currentColor` for AppKit template rasterization (while Elyx keeps `16×16` `#000000` design-canvas copies), and `wrench.svg` keeps upstream Lucide license/stroke attributes in `Assets/` while Elyx holds a compact `16×16` spec copy.

## Icon, avatar and label sizes

| Element | Size in pt | Token |
| --- | --- | --- |
| Functional and inline icons | 12 × 12, centered in a 24 or 28 slot (14 × 14 in 28 × 28 footer circles) | `size.icon`, `size.slot`, `size.icon-button` |
| Bot, project and host avatars | 20 in the sidebar, 18 on the rail, 16 in the notch | `size.avatar`, `size.avatar-rail`, `size.avatar-notch` |
| Chat transcript right-side avatars | 20 × 20 inside a 28 px right avatar column (`8 px` gap) | `size.avatar` |
| Usage rings in the notch | 16 × 16 ring, 1.5 arc, 9 × 9 glyph | `dock.ring`, `dock.ring-stroke`, `dock.ring-glyph` in `blocks/notch-dock` |
| File type icons in the right drawer | 14 × 14 with a 6 gap, in a 24 row | `treeMetric` |
| Level 1 titles: Bot, project, host | 12 | `typeSize.label` |
| Level 2 titles: chat, session, terminal | 11 | `typeSize.caption` |
| Terminal PTY grid text | 13 mono / 16 row height (`~1.99:1` aspect ratio) | `typeSize.terminal`, `lineHeight.terminal` |
| Header context, title and counts | 12 with tabular figures, inside a 28 pt capsule | `typeSize.label`, `size.icon-button` |
| Counts, host labels, durations, usage, shortcuts | 10 with tabular figures, 12 to 16 high | `typeSize.micro`, `size.chip-h` |
| Worktree marker | 2 wide with round ends (≥ 3:1 contrast on sidebar) | `size.wt-rail`, `radius.rail` |

## Status indicators

Follow `controls/status-dot.elyx`. Reserve a 12 pt optical slot where a status is applicable. Needs You outranks Working, and Working outranks unread.

- **Working**: hollow 8 pt warm amber ring with a 2 pt inside stroke, breathing from full opacity and scale to 35% and 0.88× and back over 1.5 s (static under Reduce Motion).
- **Needs You**: stationary solid 6 pt warm amber dot for a pending question or approval.
- **Done and unread**: 4.5 pt neutral ink-gray dot in `ink.secondary`, medium-weight `ink.primary` title until opened.
- **Scope & `knockoutCutout`**: a Bot's mark describes only its own chats and items (Workers never change it). Every Bot or project avatar with a mark cuts a transparent hole in its bottom-right corner (`12 / 10 / 8 pt`) via `.compositingGroup()` + `.blendMode(.destinationOut)` using shared `avatar*`, `avatarRail*` and `avatarNotch*` variants in `controls/badge.elyx`.
- **Terminals and Host icons** never show status dots or unread marks. Show directory while idle and confirmed foreground command while running; synchronize header, row and rail popup.

## Window controls

- **Traffic lights** (`controls/traffic-lights.elyx`): expanded sidebar shows red (hide), yellow (minimize to notch) and green (center & toggle `864 × 632` ↔ `1120 × 760` on current screen with spring `response 0.42, damping 0.88`, never macOS full screen). The 36 pt rail stacks red and yellow only.
- **Sidebar footer & rail actions**: in the expanded sidebar, bottom-left holds `sidebarToggle` and `search` as `28 × 28` circular Liquid Glass buttons (`8 pt` gap, `64 pt` total) anchored at `left 12, bottom 8`, paired with the right-aligned `28 pt` `UsageStrip` Liquid Glass capsule (`48..max(48, width - 96)` = `144 pt` at 240 pt; `28 × 28` circular trigger at 0 shown). On the 36 pt rail, the vertical `28 pt` Usage capsule sits above `28 × 28` circular Liquid Glass `search` and `expand` buttons (`8 pt` gap, no divider rules).

## Notch and edge docking

- **No names**: the resting notch never draws a Bot name on any host or tooltip (VoiceOver only); only the Worker count renders text.
- **Hosts** (`blocks/notch-dock.elyx`, `screens/companion-notch-dock.elyx`, `flows/flow-notch-dock.elyx`):
  - **Camera housing**: pure black island in both appearances, exact housing height (`safeAreaInsets.top`), `4 pt` bezel fillets, `12 pt` lower corners, equal wings (`36, 44, 64, 96 pt`), nothing drawn behind the camera.
  - **Menu Bar notch (`menuBarNotch`)**: a **28 pt hanging frosted notch with 8 pt concave shoulders and 16 pt continuous lower corners**, anchored flush below the system Menu Bar bottom edge (`menuBarDockTop`, unstroked top seam) with behind-window HUD frost gradient (`0.46` top → `0.64` bottom). Drag along the bar to rest at any x.
  - **Clear / auto-hidden top & screen edges**: 28 pt glass notch (`8 pt` shoulders, `16 pt` inner corners, flat bezel edge). Vertical on left/right edges.
- **Bots & Slot**: up to three overlapping 16 pt avatars (`12 pt` step, latest in front, Needs You guaranteed a place, knockout cutouts). Single slot beside Bots pages between Workers (`running` across hosts, hidden at 0, capped `99+`) and Usage (up to four 16 pt rings, neutral `<80%`, amber `80–89%`, red `≥90%`); two 3 pt page dots show on hover only.
- **Unified Minimal-mode StickyChat (`stickyPanel`, `420 × 400`)**:
  - Clicking **any** host (physical camera housing `#stickyFromHousing`, Menu Bar `#stickyFromMenuBar`, or screen edge `#stickyFromRightEdge` / `#stickyFromBottomEdge`) unfolds the **100% identical system-appearance Minimal-mode panel** directly below the host edge with `8 pt` concave shoulders—**no black camera band**, following Light/Dark appearance identically across every host.
  - Directly composes Main Window Minimal Mode: `MinimalSidebar(isSticky: true)` (`iconRailSticky`—hides traffic lights, Usage, Search and Expand while keeping the floating vertical 3-mode Liquid Glass capsule, Bot avatars and `+`), `SheetHeader(isSticky: true)` (Liquid Glass title switcher capsule with `v` chevron + `28 pt` Liquid Glass `Expand` capsule `⌘O`), compact unified ChatUI (`12 px` padding + `28 px` right avatar gutter = `332 px` agent column), and full `ChatComposer` (attach, permission chip, Harness switcher, context ring, send/stop).
  - **StickyDockMemory (`#stickyFoldedReply`)**: when a Bot replies while folded in the notch, it promotes to index 0 of the avatar stack and clicking opens directly onto that replying chat; when no new reply arrived, clicking restores the exact last viewed page.
- **Press & drag**: global `NSEvent.mouseLocation`, lift straight off the edge (`<4 pt` click, `<32 pt` stretch & spring back, `32–84 pt` `112 × 36` floating capsule + dashed landing slot, `>84 pt` `336 × 156` window preview → release opens `864 × 632` window). Edge capture at `24 pt`, release hysteresis at `32 pt`, `48 pt` corner clearance, Dock exclusion zone. Enlarge the transparent panel canvas before springs and trim after collapse.

## Header

- Order the sheet as the floating 44 pt `SheetHeader`, full-bleed chat history (with `20 px` top/bottom scroll fades and no hard divider line under the header; terminals keep a bottom `terminal.header-line` hairline), and fixed composer dock.
- Two floating `28 pt` native Liquid Glass capsules (`controls/header-group.elyx`): leading context + chat switcher (`v`), trailing Workers / Ports / Files / More. Flat `24 pt` segment highlights inside capsules on hover/open.
- **Ports (`#companionNeedsYouPorts`)**: `344 pt` Port Forward popover with **always-visible inline Open, Copy and Close actions** on every active forward row (not hover-only).
- **Workers & Worker view**: clicking a worker row, dispatch card or worker report opens that worker in the middle pane with a floating `Back` capsule (`⌘W`); finished workers add `Keep Open` + countdown; lost workers open read-only.
- **More**: Reveal in Sidebar `⇧⌘L`, Open in Orca, Close `⌘W` (never "Stop"; closing a Bot chat leaves background work running, with 6 s Undo banner).

## ChatUI protocol and motion

- **Three message categories & stack-breaking Dividers** (`blocks/message-cards.elyx`): Human messages, Agent messages/activities, and Agent Mail / Worker callback reports, plus standalone stack-breaking Dividers (`Stopped/Cancelled`, `Compacting/Compacted`, `Compaction skipped`, `botContext`, `Context cleared`, `Harness switched`, `Forked from`).
- **28 px right avatar column & shared bubbles**:
  - `userMessageRow` carries a `20 × 20` right-side Human avatar (`user.svg`, `surface.lens`, `0.5 px` `accent.primary-border`, no permanent "Human" text).
  - `workerCallbackRow`, `workerCallbackBlocked` and `agentMailWaiting` share the same borderless grey bubble surface (`surface.sheet-hover`, `13 px` body, `mail-open` header glyph, `file-output` attachment glyph) with the worker's Agent avatar in the 28 px right column.
  - Answering a Bot Task Item emits a right-aligned **Human answer receipt bubble** (`itemReplyBubble`: underlined `Answered · <Title>` + denoised Q&A) alongside the settled receipt (`taskItemAnswered` / `taskItemAnsweredOpen`).
- **Activity Stack (`blocks/activity-stack.elyx`, `screens/companion-activity.elyx`)**:
  - Pure-icon overlapping 28 pt strip using exact Lucide event glyphs (`StepGlyph.tsx` / `eventPaths.tsx`), no inline step/duration text and no trailing chevron on hover/open.
  - **3-card tether whitelist only**: only **`worker` (dispatch)**, **`inline preview` (visual)**, and **compact single-line `item updated` (`#n · title + status`)** tether below the strip along the continuous `x=14` spine/elbow.
  - **Folded errors**: failed tools remain folded inside the strip with faint 10 pt `N failed` (`opacity: 0.48`), never detaching into exposed error cards.
  - **Chronological expand**: clicking the strip restores every step and whitelisted card in chronological order on the `x=4` rail and suppresses duplicate leading icons inside cards (`rail=true`).
- **Running indicator & 1.85 s bouncy motion (`screens/motion-streaming-kit.elyx`)**:
  - `turnWorking` uses the `radio` glyph. Running Activity Stack glyphs play the 1.85 s bouncy SVG motion matrix (only the newest running glyph animates; settled glyphs transition to still `ink.secondary` over 180 ms).
  - **`item:<n>` jump & flash**: clicking a Bot item reference scrolls smoothly to center and flashes a 1.5 s double amber halo (`[data-flash]`).
  - **History pagination & scroll edges**: silent automatic prepend within `320 px` of top (no manual "Load earlier messages" button), `Latest` pill beyond `48 px` from bottom, full-bleed bidirectional `20 px` top/bottom soft fades.
- **Inline visual preview**: transcript keeps a compact row; hover/focus displays a lightweight metadata glance card (`Title`, `Format`, relative path, `Click to open`—no fake chart thumbnails); click opens a separate macOS `screens/preview-window.elyx`.
- **Decision cards, Queue & Harness switcher**: decision cards (`blocks/decision-cards.elyx`) keep primary action on the outer edge; `dispatchCard` uses a `12 px` bare Harness icon; `markdownReply` mirrors `Markdown.module.css` indents and spacing; composer hosts attach, permission chip, Harness switcher (with Main Chat default confirmation), context ring (`80%` amber, `90%` red), `/` commands & `/resume`, and queue/steer controls.

## Navigation, terminal and right drawer

- **Sidebar & rail**. In Bots, clicking a Bot avatar always opens Main Chat without changing disclosure. Hovering only the avatar crossfades the artwork to a 12 pt chat bubble and shows `Open Main Chat`. Keep the status cutout and mark visible. On exit restore the picture. The Bot name, whitespace and chevron toggle its side chats without navigating. Omit disclosure when empty. Keep + and More independent. Main Chat highlights the Bot row, and only side chats appear underneath. Projects and Term retain row disclosure. Compare `blocks/sidebar.elyx#sidebarBotsMainChat`, `#sidebarBotsAvatarHover` and `#sidebarBotsMainCollapsed`, and the same states in the window, `screens/companion-main.elyx#companionBotAvatarHover` and `#companionMainChatCollapsed`. On the 36 pt icon rail, clicking a Bot avatar still opens Main Chat directly while hovering lists side chats. Reorder by dragging (`5 pt` lift, `surface.lift`, dashed slot, `0.24 s` spring). `Subscriptions` merges accounts across Local & paired Orca hosts with drag reorder and independent Show in Notch.
- **New Bot** follows `CreationDialogs.swift#CreateBotDialog` and `BotPanels.swift#BotFields`. The expanded Bots toolbar `+ Bot` opens `screens/companion-bot-add.elyx#companionCreateBot` at 384 × 264 pt. Each agent setting adds a 36 pt row below Agent, so Claude with Model, Effort and Access is 384 × 372 pt. Keep Host, Name with a 44 × 28 pt avatar picker, and Agent in order. The 288 pt New Bot / New Chat panel belongs to the minimal rail. Choose Avatar opens the separate `blocks/bot-create-avatar.elyx#chooseAvatar` dialog. Change Avatar on an existing Bot is the same dialog (`#changeAvatar`), with the same colors, outfits and generation. Pictures are generated by local Codex only.
- **Row +** uses one `blocks/new-task-panel.elyx#launchPanel` family. Compare the seven examples at `#rowLaunchStates`. A Bot fixes its own directory and adds Bot Chat. A Project chooses or creates a worktree. A Worktree fixes its branch and host. Agent shares the picker, mode, model, and effort controls. Terminal and Bot Chat hide those rows and their spacing. Keep the 288 pt width, 12 pt insets, 8 pt gaps and row anchor during transitions.
- **13 pt / 16 pt Geometric Ghostty Terminal (`blocks/terminal-follow.elyx`, `screens/companion-terminal.elyx`)**: renders PTY text at `13 pt` mono / `16 pt` row height (`~1.99:1` aspect ratio) for crisp Unicode Box Drawing (`┌─┬─┐ │ ├─┼─┤ └─┴─┘`) and block-element geometry. Follows appearance (Builtin Tango Light or `#07080B` dark canvas, overridden by matching `terminalTheme`), with `⌘F` find highlights, `⌘`-hover OSC 8 links, OSC 133 prompt jumps, `⌥⌘K` clear and frozen-grid reconnect overlays.
- **Right drawer & CodeMirror preview (`blocks/right-drawer-tree.elyx`, `blocks/bot-items-drawer.elyx`, `blocks/bot-item-detail.elyx`, `blocks/file-drawer.elyx`)**: resizable `200–560 pt`; arrowless folder tree with `12 pt` depth indent and Material Icon Theme colors; Bot chats add a `Files | Items` switch with in-place Item detail; Finder actions on Local, upload/download + 44 pt transfer progress rows on paired servers; `AGENTS.md`, `CLAUDE.md` and `bot.json` open read-only; offline CodeMirror 6 + Lezer uses GitHub Light / Dark `syntax` tokens up to 8 MB alongside native PDF/image/media previews.

## Project structure & flows

Keep tokens in `tokens/`, authentic SVGs in `resources/assets/`, primitives in `controls/`, composites in `blocks/`, whole windows in `screens/` and journeys in `flows/`. Samples use made-up host names such as `lab-1` and `gpu-01`, and relative paths.

| Flow | Covers | Starts from |
| --- | --- | --- |
| `overview` | The notch, the window with its three tabs, and one door to each tool | — |
| **Areas** | | |
| `flow-bots` | Open, fold and manage a Bot and its chats, chat header, delete a Bot | Bots tab |
| `flow-projects` | Worktrees, their chats and terminals, empty and offline states, add a project | Projects tab |
| `flow-term` | Host terminals, find and links, reconnect, a shell that ended | Term tab |
| **Parts of an area** | | |
| `flow-launch` | The one launch panel in its seven states, choosing or creating a worktree | Row + |
| `flow-new-bot` | Host, name, agent, model and effort, Bot created, the same fields on the rail | `+ Bot` |
| `flow-new-bot-avatar` | Choose, color, dress and generate a picture for a Bot that does not exist yet, and keep the draft | Picture beside Name |
| `flow-bot-avatar` | Change the picture of an existing Bot, with or without an outfit, generate one, undo | Change Avatar |
| `flow-chat-protocol` | Activity Stack, a permission, agent mail | An open chat |
| `flow-workers` | Follow and open workers, approvals, questions, subagents | Workers in the header |
| `flow-bot-items` | Answer an item in the chat or in the right drawer | Items tab of the drawer |
| `flow-files` | Right drawer, editor, previews, Finder and transfers | Files in the header |
| **Tools** | | |
| `flow-harness` | Agent, model and effort of the open chat | Composer |
| `flow-preview-window` | Pages an agent made, full screen, beside the chat, failures | Preview row in a chat |
| `flow-port-forward` | Open, copy, add and close a port | Ports in the header |
| `flow-usage` | Usage list, subscriptions, order, rail and notch | Usage in the sidebar footer |
| `flow-quick-jump` | Search everything | `⌘K` |
| `flow-reorder` | Move Bots, projects, worktrees and hosts | Drag a row |
| **Window** | | |
| `flow-minimal` | The 36 pt rail with its lists and panels | Collapse the sidebar |
| `flow-window` | Traffic lights, centered size, column drag-resize | Green light, column edges |
| `flow-notch-dock` | Camera housing, Menu Bar notch, screen edges, quick chat, drag stages | Yellow light |
| **Reference** | | |
| `flow-design-kit` | Glass, motion, file icons, terminal contrast and palettes | — |
| **Study, not in the app** | | |
| `study-avatar-engines` | Three picture engines, signing in from the picker, dropping an image, a run that goes on after closing | No product flow leads here |

Every `screens/*.elyx` file is used by a flow. A study has its own block, here `blocks/avatar-engine-study.elyx`, and shares only controls and panels with the product. The full light and dark contrast set stays in `screens/terminal-contrast.elyx`.

Reuse these before drawing a new one:

| Part | Component |
| --- | --- |
| Text styles | `controls/text.elyx#label`, `#labelMedium`, `#caption`, `#captionTabular`, `#captionMono`, `#micro`, `#body`, `#title`, `#terminal` and variants |
| Main window outline and scrim | `blocks/window-shell.elyx#windowShell`, `#windowShellDrawer`, `#windowShellMinimal`, `#windowScrim` |
| Chat in a window | `screens/companion-main.elyx#companionChat` for a whole window, `blocks/window-shell.elyx#chatSheet` for its header, empty history and composer |
| Header | `blocks/sheet-header.elyx#sheetHeader`, `controls/header-group.elyx#headerActions`, `#headerPill`, `#headerBack` |
| Popover, menu or dialog | `controls/menu.elyx#floatingPanel`. Centered dialogs use `blocks/new-task-panel.elyx#dialogPanel` and `#dialogProblem` |
| Context menu | `controls/menu.elyx#contextMenu`, `#menuRow` and variants. Rows with a shortcut use `blocks/sheet-header.elyx#menuRow` |
| Divider inside a panel | `controls/menu.elyx#panelRule`, `#panelRuleStrong` |
| Choice list | `blocks/new-task-panel.elyx#choiceMenu`, `#choiceRow`, `#choiceRowActive`, `#choiceRowSelected`. With a note at the end: `#choiceRowNote`, `#choiceRowActiveNote`, `#choiceRowSelectedNote` |
| Form field | `blocks/new-task-panel.elyx#selectField`, `#selectFieldOpen`, `#inputField`, `#inputFieldRest` |
| Segments and switch | `controls/segments.elyx#segmentPair`, `#segmentTriple` and variants, `controls/switch.elyx#toggleSwitch`, `#toggleSwitchOn` |
| Buttons | `controls/action-button.elyx#actionButton`, `#secondaryButton`, `#disabledButton`, each with a `Small` and a `Compact` size. `#returnButton` for the one action of a creation panel, `#textButton` on a tint |
| Icon buttons | `controls/icon-button.elyx#iconButton`, `#iconButtonSmall`, `#iconButtonFloating` |
| Rows of the sidebar and the rail | `controls/sidebar-row.elyx#sidebarRow`, `#projectRow`, `#hostRow`, `#rowAction`, `#rowMore`, `#rowChevron`, `controls/sidebar-subrow.elyx#botChatRow`, `#projectSessionRow`, `#worktreeRailCapPlain`, `blocks/icon-rail.elyx#railItem` |
| Avatar and its tint | `controls/badge.elyx#avatar` and variants, `#avatarTile`, `#avatarTileIndigo`, `#avatarTilePlum`, `#avatarTileTeal`. A mascot uses `blocks/new-task-panel.elyx#mascotPicture`, and the actions under a picture `blocks/bot-create-avatar.elyx#avatarAction` |
| Message | `blocks/message-cards.elyx#userMessage`, `#assistantMessageRow` |

## Contract & token generator redlines

- **`Web/canvas/test/contract.mjs`**: locks 62 exported symbols across `blocks/activity-stack.elyx`, `blocks/message-cards.elyx` and `blocks/decision-cards.elyx` (89 DOM/Elyx pairs verified in both Light & Dark with zero `skip` exemptions). When intentionally changing chat styling or structure, update `contract.mjs` alongside the `.elyx` block and run `cd Web/canvas && npm run contract`.
- **`design/tools/tokens.mjs` & `make tokens`**: generates `Web/canvas/src/tokens.css`, `Web/canvas/src/glyphs.tsx`, `Sources/ForcasChatUI/Theme/DesignTokens.swift` and `Sources/ForcasChatUI/Theme/DesignGlyphs.swift` from `design/elyx/tokens/` and 72 pinned SVG filenames in `design/elyx/resources/assets/` (26 web + 46 Swift-only; 161 semantic colors). Never edit generated outputs by hand; always run `make tokens` and `make check-tokens`.
- **Implicit code/config tokens (never prune without updating consumers)**:
  - `primary.canvas` (`design/elyx/elyx.json` `canvasColor`)
  - `border.sheet-edge` (`Sources/ForcasChatUI/Theme/Glass.swift`)
  - `accent.done`, `accent.idle-dot` (`Web/canvas/src/ui.module.css`)
  - `syntax.tag` (`Web/shared/syntax.ts`)
  - `space.base`, `space.sm` (`Web/canvas/src/base.css`)
