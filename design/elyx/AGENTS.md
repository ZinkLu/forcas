# Forcas v2 — Elyx Design System & Prototype

Forcas is a native macOS companion for Bot and Agent conversations and live terminals on local and paired Orca runtimes. Use `flows/overview.elyx` for the main paths and the individual screens for alternate states.

## Layout and materials

Use a 4 pt grid for layout. Elyx lengths written in px map to points in the app. Keep the 44 pt header aligned with the top of the navigation area. Level 1 rows are 32 pt high, Level 2 rows and header pills are 28 pt high, and the sidebar footer places a 24 pt controls row 12 pt above the bottom edge inside a 44 pt band.

| Window | Frame | Sidebar or rail | Full-bleed content | File drawer |
| --- | --- | --- | --- | --- |
| Standard | 864 × 632 | 240 | 624 | — |
| Centered by the green light | 1120 × 760 | 240 | 880 | — |
| Minimal | 720 × 632 | 36 | 684 | — |
| Standard with files | 1080 × 632 | 240 | 632 | 208 |
| Minimal with files | 936 × 632 | 36 | 692 | 208 |

- The two-layer shell has a glass sidebar or icon rail and a full-bleed content sheet. Clip the window once at a continuous 24 pt radius. Only the two left corners of `sidebarLens` are rounded. Keep `sheetInsetWrapper` and `insetPaperSheet` for existing overrides with zero inset, no second radius and no paper shadow. Use a hairline at the seam. The sheet is white at 94% in light appearance and opaque in dark appearance.
- Use 16 pt horizontal padding for chat content, giving widths of 592, 652 and 848 pt. Opening the 208 pt drawer grows the window by 216 pt. Recalculate menu anchors and hit regions from the actual columns.
- Use `controls/glass.elyx` and compare `screens/glass-states.elyx` in both appearances. Preserve the geometry of the sidebar, notch, composer, popovers and controls across liquid, frost and solid. Use one backdrop per surface and keep `.glass` on childless backing layers, never around text or icons. The panel uses a single full-size `frostPass` with radius 24, the compact panel has 12 pt corners, and the hover lens uses radius 28.
- Every panel that floats over the content sits on `surface.popover` at 94% with a bright 0.5 pt edge and a soft shadow. This covers `panelLens`, `hoverLens`, the launch and creation panels, the host picker and Subscriptions. Keep readable text above 4.5:1 with the `#07080B` terminal behind the panel, in both appearances. `screens/terminal-contrast.elyx` is the acceptance set.
- Increase Contrast strengthens type, selection, focus and edges. Reduce Transparency uses solid surfaces. A non-key window keeps pending decisions readable. The app shell chooses the available material and passes the tier and callbacks to ForcasChatUI.
- Use integer type sizes 10, 11, 12, 13, 14 and 16 with SF Pro and SF Mono. `f.family.ui` stops at Semibold because PingFang SC has no Bold. Only `f.family.mono` may use Bold. Reserve SF Mono for code, commands, paths, file names, branches, hosts, diffs and terminal output. Counts, percentages, durations and times use SF Pro with tabular figures. In a sentence apply them to the number alone. Keep hairlines and dividers quiet. Use the shared color, size, font and optics tokens.
- Write concise English for static controls, titles, status words and placeholders. Preserve user content in its original language. Include permission scope, input requirements, consequences and actionable errors where needed. Omit slogans, onboarding filler and decorative empty-state copy.
- Use native Orca avatar metadata for Bots and projects with a monochrome fallback. Use official [ACP Registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json) glyphs for Agents, Simple Icons for command brands and Lucide or SF Symbols for controls. Never hand-draw replacement SVGs. Tint Agent and CLI glyphs with `ink.agent-icon`.

## Icon, avatar and label sizes

| Element | Size in pt | Token |
| --- | --- | --- |
| Functional and inline icons | 12 × 12, centered in a 24 or 28 slot | `size.icon`, `size.slot`, `size.icon-button` |
| Bot, project and host avatars | 20 in the sidebar, 18 on the rail, 16 in the notch | `size.avatar`, `size.avatar-rail`, `size.avatar-notch` |
| Level 1 titles: Bot, project, host | 12 | `typeSize.label` |
| Level 2 titles: chat, session, terminal | 11 | `typeSize.caption` |
| Counts, host and header context labels, durations, usage, shortcuts | 10 with tabular figures, 12 to 16 high | `typeSize.micro`, `size.chip-h` |
| Worktree count on a project row | 10 with tabular figures, no capsule | `typeSize.micro` |
| Worktree marker | 2 wide with round ends | `size.wt-rail`, `radius.rail` |

- Provider glyphs in Usage match the 12 × 12 search and sidebar icons. Artwork inside previewed files and the system cursors keep their own sizes.
- SwiftUI may draw the worktree marker at 1.5 to 2 pt. Keep `wt-rail-1-line`, `wt-rail-2-line` and `wt-rail-3-line` above 3:1 against the sidebar in both appearances.

## Status indicators

Follow `controls/status-dot.elyx`. Reserve a 12 pt optical slot where a status is applicable. Needs You outranks Working, and Working outranks unread.

- **Working** uses a hollow 8 pt warm amber ring with a 2 pt inside stroke. Breathe from full opacity and scale to 35% and 0.88× and back over 1.5 s. Reduce Motion holds the full ring still.
- **Needs You** uses a stationary solid 6 pt warm amber dot for a pending question or approval.
- **Done and unread** use a 4.5 pt neutral ink-gray dot in `ink.secondary`. Use a medium-weight `ink.primary` title for unread rows and clear the mark on open.
- **Scope**. A Bot's mark in the sidebar, on the rail and in the notch describes only its own chats and items. Workers never change it. A project's mark is the highest mark among its own sessions.
- **`knockoutCutout`**. Every Bot or project avatar that carries a mark has a transparent hole in its bottom-right corner, so the glass behind it shows through. Cut 12 pt for the 8 pt ring, 10 pt for the 6 pt dot and 8 pt for the 4.5 pt dot, which leaves 1.75 to 2 pt around each mark. Never cover the corner with an opaque white, black or shell-colored circle. In SwiftUI draw the tile and glyph, add `Circle().blendMode(.destinationOut)`, wrap them in `.compositingGroup()` and draw the mark above that group. `controls/badge.elyx` holds the shared `avatar*`, `avatarRail*` and `avatarNotch*` variants. Swap the whole variant so the mark and its cutout change together.
- Sidebar and popup row titles stay on one line with tail truncation. In chat and session rows, medium weight marks only unread and Needs You. Selection uses the row lens and `ink.primary` at regular weight.
- **Terminals and Host icons** never show status lights, activity badges or unread dots, including while running, reconnecting, read-only or exited. Show the directory while idle and the confirmed foreground command while running. Keep the header, row and rail popup synchronized. Typing a command alone leaves the directory visible. Use Swift, Docker, Vite, Activity, File or Branch glyphs for recognized commands and the terminal glyph for idle shells and unknown commands.

## Window controls

- **Traffic lights** follow `controls/traffic-lights.elyx`. The expanded sidebar shows red, yellow and green in a row, 12 pt each with 8 pt gaps. The 36 pt rail stacks red and yellow only, with 12 pt on each side. Pointing at any light shows the glyphs of the whole group.
- Red hides the window. Yellow minimizes it to the notch.
- **Green** moves the window to the middle of its current screen, between the menu bar and the Dock, and grows it to 1120 × 760. The next click restores 864 × 632 in its earlier place. It never enters macOS full screen. Use one spring for position and size with response 0.42 and damping 0.88, keep 24 pt clear on every side of a smaller screen, and crossfade at the final frame with Reduce Motion. See `screens/companion-window.elyx`.
- **Sidebar toggle and search**. In the 240 pt sidebar, pair the toggle and search at the bottom-left (`24 × 24` each, `12 × 12` glyph, `4 pt` gap, `52 pt` total) anchored at `left 12, bottom 12`, aligned flush with the composer bottom edge so neither button ever shifts as Usage resizes. When collapsed to the 36 pt rail, the same pair stacks vertically in place (`28 × 28` each, `4 pt` apart: expand at `left 4, bottom 12`, search above it, under a `16 pt` hairline) instead of crossing the sidebar.

## Top-edge notch and window transitions

- Attach the transparent glass notch to the top center of the screen. Keep a flat top, 12 pt bottom corners and a 0.5 pt rim on the sides and bottom. Check camera clearance and menu bar height on each display.
- **Bots** appear as up to three 16 pt avatars that advance 12 pt. The Bot with the latest status is leftmost and in front. Each older Bot sits lower and further right, so every bottom-right mark stays uncovered. Cut a 2 pt outline of the avatar in front from the one behind it. A new status moves its Bot to the front on the reorder spring. A single Bot shows its name.
- **Workers** are one number beside the layers glyph, the total running across all Bots. Hide it at zero and cap it at `99+`. Workers never get an avatar, a name or a status mark here.
- **Usage** is optional. Show in Notch cycles one account every 3.8 s in card order, independently of sidebar visibility. Hover pauses the cycle. Clicking it opens Subscriptions.
- Idle is 72 × 24 with the latest Bot. Every other state is 28 pt high and as wide as its content. The samples are 96 for Working, 104 for Needs You and unread, 72 for two or three Bots, 136 for one Bot with Workers, 112 for three Bots with Workers, 120 at `99+` and 136 with usage.
- **Click** opens a temporary sticky 384 × 336 minimal chat vertically, 4 pt below the attached notch. Reserve 48 pt for the header, 232 for messages and 56 for the 360 × 40 input. Give the chat keyboard focus once open. Clicking outside reverses the transition and preserves the draft. Pending approvals open the full window from a summary.
- **Press and drag** uses global `NSEvent.mouseLocation`. Below 32 pt apply resistance. Between 32 and 84 pt detach into the 36 pt rail preview. Fade the indicator by 40% of content progress, independently of drag distance. Early release snaps back. Release beyond 84 pt opens the full 864 × 632 window with its 240 pt sidebar and three traffic lights. An outside click defocuses it.
- Enlarge the transparent panel canvas before the expansion spring and trim it after collapse settles. Paint and hit-test only the visible contour. Transparent margins pass clicks through. Reduce Motion uses opacity at the destination geometry. See `notchClickSequence`, `notchDragSequence` and `notchReducedMotion` in `screens/ambient-pills.elyx`.

## Chat and fixed controls

- Preserve the main sheet order of 44 pt header, independent Worker region, scrollable history and fixed composer area. Keep ports and locate in the header. Usage belongs to the sidebar and never repeats there. The 36 pt Worker dock survives the main turn. An omitted `workerDock` keeps the last snapshot for that session. Explicit null or `open=false` collapses the entire track. The expanded roster is 320 pt with a 280 pt scroll viewport. Show Elsewhere only with data and the auto-close timer only in the worker's own session.
- Worker status, lists, approvals and callbacks live only in this content column: the dock, the roster, the approval stack and the callback bubbles on the right.
- Use `messages.turnWorking` only for `turn.working`. Dispatch badges use `sessionWorkers`. Provider subagents open their own detail by `agentId` and stay outside Worker counts. Preserve old override paths with the inline Worker chip hidden.
- Place Worker approvals, paired host requests, root task summary, one personal queue and the editor in that order. Identify requesters by `dispatchId` and deduplicate by `approvalId`. Limit decisions to the selected request and show its scope. Move answered decisions to history. Main-chat permissions remain in the conversation. Waiting Agent Mail belongs in history and is replaced in place by `deliveryId`. The draft count excludes mail.
- The Composer uses a 16 pt corner radius and 16 pt filter radius. The inside stroke increases from 0.5 to 1 pt on focus. Keep the 24 pt history fade attached to the top of the fixed controls as approvals and multiline drafts grow. Show the latest-message button beyond 48 pt from the bottom and resume following within 4 pt.
- In `screens/motion-streaming-kit.elyx` streaming spans settle over 180 ms from 0 opacity, 1.8 pt blur and 1.5 pt vertical offset. The 2 × 13 pt ink bead fades on completion. Thinking collapses from a two-line preview to one expandable row. Execution summaries group read, edit and test events. Send and Stop transition over 180 ms.
- Hover or focus opens the 320 × 220 inline preview. Click or Return opens the 560 × 420 dialog. Esc or Close restores the trigger focus and scroll anchor.

## Navigation and tools

- Use the Bots, Projects and Term switcher. The 36 pt rail shows only top-level icons in 28 pt slots, 4 pt apart, with 4 pt above and below each divider. Hover for 90 ms or use keyboard focus to open a popup without shifting the sheet. Wait 140 ms on exit and keep it open along the diagonal path to the popup. Keep the header fixed and scroll long lists within the popup.
- **Main Chat**. Clicking a Bot's avatar, its row or the header of its rail popup opens its Main Chat (`chat.home`). Orca cannot delete that chat, so no list ever shows it: not the sidebar, the rail popup or the title menu. While it is open the Bot row, avatar and popup header carry the selection and the window title is the Bot's name. A Bot without side chats has nothing below its row, not even a placeholder.
- **Bots** list only their own side chats. There are no Worker rows and no Worker summary under a Bot. The title menu lists pending requests and opens the matching chat or item. Toolbar + Bot opens the 384 × 220 creation dialog. The Bot row + opens a separate 264 × 152 menu. Agent and terminal launches in the Bot directory depend on runtime support.
- **Projects** group Agent and terminal rows by worktree, each with its 2 pt marker, branch, host label and + on hover. Preserve worktree shortcuts.
- **Launch panel**. The project + and the worktree + open the same 288 pt `launchPanel` from `blocks/new-task-panel.elyx` beside their row, with `scope: project | worktree`. Worktree scope starts with a read-only bar of marker color, branch and host. Project scope replaces that bar with a worktree picker and an inline New Worktree form of host, branch and base. Everything below is shared: Terminal or Agent, then Chat or TUI, Model and Effort in place, then Start on Return. Dim a mode or an effort level that the agent or model does not support.
- **Hosts** in New Worktree, New Bot and Add Project are Local and paired Orca servers only. New Worktree narrows them to hosts where the project is registered. Changing the host reloads its agents. SSH targets without Orca appear only in the Term host picker.
- **Add Project** switches between Existing Path and Clone URL. Local offers a folder picker and a remote host takes a typed path. Clone URL takes a repository and a destination, clones on the chosen host and adds the project there. Orca reports no clone percentage, so show the indeterminate loading line.
- **Create from the rail**. Hovering + opens the panel of the current mode with the same 90 and 140 ms timing: New Bot, the launch panel or the host picker. Focusing an input locks it until Esc or an outside click, so moving the pointer away cannot close it.
- **Term** groups open terminals by host. + Host opens the searchable SSH picker. Keep an empty host or worktree until the next sidebar action.
- **Order** comes from dragging alone, for Bots, projects, worktrees inside their project and hosts. Lift after 5 pt, fold the group while it is held, mark the landing place with a recessed dashed slot, float the row on `surface.lift` with a soft shadow and move its neighbors on a 0.24 s spring with 0.08 bounce. A group never leaves its level. Nothing in the sidebar, on the rail or in a context menu pins.
- **Subscriptions** merges each provider, account and organization across Local and paired Orca servers. Drag a card by its body to set the order in both lower-left Usage views. Use the same 5 pt lift threshold, dashed slot, shadow and spring as sidebar groups. Escape cancels. The eye toggles whether that account appears in the sidebar footer and above rail search. Select `All` for every account or `Shown` for visible accounts in card order. Keep hidden positions across refreshes and never backfill with hidden accounts. Show in Notch is independent.
- **Usage** displays the fullest window per shown account as a 12 pt monochrome glyph and a 10 pt tabular number without a ring or percent sign. Use `ink.secondary` below 80, `accent.quota-warn-ink` from 80 through 89 and `accent.error` from 90. Hover shows the percentage, reset and hosts. Click opens Subscriptions.
- **Usage sizing and scrolling** keep the toggle, search and rail hairline fixed with zero button displacement. In the 240 pt sidebar, the frosted Usage pill sits right-aligned (`right 12, bottom 12, height 24`) and hugs content with `8 pt` horizontal padding, `3 pt` between glyph and number, and `12 pt` between accounts (`min-width: 28 pt` per item): 0 shown accounts collapses to a quiet `24 × 24` Subscriptions fallback trigger; 1 shown hugs to `48 pt` (~48–52 pt, balanced against the `52 pt` left tool pair); 3 shown hugs tightly to `124 pt` (~124–132 pt); 4–10 shown caps at `maxWidth = 152 pt` (`12 pt` clear of search, always `≥ 8 pt`) and scrolls horizontally. On the 36 pt rail, the `28 pt` frosted Usage capsule is bottom-anchored above the fixed `16 pt` hairline, search and expand buttons and hugs upward (`6 pt` top/bottom padding, `2 pt` within each pair, `8 pt` between pairs): 0 shown collapses to a `28 × 28` Subscriptions trigger; 1 shown hugs to `37 pt` (~36–40 pt); 3 shown hugs to `103 pt` (~96–104 pt); 4–10 shown caps at `maxHeight = 120 pt` (112–120 pt) and scrolls vertically. Support mouse and trackpad without scrollbars, fade only overflow edges inside the capsule mask (`20 pt` leading / `28 pt` trailing horizontally, `18 pt` top/bottom vertically), and clear each fade at its limit. Opening Subscriptions activates the entire Usage capsule. See `sidebarFooterSingle`, `sidebarFooterOverflow`, `sidebarFooterEmpty`, `iconRailUsageSingle`, `iconRailUsageEmpty`, `companionUsageOverflow`, `minimalUsageOverflow` and `minimalUsageMidScroll`.
- **Search** is a magnifier paired beside the sidebar toggle at the bottom-left of the expanded footer (`4 pt` gap) and stacked immediately above the toggle on the 36 pt rail. It opens Quick Jump, as ⌘K does. The sidebar has no search field.
- The 44 pt terminal header and full-bleed PTY stay dark. Search with ⌘F and inspect links with ⌘ hover. Keep the grid and last output in place through reconnect, resume and snapshot synchronization. ⌥⌘K clears the terminal.
- Ports shows active forwards and a one-line add action.
- The right drawer in Projects and Term lists files and Git A/M status. Show the latest file in the center editor without diff backgrounds. Use the offline WKWebView editor and native media viewers for remote and local previews.

## Project structure

Keep tokens in `tokens/`, authentic glyphs in `resources/assets/`, primitives in `controls/`, composites in `blocks/` and screen groups in `screens/`. Keep focused state variants in their screen files. Link the key paths and selected dark examples in `flows/overview.elyx`. Use fictional host labels and relative paths in public fixtures.
