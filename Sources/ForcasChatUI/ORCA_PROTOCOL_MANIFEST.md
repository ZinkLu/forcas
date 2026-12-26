# Orca Native Chat rendering contract

ForcasChatUI imports OrcaProtocol, SwiftUI, ImageIO and WebKit. The embedding app supplies ChatCallbacks, ChatComposerActions and QueueActions. No session, runtime client, file reader, credential, panel or navigation controller crosses this boundary.

Run `python3 Scripts/audit-chat-protocol.py /path/to/orca-repo` against a read-only Orca checkout on each update. It checks the three upstream unions, that Orca has every RPC method Forcas calls, worker RPC registrations, interactive capabilities, owner gates and background task fields against the local decoders, stream consumers, registry and this manifest. Local checks also run without a checkout. Extend the typed decoder, add a rendering rule and a fixture, then run `make check`. A new upstream type or an unreadable declaration fails the audit.

## Worker state and actions

`agentSession.history` supplies `backgroundTasks` and `subagentRoster`. Snapshot, reset and batch frames publish `backgroundTasks` at the top level. A missing field preserves state. Null clears it. The status summary carries a task array instead of the monitoring object.

The WebSocket handshake advertises `agent-session.background-task-stop.v1`, `agent-session.background-task-row-stop.v1`, `agent-session.background-task-child-views.v1` and `orchestration.person-approvals.v1`. `agent-session.commands-on-request.v1` makes the client ask for a chat's commands itself, `aiVault.chat-rows.v1` gives every past chat one row, and `bots.item-waiting.v1` with `bots.persistent-needs-you.v1` keeps the status and the count of a Bot's items as Orca stores them. `agent.launch.v2` lets `agent.launch` answer with a chat or a terminal, and Forcas opens either. For paired connections the host must separately grant `orchestration.paired-worker-approvals.v1` and `orchestration.paired-worker-dock-owner.v1` for their corresponding actions. A read-only probe can verify the first snapshot with an existing local pairing via `FORCAS_LOCAL_STREAM_PROBE=read-only make probe`.

- A visible session owns `workerDock`, `tasks`, `settledTasks`, `children` and `incomplete` independently of the parent turn. `orchestration.workerDockRead` seeds a cold visit or reads a detail window. `orchestration.workerDockSubscribe` publishes identities and details. `orchestration.sessionWorkers` supplies dispatch activity.
- `orchestration.workerApprovalsSubscribe` replaces the list at complete. `orchestration.workerApprovalsUnsubscribe` releases either subscription by request ID. `orchestration.approvalAnswer` uses the nested dispatch and approval IDs.
- Owner actions use `orchestration.workerDockStop` and `orchestration.workerDockAcknowledge`. Reports use `orchestration.workerDockResult`.
- A Worker opens in place of its parent chat. A chat is known from `orchestration.sessionWorkers`. Otherwise `orchestration.partyLocation` finds it, and `orchestration.partyOpen` resumes one whose terminal Orca closed. That starts a process, so only a click may call it. What can't be opened is read once with `orchestration.workerRead` and takes no messages. Forcas never moves Orca's own window for this.
- `orchestration.workerAutoClose` says when Orca closes a finished Worker. The countdown runs locally and `orchestration.workerKeepOpen` stops it. `orchestration.workerList` supplies the number on the notch for a whole host.
- `supportsTaskStop` and `supportsStopAll` gate separate background-scoped `agentSession.cancel` actions. Only current `commandDetailsAvailable` tuples authorize `agentSession.backgroundCommand`. Confirmed `agentSession.rewind` writes carry the original journal item ID, epoch and fence.

## Journal items

The root contract is `src/shared/agent-session/journal/agent-session-journal-types.ts` (AgentJournalItemBody). AgentJournalOrcaCardItem is declared in `src/shared/agent-journal-orca-card-items.ts`. Identity, revision, sequence and scope stay on the original journal item. Presentation parts have separate SwiftUI identities. Only an original request ID and revision may resolve a prompt.

| Journal kind | Swift presentation |
| --- | --- |
| `message` | Role and ordered NativeChatBlock fragments. User messages may carry skills, commands, goals, images or agent mail. |
| `tool-call` | ExecutionCard, including duration, exit status, preview, images and item details. |
| `diff` | ChatDiff. Counts exclude patch headers. File navigation is a host callback. |
| `approval` | ChatPromptView. Known plan and URL subjects, policy detail and provider choices. |
| `question` | QuestionStepper. Legacy choices and free text, grouped answers, optional steps and receipts. |
| `status` | ChatNotice, embedded cards, goal, usage, compaction, context boundary, warnings and errors. Legacy turnLifecycle uses the turn path. |
| `turn` | Live state, observed outcome and cancellation. An absent verdict never implies success. |
| `agent-start` | Started, Reopened or Follow-up with a worker chip, live dispatch state and Markdown task. Adjacent updates merge only for the same dispatch and scope. |
| `agent-handoff` | Handed off with the destination worker and Markdown task. |
| `automation-saved` | Saved automation name and change. |
| `tool-added` | Tool added, with setup delegated to Orca. |
| `wait-ended` | Wait and automation facts. |
| `automation-run-not-started` | Run, message and failure. Retry belongs to the original host. |
| `bot-item-note` | Item numbers, titles, changes and status. A `commented.question` shows Needs You or Answered when an up-to-date owner snapshot resolves the question. |

## Native blocks and roles

See `src/shared/native-chat/native-chat-types.ts` (NativeChatRole and NativeChatBlock).

| Native block | Renderer |
| --- | --- |
| `text` | UserBubble or ChatMarkdownView for user and assistant. ThinkingStrip for reasoning. System and tool roles use ChatNotice. Typed `from` metadata or a matching `mail-notice` source identifies trailing agent replies. UTF-16 ranges separate the subject, body and payload. `worker_done` reports use the original dispatch. |
| `tool-call` | Calls and `tool-result` pair by producer, attempt, turn and call ID. The timeline can revise either side. |
| `image-ref` | ChatPicture requests bounded, host-authorized bytes. It never opens a local path from prose. |
| `subagent-group` | Roster entries become agent cards in host order. |
| `subagent` | Name, state, role, model, effort, token total, live operation and latest message. The live strip keeps the latest state per child ID. |
| `background-task` | Provider label, state, token total, summary and error. Background tasks never add to the child-agent count. |

ChatMarkdown parses inline Markdown, code fences, lists, block quotes and GFM tables. Only assistant prose admits standalone visual and webhook directives from `src/shared/native-chat/visuals/native-chat-visual-directive.ts`. An incomplete streaming tail stays hidden. A visual must be a valid basename. At most eight 512 KiB visuals mount per message. `agentSession.readVisual` supplies the HTML to an isolated sandbox with no native bridge, local files, persistent storage or network loads. `agentSession.readVisualImage` supplies the pictures that the page names by path; they are put into the HTML as `data:` addresses before it is shown (`OrcaVisualImages`), and a missing one leaves a note. Pictures from the web are never fetched. A web or mail link opens in the browser only right after a click of a person. Its `error` tells a missing page (`not_found`, `not_a_file`, `outside_folder`, `session_not_found`) from one that is `too_large`; everything else can be tried again (`OrcaVisualPage`). A webhook directive carries a hook reference only.

## Bot cards

The source of truth is `src/shared/native-chat/bot-cards/native-chat-bot-card-kind.ts` (NativeChatBotCardKind) and its sibling native-chat-bot-card-fields.ts. ChatCardRegistry resolves aliases. ChatCardContent extracts only display fields. ProtocolCard shows host-owned setup and account actions through Open in Orca.

| Carrier | Registered kind | Presentation |
| --- | --- | --- |
| botMemoryUpdated | `memoryUpdated` | Counts only. Memory values stay private. |
| connectorOffer | `connectorOffer` | Source, workspace and access type. |
| botImportPlan | `importPlan` | Source, items, destinations and reasons. |
| botImportDone | `importDone` | Created items and paused schedules. |
| botRequest | `botRequest` | Subject, destination and refusal. |
| sent-session-request | `sentSessionRequest` | Question or handoff, recipient, subject and Open in Orca. |
| googleSetup | `googleSetup` | Google setup on the source host. |
| composioSetup | `composioSetup` | Composio setup on the source host. |
| botCreateOffer | `createOffer` | Bot proposal, purpose and agent. |
| toolAdded | `toolAdded` | Named tool and host setup. |
| ::orca-webhook | `webhook` | Host webhook details. |

Additional carriers include automationRun, automationResult, botContext, tidyUp, threadGoal, tookOver, forkedFrom, usageLimitTurnItemId and usage-limit failures. Opaque provider frames retain their ordinary text. Future unknown card names use a neutral card, display text and Open in Orca. They cannot trigger execution, file access, URL navigation, a fabricated approval or a guessed RPC.

## Interactions and subscriptions

| Surface | Orca contract and rule |
| --- | --- |
| History and activity | `agentSession.history`, `agentSession.subscribe`, `agentSession.item`, `agentSession.subscribeStatus`, `agentSession.subscribeTurnCompletions`, `agentSession.unsubscribe`. ChatTurnIndicator uses working, latestTurn, activity, reported time, worker count, tokens and incremental text. A batch without rows still counts: it can carry a live contextUsage push. |
| Approval | `agentSession.currentRequests` checks live prompt identity. `agentSession.respondToApproval` preserves original option IDs. allow_once, allow_always, reject_once and reject_always label the four intents. Unknown subjects and shortened requests stay host-only. |
| Question | `agentSession.respondToQuestion` sends optionId for a single legacy choice or ordered questionId, optionIds and other values as answers. See `src/shared/agent-session/requests/prompts/agent-session-question-answer.ts`. Skipping requires skippable. The final submission needs at least one answer. Resolved and cancelled receipts are read-only. |
| Composer | `agentSession.commands` supplies slash commands and skills. File suggestions use `files.searchPaths`. Skill references preserve host paths. Attachments use the host upload contract. |
| Models and permissions | `agentSession.options`, `agentSession.modelCatalog`, `agentSession.setOption` control model, effort, permissionMode, fastMode, serviceTier, interactionMode and thread goal. Choices are scoped to one draft and fenced by the current connection. |
| Context usage | The count and the window are measured apart, each stamped with capturedAt. `OrcaContextFacts` reads them from turn rows, latestTurn, the outer contextUsage of a live batch and the `agentSession.options` answer. `ChatContextLedger` keeps the newest of each, whichever way it arrived. A live push stands until the host sends null or the stream is reset or replaced. A context clear, contextFloor or a new journal epoch voids what came before. An estimate divides input, cache creation and cache read tokens by the newest window and leaves output out. An unknown or unrecognized count hides the ring. See `src/shared/agent-session/conversation-context/structured-agent-session-context-usage.ts`. |
| Delivery | `agentSession.send` carries a message or injects into a supported live turn. Queue adds queue-if-active. Stop uses `agentSession.cancel`. Operations in `agentSession.options.conversationCommands` use `agentSession.conversationCommand`. Compact accepts instructions and queueing only when supported. |
| Queue | OrcaQueueCard waiting, returned, dispatched and withdrawn states. Waiting agent mail appears in the transcript with host-authorized send, steer, edit, delete and resume actions. Only personal messages can be reordered. Edit requires `agentSession.queuedMessageEditHold`, then `agentSession.queuedMessageUpdate`. Send, remove and resume use `agentSession.queuedMessageSend`, `agentSession.queuedMessageDelete` and `agentSession.queuedMessagesResume`. The host publication supersedes unary receipts. |

## Around the transcript

ForcasCore makes these calls for the rest of the window. One `status.get` per connection tells what the host can do, and `OrcaHostCapabilities` shares the answer. A call whose capability is missing is not offered.

| Surface | Orca contract and rule |
| --- | --- |
| Commands and Skills | `agentSession.commands` is read when the `/` menu opens and after `commandsChanged`, for the picked Agent where supported. Streamed lists supersede earlier reads. `skills.discover` supplements the catalog. The menu keeps all matching commands and up to 500 matching Skills. Codex writes a Skill with `$`, Pi, OMP and Auggie with `/skill:`, every other Agent with `/`. |
| Command routing | `ChatCommandMenu` merges the catalog with session operations, model and effort selection, interaction modes and fork. Other Agent commands keep their spelling and arguments. Gemini and Antigravity use host compaction first, with `/compress` as a fallback only when explicitly reported and `/compact` is absent. |
| Past chats | When history is available, `/resume` and `/sessions` open it locally. Otherwise the Agent can supply these commands. `aiVault.listSessions` finds chats of the same Agent and workspace. `agentSession.reveal` brings back one that Orca still has. `aiVault.prepareSessionResume` and `agentSession.create` carry on one that ran in a terminal, with the Bot's permission in a Bot's folder. |
| Another Agent | `bots.agentChoices` and `agentSession.modelCatalog` ask the chat's own host. `agentSession.setTargetSelection` keeps the pick for every client. Every message, steer and queued message names its Agent in `targetSelection`, so a pick made in Orca's window is never inherited. |
| A Bot's items | `bots.items.owner.list` and `bots.items.owner.show` are read only while somebody looks, and again after `botsChanged`. `bots.items.owner.comment` answers with the question's `questionId`, and with a `requestId` that a repeat keeps. Older hosts get Open in Orca. A linked file opens only when `files.resolveTerminalPath` places it in the Bot's own folder. |
| Closing | `session.tabs.close` closes a chat. `session.tabs.reopenClosed` undoes it. Orca reopens the tab that anybody closed last, so the list read after it has to show the right one. |
| Adding a project | `repo.gitAvailable`, `repo.defaultCreateParent`, `files.browseServerDir` and `repo.checkCloneTarget` fill in the form. `repo.add` takes a folder that is there. `repo.clone` runs once, or `repo.cloneCancellable` where `repo.cloneCancel` can stop it. When its answer is lost, `repo.list` is searched for the path. `projectHostSetup.clone` is never used. |
| A new worktree | `repo.baseRefDefault`, `repo.searchRefs`, `repo.hooks` and `preflight.detectAgents` fill in the form. `worktree.create` names the repository, the branch and the decision about its setup. The answer has the branch Orca really made. A lost answer is asked for under the same request, where the host remembers it. |
| Starting an Agent | `agent.launch` opens a chat or a terminal, and `agent.launchReplay` tells what became of a launch whose answer was lost. Hosts that can't take the choice between the two get `agentSession.create` or `terminal.createAgentSession`. `bots.create` takes the Agent, its launch options and its permission. That permission goes along with everything started in the Bot's folder, and a host that can't carry it starts nothing. |
| Usage | `accounts.list` always sends `refreshUsage`, which is true only after a click. `accounts.subscribe` replaces asking while somebody looks. |
| Files | `files.readDir`, `files.stat`, `files.readChunk` and `files.writeIfUnchanged` serve the tree, the previews and the editor. |
| Uploads and downloads | They get a WebSocket of their own, because one slow write closes a whole connection. A download reads pieces of at most 512 KiB with `files.readChunk`, two at a time, and goes on after a lost connection. An upload finds a free name with `files.pathsExist` and makes folders with `files.createDirNoClobber`. Up to 50 MiB go through `files.uploadBegin`, `files.saveChunk` and `files.uploadCommit`, or end with `files.saveAbort`. Larger files go through `files.writeBase64Chunk` and `files.commitUpload` into a hidden `.forcas-upload-` file first. `files.delete` removes that file after a failure, if need be on the next connection. Every write names its computer in `expectedExecutionHostId`. A host without `files.mutation-ownership.v1` ignores that name, so it gets no upload. |

## Task lists

`src/shared/native-chat/input/task-lists/native-chat-task-list.ts`, `native-chat-task-list-state.ts` and `native-chat-task-list-frames.ts` define the plan strip above the composer. `OrcaTaskList` normalizes `TodoWrite` and `update_plan` snapshots, including complete Codex `notification:turn/plan/updated` system frames. `ChatTasks` shows historical snapshots in the transcript and renders the current plan once, above the composer. `ChatRow.dockedTasks` uses the newest successful root plan and clears on an explicit empty list. Malformed, clipped or failed calls cannot replace it. Child agent plans remain in their own history.

## Presentation and motion

Standalone transcripts and individual messages hide the assistant's terminal `NO_REPLY` marker and its streaming prefixes, following `src/shared/bot-quiet-result.ts`. Presentation never changes the journal. An embedding client that already filters bot conversations can set `ChatTurnIndicator.suppressBotMarkers` to false to preserve literal project replies. Empty quiet answers add no placeholder.

The host supplies `streamingItem` and an `InkAppend` with the newly arrived character count and a monotonic timestamp. Only a fresh, append-only suffix is animated. History, replacements, reduced motion and expired deltas draw at full opacity. The timeline follows content growth until the reader scrolls up. Explicit disclosure choices survive settling.

Only the host can execute `rewind`, `openWorker` and `stopWorker`. Without those optional capabilities the interface links back to Orca. A missing child stop capability cannot cancel the parent. The roster keeps provider tasks and subagents separate. Child messages open in their own sheet. Working uses a breathing amber ring. Reduced motion freezes the ring. Needs You uses a steady amber dot and Done & Unread uses a 4.5 pt ink dot.

## Offline rendering

`Resources/Render/` bundles two upstream distributions (`katex.min.js` and `mermaid.min.js`) as SwiftPM package resources copied into `Contents/Resources/Render` by `Scripts/build-app.sh`. The canvas loads KaTeX on demand with `trust: false`. `ChatRenderScripts` caches Mermaid and its host script from `Bundle.main` (packaged app) or `Bundle.module` (dev/test).

For Markdown fences, `ChatVisualRenderer` renders Mermaid in a shared, network-denied offscreen `WKWebView` and caches 2× snapshots by content, appearance and width. Failed renders leave the copyable code block in place. Opening a diagram uses the host window when available and the inline overlay otherwise.

HTML visuals with Mermaid and standalone diagrams run the same bundled library inside the opaque `VisualFrame` iframe. The host renders `.mermaid` and Markdown-generated `language-mermaid` blocks with `securityLevel: "strict"` and `htmlLabels: false`. The CSP still blocks CDN scripts, and the frame has no native message bridge.

| Distribution under the upstream checkout's node_modules | SHA-256 of the original minified file | License files in order |
| --- | --- | --- |
| `katex/dist/katex.min.js` (0.18.10) | `608ba65190845e9a9b6865ec75cd5d04fa9bc1ef86a6d23e6b01340d5f55eee3` | `katex/LICENSE` |
| `mermaid/dist/mermaid.min.js` (11.17.2) | `581ed7d74bd9048d0e3a91363927d72ef22942d7722546b27f7cc29e35390eb8` | `mermaid/LICENSE`, `dompurify/LICENSE` |

To regenerate each bundled script, verify the distribution, join its license files with LF and prepend `/*\n<licenses>\n*/\n` to the unmodified script, then save to `Sources/ForcasChatUI/Resources/Render/` and update the SHA-256 constants in `ChatRenderScripts.swift`. Run `ChatStreamPolishTests` to verify SHA-256 digests, offline MathML/SVG generation, and light/dark snapshot rendering.

Set `FORCAS_CHAT_STREAM_RENDER_DIR` to an absolute temporary directory and run `ChatStreamPolishTests.testRenderTranscriptSurfaces` to export both appearances at 2×.
