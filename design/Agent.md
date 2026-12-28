# Working on the Forcas Elyx project

How to add, reuse, remove and check parts of `design/elyx/`. The look, the list of flows and the shared parts are in `design/elyx/AGENTS.md`. The behavior is in `docs/`. Write each rule in one place only.

## Before you start

- Install the official `elyx` skill for your agent: [Elyx skills & plugin](https://elyx.design/docs/ai/elyx-skills-plugin).
- Read `elyx man components`, `elyx man instance`, `elyx man variants` and `elyx man project-structure`. This guide applies [Organizing your project](https://elyx.design/docs/projects/organizing-your-project), [Project Graph](https://elyx.design/docs/projects/project-graph), [Variants](https://elyx.design/docs/design-system/variants) and [Instances](https://elyx.design/docs/design-system/instances) to Forcas.
- Run `elyx` in `design/elyx/`. The source of a board shows only what differs from its base, so read the whole board with `elyx tree` and look at it with `elyx render`.

## Where new work goes

| You have | Put it | Example |
| --- | --- | --- |
| A new state of a part | A variant beside the part | `launchBranchConflict` beside `launchPanel` |
| A part that a second file needs | Export it, and move it to `controls/` if it is small and general | The segments of the launch panel became `controls/segments.elyx` |
| A state where the window matters | A board in `screens/` | `companionCreateBot` shows where New Bot opens. Its later states are the dialog alone |
| Another step of a known task | A frame in its flow | Every transfer state is in `flow-files` |
| A task or a tool with its own entry | A new flow, a row in the flow table of `AGENTS.md`, and a door in `flows/overview.elyx` | `flow-port-forward` starts at Ports in the header |
| An idea the app does not have | Its own block and a `study-` flow whose first note says so. No product flow links to it | `study-avatar-engines` |

- One area or one tool per flow. Do not make a flow for a single button or state, and do not collect tools on one canvas.
- Show each state in one flow. Only the frame a flow starts from may repeat, and a dialog that opens for different Bots or drafts.
- A flow frame is an instance of a board. Draw in `blocks/` or `screens/`, never in `flows/`.
- Links join frames of the same file. Where the journey goes on elsewhere, the `doc` of the last frame names that flow.
- Keep `overview` to the main entries. A new state never goes there.
- Give each task its own row and read it left to right. Leave at least 48 px between boards, and keep arrows off boards and labels.

## What a link has to say

`elyx diagnostics` only checks that both ends exist. Look at both pictures of every link you add, and of every link whose boards you changed:

- **Action.** The line starts at the control its label names, and the next frame is what that control does. `Click name` starts at the name of the Bot row. Only an event without a control, such as `Host drops`, starts at the whole frame.
- **Object.** The Bot, chat, host, file, picture, draft and settings are the same on both ends, apart from what the action changes. The sidebar, the header and the dialog agree with each other. A window often swaps the whole sidebar for a variant, so compare its rows and their marks first. If something else happened in between, the note of the next frame says so.
- **Way back.** Cancel, Undo and Discard lead to the state before that step. If the Bot already wears Scientist, Undo after Detective brings Scientist back, not the plain robot.

Two results need two boards. In `flow-bot-avatar`, Use Avatar under Detective once led to the saved Scientist: both ends existed, and the journey was wrong. If one dialog opens from two places, such as an empty New Bot and the draft `release-notes`, give each place its own row, so that the name does not change halfway.

## Instance, variant, base or local layer

- **Instance**: only words, an icon or a size differ. Override just that. A layer inside a board can be the source as well, if that board defines it: `minimalCompanionZen` shows the answer of the wide window through `main.companionMain.workerResult`.
- **Variant**: the difference has a name, or a second board needs it, like `sidebarRowNeedsYou` or `segmentPairSecond`. Register it in `@variants(...)` of the part it derives from.
- **Common base**: several parts share a shell and differ inside. The base leaves the inside empty and each part inserts its own. `floatingPanel` carries 30 menus and dialogs. `sheetHeader`, `dialogPanel` and `chatSheet` work the same way.
- **Local layer**: it appears once. Extracting it only to save lines makes both places harder to read.

### Start with what every state shows

Each state then inserts what only it shows. `companionChat` is one request, its steps and an empty composer, and the boards for workers, approvals and Task Items add their own rows. `treeFile` is an icon and a name, and only changed files insert a git mark.

This project once worked the other way. Boards started from the busiest chat and hid most of it, which took 925 `display: .none` overrides and left nearly half of all layers hidden. Hide a layer only when a variant swap has to keep it.

A state that must undo its parent has the wrong parent. `changeDressed` derives from `changeAvatarSelected`, because the dressed New Bot wears its outfit on another mascot.

## What Elyx ignores without a message

Checked with CLI 1.0.2.

- `children: [...]` on an instance. Use `overrides: [insert(x, after = …), remove(…)]`.
- `@with-variant` on a plain frame.
- An override block that holds only a variant swap, once its layer is gone. After you remove a layer, search for its name.
- `fill[0].linear-gradient.angle` and a whole `stops: [...]` list on an instance. Override single stops, or write the gradient out.
- Repeated values. An override equal to the component's own value does nothing until a later board swaps the variant, and then it is lost. Give samples words that no board uses, such as `Label`.
- Inserted parts of a private component that you insert by its own name. A flow can draw it without them. Declare the layer where you insert it: `narrow = frame : railDetail {}` in `screens/glass-states.elyx`.
- A `route` that runs far across the window it starts in. The line leaves by the nearest edge. Leave it 12 px or more before the first turn.
- Unused imports and unused components.

These follow the rules but surprise:

- `elyx tree` leaves out the light, refraction, depth and dispersion of glass, the saturation of a blur and the sides of a border. An override of these looks like a repeat in the tree. Compare renders before you drop it.
- `elyx normalize` drops an override that equals the value of the swapped-in variant, even when the parent board set another one. Replace the layer instead: `glassUnfocused` removes the Forcas menu bar and inserts the one of Finder.
- `elyx normalize` also drops comments above override blocks. Put a comment above a declaration.
- `left`, `top` and `doc` are not inherited. Give every new board its own place, and write the note a reader of the flow needs on the flow frame.
- `meta` on an instance replaces the whole map, so repeat `code` when you add a key.
- `@with-context(appearance="dark")` on a board does not reach a flow. Repeat it on the flow frame.
- A link on a block or a screen is drawn in every flow that shows it. Write `connections` in `flows/` only.

## Removing a part

The Project Graph calls a layer unused when no other layer uses it as a source, contains it or links to it. In the app, run **Show Project Graph**, turn on **Highlight Unused Components** and leave **Count Variants as Use** off. The result is a list of candidates, not of dead parts. A single text match, a clean `elyx diagnostics` or a variant that resolves proves nothing either way.

Then search outside the design, from the repository root:

```sh
git grep -nw dispatchFailed -- design docs Sources Tests Web AGENTS.md
```

| Who else uses the design | What it pins |
| --- | --- |
| `// elyx: file#board.layer` comments in `Sources/` and `Web/` | Files, boards and layer names |
| `Web/canvas/test/contract.mjs` | Boards and layer paths of the chat |
| `design/tools/tokens.mjs` | Tokens and SVG file names |
| The index tables in `docs/` | States of the app, also those that no flow shows |

- 244 components have no use by this rule (December 2026). Nearly all are states of the app, such as a failed dispatch, a hovered row or an offline host. They stay as long as the app has the state.
- Delete the definition with its `@variants` entry, the images only it used, and its name in the docs. Do not keep an archive file, because Git has it.
- Do not rename or move an exported part in passing.

## Size

Three numbers that mean different things:

- **Lines.** About 35% are closing brackets and blank lines that the formatter requires. Never strip or pack lines to look smaller.
- **Repeated source.** The same block written out in several places. Share it.
- **Layers of a board** once every part is filled in. This is what gets drawn. `companionMain` is 66 lines and 276 layers.

```sh
cat */*.elyx | wc -lc

layers='def walk($above): (.hidden or $above) as $hidden | $hidden, (.children[] | walk($hidden));
  [inputs.tree | if .type == "board" then .children[] else . end | walk(false)]
  | "\(length) layers, \(map(select(.)) | length) hidden"'
elyx tree screens/companion-main.elyx --ref companionMain --depth full | jq -nr "$layers"
for flow in flows/*.elyx; do elyx tree "$flow" --depth full; done | jq -nr "$layers"
```

A layer is hidden when it or any layer around it is, and it counts once. The tree of a whole file starts with the file itself, which is no layer.

| | Before the cleanup, `bc1167e` | After it, December 2026 |
| --- | --- | --- |
| Files, lines | 73, 76,618 | 94, 55,863 |
| Layers in all flows | 118,822 | 54,348 |
| Hidden layers | 47% | 1% |

A full window has about 280 layers, half of them the sidebar. The median flow frame has 105. If a new board goes far beyond a window or hides more than a few layers, show the panel alone or look for a lighter base. Boards that compare several windows, as in `flow-design-kit`, are the exception. `blocks/message-cards.elyx` and `blocks/new-task-panel.elyx` stay whole, because the contract and the Swift comments name their paths.

## Before you commit

1. Run `elyx normalize -w` on every file until nothing changes, one file per call, and read the diff. It sorts `remove(…)` entries by the state of the whole project, so files you did not edit can change their order.
2. Run `elyx diagnostics` for the whole project. It must report nothing.
3. Compare before and after in light and dark. Name the files that use your change too. A control also changes flows you did not edit, and glass shows its light and refraction only over content:

   ```sh
   elyx diff --base origin/design -o /tmp/design.html controls/menu.elyx flows/flow-bots.elyx
   elyx diff --base origin/design -o /tmp/design-dark.html --context appearance=dark controls/menu.elyx flows/flow-bots.elyx
   ```

4. Look at every flow you touched: what each link says (see above), labels, overlaps and spacing. If you swapped a board out, check that its state still shows somewhere: the flow that owns it, or a small board like `companionActivityWriting`.
5. From the repository root, run `make check-tokens`, `Scripts/check-architecture.sh` and `git diff --check`, and `npm run contract` in `Web/canvas`.
6. Update the tables in `design/elyx/AGENTS.md` and the indexes in `docs/` when a flow or a shared part changed.

Keep renders, reports and scripts outside the repository.
