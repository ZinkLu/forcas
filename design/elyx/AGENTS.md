# Forcas v2 — Elyx Design System & Prototype

Forcas is a native macOS companion for Bot and Agent conversations and live terminals on local and paired Orca runtimes. Use `flows/overview.elyx` for the main paths and the individual screens for alternate states.

## Layout and materials

Use a 4 pt grid for layout. Elyx lengths written in px map to points in the app. Keep the 44 pt header aligned with the top of the navigation area. Level 1 rows are 32 pt high, Level 2 rows and header pills are 28 pt high. Keep the 24 pt avatar and 20 pt action slots aligned across modes.

| Window | Frame | Sidebar or rail | Full-bleed content | File drawer |
| --- | --- | --- | --- | --- |
| Standard | 864 × 632 | 240 | 624 | — |
| Minimal | 720 × 632 | 44 | 676 | — |
| Standard with files | 1080 × 632 | 240 | 632 | 208 |
| Minimal with files | 936 × 632 | 44 | 684 | 208 |

- The two-layer shell has a glass sidebar or icon rail and a full-bleed content sheet. Clip the window once at a continuous 24 pt radius. Only the two left corners of `sidebarLens` are rounded. Keep `sheetInsetWrapper` and `insetPaperSheet` for existing overrides with zero inset, no second radius and no paper shadow. Use a hairline at the seam. The sheet is white at 94% in light appearance and opaque in dark appearance.
- Use 16 pt horizontal padding for chat content, giving widths of 592 and 644 pt. Opening the 208 pt drawer grows the window by 216 pt. Recalculate menu anchors and hit regions from the actual columns.
- Use `controls/glass.elyx` and compare `screens/glass-states.elyx` in both appearances. Preserve the geometry of the sidebar, notch, composer, popovers and controls across liquid, frost and solid. Use one backdrop per surface. The panel uses a single full-size `frostPass` with radius 24, the compact panel has 12 pt corners, and the hover lens uses radius 28.
- Increase Contrast strengthens type, selection, focus and edges. Reduce Transparency uses solid surfaces. A non-key window keeps pending decisions readable. The app shell chooses the available material and passes the tier and callbacks to ForcasChatUI.
- Use integer type sizes 10, 11, 12, 13, 14 and 16 with SF Pro and SF Mono. Reserve SF Mono for code, commands, paths, branches, hosts, diffs and terminal output. Counts, percentages, durations and times use SF Pro with tabular figures. Keep hairlines, dividers and the desaturated worktree rails quiet. Use the shared color, size, font and optics tokens.
- Write concise English for static controls, titles, status words and placeholders. Preserve user content in its original language. Include permission scope, input requirements, consequences and actionable errors where needed. Omit slogans, onboarding filler and decorative empty-state copy.
- Use native Orca avatar metadata for Bots and projects with a monochrome fallback. Use official [ACP Registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json) glyphs for Agents, Simple Icons for command brands and Lucide or SF Symbols for controls. Never hand-draw replacement SVGs. Tint Agent and CLI glyphs with `ink.agent-icon`.

## Status indicators

Follow `controls/status-dot.elyx`. Reserve a 12 pt optical slot where a status is applicable.

- **Working** uses a hollow 8 pt warm amber ring with a 2 pt inside stroke. Breathe from full opacity and scale to 35% and 0.88× and back over 1.5 s. Reduce Motion holds the full ring still.
- **Needs You** uses a stationary solid 6 pt warm amber dot for a pending question or approval. Its count takes priority over unread activity.
- **Done and unread** use a 4.5 pt neutral ink-gray dot in `ink.secondary`. Use a medium-weight `ink.primary` title for unread rows and clear the mark on open. Cap the unread count at `99+`.
- Sidebar and popup row titles stay on one line with tail truncation. In chat and session rows, medium weight marks only unread and Needs You. Selection uses the row lens and `ink.primary` at regular weight.
- **Terminals and Host icons** never show status lights, activity badges or unread dots, including while running, reconnecting, read-only or exited. Show the directory while idle and the confirmed foreground command while running. Keep the header, row and rail popup synchronized. Typing a command alone leaves the directory visible. Use Swift, Docker, Vite, Activity, File or Branch glyphs for recognized commands and the terminal glyph for idle shells and unknown commands.

## Top-edge notch and window transitions

- Attach the transparent glass notch to the top center of the screen. Keep a flat top, 12 pt bottom corners and a 0.5 pt rim on the sides and bottom. The legacy `ambientPill*` symbols refer to this same contour. Check camera clearance and menu bar height on each display.
- Idle is 72 × 24 with the latest Bot and Agent icons. Working is 104 × 28, Needs You 120 × 28, Done 112 × 28 and the `99+` example 128 × 28. Pinned quota uses 144 × 28 with one rotating provider icon, progress ring and percentage. Pause rotation on hover. The quota control opens the multi-server subscription popover.
- **Click** opens a temporary sticky 384 × 336 minimal chat vertically, 4 pt below the attached notch. Reserve 48 pt for the header, 232 for messages and 56 for the 360 × 40 input. Give the chat keyboard focus once open. Clicking outside reverses the transition and preserves the draft. Pending approvals open the full window from a summary.
- **Press and drag** uses global `NSEvent.mouseLocation`. Below 32 pt apply resistance. Between 32 and 84 pt detach into the 44 pt rail preview. Fade the indicator by 40% of content progress, independently of drag distance. Early release snaps back. Release beyond 84 pt opens the full 864 × 632 window with its 240 pt sidebar. An outside click defocuses it. The two vertical controls hide the window (red) or minimize to the notch (yellow).
- Enlarge the transparent panel canvas before the expansion spring and trim it after collapse settles. Paint and hit-test only the visible contour. Transparent margins pass clicks through. Reduce Motion uses opacity at the destination geometry. See `notchClickSequence`, `notchDragSequence` and `notchReducedMotion` in `screens/ambient-pills.elyx`.

## Chat and fixed controls

- Preserve the main sheet order of 44 pt header, independent Worker region, scrollable history and fixed composer area. Keep quota, ports and locate in the header. The 36 pt Worker dock survives the main turn. An omitted `workerDock` keeps the last snapshot for that session. Explicit null or `open=false` collapses the entire track. The expanded roster is 320 pt with a 280 pt scroll viewport. Show Elsewhere only with data and the auto-close timer only in the worker's own session.
- Use `messages.turnWorking` only for `turn.working`. Dispatch badges use `sessionWorkers`. Provider subagents open their own detail by `agentId` and stay outside Worker counts. Preserve old override paths with the inline Worker chip hidden.
- Place Worker approvals, paired host requests, root task summary, one personal queue and the editor in that order. Identify requesters by `dispatchId` and deduplicate by `approvalId`. Limit decisions to the selected request and show its scope. Move answered decisions to history. Main-chat permissions remain in the conversation. Waiting Agent Mail belongs in history and is replaced in place by `deliveryId`. The draft count excludes mail.
- The Composer uses a 16 pt corner radius and 16 pt filter radius. The inside stroke increases from 0.5 to 1 pt on focus. Keep the 24 pt history fade attached to the top of the fixed controls as approvals and multiline drafts grow. Show the latest-message button beyond 48 pt from the bottom and resume following within 4 pt.
- In `screens/motion-streaming-kit.elyx` streaming spans settle over 180 ms from 0 opacity, 1.8 pt blur and 1.5 pt vertical offset. The 2 × 13 pt ink bead fades on completion. Thinking collapses from a two-line preview to one expandable row. Execution summaries group read, edit and test events. Send and Stop transition over 180 ms.
- Hover or focus opens the 320 × 220 inline preview. Click or Return opens the 560 × 420 dialog. Esc or Close restores the trigger focus and scroll anchor.

## Navigation and tools

- Use the Bots, Projects and Term switcher. The minimal 44 pt rail shows only top-level icons. Hover or keyboard focus opens a popup without shifting the sheet. Keep the header fixed and scroll long lists within the popup.
- **Bots** support drag ordering and chats. The selected chat can expand `chatTree` Worker rows. Share the list between the sidebar and Bot popup. Show up to five running and two finished rows before expansion. The title menu lists pending requests and opens the matching chat or item. Toolbar + Bot opens the 384 × 240 creation dialog. The Bot row + opens a separate 264 × 164 menu. Agent and terminal launches in the Bot directory depend on runtime support.
- **Projects** group Agent and terminal rows by worktree. Keep the thin rail and branch / host divider with pin and add actions on hover. The 264 × 164 Project menu supports choosing the worktree and host, creating a branch and returning to the previous target. The Agent picker is 264 × 200. Preserve worktree shortcuts.
- **Term** groups open terminals and pinned hosts. + Host opens the searchable SSH picker. Keep an unpinned empty host or worktree until the next sidebar action. Pinned groups remain at the top.
- The 44 pt terminal header and full-bleed PTY stay dark. Search with ⌘F and inspect links with ⌘ hover. Keep the grid and last output in place through reconnect, resume and snapshot synchronization. ⌘K opens Quick Jump and ⌥⌘K clears the terminal.
- Quota and ports sit together in both densities. Deduplicate subscriptions across local and paired servers, retain server tags and offer pinning. Ports shows active forwards and a one-line add action.
- The right drawer in Projects and Term lists files and Git A/M status. Show the latest file in the center editor without diff backgrounds. Use the offline WKWebView editor and native media viewers for remote and local previews.

## Project structure

Keep tokens in `tokens/`, authentic glyphs in `resources/assets/`, primitives in `controls/`, composites in `blocks/` and screen groups in `screens/`. Keep focused state variants in their screen files. Link the key paths and selected dark examples in `flows/overview.elyx`. Use fictional host labels and relative paths in public fixtures.
