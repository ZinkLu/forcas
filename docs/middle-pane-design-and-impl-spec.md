# Forcas 中间栏设计与实现规范

这份文档给实现中间栏的工程师和 Agent 使用。它说明每个区域的外观和状态、要用的 Orca 接口、现有代码里必须修的缺陷，以及实施顺序。

三个来源各管一件事：

| 来源 | 决定什么 |
| --- | --- |
| `design/elyx/` | 外观、尺寸、文案和状态。规则写在 `design/elyx/AGENTS.md`，与本文冲突时以它为准 |
| Orca 源码 | 协议。本文只收录在审计版本里逐行核对过的接口和字段 |
| 本文 | 两者怎么对应、现有代码差在哪里、先做什么 |

动手前先读第 0、1、2、4、7 节，再按要做的区域查第 3、5、6 节。

---

## 0. 基线与约定

### 0.1 审计基线

| 项 | 值 |
| --- | --- |
| 设计基线 | `5c089de`（`ZinkLu/elyx-middle-pane-base`），左侧栏已验收 |
| Forcas 代码 | `501e8cdae1b538725e95360dd766af26f33a2452`。`Sources/` 和 `Tests/` 到 `5c089de` 没有变化，本文的 Swift 行号对两个版本都有效 |
| Orca 审计版本 | `50dd64bfd0736a25d0fc39fb76cee4269d207ae2`，v1.4.214，2026-12-22 |
| Orca 复查版本 | `13691a1b83049a57529ecb9723d2f6963c21a088`。本文引用的文件里只有 `bot-launch-sync.ts` 和 `structured-agent-session-queued-target-commit.ts` 有小改动，结论不变 |
| 最低系统 | macOS 14，对应 Safari 17 的 WebKit |

### 0.2 写法

- `Sources/…`、`Tests/…`、`Scripts/…`、`design/…` 是本仓库路径。`orca:` 开头的是 Orca 仓库路径，行号以审计版本为准。
- `blocks/activity-stack.elyx#activityStack` 表示这个 Elyx 文件里的导出符号，路径从 `design/elyx/` 算起。
- 协议结论都来自源码，**没有对真实主机调用过**。体积和性能数字是在 Linux 上的 Chromium 里测的，不代表 WKWebView。其他没有验证的内容会写明“未验证”。

### 0.3 用词

| 用词 | 含义 |
| --- | --- |
| Agent | 在会话里执行任务的程序，例如 Codex、Claude。界面一律写 Agent。协议和部分源码把它叫 harness |
| Worker | 父会话通过 Orca 派出的独立任务，有自己的 `dispatchId`。Agent 自带的 subagent 不是 Worker |
| 父会话 | 派出 Worker 的那个会话 |
| Main Chat | Bot 的主会话，满足 `bot.chatSessionId === sessionId`。Orca 界面叫 Home Chat |
| Task Item | Bot 的任务条目，接口是 `bots.items.*` |
| 轨迹条 | Activity Stack，把连续的中间步骤收成一条的组件 |
| 预选 | 会话上记录的“下一条消息用哪个 Agent”，字段是 `stagedTargetSelection` |
| owner | 通过 WebSocket 配对的客户端身份。Orca 把它当作本人 |
| 固定区 | 输入框，以及它上方的审批、任务和队列 |

### 0.4 已定的决定

下面这些来自用户确认过的要求，实现时不要重新讨论。

| 主题 | 决定 |
| --- | --- |
| 分工 | 消息区换成透明的 `WKWebView` + React。窗口、侧栏、Header、弹层、终端、预览窗和**输入框**保持原生 |
| 协议 | Swift 是唯一的协议客户端。网页拿不到任何令牌、主机地址或 RPC 通道 |
| 动效 | 网页里由脚本或关键帧驱动的动效按 60 fps 验收，滚动跟随屏幕刷新率 |
| 虚拟列表 | MVP 不做。首屏只画最近 10 到 20 轮，保证跨段选择不断 |
| 终端 | 跟随外观。浅色默认 Builtin Tango Light，深色沿用现有的 `#07080B` 画布 |
| 代码高亮 | 只有 GitHub Light 和 GitHub Dark，编辑器和聊天代码块共用 |
| Worker | 数量只数正在运行的 Worker。Header 上没有 Needs You 标记。点一行就在中间栏打开 |
| Task Item | 在卡片里直接回答，不用跳到 Orca |
| Header | 没有靶心图标、没有 Usage、没有独立的 Worker 横条。标题菜单里没有 Needs You 分组 |
| 关闭 | 一律写 Close，不写 Stop。关闭 Bot 会话不会停止它的后台任务 |
| 麦克风 | 输入框没有麦克风 |

下面这些是设计时补上的，画板已经按它们画好，但**没有逐条和用户确认过**。要改的话先改 Elyx，再改本文。

| 主题 | 决定 | 原因 |
| --- | --- | --- |
| Open in Orca | 只留在三处：More 菜单；主机太旧、不能在这里回答的 Task Item；只有 Orca 能完成的步骤（登录、连接器、导入、被挡住的自动化、主机拒绝的 Rewind、来自 Bot 或配对服务器的请求、已过期或属于别人的审批） | 能在这里做完的事都不离开 Forcas |
| 等人决定的 Worker | 不计入数量，也不在下拉里。入口是派发卡片和输入框上方的审批 | 数量只报正在运行的 |
| 没有 Close 的视图 | Main Chat 和 Worker 视图的 More 里没有 Close | Main Chat 不能删除。关掉 Worker 的会话会让它停下 |
| `⌘W` | 依次关菜单、关文件、从 Worker 返回、关会话、隐藏窗口，见 5.2 | 现在的版本没有关会话这一步 |
| 撤销 | 关闭后显示 “Chat closed · Undo” 6 秒 | `⌘W` 容易误按，Orca 有恢复标签的接口 |
| 切换器的位置 | 紧跟在权限后面，空闲和运行时都在同一处 | 运行中也能切换，按钮不该跟着一轮的开始和结束左右移动 |
| Keep Open | Worker 完成后，Header 右侧显示它和倒计时 | Orca 约 2 分钟后自动关闭 Worker 的终端 |
| 队列没有 Pause | 运行时每条消息可以 Steer，主机扣住队列时显示 Resume，见 5.10 | 基线画了 Pause，但 Orca 没有暂停队列的接口，应用也从来没有显示过它 |

---

## 1. 架构边界与 MVP 技术栈

### 1.1 原生和网页怎么分

| 区域 | 技术 | 位置 |
| --- | --- | --- |
| 窗口、红绿灯、刘海、磁吸 | AppKit + SwiftUI | `Sources/Forcas/`，本次不改 |
| 侧栏 240 pt 和窄栏 36 pt | SwiftUI | 设计已验收，本次不改 |
| Header 和它的下拉 | SwiftUI | `Sources/Forcas/Workspace/SheetHeader.swift`、`ContextActions.swift`、`PortPopover.swift` |
| **消息区** | 透明 `WKWebView` + React | 新增 `Sources/ForcasChatUI/Canvas/ChatCanvas.swift`（建议名） |
| 输入框、附件、队列、`@` 和 `/` 菜单、输入法 | SwiftUI + AppKit | `Sources/ForcasChatUI/Composer/`，共 2,024 行，保留 |
| Worker 审批、根任务摘要 | SwiftUI | `Sources/ForcasChatUI/Transcript/WorkerApprovals.swift`、`ChatTasks.swift` |
| Agent 切换器 | SwiftUI | 新增 `Sources/ForcasChatUI/Composer/HarnessSwitcher.swift` |
| 终端 | GhosttyVt + SwiftUI `Canvas` | `Sources/ForcasCore/Terminal/`、`Sources/Forcas/Terminal/` |
| 文件编辑器 | CodeMirror 6，独立 `WKWebView` | `Sources/Forcas/Files/CodeEditor.swift`。第 5 步并入画布 |
| 预览窗 | `NSWindow` + 沙盒 `WKWebView` | 新增 `Sources/Forcas/Workspace/PreviewWindow.swift` |
| 文件抽屉 | SwiftUI | `Sources/Forcas/Files/FileTree.swift` |

三条边界：

1. **玻璃只画在原生层。** 网页用半透明纯色。`backdrop-filter` 能不能采到 WebView 下面的原生层未验证，不要依赖它。网页里的悬停浮卡用 94% 不透明的 `surface.popover`。
2. **分段在 Swift 里做。** 哪些步骤进同一条轨迹条、哪些卡片会断开它，由 `ChatRow.sections`（`Sources/ForcasChatUI/Transcript/ChatRegistry.swift:131`）决定。它是纯函数，已有 `ForcasChatUITests` 覆盖。网页只画收到的行。
3. **一个窗口一个画布。** 一个 `WKWebView` 不能同时出现在两个窗口。刘海下的临时聊天在 MVP 里继续用原生 `ChatTranscript`。

### 1.2 Target 归属

根目录 `AGENTS.md` 的四个 target 边界不变：

| Target | 本次新增 | 限制 |
| --- | --- | --- |
| `OrcaProtocol` | 新字段的解析、能力标志、请求参数 | 不能引入 AppKit、SwiftUI、WebKit。载荷只用 `JSONValue` |
| `ForcasCore` | 打开 Worker、提交答案、切换 Agent、清理缓存的流程 | 不能引入 AppKit、SwiftUI、WebKit |
| `ForcasChatUI` | 画布宿主、分段、Agent 切换器 | 可以用 WebKit，**不能依赖 `ForcasCore`**。所有操作经过 `ChatCallbacks` |
| `Forcas` | Header、预览窗、菜单 | 不写协议调用 |

- 画布源码放 `Scripts/Canvas/`，产物放 `Sources/ForcasChatUI/Resources/Canvas/`，并在 `Package.swift` 的 ForcasChatUI 资源里加 `.copy("Resources/Canvas")`。做法照搬 `Scripts/build-editor.sh`：`npm ci --ignore-scripts`、精确版本号、esbuild 目标 `safari17`、随包附 `Licenses.txt`，产物提交进仓库。
- 这些 JavaScript 依赖只在构建时使用，不违反“零第三方 SPM 依赖”。
- 新用到的 RPC 要登记到 `Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md`，并通过 `make audit-chat`。

### 1.3 依赖

体积是 esbuild 压缩后的大小，括号里是 gzip。版本是体积测量时用的，落地时写死精确版本。

| 包 | 测量版本 | 用在哪里 |
| --- | --- | --- |
| `react`、`react-dom` | 19.3.1 | 画布框架 |
| `@radix-ui/react-collapsible` | 1.2.6 | 轨迹条、思考、任务、diff 的展开 |
| `@radix-ui/react-hover-card` | 1.3.1 | 轨迹条和步骤的速览卡、预览入口的小图 |
| `@radix-ui/react-tooltip` | 1.5.1 | 图标按钮的提示 |
| `@formkit/auto-animate` | 0.11.0 | 新步骤加入时，其他图标让位 |
| `streamdown`，只引 `streamdown/core` | 2.8.3 | 流式 Markdown、未闭合语法修补、逐词渐入 |
| `@streamdown/cjk` | 1.0.7 | 中文标点旁的加粗。不加它，`**加粗。**后面` 不会生效 |
| `use-stick-to-bottom` | 1.1.6 | 跟随最新消息 |
| `lucide-react` | 1.95.0 | 图标，按需引入 |
| CodeMirror 6 + `@lezer/highlight` | 见 `Scripts/Editor/package.json` | 编辑器和聊天代码块共用解析器 |

| 包组 | 体积 |
| --- | --- |
| 首屏 `chat.js` | 745 KB（240 KB） |
| 懒加载 `code.js`，含高亮和编辑器 | 717 KB（253 KB） |
| 现有 `editor.js`，第 5 步后删除 | 719 KB |

不引入：

| 包 | 原因 |
| --- | --- |
| `motion` | 多约 100 KB。它的高度动画由脚本逐帧执行，在 WKWebView 里不会更顺 |
| Shiki | 两套 GitHub 主题就要 2.3 MB，且与编辑器各用一套解析器 |
| Base UI | 6 个原语 218 KB，Radix 只要 131 KB |
| 完整的 `streamdown` | 多出原始 HTML 解析，不需要 |
| 虚拟列表库 | 会移除屏幕外的行，跨段选区会断 |

Radix 只提供行为和键盘操作，不带样式。外观全部来自第 2 节的 Elyx 样式。

### 1.4 画布接口

Swift 到网页只有一个入口。一次只有一批在途，上一批执行完再发下一批，期间的变化先在 Swift 里合并。

```ts
window.forcas.apply({
  session: string,   // 会话 ID
  rev: number,       // 递增。网页丢弃比当前小的 rev
  ops: Op[]
})

type Op =
  | { op: "reset", rows: Row[], open: Record<string, boolean>, older: boolean }
  | { op: "upsert", row: Row, after?: string }               // 不写 after 就追加到末尾
  | { op: "append", id: string, base: number, text: string } // base 是网页应当已有的长度，对不上就请求重发
  | { op: "remove", id: string }
  | { op: "prepend", rows: Row[], older: boolean }           // 更早的记录，阅读位置不动
  | { op: "asset", key: string, src: string | null, width: number, height: number }
                                                             // 图片、公式、图表。src 是 data: 地址，null 表示读取失败
  | { op: "environment", theme: "light" | "dark", contrast: boolean, solid: boolean,
      reduceMotion: boolean, column: number, top: number, bottom: number }

type Row =
  | { kind: "user", id: string, text: string, images: ImageRef[], at: number, rewind: boolean }
  | { kind: "stack", id: string, state: StackState, steps: Step[], ms: number }
  | { kind: "answer", id: string, markdown: string, streaming: boolean }
  | { kind: "taskItem", id: string, uid: string, number: number, title: string, state: TaskItemState,
      question?: Question, answer?: string, at?: number }
  | { kind: "approval" | "question", id: string, state: string, body: unknown }
  | { kind: "dispatch" | "report", id: string, dispatchId: string, body: unknown }
  | { kind: "visual", id: string, file: string, title: string, format: string }
  | { kind: "divider", id: string, type: "harness-switched" | "model-switched" | "forked" | "cleared", text: string }
  | { kind: "receipt" | "notice" | "changes" | "card", id: string, body: unknown }

type StackState = "running" | "done" | "failed" | "stopped"
type Step = { id: string, kind: StepKind, verb: string, target?: string, result?: string,
              state: StackState, ms?: number, detail?: unknown }
type StepKind = "thought" | "read" | "search" | "edit" | "run" | "web" | "mcp"
              | "subagent" | "tasks" | "text" | "compaction"
```

- 轨迹条的 `id` 用第一步的 `itemId`，新步骤加入时不变，展开状态才不会丢。
- `StepKind` 由 `ToolRun.displayName`（`Sources/ForcasChatUI/Transcript/ActivityCards.swift:149`）扩展而来。
- `body: unknown` 是示意，落地时为每种卡片写出具体类型。

网页到 Swift 用 `window.webkit.messageHandlers.canvas.postMessage(JSON.stringify(…))`。Swift 只认下表的动作，逐个校验参数，其余丢弃。

| `action` | 参数 | Swift 落点 |
| --- | --- | --- |
| `answerItem` | `uid`、`questionId`、`text`、`requestId` | 新增 `ChatCallbacks.answerItem` |
| `decide` | `itemId`、`optionId` | `decide` |
| `answerQuestion` | `itemId`、`answers[]` | `answer` |
| `openWorker` | `dispatchId`、`messageIds?` | `openWorker(WorkerLink)` |
| `openPreview` | `file`、`title` | 新增 `ChatCallbacks.openPreview`，由 `PreviewWindow` 打开 |
| `openFile` | `path`、`line?` | `openFile` |
| `openLink` | `url` | `openURL`，只放行 `https`、`http`、`mailto` |
| `copy` | `text` | `copy` |
| `loadOlder` | `session` | `earlier` |
| `asset` | `key`、`kind`（`image`、`math`、`mermaid`）、`text?`、`width?` | `loadImage` 或 `ChatVisualRenderer`，结果用 `asset` 发回 |
| `detail` | `itemId` | `viewDetails`，读取完整输出 |
| `rewind` | `itemId` | `rewind` |
| `disclosure` | `key`、`open` | `disclosures` |
| `openOrca` | `itemId` | `openOrca` |
| `painted` | `session`、`rev` | 切换会话时撤下旧画面 |
| `resync` | `session` | 重新发一次 `reset` |

`ChatCallbacks` 在 `Sources/ForcasChatUI/Transcript/ChatCallbacks.swift:18`。

**公式和图表。** MVP 继续由 `ChatVisualRenderer`（`Sources/ForcasChatUI/Visual/ChatVisualRenderer.swift`）离屏渲染成图片，再传进画布。画布稳定后，改为在页面里按需加载现有的 `katex.min.js` 和 `mermaid.min.js`，并停用这个离屏 WebView。

**切换会话。** 保留旧画面，等网页回报 `painted` 再换。隐藏的页面不会触发绘制回调，所以加 300 ms 兜底。

**进程退出。** 在 `webViewWebContentProcessDidTerminate` 里重新加载并重发当前会话。`CodeEditor` 已有同样的处理。

### 1.5 安全

消息区会显示模型输出和文件内容，按不可信内容处理。

- 只用 `loadFileURL` 加载包内页面。CSP 沿用 `Sources/Forcas/Resources/Editor/index.html:5` 的写法：`default-src 'none'`、`connect-src 'none'`，画布只多开放 `img-src data:`。
- 拦截一切导航，参照 `Sources/Forcas/Files/CodeEditor.swift:134`。链接只能经 `openLink` 由 Swift 打开。
- 校验消息来源：同一个 `WKWebView`、主框架、包内页面地址、大小上限。参照 `CodeEditor.swift:162`。
- Markdown 里的原始 HTML 一律转义。Streamdown core 默认如此，并会拦截 `javascript:` 链接。
- 图片先由 Swift 读好，以 `data:` 传入。以后可换成 `WKURLSchemeHandler`。
- Agent 生成的 HTML 预览**不进画布**，继续在独立的沙盒 WebView 里打开，见 3.9。
- 不把令牌、主机地址、完整的主机路径写进页面、日志或 `OSSignposter`。

### 1.6 透明、主题与尺寸

- **透明**：首次加载前执行 `webView.setValue(false, forKey: "drawsBackground")`。这是私有接口，集中封装在一处。macOS 26 起改用 SwiftUI 公开的 `webViewContentBackground`。
- **主题**：Swift 设置 `document.documentElement.dataset.theme`，页面不重新加载。CSS 变量由 `elyx tokens` 生成，浅色和深色各一套，见第 2 节。
- **辅助功能**：Increase Contrast、Reduce Transparency、Reduce Motion 由原生读取，经 `environment` 传入。
- **底部留白**：输入框是原生的，网页不知道它有多高。固定区高度变化时传 `bottom`，网页据此设置 `padding-bottom`，并保持阅读位置或继续跟随。
- **列宽**：消息区左右各 16 pt，正文宽 592（标准窗口）、652（窄栏）、848（居中放大）、600 和 660（打开文件抽屉时）。

### 1.7 动效

| 动效 | 规格 | 实现 |
| --- | --- | --- |
| 新步骤加入轨迹条 | 180 ms ease-out，透明度 0 到 1，缩放 0.8 到 1，右侧文字平移 20 pt | CSS 关键帧 + auto-animate |
| 正在运行的图标 | 1.5 s 往返，透明度 100% 到 35% | CSS 关键帧 |
| 速览卡 | 停留 300 ms 后出现，移开 120 ms 后消失。出现时 140 ms，上移 4 pt。同一条上换图标时 0 延迟 | Radix HoverCard |
| 轨迹条展开和收起 | 220 ms ease-out。列表裁剪展开，下方内容用 `transform` 平移 | Radix Collapsible + CSS |
| 回答后卡片收成一行 | 220 ms，裁剪加透明度 | CSS |
| 流式文字 | 每个词 180 ms，从 0 透明、1.8 pt 模糊、下移 1.5 pt 落定。长回复自动关闭 | Streamdown `animated` |
| 预览页出现 | 180 ms 淡入 | 原生 |
| 发送和停止按钮互换 | 180 ms | 原生 |

- 只动 `opacity` 和 `transform`。展开高度时裁剪容器，不要逐帧改动下方内容的布局。
- 离开屏幕的循环动画要暂停。
- Reduce Motion 打开时直接换到终态，呼吸动画停在完整状态。
- 逐词淡入会让每个词多一个合成层。如果实机掉帧，改成 Orca 的做法，只过渡文字颜色（`orca:src/renderer/src/components/native-chat/markdown/native-chat-markdown.css:98`）。

### 1.8 性能验收

| 项 | 目标 | 怎么测 |
| --- | --- | --- |
| 动效 | 稳定 60 fps：95% 的帧间隔不超过 20 ms，没有超过 50 ms 的帧 | 在页面里用 `requestAnimationFrame` 记录 10 秒。场景：流式输出、连续加入 10 个步骤、展开 24 步的轨迹条 |
| 滚动 | 跟随屏幕刷新率 | Instruments 的 Core Animation 模板 |
| 单次流式更新 | 中位不超过 5 ms | 画布内打点。原型在 Chromium 里是 3.1 ms |
| 切换会话 | 首屏 10 到 20 轮，200 ms 内可读 | 从发出 `reset` 到收到 `painted`。原型一次挂载 50 轮要 387 ms，200 轮要 1,346 ms，所以必须分批 |
| 内存 | 画布进程常驻不超过 150 MB，打开编辑器后不超过 200 MB | 活动监视器。只测过脚本堆是 14 到 31 MB |
| 跟随 | 离底部 48 pt 以内才跟随，回到 4 pt 以内恢复 | 手动滚动加自动化 |

这些是验收目标，不是已有的测量结果。WKWebView 的帧率和内存要在 Mac 上第一次跑通后先量一次。

只重画最后一块：已完成的段落不再解析。更早的轮次在空闲时补上，补完前不改变阅读位置。

### 1.9 系统版本

最低支持 Safari 17。下面的能力只能当增强，不能当前提：

| 能力 | 最低版本 | 没有时 |
| --- | --- | --- |
| `@starting-style` | 17.5 | 用关键帧 |
| `content-visibility: auto` | 18 | 首屏本来就只画 20 轮 |
| `field-sizing` | 26.2 | 网页里的自定义回答用自动增高的 `textarea` |
| 高度从 0 到 `auto` 的过渡 | 正式版没有 | 用 Radix 提供的内容高度变量 |

---

## 2. 样式真源与双向挂链

### 2.1 从 Elyx 取样式

不要目测截图，也不要手抄颜色。在 `design/elyx/` 里运行：

```sh
elyx tree   blocks/activity-stack.elyx --ref activityStack --depth full     # 结构、resolvedSize、doc、meta
elyx css    blocks/activity-stack.elyx --ref activityStack --format json    # 每层的 CSS，带变量名
elyx css    blocks/activity-stack.elyx --ref activityStack --format json --context appearance=dark
elyx tokens tokens/colors.elyx                                              # 颜色变量，两个主题
elyx render blocks/activity-stack.elyx --ref activityStack --no-annotations --scale 2 -o /tmp/strip.png
```

`elyx css` 的一条规则：

```json
{ "className": "activityStack", "name": "activityStack",
  "declarations": [
    { "property": "height", "value": "var(--elyx-size-subrow-h, 28px)" },
    { "property": "gap", "value": "8px" },
    { "property": "background", "value": "var(--elyx-surface-sheet-subtle, rgb(245 247 251 / 1))" },
    { "property": "border-radius", "value": "var(--elyx-radius-sm, 8px)" },
    { "property": "padding", "value": "0px 8px 0px 4px" } ],
  "target": { "filePath": "…", "sourceRef": "activityStack", "overridePath": "" } }
```

- 深色下变量名不变，只有后备值变。网页用同一份规则，切换 `data-theme` 就行。
- 变量名是 `--elyx-<组>-<名字>`，例如 `ink.agent-icon` 对应 `--elyx-ink-agent-icon`。
- `font-family` 不要照抄。导出的 `"PingFang SC"` 和 `"Menlo"` 只是设计文件渲染时用的字体。网页里界面文字写 `-apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif`，等宽写 `ui-monospace, "SF Mono", Menlo, monospace`，与编辑器现有写法一致。原生用系统字体。
- 数字、时长和计数加 `font-variant-numeric: tabular-nums`，原生用 `.monospacedDigit()`。
- 弹层有两层底。`panel` 是取背景的玻璃层，只在原生画。`frostPass` 是 94% 的 `surface.popover`，网页里只画这一层。
- `elyx tokens` 的每一项有 `name`、`rootScope`、`value` 或 `alias`，深色项带 `context.appearance: "dark"`。用它生成 `Scripts/Canvas/tokens.css`，浅色写进 `:root`，深色写进 `:root[data-theme=dark]`。**生成结果要提交**，这样构建不需要安装 Elyx。
- `filePath` 是绝对路径，不要把 `--format json` 的输出提交进仓库。
- 原生侧的颜色在 `Sources/ForcasChatUI/Theme/`，也以 `elyx tokens` 为准核对。

### 2.2 双向挂链

`meta.code` 的格式沿用 `elyx-code` 规范。这份规范没有装在本次使用的机器上，所以代码一侧的注释格式由本节定义。以后装上了，如果写法不同，以它为准并统一替换。

设计到代码：组件的 `meta.code` 写 `路径#符号`。还没有实现的加 ` (new)`。

```elyx
export harnessMenu = frame {
  meta: {
    code: "Sources/ForcasChatUI/Composer/HarnessSwitcher.swift#HarnessMenu (new)",
    models: "agentSession.modelCatalog {agent, sessionId}"
  },
```

代码到设计：在对应类型或组件上方写一行注释。

```swift
// elyx: blocks/harness-menu.elyx#harnessMenu
struct HarnessMenu: View {
```

```tsx
// elyx: blocks/activity-stack.elyx#activityStack
export function ActivityStack(…) {
```

规则：

1. 实现完成后去掉 `meta.code` 里的 ` (new)`。改名或移动文件时两边一起改。
2. `meta` 里的 `rpc`、`read`、`submit`、`motion`、`fps`、`primitive`、`web` 等键是给实现者的说明，用 `elyx tree` 读取。
3. 改动外观先改 Elyx，再改代码。提交前在 `design/elyx/` 运行 `elyx normalize -w <文件>` 和 `elyx diagnostics`，结果必须是 0 errors、0 warnings。
4. React 组件可以用 `elyx code preview` 渲染成图片，也可以把 `.tsx` 直接放到画板上和设计稿并排比较，见 `elyx man code`。

---

## 3. Orca 协议契约

### 3.1 身份与主机能力

连接方式决定 Orca 把 Forcas 当成谁：

| 连接 | 身份 | 能做什么 |
| --- | --- | --- |
| 本机 Unix socket + `authToken` | 等同 agent | 只有一问一答。流式调用只放行 `browser.screencast` |
| 配对后的 WebSocket | owner | 可以订阅，也可以执行只限 owner 的操作，例如回答 Task Item、停止 Worker |

依据：`orca:src/main/runtime/rpc/server/runtime-rpc-request-admission.ts:64`、`:100`；`orca:src/main/runtime/rpc/callers/rpc-caller-identity.ts:20`、`:25`、`:38`；`orca:src/main/runtime/rpc/methods/bots-caller-gates.ts:9`。

Forcas 先用 Unix socket 取得配对信息，再升级到 WebSocket（`Sources/ForcasCore/Store/ForcasStore.swift:655`）。**本文所有新调用都走升级后的连接。** 只有 Unix socket 时，把提交类操作显示为离线，不要尝试发送。

Orca 对请求做严格校验，旧主机遇到不认识的字段会拒绝整个请求。所以每个新字段都要先查 `status` 返回的 `capabilities`，解析在 `OrcaModelCapabilities`（`Sources/OrcaProtocol/Wire/ChatModels.swift:142`）。需要新增的标志：

| 能力 | 允许什么 | 没有时 |
| --- | --- | --- |
| `agent-session.switch-provider.v2` | `agentSession.send` 带 `targetSelection` 和 `optionsAgent` | 不带这两个字段。切换器里其他 Agent 变暗，底部写 “Update Orca on lab-1 to switch Agents” |
| `agent-session.staged-target-selection.v1` | `agentSession.setTargetSelection`，读取 `stagedTargetSelection` | 选择只留在本机，发送时带上 |
| `bots.item-comment-question-id.v1` | 回答时带 `questionId` | 卡片只显示 Open in Orca |
| `bots.item-comment-request-id.v1` | 回答时带 `requestId` | 不带。发送失败后先重读 item，再决定要不要重发 |
| `bots.item-comment-skipped.v1` | 多题时带 `skipped` | 不显示 Skip |
| `orchestration.worker-keep-open.v1` | `orchestration.workerAutoClose` 和 `workerKeepOpen` | 隐藏 Keep Open |

能力定义在 `orca:src/shared/agent-session/capabilities/agent-session-runtime-capabilities.ts:186`、`:189`，`orca:src/shared/bot-runtime-capabilities.ts:44`、`:49`、`:61`，`orca:src/shared/orchestration/orchestration-runtime-capabilities.ts:24`。

远端会话的 Agent、模型、文件和终端，都要向**会话所在的主机**查询。两台机器安装的 Agent、账号和模型可能不同，不能用本机列表代替。

### 3.2 Worker：列表、打开、保留与停止

#### 数据从哪来

两个接口按 `dispatchId` 合并。Forcas 都已经接入。

| 接口 | 给什么 | 怎么更新 |
| --- | --- | --- |
| `orchestration.workerDockSubscribe` | 状态、标题、Agent、能不能停止 | 订阅流 |
| `orchestration.sessionWorkers` | 打开所需的定位信息，最近 50 个 | 收到 `orchestrationSessionWorkersChanged` 后重读 |

```jsonc
// orchestration.workerDockSubscribe
{ "party": "orca_session_id:<sessionId>", "includeRows": true, "currentOnly": true }

// 快照里 rows[] 的一行。identities[] 有全部行的状态，rows[] 可能分页
{ "kind": "worker", "id": "…", "dispatchId": "ctx_…", "source": "…",
  "name": "Atlas", "title": "Profile history loading", "agent": "codex", "model": "gpt-5",
  "state": "running", "startedAt": 1766389000000, "changedAt": 1766389120000, "reason": null,
  "progressNote": "Running the load tests", "settlement": null, "resultId": null,
  "stoppable": true, "ownerActionsAvailable": true }

// orchestration.sessionWorkers。session 是裸 ID，没有前缀
{ "session": "<sessionId>" }

// workers[] 的一行
{ "dispatchId": "ctx_…", "taskId": "task_…", "runId": "…", "title": "Profile history loading",
  "agent": "codex", "state": "working", "activity": "working", "pendingQuestion": false,
  "liveness": "live", "host": "local", "hostEnvironmentId": null, "worktreeId": "…",
  "address": "…", "paneKey": null, "chatSessionId": "<workerSessionId>",
  "startedAt": 1766389000000, "settledAt": null }
```

- `state` 共 11 种：`starting`、`running`、`waiting`、`saving`、`failed`、`unexpected`、`stopping`、`unavailable`、`needs-you`、`idle`、`coordinator`。
- `kind` 有 `worker`、`agent`、`command`、`workflow`、`monitor`、`unknown`。旧主机不发，按 `worker` 处理。
- `sessionWorkers` 的 `state: "working"` 只表示派发还没结束，Worker 等人回答时也是这个值，**不能用来计数**。
- 快照里的 `elsewhere[]` 是别的会话在跑的 Worker，不计入本会话。

依据：`orca:src/shared/orchestration/dock/worker-dock.ts:22`、`:37`、`:88`；`orca:src/shared/orchestration-session-workers.ts:22`；`orca:src/main/runtime/rpc/methods/orchestration/worker-dock-methods.ts:127`；`orca:src/shared/remote-runtime/session-graph/runtime-client-events.ts:85`。

#### 计数规则

Header 的数字和下拉列表用同一个条件：`kind == worker`，并且 `state` 是 `running`、`starting` 或 `stopping`。这与 Orca 自己的算法一致（`orca:src/renderer/src/components/native-chat/tools/tasks/dock/worker-dock-summary.ts:71`），只是多了 `kind` 这一条。

| 情况 | 数字 | 列表 | 用户从哪里看到它 |
| --- | --- | --- | --- |
| `running`、`starting`、`stopping` | 计入 | 有一行，带运行环 | Header 下拉 |
| 等人决定：`needs-you`、`waiting` | 不计 | 不显示 | 派发卡片上的 Needs You，以及输入框上方的审批 |
| `unavailable` | 不计 | 留在原位，变暗，不带环 | Header 下拉。只剩这种行时数字为 0，整段隐藏 |
| `failed`、`unexpected`、已结束 | 不计 | 不显示 | 消息区的汇报气泡 |
| subagent、命令、监控 | 不计 | 不显示 | 轨迹条和后台任务卡片 |

数字为 0 时整段隐藏，右边的按钮不移动。超过 99 写 `99+`。

终端没有自己的 Worker 数量：Orca 把 Worker 挂在聊天会话上（`orca:src/main/runtime/orchestration/dock/worker-dock-source.ts:24` 要求 `orca_session_id:` 开头）。单独打开的终端不显示这一段。从父会话进入的 Worker 终端会显示，因为那是父会话的列表。

#### 在中间栏打开

按顺序尝试，前一步成功就停：

| 顺序 | 条件 | 调用 | 结果 |
| --- | --- | --- | --- |
| 1 | `chatSessionId` 非空 | `agentSession.history` + `agentSession.subscribe` | 实时会话，可以发消息 |
| 2 | 终端还开着 | `orchestration.partyLocation`，再用 `terminal.multiplex` 绑定 `handle` | 实时终端，可以输入 |
| 3 | 终端被 Orca 自动关闭 | `orchestration.partyOpen` | 在新终端里恢复原对话。**会真的启动一个进程**，只能由用户点击触发 |
| 4 | 都找不到 | `orchestration.workerRead` | 只读记录，标 Read-only 和主机名 |

```jsonc
// orchestration.partyLocation 与 partyOpen 的参数相同
{ "address": "dispatch:ctx_…" }

// 返回
{ "location": { "kind": "chat", "sessionId": "…", "worktreeId": "…" } }
{ "location": { "kind": "terminal", "handle": "term_…" } }                          // 有 environmentId 时终端在另一台主机
{ "location": null, "lost": "terminal", "pairedServer": "…" }

// orchestration.workerRead
{ "dispatch": "ctx_…", "source": "auto", "limit": 200 }
// 返回之一。cursor 用于翻页和轮询
{ "dispatchId": "ctx_…", "source": "transcript", "provider": "codex",
  "transcript": { "messages": [ … ], "nextCursor": "…", "limited": false, "returnedMessageCount": 42 },
  "cursor": "…", "status": { "worker": "…", "terminal": "…" }, "archived": true, "warnings": [] }
{ "dispatchId": "ctx_…", "source": "terminal", "terminal": { … }, "cursor": null,
  "fallbackReason": "transcript_missing", "warnings": [] }
```

- `partyOpen` 在后台标签里恢复对话，不会抢走那台机器的焦点，所以远端主机也能用（`orca:src/main/runtime/rpc/methods/orchestration/worker/follow-up/worker-follow-up-placement.ts:60`）。它失败时转到第 4 步，错误码是 `worker_asleep`、`worker_agent_unavailable`、`worker_unreachable`、`worker_reopen_failed`。
- `workerRead` 的错误码：`worker_never_started`（启动就失败，只有 `last_error` 可显示）、`dispatch_not_found`。
- `partyLocation` 和 `partyOpen` 只回答本机记录。Worker 在另一台配对主机上、Forcas 也连着那台时，在那条连接上从第 1 步重来。没有连着时直接走第 4 步。
- 订阅会话不会启动或唤醒 Agent（`orca:src/main/runtime/rpc/methods/structured-sessions/subscriptions/structured-agent-session-subscribe-method.ts:25`、`:36`）。
- Orca 桌面端用同样的顺序（`orca:src/renderer/src/lib/open-orchestration-worker.ts:109`）。
- 依据：`orca:src/main/runtime/rpc/methods/orchestration/caller-show.ts:72`、`:124`、`:134`；`orca:src/main/runtime/rpc/methods/orchestration/worker/worker-control.ts:96`。

#### Keep Open

Worker 完成后，Orca 会在约 2 分钟后自动关闭它的终端。

```jsonc
// orchestration.workerAutoClose：paneKey、sessionId、terminal 三选一
{ "sessionId": "<workerSessionId>" }
// orchestration.workerKeepOpen：多一个 keep
{ "sessionId": "<workerSessionId>", "keep": true }
// 两者返回相同
{ "autoClose": { "kept": false, "closesAt": "2026-12-22T14:40:12.000Z" } }   // 还在运行时 closesAt 为 null
{ "autoClose": { "kept": true } }
{ "autoClose": null }                                                          // 没有自动关闭
```

- 只有拿到 `closesAt` 才显示 Keep Open 和倒计时。`null`、`kept: true` 和旧主机都隐藏。
- 点击失败时按钮恢复，倒计时继续，输入框上方显示 “Couldn’t keep this chat open” 和 Retry。这个状态没有单独的画板，复用 `chatMenuClosed` 的通知样式。
- 依据：`orca:src/main/runtime/rpc/methods/orchestration/worker/worker-keep-open.ts:20`、`:38`；`orca:src/shared/orchestration/workers/worker-auto-close.ts`（字段类型和等待时长）。

#### 停止

停止用 Worker 视图里输入框的停止按钮，对 Worker 自己的会话调用 `agentSession.cancel`，与普通会话相同。Header 下拉里没有停止按钮。

需要停止整个派发时用 `orchestration.workerDockStop {party, dispatch}`，已有实现（`Sources/ForcasCore/Chat/Workers/WorkerActions.swift`）。它只限 owner，且 `stoppable` 与 `ownerActionsAvailable` 都要为真。Worker 在另一台服务器上时返回 `remote_owner_actions_unsupported`。

### 3.3 关闭会话与撤销

| 操作 | 接口 | 效果 |
| --- | --- | --- |
| 关闭工作区里的会话标签 | `session.tabs.close {worktree, tabId, reason: "user"}` | 可能返回 `refused` |
| 关闭会话 | `agentSession.close {sessionId}` | 收起界面，保留记录，以后能再打开 |
| 撤销 | `session.tabs.reopenClosed {worktree}` | 恢复这个工作区最近关闭的标签 |
| 永久删除 | `agentSession.delete` | 只限 owner，不可恢复。界面不提供 |
| 归档单个会话 | 没有这个接口 | 不要做“归档”按钮 |

- **Bot 名下的会话关闭后，正在做的工作会继续**（`orca:src/main/bots/bot-session-tabs.ts:25`，判断在 `agentSession.close` 里）。所以按钮只能写 Close。
- 工作区里的普通会话关闭后，Agent 会停下。文案同样写 Close，不额外解释。
- 必须带 `reason: "user"`。不带时主机分不清是用户点的还是后台清理，可能拒绝。
- 撤销只适用于有标签的会话。拿不到 `tabId`、只能用 `agentSession.close` 时，通知里不显示 Undo。
- 已有实现：`Sources/ForcasCore/Companion/CompanionNavigation.swift:304`、`Sources/OrcaProtocol/Clients/CompanionRPC.swift:217`。Header 只需要调用它。还没有 `session.tabs.reopenClosed`。
- 依据：`orca:src/main/runtime/rpc/methods/structured-sessions/conversation/structured-agent-session-close-method.ts:21`、`:28`；`orca:src/main/runtime/rpc/methods/session-tabs/session-tab-close-methods.ts:19`、`:188`。

### 3.4 切换 Agent、模型和 Effort

#### 列表

| 要什么 | 接口 | 说明 |
| --- | --- | --- |
| 能选的 Agent | `bots.agentChoices` | 返回 `agents`、`defaultAgent`、`newChatAgents[]`（不可用时带 `unavailable` 原因）、`unavailable`。主机最多等 10 秒才回答，先显示已知的列表 |
| 会话能力 | `agentSession.agents` | 是否支持图片、插话、压缩等 |
| 模型和 Effort | `agentSession.modelCatalog {agent, sessionId}` | 每个模型带自己的 Effort 列表 |
| 当前选择 | `agentSession.options {sessionId}` | `current.model`、`current.effort` |

```jsonc
// agentSession.modelCatalog 的一行
{ "id": "gpt-5", "label": "GPT-5", "isDefault": true, "defaultEffort": "medium",
  "efforts": [ { "value": "low", "label": "Low" }, { "value": "high", "label": "High" } ],
  "supportsFastMode": true }
```

- `efforts` 为空时不显示 Effort 分段（画板 `harnessMenuPlain`）。`chatEfforts` 是只在聊天里可用的额外档位，有就并入。
- `supportsFastMode` 为真才显示 Fast Mode 开关。缺省表示主机不知道，不显示。
- 依据：`orca:src/main/runtime/rpc/methods/bots-agent-choices.ts:61`、`:136`；`orca:src/main/runtime/rpc/methods/structured-sessions/catalog/structured-agent-session-options-read.ts:114`、`:138`；`orca:src/shared/agent-session/options/model-catalog/agent-session-model-option.ts:3`。

#### 什么时候能切

| 会话状态 | 能否切换 | 发生什么 |
| --- | --- | --- |
| 还没创建 | 能 | 直接用选中的 Agent 调用 `agentSession.create` |
| 空会话 | 能 | 同一个会话，没有分隔行 |
| 空闲，有历史 | 能 | 同一个会话。下一条消息交给新 Agent，并插入分隔行 |
| 正在运行 | 能，要排队 | 消息排队，本轮结束后切换。不会插进旧 Agent 的当前轮次 |
| 有没完成的 Worker 任务或后台任务 | 排队等待 | 手动发送会被拒绝：`workerTaskOpen`、`backgroundTasksRunning` |

会话 ID 和记录都不变，不新开，也不 fork。Orca 把之前的对话整理成最多 128 KiB 的交接上下文给新 Agent。切回原来的 Agent 时恢复它自己的会话。

#### 请求

选中时先记录预选，让各端显示一致：

```jsonc
// agentSession.setTargetSelection。严格校验，不接受 permissionMode
{ "envelope": { "sessionId": "…", "clientOperationId": "<毫秒>-<32 位 hex>",
                "expectedRuntimeFence": 7, "payloadFingerprint": "<sha256>" },
  "targetSelection": { "agent": "claude", "options": { "model": "sonnet", "effort": "high" } } }

// 取消预选
{ "envelope": { … }, "targetSelection": null }
```

发送时再明确写一次：

```jsonc
// agentSession.send
{ "envelope": { … },
  "delivery": "queue-if-active",
  "targetSelection": { "agent": "claude", "options": { "model": "sonnet", "effort": "high" } },
  "body": { "kind": "message", "role": "user", "blocks": [ { "type": "text", "text": "Review the diff." } ] } }
```

#### 发送规则

1. **每次发送都带 `targetSelection`，不切换时写当前 Agent**：`{"agent": "codex"}`。不带的话，主机会套用会话上的预选，而那个预选可能是用户在 Orca 桌面端选了还没发的（`orca:src/main/native-chat/agent-session-wire/operations/structured-agent-session-target-selection.ts:36`）。
2. **Steer 也要带。** 预选了另一个 Agent 时，不带 `targetSelection` 的 Steer 会被改成排队，本轮结束后切换 Agent（`orca:src/shared/agent-session/requests/structured-agent-session-send-delivery.ts:12`）。
3. 带 `selection` 或 `options` 时同时带 `optionsAgent`，写这组模型属于哪个 Agent。会话已经被别处切走时，主机会丢掉这组旧模型，不会把它用在新 Agent 上。`selection` 和 `options` 只能二选一。
4. 不切换 Agent 时，`targetSelection` 里不写 `options`，模型仍走原有的 `selection` 或 `options`。如果写了，以 `targetSelection` 里的为准。
5. 由设置或命令行产生的预选（`changedBy.via` 是 `settings` 或 `cli`）优先级最高，连本次发送写明的 Agent 也会被它覆盖。用户想留在当前 Agent 时，先调用 `setTargetSelection` 传 `null`，再发送。
6. 所有控制字段都计入 `payloadFingerprint`（`orca:src/shared/agent-session/requests/structured-agent-session-send-mutation.ts:43`）。`OrcaChatMutation.parameters` 会对传入的全部 `fields` 求哈希，把新字段放进 `fields` 就行。`OrcaQueueCard.fingerprint` 只对 `body` 求哈希，不用改。

#### 读取预选

预选在会话状态的 `stagedTargetSelection` 里（`orca:src/shared/agent-session/agent-session-wire.ts:252`）：`{agent, options?, modelLabel?, changedBy?: {at, via?, by?}}`。

- 有预选，且 Agent 与当前不同：控件显示“当前 → 目标”两个图标（`harnessControlStaged`），发送时带这个目标。
- 用户选回当前 Agent：主机清掉预选，控件恢复。

#### 拒绝原因

| `reason` | 含义 | 界面 |
| --- | --- | --- |
| `pickUnavailable` | 目标 Agent 在这台主机上不能用 | 保留草稿，重新打开切换器，目标变暗并写原因 |
| `pickDropsApprovals` | 切换会丢掉当前的审批保护 | 保留草稿，显示主机返回的说明 |
| `hostDisabled` | 主机关闭了切换功能 | 其他 Agent 变暗 |
| `recordMissing` | 会话不存在 | 按会话不可用处理 |
| `workerTaskOpen`、`backgroundTasksRunning` | 还有没做完的 Worker 任务或后台任务 | 消息留在队列，切换器底部写 “Starts after this task”（与 `harnessMenuQueued` 同一位置，没有单独画） |

依据：`orca:src/main/native-chat/agent-session-wire/operations/structured-agent-session-target-selection.ts:70`；`orca:src/main/native-chat/agent-session-wire/delivery/structured-agent-session-queued-send-pick.ts:92`；`orca:src/main/native-chat/agent-session-wire/delivery/structured-agent-session-send-admission.ts:173`。

#### 分隔行

切换后主机写入一条 `status` 记录：

```jsonc
{ "kind": "status", "presentation": "harness-switched",
  "harnessSwitch": { "fromAgent": "codex", "toAgent": "claude", "toModelLabel": "Sonnet",
                     "changedBy": { "at": 1766389000000, "via": "composer" } } }
```

- 显示 “Switched from Codex to Claude”。Bot 的非主会话在后面加 “This chat only”。
- `presentation: "model-switched"` 时 Agent 不变，只换了模型，写 “Switched from GPT-5 to GPT-5 mini”。

#### Bot 主会话的确认

在 Main Chat 里换 Agent，会同时改掉 Bot 的默认 Agent，以后的新会话和自动化都会跟着变（`orca:src/main/bots/bot-provider-switch-sync.ts:69`）。

| 条件 | 是否确认 |
| --- | --- |
| Main Chat，Agent 变了 | 要。在切换器原位换成确认面板（`harnessConfirm`） |
| Main Chat，只换模型或 Effort | 不要 |
| Bot 的其他会话、工作区会话 | 不要 |

判断条件是 `bot.chatSessionId === sessionId`。确认之后才调用 `setTargetSelection`，取消时什么都不发。

### 3.5 Bot Task Item 的回答

#### 读取

消息流里的卡片只有问题文字，没有选项。选项要用 `uid` 另读一次。

```jsonc
// 1. 消息流里的记录
{ "kind": "bot-item-note", "noteId": "w41", "by": "bot",
  "entries": [ { "uid": "…", "number": 12, "title": "Ship the scroll fix", "status": "needs_you",
                 "event": "commented", "text": "…", "question": { "id": "e41", "text": "…" } } ] }

// 2. bots.items.owner.show
{ "item": "<uid>", "newest": true }

// 返回（节选）
{ "item": { "uid": "…", "number": 12, "status": "needs_you", "lastEventId": "e41", "waitingAsk": "e41",
            "question": {
              "eventId": "e41", "text": "…", "gist": "Which changes go out today?",
              "decisions": [
                { "question": "Which changes go out today?",
                  "replies": [ { "label": "Scroll fix only", "detail": "48 tests pass", "recommended": true },
                               { "label": "Scroll fix and search", "recommended": false } ],
                  "multi": true } ],                       // multi 只在允许多选时出现
              "partiallyAnswered": true } },               // 只在部分已答时出现
  "events": [ … ] }
```

- 上限：5 个问题，每题 8 个选项。问题 500 字符，选项名 150，说明 500（`orca:src/shared/bots/bot-item-ask.ts:11`）。
- 没有 `decisions` 时，卡片只显示问题和自定义回答。
- 依据：`orca:src/shared/bots/bot-item-question-view.ts:5`；`orca:src/shared/bots/bot-item-note.ts:14`。

#### 判断状态

| 条件 | 状态 | 画板 |
| --- | --- | --- |
| `waitingAsk` 等于卡片的问题编号 | 等待回答 | `taskItemCard` |
| `waitingAsk` 不同，且 `status` 仍打开 | 已回答，或者 Bot 换了问题 | 在 `events` 里找 `data.answers` 等于该编号的评论。找到就是答案（`taskItemAnswered`），找不到就是换了问题 |
| `status` 是 `done` 或 `canceled` | 已关闭 | `taskItemClosed` |

不要预先选中任何选项，有 Recommended 也一样。

#### 提交

```jsonc
// bots.items.owner.comment
{ "item": "<uid>", "text": "Scroll fix only", "questionId": "e41", "requestId": "forcas:e41:<uuid>" }
// 返回
{ "eventId": "e42" }
```

顺序：

1. 重新调用 `show`。`waitingAsk` 变了就换成新问题，清掉选择，显示 “The question changed. Choose again.”。
2. 发送 `comment`，卡片进入 Submitting，按钮和选项锁定。
3. 成功后不要自己改成已回答，等 `botsChanged` 触发重读，由主机的状态决定。
4. Bot 由主机唤醒，不用另发消息（`orca:src/main/runtime/rpc/methods/bots-items-owner-comment.ts:20`）。

| 字段 | 作用 |
| --- | --- |
| `questionId` | 防止答错问题。Bot 已经换了问题时返回 `item_changed`，item 已关闭时返回 `item_closed` |
| `requestId` | 防止重复提交。重试必须用同一个值，主机返回第一次的结果。最长 128 字符 |
| `skipped` | 多题时跳过的题目下标 |
| `plain` | 只是评论，不算回答。本次不用 |

#### `text` 怎么拼

| 情况 | 写法 |
| --- | --- |
| 一题，选了一个选项 | 选项名：`Scroll fix only` |
| 一题，多选 | 按选项顺序用 `, ` 连接，自己写的话放最后：`Scroll tests, Keyboard tests` |
| 一题，自己写 | 用户输入的原文 |
| 多题 | 每题一行，`问题首行 → 答案`，最后一次性提交一条 |

主机靠“问题首行”把答案和题目配对，拼错会变成部分已回答。**直接移植** Orca 的函数，不要自己写：`botItemQuestionLine`（`orca:src/shared/bots/bot-item-ask.ts:88`）、`botItemPicksText`（同文件）、`botItemAnswersText`（`orca:src/shared/bots/bot-item-answer-lines.ts:91`）。Orca 是 MIT 许可，保留版权声明即可。

#### 刷新

订阅 `runtime.clientEvents.subscribe`。收到 `botsChanged` 且涉及 `items` 时，只重读 `itemUids` 点名的 item（`orca:src/shared/bots/bot-change-scope.ts:45`）。`BotItemQuestions.changed`（`Sources/ForcasCore/Chat/Workers/BotItemQuestions.swift:43`）已经处理了这个事件。

参考实现是 Orca 手机端：`orca:mobile/src/bots/items/MobileBotNeedsYouAnswers.tsx:145`。

### 3.6 Permission 与提问

这两类现有代码已经支持，只换外观。不要和 Task Item 混在一起：

| 卡片 | 来源 | 提交 |
| --- | --- | --- |
| Permission（工具、计划、网址） | 会话记录 `approval` | `agentSession.respondToApproval` |
| 提问（AskUserQuestion） | 会话记录 `question` | `agentSession.respondToQuestion` |
| Worker 审批 | `orchestration.workerApprovalsSubscribe` | `orchestration.approvalAnswer` |
| Task Item | `bot-item-note` + `bots.items.owner.show` | `bots.items.owner.comment` |

主会话的 Permission 留在消息流里。Worker 的审批放在输入框上方，最高 168 pt。

### 3.7 终端配色

#### 取色顺序

1. 终端行自带的 `terminalTheme`，并且 `mode` 与 Forcas 当前外观一致。
2. 内置色板：浅色用 Builtin Tango Light，深色用现有的 `#07080B` 画布。数值见附录 B。

```jsonc
// session.tabs.* 终端行
"terminalTheme": { "mode": "light", "minimumContrastRatio": 4.5,
  "theme": { "foreground": "#2e3434", "background": "#ffffff", "cursor": "#2e3434",
             "selectionBackground": "#accef7", "black": "#2e3436", "red": "#cc0000",
             "brightWhite": "#3d3d3d" } }
```

- 主机只下发 Orca **当前模式**的一套颜色。Orca 是深色而 Forcas 是浅色时，必须用内置浅色。
- `background` 和 `cursor` 可能是 `rgba(...)`，解析时不能只认十六进制。
- 字段可以缺，缺的颜色用内置色板补。
- 依据：`orca:src/shared/remote-runtime/session-graph/runtime-mobile-session-tab-contracts.ts:30`、`:55`；`orca:src/shared/terminal-themes/mobile-terminal-theme.ts:33`。

#### 对比度修正

Orca 按**背景亮度**决定下限：浅色背景 4.5，深色背景 3（`orca:src/shared/terminal-themes/terminal-contrast-correction.ts:5`）。低于下限的文字颜色向可读方向调整，色块背景不动。Forcas 照做，GhosttyVt 的 `ghostty_color_contrast` 可以算对比度。

Tango Light 在白底上最低是 3.29（亮品红），另有绿 3.53、亮红 4.18、黄 4.39 低于 4.5。修正后的值见附录 B。

#### 告诉程序当前配色

- GhosttyVt：`GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND`、`_BACKGROUND`、`_CURSOR`、`_PALETTE`，运行中可以更换。256 色板用 `ghostty_color_palette_generate` 从 16 色生成。
- 程序询问明暗时按当前外观回答，外观变化时通知订阅了变化的程序。
- Forcas 新建终端时，`terminal.create` 的 `terminalColorQueryReplies` 写当前色板的前景和背景。
- `terminal.setViewerColors` 设置的是**整台主机**的默认值，只对无界面的主机有效，并且后写的覆盖先写的（`orca:src/main/runtime/rpc/methods/terminal/terminal-viewer-colors-method.ts:12`）。MVP 不用它。

#### 下一阶段

读取本机 iTerm2 和 Ghostty 配色。Orca 没有读取 iTerm2 的代码，要自己写：偏好域 `com.googlecode.iterm2`，用 `Default Bookmark Guid` 在 `New Bookmarks` 里找到配置，读取 `Foreground Color`、`Background Color`、`Cursor Color`、`Selection Color`、`Ansi 0 Color` 到 `Ansi 15 Color`。每个颜色是 `Red Component`、`Green Component`、`Blue Component` 三个 0 到 1 的小数，可带 `Color Space`。分别设置明暗时键名带后缀 ` (Light)` 或 ` (Dark)`。

深色色板也可以换成 Orca 的默认值 Ghostty Default Style Dark。这只改 `tokens/colors-dark.elyx` 的 `darkTerminal` 一组。

### 3.8 文件、缓存与 Bot 目录

| 用途 | 接口 |
| --- | --- |
| 目录 | `files.readDir`，搜索 `files.searchPaths` |
| 内容 | `files.readChunk`，元信息 `files.stat` |
| 保存 | `files.writeIfUnchanged`，磁盘上的版本变了就拒绝 |

方法定义在 `orca:src/main/runtime/rpc/methods/files/files.ts`，保存在同目录 `files-mutation-methods.ts:74`。

**限制**（已在代码里）：文本 8,388,608 字节，预览 268,435,456 字节，编辑器消息 48 MB。超过文本上限时显示大小和 Open in Default App，不截断。

**缓存**在 `Sources/ForcasCore/Workspace/RemoteFileCache.swift`：

- 位置 `~/Library/Caches/ai.forcas.app/Workspace`，目录权限 0700，文件 0600。
- 上限 256 MB 或 512 个文件，先删最久没访问的。
- `.env`、密钥和凭据文件只在内存里，从不写盘。
- 抽屉先显示缓存里的内容，再在后台刷新，打开期间每 30 秒刷新一次。
- 现在只缓存文件内容。目录列表没有写盘，要做到“先显示本地列表”，需要把上次的目录列表也按主机和路径存下来，同样受上限和清理约束。

**清理缓存**：抽屉标题的右键菜单里有 Refresh 和 Clear Cache。需要新增 `removeAll()`，只删缓存副本，不碰原文件。有未保存修改的文件不受影响。

**Bot 目录**：Bot 会话里打开右侧抽屉，看到的是 Bot 自己的目录，在 Bot 所在的主机上。请求里的 `worktree` 写 `folder:<folderWorkspaceId>`。Forcas 已有 `bot.folderKey`（`Sources/OrcaProtocol/Wire/OrcaSidebarIndex.swift:4`），`OrcaFileClient` 也认识 `folder:` 前缀（`Sources/OrcaProtocol/Clients/OrcaFiles.swift:71`），所以只要用 `bot.folderKey` 建一个 `WorkspaceExplorerService`，并去掉 `SheetHeader.swift:23` 里 Bot 不显示抽屉按钮的条件。

| 文件 | 谁写 | 打开方式 |
| --- | --- | --- |
| `SOUL.md`、`MEMORY.md` | Orca 建初稿，之后由用户和 Bot 修改 | 可编辑 |
| `memory/<主题>.md`、`memory/journal/YYYY-MM.md`、`memory/archive.md` | Bot | 可编辑 |
| `AGENTS.md`、`CLAUDE.md`、`bot.json` | Orca 会重写 | 只读 |

依据：`orca:src/main/bots/bot-home.ts:215–290`。

### 3.9 HTML 预览

- 内容来自 `ChatCallbacks.readVisual(file)`，背后是 `agentSession.readVisual`。上限 524,288 字节。
- 继续使用现有沙盒：非持久化的 `WKWebsiteDataStore`、CSP `default-src 'none'`、`iframe sandbox="allow-scripts"`、没有消息桥（`Sources/ForcasChatUI/Visual/ChatVisual.swift:171`）。
- “Open in Browser” 把内容写到应用自己的临时目录再交给默认浏览器，窗口关闭时删除。
- 新窗口是 `NSWindow`，样式含 `titled`、`closable`、`miniaturizable`、`resizable`，`collectionBehavior` 加 `fullScreenPrimary`。主窗口永远不进入系统全屏。

---

## 4. 已知现网缺陷

行号对应 `5c089de`。P0 会把消息发错、打断用户，或者让用户没法回答，先修。P1 是设计落地的前提，或者是明显的显示错误。P2 随对应区域一起做。

| 编号 | 级别 | 问题 | 随第 7 节哪一步修 |
| --- | --- | --- | --- |
| D1 | P0 | 发消息没有写明 Agent，会误用 Orca 桌面端的预选 | 第 1 步，**最先** |
| D2 | P0 | 打开 Worker 会跳到 Orca | 第 1、3 步 |
| D3 | P0 | Task Item 丢掉了选项，只能去 Orca 回答 | 第 1、4 步 |
| D4 | P1 | 终端固定为深色 | 第 2 步 |
| D5 | P1 | 短消息气泡被拉宽 | 第 4 步，也可以先在原生里修 |
| D6 | P1 | Header 有靶心和 Usage，Worker 数量偏大，`⌘W` 不关会话 | 第 3 步 |
| D7 | P1 | 预览是应用内浮层，不能独立放大 | 第 4 步 |
| D8 | P2 | 编辑器不是 GitHub 配色 | 第 5 步 |
| D9 | P2 | 文件缓存不能清理 | 第 5 步 |
| D10 | P2 | Open in Orca 出现得太多 | 第 3、4 步 |
| D11 | P2 | 没有 Agent 切换器，切换后的分隔行也不显示 | 第 6 步 |

### D1 发消息没有写明 Agent（P0，最先修）

**现状。** Forcas 调用 `agentSession.send` 时不带 `targetSelection`。主机发现没写，就套用会话上的预选。例如用户在 Orca 桌面端选了 Claude，还没发送，这时从 Forcas 发一句话，会话就会切到 Claude。Steer 也受影响：它会变成排队消息，本轮结束后切换 Agent。

| 位置 | 内容 |
| --- | --- |
| `Sources/ForcasCore/Chat/Delivery/ChatDelivery.swift:84`、`:153`、`:185` | 唯一的发送点：建 `fields`，算指纹，发送 |
| `Sources/OrcaProtocol/Wire/OrcaChatQueue.swift:7` | 基础字段 |
| `Sources/OrcaProtocol/Wire/ChatModels.swift:142` | 能力标志 |

**改法。**

1. `OrcaModelCapabilities` 增加 `switchProvider`（`agent-session.switch-provider.v2`）和 `stagedTarget`（`agent-session.staged-target-selection.v1`）。
2. 在模型校验之后、算指纹之前加字段。message、queue、steer 三种都要加：

```swift
// Sources/ForcasCore/Chat/Delivery/ChatDelivery.swift
if followUps.capabilities?.switchProvider == true,
  let agent = activeSessionStatus?.agent.nonEmptyAgent
{
  // target 是切换器里选中的目标。没有切换时是 nil。
  fields["targetSelection"] = target?.json ?? ["agent": .string(agent)]
  if target == nil, fields["selection"] != nil || fields["options"] != nil {
    fields["optionsAgent"] = .string(agent)
  }
}
```

3. `agent` 只取主机为这个会话发布的状态，也就是 `activeSessionStatus.agent`。不要用 `chatModelContext.agent`（`Sources/ForcasCore/Chat/Composer/ChatModelService.swift:220`）：它还会退回到标签和 Bot 的默认值，那些值可能过期，而带上过期的 Agent 等于要求主机切换。没有会话状态时不带这个字段。
4. 切换到另一个 Agent 时，模型和 Effort 写进 `targetSelection.options`，不再带 `selection` 或 `options`。
5. 切换器做好之前 `target` 一直是 nil，消息总是发给当前 Agent。做好之后，会话上的预选要先显示在控件上（5.10），发送时带显示的那一个。

**验收。** 在 `Tests/ForcasCoreTests/ForcasStoreTests.swift` 和 `Tests/OrcaProtocolTests/StructuredChatTests.swift` 里加：

| 用例 | 期望 |
| --- | --- |
| 新主机，message、queue、steer | 都有 `targetSelection.agent`，等于会话状态里的 Agent |
| 同时改了模型或 Effort | 另有 `optionsAgent` |
| 会话上有别的预选 | 发出的仍是当前 Agent |
| 旧主机，或者没有会话状态 | 两个字段都没有 |
| 指纹 | 由包含新字段的 `fields` 算出 |

### D2 打开 Worker 会跳到 Orca（P0）

**现状。** 点 Worker 会调用 `agentSession.reveal` 或 `terminal.focus`，再把 Orca 带到前面。远端 Worker 只有在侧栏里已经有那个标签时才能打开，否则提示 “Worker unavailable on this host”。

| 位置 | 内容 |
| --- | --- |
| `Sources/ForcasCore/Chat/Workers/WorkerNavigation.swift:50`、`:68` | 两个跳转调用 |
| `Sources/ForcasCore/Chat/Workers/WorkerNavigation.swift:44` | 只有本机才允许重新打开终端 |
| `Sources/Forcas/Chat/WorkerNavigation.swift:6` | 激活 Orca |

**改法。**

1. `CompanionStore` 增加“正在看的 Worker”（建议名 `workerView`），记录 `dispatchId`、来源（会话、终端或只读记录）和所在主机。`selection` 不变，侧栏仍然选中父会话。
2. 按 3.2 的四步定位。删掉两个跳转调用和激活 Orca 的代码。
3. `partyOpen` 由用户点击触发时，对远端主机也放开。
4. 进入前记下父会话的阅读位置，Back 时恢复。父会话的草稿不动。
5. `WorkerLink`（`Sources/OrcaProtocol/Wire/WorkerLink.swift:4`）和 `WorkerPartyLocation`（`Sources/OrcaProtocol/Wire/WorkerDock.swift:233`）继续使用。

**验收。** Worker 是会话、是开着的终端、是已关闭的终端、只剩记录，这四种情况都在中间栏打开，Orca 不会到前面来。Back 后父会话的阅读位置和草稿不变。扩展 `Tests/ForcasCoreTests/WorkerActionTests.swift` 和 `Tests/ForcasCoreTests/ChatWorkersTests.swift`。

### D3 Task Item 丢掉了选项（P0）

**现状。** `bots.items.owner.show` 已经在调用，但解析只留下 `uid`、`status`、`lastEventId`、`waitingAsk`，问题和选项被丢掉。卡片只能显示 Open in Orca。

| 位置 | 内容 |
| --- | --- |
| `Sources/OrcaProtocol/Wire/BotItemNote.swift:103` | `BotItemQuestionState` 只有四个字段 |
| `Sources/ForcasCore/Chat/Workers/BotItemQuestions.swift:29` | 读取 |
| `Sources/ForcasChatUI/Transcript/BotQuestionCard.swift:73` | 卡片上的 Open in Orca |

**改法。**

1. 给 `BotItemQuestionState` 加 `question`：`eventId`、`text`、`gist`、`decisions[]`、`partiallyAnswered`。每个 decision 有 `question`、`replies[]`（`label`、`detail`、`recommended`）、`multi`。超过 5 题或 8 个选项时按主机上限截断，字段缺失时退回纯文字问题。
2. 移植三个拼接函数（3.5），放进 `OrcaProtocol`。
3. `ChatCallbacks` 增加 `answerItem`。`ForcasCore` 里按 3.5 的顺序提交，`requestId` 在第一次点 Submit 时生成并保存，重试沿用。
4. 只在 WebSocket 连接上提交。
5. 卡片按 5.6 重画。

**验收。** 扩展 `Tests/OrcaProtocolTests/BotItemNoteTests.swift`、`Tests/ForcasCoreTests/BotItemQuestionTests.swift`、`Tests/ForcasChatUITests/BotQuestionTests.swift`：单选、多选、多题、自己写、问题已更新、已关闭、重复提交、离线、旧主机。拼接结果与 Orca 的测试样例逐字相同。

### D4 终端固定为深色（P1）

| 位置 | 现状 | 改法 |
| --- | --- | --- |
| `Sources/ForcasCore/Terminal/TerminalGrid.swift:136`、`:137` | 前景、背景写死 | 传入一个 `TerminalTheme` 值类型：前景、背景、光标、选区、16 色、明暗、最低对比度 |
| `Sources/ForcasCore/Terminal/TerminalGrid.swift:164` | 永远回答 `GHOSTTY_COLOR_SCHEME_DARK` | 按当前主题回答，主题变化时通知 |
| `Sources/Forcas/Terminal/TerminalCanvas.swift:169`、`:346`、`:363` | 背景和 `colorScheme` 写死深色 | 去掉，跟随外观 |
| `Sources/OrcaProtocol/Clients/CompanionRPC.swift:147` | 新建终端时写死 `#f5f7fa`、`#07080b` | 用当前色板 |
| Header 背景 `TerminalHeaderBackground` | 深色 | 与终端同一个背景色 |

取色顺序见 3.7。换主题时画面和滚动位置不变，不要重建终端。

**验收。** 切换外观后，`git status`、`swift test`、`ls --color` 的输出在两个主题下都清楚。浅色下没有低于 4.5:1 的文字。扩展 `Tests/ForcasCoreTests/TerminalGridTests.swift`。

### D5 短消息气泡被拉宽（P1）

**现状。** `Sources/ForcasChatUI/Transcript/UserBubble.swift:71` 先用 `.frame(maxWidth: 388 或 456)` 撑开，再画背景。里面的 `Sources/ForcasChatUI/Markdown/RichMarkdown.swift:29` 又用了 `maxWidth: .infinity`。所以 “Ship it.” 也有大半行宽。

**改法。** 背景画在贴合内容的尺寸上，再把整个气泡限制在 456 以内、靠右。网页里是 `width: fit-content; max-width: min(456px, 100%)`。

**验收。** “Ship it.” 的气泡宽度等于文字宽度加 24 pt。长消息在 456 pt 处换行，多行时宽度等于最长的一行。有附件或引用时同样成立。

### D6 Header（P1）

| 位置 | 现状 | 改法 |
| --- | --- | --- |
| `Sources/Forcas/Workspace/SheetHeader.swift:7`、`:90` | 靶心按钮 | 删除，改成 More 菜单里的 Reveal in Sidebar |
| `Sources/Forcas/Workspace/SheetHeader.swift:23` | Bot 会话没有抽屉按钮 | 所有视图都显示 |
| `Sources/Forcas/Workspace/SheetHeader.swift:37` | 有 Usage | 删除。Usage 只在侧栏 |
| `Sources/ForcasChatUI/Transcript/ChatLayout.swift:46` | Header 下有 Worker 横条 | 删除，数量放进 Header |
| `Sources/ForcasChatUI/Transcript/WorkerRoster.swift:188` | 把所有 `mark == .working` 的行都算进去，包括 `saving` 和不是 Worker 的行 | 按 3.2 的条件过滤 `kind` 和 `state` |
| `Sources/Forcas/Workspace/ContextActions.swift:103` | 标题菜单里有 Needs You 分组 | 删除，状态画在各自的行上 |
| `Sources/Forcas/ForcasApp.swift:91` | `⌘W` 依次关弹层、关文件、隐藏窗口 | 加入关会话，见 5.2 |

**验收。** 扩展 `Tests/ForcasTests/HeaderAndPopoversPolishTests.swift`。数量用包含 `needs-you`、`saving`、`agent`、`unavailable` 的混合数据测。

### D7 预览是应用内浮层（P1）

`Sources/ForcasChatUI/Visual/InlineVisual.swift:219` 的 `VisualPopup` 固定为 560 × 420，盖在聊天上面。改成独立的 `NSWindow`，见 5.9。悬停小图 320 × 220 保留。

### D8 编辑器不是 GitHub 配色（P2）

- 颜色在 `Sources/Forcas/Resources/Editor/index.html:9`，换成附录 B 的 GitHub Light 和 GitHub Dark。
- `Scripts/Editor/editor.js:77` 的 `palette` 里，`definition`、`propertyName`、`attributeName` 共用 `--name`。拆成两个：`definition` 用 `#953800`，`propertyName` 和 `attributeName` 用 `#0550ae`。`tagName` 单独一个，浅色 `#0550ae`、深色 `#7ee787`。`keyword` 的字重改回 400。
- 改完运行 `make editor`，把产物一起提交。

### D9 文件缓存不能清理（P2）

`Sources/ForcasCore/Workspace/RemoteFileCache.swift:77` 有 `removeHost`，没有 `removeAll()`。加上它，删除缓存目录里的全部文件，再由抽屉的 Clear Cache 调用。有未保存修改的文件不受影响。扩展 `Tests/ForcasCoreTests/RemoteFileCacheTests.swift`。

### D10 Open in Orca 出现得太多（P2）

只保留 0.4 列出的三处。其余按下表换掉：

| 位置 | 现在什么时候出现 | 改成 |
| --- | --- | --- |
| `Sources/ForcasChatUI/Transcript/AgentMessageCard.swift:28`、`Sources/ForcasChatUI/Transcript/BotQuestionCard.swift:29` | 点条目标签 `#12` | 普通标签，不能点 |
| `Sources/ForcasChatUI/Transcript/AgentMessageCard.swift:154`、`:163` | 汇报被截断，或者没有汇报正文 | 点气泡打开 Worker |
| `Sources/ForcasChatUI/Transcript/BotQuestionCard.swift:73` | 每一张 Task Item | 直接回答。只有旧主机保留 |
| `Sources/ForcasChatUI/Transcript/WorkerDock.swift:80`、`:89`、`:149` | Worker 横条里 | 随横条一起删除 |
| `Sources/ForcasChatUI/Transcript/WorkerDetails.swift:109`、`:153` | 结果读不到，或者没有链接 | Retry。没有内容时不放按钮 |
| `Sources/ForcasChatUI/Transcript/SubagentThreads.swift:75`、`:135` | 打开 subagent，或者它还没有记录 | 在中间栏打开它的记录 |
| `Sources/ForcasChatUI/Transcript/ActivityCards.swift:274`、`Sources/ForcasChatUI/Transcript/ChatDiff.swift:156`、`Sources/ForcasChatUI/Visual/ChatVisual.swift:53` | 完整输出、差异或图片读取失败 | Retry |
| `Sources/ForcasChatUI/Visual/InlineVisual.swift:245` | 预览浮层底部 | 预览窗里的 Open in Browser |
| `Sources/ForcasChatUI/Transcript/WaitingAgentMail.swift:76`、`Sources/ForcasChatUI/Composer/QueueStrip.swift:110` | 不能操作的排队消息 | 删除 |
| `Sources/ForcasChatUI/Transcript/UserBubble.swift:112` | “Rewind in Orca ↗” | 主机支持时才显示 Rewind。主机拒绝某个检查点时，用 `rewindUnavailable` 说明，那张卡保留 Open in Orca |
| `Sources/ForcasChatUI/Markdown/ChatMarkdownView.swift:130` | Webhook 设置 | 保留，只有 Orca 能设置 |
| `Sources/Forcas/Workspace/ContextActions.swift:114` | 标题菜单的 Needs You 分组 | 随分组一起删除 |
| `Sources/ForcasChatUI/Transcript/ChatCards.swift:165` | 所有要用到主机的卡片，以及 subagent 和后台任务 | 登录、连接器、导入等只有 Orca 能完成的卡片保留，其余删除 |
| `Sources/ForcasChatUI/Transcript/ChatCards.swift:230` | 每一条失败通知 | Retry。没有可重试的动作时不放按钮。送达状态不明时是 Reload |
| `Sources/ForcasChatUI/Transcript/ChatPrompt.swift:132`、`:321`、`Sources/ForcasChatUI/Transcript/WorkerApprovals.swift:236` | 这里不能回答的请求 | 保留：已过期、属于别人、来自配对服务器 |

应用菜单里的 Open in Orca（`Sources/Forcas/ForcasApp.swift:131`）保留。

### D11 没有 Agent 切换器（P2）

`Sources/` 里没有 `targetSelection`、`stagedTargetSelection`、`harness-switched`。输入框只能改当前 Agent 的模型，别处切换后的分隔行会当作普通提示显示。按 3.4 和 5.10 实现。

---

## 5. 各区域规格

尺寸单位是 pt。每一节先列画板，再写尺寸、状态和交互。没有写到的数值用 `elyx css` 取。

### 5.1 布局

| 窗口 | 外框 | 侧栏 | 内容 | 抽屉 | 消息列宽 |
| --- | --- | --- | --- | --- | --- |
| Standard | 864 × 632 | 240 | 624 | 无 | 592 |
| 居中放大 | 1120 × 760 | 240 | 880 | 无 | 848 |
| Minimal | 720 × 632 | 36 | 684 | 无 | 652 |
| Standard 加抽屉 | 1080 × 632 | 240 | 632 | 208 | 600 |
| Minimal 加抽屉 | 936 × 632 | 36 | 692 | 208 | 660 |

从上到下只有三层：44 pt 的 Header、可滚动的消息区、固定区。Header 和消息区之间没有任何横条。

固定区从上到下：Worker 审批（`workerApprovalStack`，最高 168）、根任务摘要、队列、输入框。固定区顶部有 24 pt 的渐隐，随它的高度移动。

### 5.2 Header

画板：`blocks/sheet-header.elyx`、`controls/header-group.elyx`、`screens/companion-header.elyx`。

左右各一个玻璃胶囊，高 28，图标 12，文字 12，完全圆角，全部用系统字体。指向某一段，或者打开它的菜单时，胶囊里面填一块 24 高的底色，胶囊本身不变。

**左侧**

| 视图 | 内容 | 组件 |
| --- | --- | --- |
| Bot 的会话 | `[头像 forcass \| 标题 ⌄]` | `sheetHeaderBot` |
| Bot 的 Main Chat | `[头像 forcass ⌄]`，名字只出现一次 | `sheetHeaderBotMain` |
| 工作区会话 | `[● Forcas / main Local \| 图标 标题 ⌄]` | `sheetHeaderWorktreeAgent` |
| 工作区终端 | `[● Forcas / main Local \| 图标 swift test ⌄]` | `sheetHeaderWorktreeTerminal` |
| 主机终端 | `[主机图标 lab-1 \| 图标 htop · gpu check ⌄]` | `sheetHeaderWildTerminal` |
| Worker | `[← Back] [图标 Atlas · Codex \| 任务标题]` | `sheetHeaderWorker` |
| 打开了文件 | `[← Back] 文件名` | `blocks/file-drawer.elyx` 里的文件头 |
| 没有选中 | `[Projects]` | `sheetHeaderNoSelection` |

- 点第一段：在侧栏里滚动到这个标签并高亮。侧栏收起时先高亮窄栏里的图标。
- 点第二段：打开会话列表（5.3）。

**右侧**，从左到右固定是 Workers、Ports、抽屉、More：

| 段 | 尺寸 | 什么时候显示 |
| --- | --- | --- |
| Workers：层叠图标 + 数字 | 40 × 24 起 | 数量大于 0。计数规则见 3.2 |
| Ports：地球图标 + 数字 | 40 × 24 起 | 会话、终端。没有转发时只剩图标。Worker 视图里隐藏 |
| 抽屉 `panel-right` | 28 × 24 | **所有视图**。没有选中时变暗 |
| More `•••` | 28 × 24 | **所有视图**。没有选中时变暗 |

一段消失时，它右边的段不移动。四段齐全时胶囊宽 140，只剩两个按钮时宽 60（`headerActionsQuiet`）。文件视图在最左边多一个换行按钮。

**抽屉打开时的根目录**：Bot 会话是 Bot 的目录，工作区是工作区根目录，终端是它的当前目录，Worker 是它自己的工作区。

**`⌘W`** 每按一次只做一件事，按这个顺序：

1. 有打开的菜单或面板，关掉它。
2. 有打开的文件，关掉文件，回到会话。
3. 在 Worker 视图里，回到父会话。
4. 有可以关闭的会话或终端标签，关掉它，并显示 “Chat closed · Undo”。
5. 都没有（例如在 Main Chat 里），隐藏窗口。

### 5.3 Header 的四个下拉

所有下拉都用 `glass.panelLens`（94% 不透明），从触发段下方 4 pt 处落下。左侧的与触发段左对齐，右侧的与胶囊右对齐。`↑` `↓` 移动，Return 确认，Esc 关闭，点外面也关闭。同时只能打开一个。

| 下拉 | 组件 | 尺寸 | 行高 |
| --- | --- | --- | --- |
| 会话列表 | `blocks/sheet-header.elyx#sessionListPopover` | 240 宽 | 32 和 28 |
| Workers | `blocks/workers-popover.elyx#workersPopover` | 240 宽，最多 7 行后滚动 | 28 |
| Ports | `blocks/ports-popover.elyx#portsPopover` | 240 宽 | 28 |
| More | `blocks/sheet-header.elyx#chatMenu` | 208 宽 | 28 |

**会话列表**与侧栏的行、顺序、状态完全一致：工作中是空心琥珀环，Needs You 是实心琥珀点，未读是墨灰小点。第一行是 Bot，打开 Main Chat，行尾的 `+` 新建会话。没有 Needs You 分组。没有其他会话时只剩第一行（`sessionListEmpty`）。

**Workers** 每行：Agent 图标、任务名、运行环、箭头。

| 状态 | 组件 | 表现 |
| --- | --- | --- |
| 运行中 | `workerItem` | 空心呼吸环 |
| 正在看 | `workerItemCurrent` | 选中底色，没有箭头 |
| 正在重新打开终端 | `workerItemOpening` | “Opening…”，行留在原位 |
| 主机离线 | `workerItemUnavailable` | 变暗，写 “lab-1 offline”，没有环 |

- 按开始时间排序，状态变化时不重排。运行在别的主机上时写主机名。
- 点一行就在中间栏打开。列表里没有停止按钮。

**Ports** 每行：本地端口、服务名、打开按钮。悬停时多出 Copy 和 Close。提示写主机和远端端口，例如 `lab-1:4187`。

| 状态 | 组件 | 文案 |
| --- | --- | --- |
| 没有转发 | `portsEmpty` | 只有 “Forward Port” |
| 输入端口 | `portsAdding` | Return 确认，Esc 取消。主机默认是会话所在的主机 |
| 选主机 | `portsChooseHost` | 只列配对主机 |
| 端口被占用 | `portsConflict` | “4187 is in use on this Mac”，同时给出一个空闲端口 |
| 超出范围 | `portsInvalid` | “Use 1 to 65535” |
| 正在启动 | `portItemStarting` | “Starting…” |
| 由 Orca 管理 | `portItemManaged` | 悬停只有 Copy 和 Open |

**More**：`Reveal in Sidebar ⇧⌘L`、`Open in Orca`、分隔线、`Close ⌘W`。

- Main Chat 和 Worker 视图没有 Close。前者 Orca 不允许删除，列表里也不会出现。后者关掉就会停止正在运行的 Worker。
- 关闭后在输入框上方 8 pt 处靠右显示 “Chat closed · Undo”，6 秒后消失（`screens/companion-header.elyx#companionChatClosed`）。关闭的是 Bot 的会话时，回到它的 Main Chat。

### 5.4 Worker 视图

画板：`screens/companion-workers.elyx`。

| 画板 | 情况 |
| --- | --- |
| `companionWorkersOpen` | 从 Header 打开列表 |
| `companionWorkerView` | 实时会话，可以发消息、停止 |
| `companionWorkerViewDone` | 已完成，右侧多出 “Keep Open 1:42” |
| `companionWorkerViewReadOnly` | 只剩记录。Header 写 “Read-only · lab-1”，输入框变暗，写 “This worker has closed” |
| `companionWorkerTerminal` | Worker 是终端，直接输入，没有输入框 |
| `companionWorkerFailed` | 父会话里的失败汇报 |
| `companionWorkersAttention` | 有 Worker 在等决定：不计入数量，由派发卡片和审批带路 |

- 消息区和输入框换成 Worker 自己的。第一条是父会话派出的任务，右侧气泡，署名 “forcass · Task · #3”。
- 侧栏仍然选中父会话。Header 的 Workers 段仍然列出父会话的 Worker，可以直接换到另一个。
- Back 回到父会话，恢复阅读位置和草稿。`⌘W` 与 Back 相同。
- 停止用输入框里的停止按钮，只停这个 Worker 的当前轮次。
- Keep Open 只在拿到 `closesAt` 时出现，点击后倒计时消失。

### 5.5 Activity Stack

画板：`blocks/activity-stack.elyx`、`screens/companion-activity.elyx`、`screens/chat-protocol-kit.elyx#orcaTranscriptKit`。

一段连续的中间步骤收成一条 28 高的轨迹条，宽度贴合内容。

#### 哪些进轨迹条

| 记录 | 去向 |
| --- | --- |
| 思考（`reasoning`） | 步骤 `thought` |
| 工具调用（`tool-call`） | 步骤 `read`、`search`、`edit`、`run`、`web`、`mcp` |
| `diff` | 并入同一文件的 `edit` 步骤。没有对应步骤时单独算一步 |
| `TodoWrite`、`update_plan` | 步骤 `tasks`，只有一步，原位更新。当前计划仍显示在输入框上方 |
| Agent 自带的 subagent | 步骤 `subagent`，点开进入它自己的记录 |
| 工具之间的文字 | 步骤 `text` |
| 上下文压缩 | 步骤 `compaction` |
| 最后的回答 | 不进，正常显示 |
| Task Item、Permission、提问、派发、Worker 汇报、预览、用户消息 | **不进，并且结束上面那一条** |
| 错误、用量、登录、分隔行等通知 | 不进，同样结束上面那一条 |

**分段规则**，写在 `ChatRow.sections`（`Sources/ForcasChatUI/Transcript/ChatRegistry.swift:131`）里：

1. 按顺序扫描，把能进的步骤放进当前这一条。`scope` 变化（例如进入 subagent）时另起一条。
2. 遇到不能进的记录，结束当前这一条，再放这条记录。之后的步骤另起一条，**只有一步也另起**，不和前面合并。
3. 会话记录**不区分**过渡文字和最后的回答，只能按位置判断：同一条里，后面还有步骤的文字是 `text`，最后一个步骤之后的文字是回答。
4. 正在输出的末尾文字先按回答显示。随后又来了步骤，它就收进轨迹条，变成一个 `text` 图标。
5. 一轮结束时不重排，已经画好的位置不变。

#### 折叠态

| 部分 | 规格 |
| --- | --- |
| 容器 | 高 28，圆角 8，底色 `surface.sheet-subtle`，内边距左 4 右 8 |
| 图标 | 12 × 12，放在 20 × 20 的格子里，格子之间没有间隙，颜色 `ink.secondary` |
| 右侧文字 | 12 号，`ink.secondary`，数字等宽。例如 “8 steps · 42s” |
| 末尾 | 12 号箭头，`ink.tertiary` |
| 超过 10 步 | 只留最近 10 个图标，最前面写 `+14`，整条宽度不再变 |

图标：思考 sparkles、读取 file-text、搜索 search、编辑 edit、运行 terminal、网页 port-globe、MCP plug、subagent bot、任务 list-checks、过渡文字 message-square-text、压缩 fold-vertical。

| 状态 | 组件 | 文字 |
| --- | --- | --- |
| 已完成 | `activityStack` | “8 steps · 42s” |
| 正在思考 | `activityStackThinking` | “Thinking 0:08” |
| 正在运行 | `activityStackRunning` | 当前步骤，例如 “Editing ChatTranscript.swift 0:26” |
| 有失败 | `activityStackFailed` | “1 failed” 用错误色，图标同色 |
| 被停止 | `activityStackStopped` | “Stopped · 5 steps · 12s”，没有警告色 |

- 只有最后一个正在运行的图标是琥珀色，带一块浅底，1.5 s 往返呼吸。
- 失败后又自己修好的步骤不提示。只有到结尾仍然失败才写 “1 failed”。
- 轨迹条正在运行时，**不再显示** Working 那一行。两者都是 28 高，永远只有一个。

#### 悬停

指向整条：上方 4 pt 处出现一行小卡 “Thought 8s · Read 3 · Edited 1 · Ran 2”（`activitySummary`）。指向某个图标：同一张卡换成这一步的详情（`activityStepDetail`，最宽 320），例如 “Edited ChatTranscript.swift +18 −6 3s”。延迟和动效见 1.7。小卡不拿焦点。

#### 展开

点整条，在原位向下展开（`activityStackOpen`）。点过的那一条不移动，下面的内容下移。每一步一行，高 28：左侧一条连线和图标，然后是动词、对象、结果、耗时。

| 步骤 | 行里显示 | 点开后 |
| --- | --- | --- |
| 思考 | 摘要的第一句，时长 | 完整摘要，`ink.secondary` |
| 过渡文字 | 全文，不加动词 | 无 |
| 读取、搜索 | 文件名或关键词，行数或结果数 | 无，点文件名打开文件 |
| 编辑 | 文件名，`+18 −6` | 最多 40 行差异，更多时 “Show All” 打开文件 |
| 运行 | 命令，结果，例如 “48 passed” | 最后 6 行输出，“Show All” 读完整输出 |
| 任务 | 当前任务，“1 of 3” | 任务列表 |

- 失败的运行展开时直接带输出，先显示说明原因的行（`activityStackFailedOpen`）。
- 运行中也可以展开。新步骤加在末尾，已有的行不动（`activityStackLive`）。
- 展开状态按轨迹条的 `id` 保存在这个会话里。

### 5.6 决策卡

画板：`blocks/decision-cards.elyx`、`screens/companion-needs-you.elyx`、`screens/chat-protocol-kit.elyx#orcaDecisionKit`。

Task Item、Permission、提问共用一个外框：宽度占满消息列，内边距 16，圆角 12，1 pt 琥珀描边，段间距 12。内容依次是标题和状态、问题、选项、自定义回答、操作行。

| 部分 | 规格 |
| --- | --- |
| 标题 | 14 号 Medium。Task Item 后面跟编号 `#12`，右侧是实心点和 “Needs You” |
| 问题 | 13 号，可以换行 |
| 选项 | 高 36，圆角 8，间距 4。左侧数字键，标签 12 号 Medium，说明 11 号。列宽小于 420 时说明换到第二行，高 44 |
| Recommended | 16 高的小标签，只是提示，**不预先选中** |
| 选中 | 浅墨色底、更清楚的边、右侧对勾。不用琥珀色 |
| 自定义回答 | 高 36，占位符 “Something else…”，随内容增高 |
| 操作 | 按钮高 28，间距 8。每张卡只有一个主按钮，总在外侧：Task Item 和提问靠右，它在最右；许可、计划和网址靠左，它在最左 |

**Task Item 的状态**

| 组件 | 情况 | 表现 |
| --- | --- | --- |
| `taskItemCard` | 等待回答 | Submit 不可用 |
| `taskItemChosen` | 选了一项 | Submit 可用，再点别的就换 |
| `taskItemReplying` | 自己写 | 清掉单选的选择 |
| `taskItemSubmitting` | 已提交 | “Submitting…”，全部锁定 |
| `taskItemUpdated` | `item_changed` | “The question changed. Choose again.”，新选项替换旧的，不保留选择 |
| `taskItemOffline` | 断线 | “Reconnecting…”，选择保留 |
| `taskItemMultiple`、`taskItemMultipleNext` | 多个问题 | 一次一题，“1 of 2”，“Next”，最后一题才是 Submit |
| `taskItemOlderHost` | 主机没有 `questionId` 能力 | “Update Orca to answer here.” 和 Open in Orca |
| `taskItemAnswered` | 已回答 | 收成一行：标题、选择、时间。多题时写 “2 answers”，点开看每题（`taskItemAnsweredOpen`） |
| `taskItemClosed` | `item_closed` | 收成一行，写 “Closed” |

数字键 1 到 8 选择，Return 提交，Esc 离开输入但保留内容。在别的设备上回答时，这张卡以同样的方式收起。

**Permission**：`approvalCard`（工具）、`planApprovalCard`（计划，“Approve”“Request Changes”）、`urlApprovalCard`（网址，“Open”“Decline”）。Allow Once 是唯一的主按钮。Always 的范围要写清楚，例如这条命令和这个目录。结果收成一行：“Allowed once”“Denied”“Cancelled”“Page opened”。

**提问**：`askQuestionCard`、`askQuestionMultiple`、`askQuestionFreeText`，结果是 `questionReceipt`。

**Worker 审批**：`blocks/worker-approvals.elyx#workerApprovalStack`，在输入框上方，一次展开一个。按钮依次是 Allow、Allow for Session、Deny。Allow 只对这一次有效。主机允许按会话授权时才有 Allow for Session，并写明只对这个 Worker 有效。

### 5.7 派发与 Worker 汇报

画板：`blocks/message-cards.elyx`、`screens/chat-protocol-kit.elyx#protocolDispatchKit`、`screens/chat-protocol-kit.elyx#protocolWorkerCallbacks`。

- **派发卡片**（`dispatchCard`）：宽度占满，写 Worker、Agent、任务和实时状态。点击打开 Worker。
- **汇报**（`workerCallbackRow`）：靠右，Worker 自己的头像加气泡，不是信封。最多 8 行，点击打开 Worker 看全文。`workerCallbackBlocked` 是失败的汇报。
- **等待中的 Agent Mail**：`agentMailWaiting`、`agentMailSending`、`agentMailFailure`、`agentMailDelivered`，按 `deliveryId` 原位替换。不计入个人队列。只有一个发送按钮：一轮正在运行时是 Steer，空闲时是 Send，失败后是 Retry。后面是 Edit 和 Delete。

### 5.8 用户消息、回答与其他记录

画板：`blocks/message-cards.elyx`、`screens/companion-main.elyx`、`screens/motion-streaming-kit.elyx`。

- **用户气泡**：贴合内容，最宽 456，内边距 8 和 12，圆角 12，13 号。`userMessageShort` 是短消息，`userMessageLong` 是长消息。悬停时显示时间、Copy 和 Rewind。超过 176 高时折叠，写 “Show More”，展开后写 “Show Less”。
- **回答**：13 号正文，没有气泡。代码块用编辑器同一套 GitHub 配色，底色是 `syntax.block`。在气泡里底色换成 `syntax.bg`，否则看不出边界。表格和代码块自己横向滚动，消息区不横向滚动。
- **恢复**（`usageResume`、`usageFailed`、`interruptedResume`、`restartResume`）：按钮靠右，依次是 Cancel、Switch、Continue。失败后最后一个是 Retry。没有核实过的去处时不显示 Switch。
- **流式输出**：逐词落定，末尾有 2 × 13 的墨滴，结束时淡出。
- **选择文字**：正文可以跨段、跨行选择。图标、按钮、计数和时间设 `user-select: none`，复制出来的内容才干净。
- **文件改动**（`turnChanges`）：一轮结束时一行，点开是文件列表。
- **分隔行**：切换 Agent、fork、清空上下文，都用同一种 24 高的细线加文字（`harnessSwitchedDivider`、`forkedFromDivider`、`contextClearedDivider`）。
- **其他卡片**：登录、用量、连接器、自动化等见 `screens/chat-protocol-kit.elyx#orcaCardRegistry`。没见过的类型用中性卡片显示文字，不猜测操作。

### 5.9 预览

画板：`blocks/message-cards.elyx#inlineVisualTrigger`、`screens/motion-streaming-kit.elyx#companionVisualHover`、`screens/preview-window.elyx`。

- 消息里只有一行入口，高 28：图标、标题、类型、打开箭头。
- 悬停或获得焦点 300 ms 后显示 320 × 220 的小图，靠近窗口边缘时翻到另一侧。
- 点击或 Return 打开**独立的 macOS 窗口**，默认 960 × 680，记住上次的位置和大小。再点同一个预览，把已有的窗口带到前面。
- 顶栏 44 高：红黄绿三灯、标题、Refresh、Open in Browser。绿灯进入系统全屏，全屏后顶栏收起，指针移到上边缘时再出现。
- `⌘W` 关闭预览窗，不影响主窗口。

| 状态 | 画板 | 文案 |
| --- | --- | --- |
| 加载中 | `previewLoading` | “Loading preview” |
| 失败 | `previewFailed` | “Couldn’t load the preview”、“Check the connection to lab-1.”、“Retry” |
| 文件没了 | `previewMissing` | “File not found”、“It’s no longer in this session.” |
| 超过 512 KiB | `previewTooLarge` | “Too large to preview”、“Pages open here up to 512 KiB.”、“Open in Browser” |

刷新时保留旧页面，新的准备好再换。

### 5.10 输入框与 Agent 切换器

画板：`blocks/composer.elyx`、`blocks/harness-menu.elyx`、`screens/companion-harness.elyx`。

输入框保持原生，圆角 16，内边距 12，聚焦时描边从 0.5 变成 1。工具行从左到右：附件、权限、**Agent 切换器**、上下文用量、（空隙）、发送。没有麦克风。

运行时只有最右边变：发送换成停止，写了草稿再加上 Queue 和 Steer。左边四个的位置不变。现在的代码会在一轮开始和结束时把模型按钮从右边移到左边再移回去，要去掉这两处条件：`Sources/ForcasChatUI/Composer/ChatComposer.swift:176`、`:190`。权限在运行时不能改，它的箭头变暗但仍占位（`:238` 现在会去掉箭头）。

**控件**（`harnessControl`）高 24，最宽 200：Agent 图标、“GPT-5 · High”、箭头。

| 组件 | 情况 |
| --- | --- |
| `harnessControlOpen` | 面板打开 |
| `harnessControlStaged` | 当前 Agent → 下一条的 Agent，两个图标 |
| `harnessControlFixed` | 只读会话，或者主机不能改：没有箭头 |

**面板**（`harnessMenu`）宽 288，在输入框上方 8 pt，左边与控件对齐。三段：Agent（两列）、模型、Effort 分段。绝不用系统原生的 Picker。

| 组件 | 情况 | 底部文字 |
| --- | --- | --- |
| `harnessMenuFast` | 模型支持 Fast Mode，多一个开关 | |
| `harnessMenuStaged` | 选了另一个 Agent，当前的标 “Current” | “Starts with your next message” |
| `harnessMenuQueued` | 当前一轮还没结束，或者还有没完成的任务 | “Starts after this turn”；有任务没完成时写 “Starts after this task” |
| `harnessMenuAgents` | 点了 “More Agents…”，不可用的变暗并写原因 | “Sign in”“Not installed” 写在行尾 |
| `harnessMenuOlderHost` | 主机太旧 | “Update Orca on lab-1 to switch Agents” |
| `harnessMenuPlain` | 模型没有 Effort | |

- 选模型或 Effort 不关闭面板。选 Agent 后，模型和 Effort 换成那个 Agent 的，默认选目录里 `isDefault` 的模型和它的 `defaultEffort`。
- 再选一次当前 Agent 就取消切换。
- 列表先用缓存，后台刷新，不要让面板等网络。
- **Main Chat 里换 Agent**：面板原位换成确认（`harnessConfirm`，288 × 160）。标题 “Switch forcass to Claude?”，正文 “Main Chat, new chats and automations will use Claude.”，按钮 Cancel 和 Switch。Return 确认，Esc 回到面板。
- 切换完成后，消息区出现 “Switched from Codex to Claude · This chat only”。

**队列**高 40，在输入框上方 8 pt。消息只在一轮运行时排队，本轮结束就自动发出，所以空闲的会话上没有队列。唯一的例外是主机扣住了它：`queuePause.reason` 是 `stopped`、`failed` 或 `restarted`（`orca:src/shared/agent-session/requests/agent-session-queued-message-wire.ts:14`）。

| 组件 | 情况 | 按钮 |
| --- | --- | --- |
| `queueStrip` | 一轮正在运行 | Edit（图标）、Steer、Remove（图标） |
| `queuePaused` | 主机扣住了队列 | Edit、Send Now（箭头图标）、Resume、Remove |
| `queueBusy` | 正在发出，标签写 “Sending” | 与 `queueStrip` 相同，整组变暗 |
| `queueExpanded` | 点 “Queued · 3” 展开，最高 160，超出滚动 | 每行各有一组。左边是拖动手柄，只能在自己的消息之间排序。已经标 “Steer” 的消息正在送进这一轮，只有 Edit 和 Remove。标 “Returned” 的是发送失败后退回来的，按钮是 Retry |

- 主机或这条消息不支持插话时没有 Steer。
- Resume 调用 `agentSession.queuedMessagesResume`。Orca 没有暂停队列的接口，`QueueActions.pause`（`Sources/ForcasChatUI/Composer/ComposerModel.swift:225`）从来没有被赋值，可以连同 `Sources/ForcasChatUI/Composer/QueueStrip.swift:104` 的分支一起删掉。

其余输入框状态（附件、插话、拖放、只读、重连）不变，画板都在 `blocks/composer.elyx`。

### 5.11 终端

画板：`blocks/terminal-follow.elyx`、`screens/companion-terminal.elyx`、`screens/terminal-contrast.elyx`。

- 浅色是白底 Tango Light，深色是 `#07080B`。Header 与终端同色，底边只有一条细线（`terminal.header-line`）。
- 浮层在两种终端上都是 94% 的底。验收画板是 `overTerminalLaunch`、`overTerminalProjects`、`overTerminalHosts`、`overTerminalUsage`、`overTerminalWorkers`、`overTerminalPorts`，以及各自的 `Dark`。文字对比度都要高于 4.5:1。
- 16 色样张是 `terminalPalette` 和 `terminalPaletteDark`。
- 选中的文字用前景色，不保留原来的颜色。绿色、黄色放在浅蓝选区上只有 2.2 到 2.7。
- 提示符、光标、查找、链接、重连、只读、退出的行为不变。`screens/companion-terminal.elyx` 共 45 张画板，跟随外观。

### 5.12 编辑器与文件抽屉

画板：`blocks/file-drawer.elyx`、`blocks/bot-directory.elyx`、`screens/companion-files.elyx`。

- **编辑器**：CodeMirror 6 + Lezer，只有 GitHub Light 和 GitHub Dark。12 号等宽，行高 20。有未保存修改时状态栏提示，`⌘S` 保存。行号旁的细条表示 Git 改动，正文没有差异底色。
- **只读**（`centerCodePreviewReadOnly`）：没有光标、保存和 Git 细条，仍可选择和复制。
- **太大**（`centerFileTooLarge`）：“24 MB · Too large to edit” 和 “Open in Default App”。
- **抽屉**：宽 208，打开时窗口加宽 216。先显示缓存，再后台刷新。标题的右键菜单有 Refresh 和 Clear Cache。
- **Bot 目录**：`companionBotDirectory` 是打开抽屉，`companionBotDirectoryFile` 是打开 `SOUL.md`。`AGENTS.md`、`CLAUDE.md`、`bot.json` 只读。
- Back 回到打开文件之前的会话，草稿和阅读位置不变。

### 5.13 键盘与无障碍

| 按键 | 作用 |
| --- | --- |
| Return、Shift-Return | 发送、换行 |
| `⌘W` | 见 5.2 |
| `⇧⌘L` | 在侧栏里定位当前标签 |
| `⌘S` | 保存文件 |
| `⌘F` | 在终端里查找 |
| 1 到 8 | 决策卡获得焦点时选择选项 |
| Space、Return | 展开或收起轨迹条、步骤 |
| Esc | 关闭最上面的一层 |

- 图标步骤要有完整的读法，例如 “Edited ChatTranscript.swift, 18 added, 6 removed”。整条的读法用悬停小卡的内容。
- 状态不能只靠颜色。运行、失败、停止都有文字。
- 新消息和状态变化用 `aria-live="polite"`，流式输出过程中不逐字播报，结束后播报一次。
- 焦点不因为流式更新、卡片收起或切换主题而丢失。卡片收成一行后，焦点落在那一行上。

---

## 6. Elyx 画板与组件索引

本次改动和新增的全部设计文件。路径从 `design/elyx/` 算起，**新**表示新增的文件。命令见 2.1，例如：

```sh
cd design/elyx
elyx css  blocks/decision-cards.elyx --ref taskItemCard --format json
elyx tree screens/companion-activity.elyx --ref companionActivityOpen --depth shallow
elyx find screens/companion-main.elyx --at 640,240      # 从坐标找到图层
```

### 6.1 变量、控件与图标

| 文件 | 导出 | 用途 |
| --- | --- | --- |
| `tokens/colors.elyx` | 新增 `terminal`、`syntax` | Tango Light 终端色板，GitHub Light 代码配色 |
| `tokens/colors-dark.elyx` | 新增 `darkTerminal`、`darkSyntax` | 深色终端画布，GitHub Dark 代码配色 |
| `controls/header-group.elyx` **新** | `headerCount`、`headerCountHover`、`headerCountOpen` | Workers 和 Ports 的数字段 |
| | `headerAction`、`headerActionHover`、`headerActionOpen`、`headerActionDisabled` | 抽屉、More、换行按钮 |
| | `headerActions`、`headerActionsQuiet` | 右侧整组。Quiet 是只剩两个按钮 |
| | `headerBack` | 左侧返回按钮 |
| `controls/board-title.elyx` **新** | `boardTitle` | 样张页的标题，不进应用 |
| `controls/badge.elyx` | 删除 `portPill`、`portPillActive` | 由 `headerCount` 代替。其余导出不变 |
| `resources/assets/` | 新增 `message-square-text.svg`、`fold-vertical.svg`、`flag.svg` | 来自 Lucide。过渡文字、压缩、目标 |

### 6.2 组件

**`blocks/sheet-header.elyx`**：Header、会话列表、More

| 符号 | 状态 |
| --- | --- |
| `sheetHeaderBot` | Bot 的会话，有 Worker 和 Port |
| `sheetHeaderBotWorkersOpen`、`sheetHeaderBotPortsOpen`、`sheetHeaderBotSessionsOpen`、`sheetHeaderBotFilesOpen`、`sheetHeaderBotMenuOpen` | 对应的段处于打开状态 |
| `sheetHeaderBotQuiet` | 没有运行中的 Worker |
| `sheetHeaderBotMain` | Main Chat |
| `sheetHeaderWorker`、`sheetHeaderWorkerDone`、`sheetHeaderWorkerKept`、`sheetHeaderWorkerReadOnly`、`sheetHeaderWorkerTerminal` | Worker 视图：运行中、已完成带倒计时、已保留、只读、终端 |
| `sheetHeaderWorktreeAgent`、`sheetHeaderWorktreePortsOpen`、`sheetHeaderWorktreeFilesOpen` | 工作区会话 |
| `sheetHeaderWorktreeTerminal` | 工作区终端 |
| `sheetHeaderWildTerminal`、`sheetHeaderWildTerminalFilesOpen`、`sheetHeaderWildTerminalPortsOpen` | 主机终端 |
| `sheetHeaderNoSelection`、`sheetHeaderMissingGroup` | 没有选中，或者选中的分组已经不在 |
| `sessionListPopover`、`sessionListEmpty` | 会话列表，以及没有其他会话 |
| `chatMenu`、`chatMenuClosed` | More 菜单，以及关闭后的撤销通知 |
| `groupContextEmpty`、`groupContextProject` | 侧栏分组的右键菜单 |

**`blocks/workers-popover.elyx`** **新**：Workers 下拉

| 符号 | 状态 |
| --- | --- |
| `workerItem`、`workerItemHover` | 运行中的一行 |
| `workerItemCurrent` | 正在看的 Worker |
| `workerItemOpening` | 正在重新打开终端 |
| `workerItemUnavailable` | 主机离线 |
| `workersPopover`、`workersPopoverCurrent`、`workersPopoverMany` | 普通、在 Worker 视图里、超过 7 行 |

**`blocks/ports-popover.elyx`**：Ports 下拉

| 符号 | 状态 |
| --- | --- |
| `portItem`、`portItemHover`、`portItemManaged`、`portItemStarting` | 一行：普通、悬停、由 Orca 管理、正在启动 |
| `portsPopover`、`portsEmpty` | 有转发、没有转发 |
| `portsAdding`、`portsChooseHost`、`portsConflict`、`portsInvalid` | 新建转发：输入端口、选主机、端口被占用、超出范围 |

**`blocks/activity-stack.elyx`** **新**：轨迹条

| 符号 | 状态 |
| --- | --- |
| `activityStep`、`activityStepHover`、`activityStepActive`、`activityStepFailed` | 单个图标 |
| `activityStack`、`activityStackHover` | 折叠 |
| `activityStackThinking`、`activityStackRunning` | 正在思考、正在运行 |
| `activityStackFailed`、`activityStackStopped` | 有失败、被停止 |
| `activityStackShort`、`activityStackLong` | 断开后的短条、超过 10 步 |
| `activitySummary` | 悬停整条 |
| `activityStepDetail`、`activityStepThought`、`activityStepRun` | 悬停单个图标：编辑、思考、运行 |
| `activityEvent`、`activityEventHover`、`activityEventFailed` | 展开后的一行 |
| `activityNote`、`activityThought`、`activityThoughtOpen` | 过渡文字、思考、展开的思考 |
| `activityEdit`、`activityEditOpen`、`activityDiff` | 编辑、展开的编辑、差异 |
| `activityTasks`、`activityOutput`、`activityOutputFailed` | 任务、命令输出、失败的输出 |
| `activityStackOpen`、`activityStackLive`、`activityStackFailedOpen` | 展开：已完成、运行中、有失败 |

**`blocks/decision-cards.elyx`** **新**：决策卡

| 符号 | 状态 |
| --- | --- |
| `decisionOption`、`decisionOptionHover`、`decisionOptionSelected` | 选项 |
| `decisionReply`、`decisionReplyFocused` | 自定义回答 |
| `decisionCard` | 公共外框 |
| `taskItemCard`、`taskItemChosen`、`taskItemReplying`、`taskItemSubmitting` | Task Item：等待、已选、自己写、提交中 |
| `taskItemUpdated`、`taskItemOffline`、`taskItemOlderHost` | 问题已更新、断线、主机太旧 |
| `taskItemMultiple`、`taskItemMultipleNext` | 多个问题：第一题、最后一题 |
| `taskItemAnswered`、`taskItemAnsweredOpen`、`taskItemClosed` | 已回答、展开的回答、已关闭 |
| `approvalCard`、`planApprovalCard`、`urlApprovalCard`、`approvalSubmitting` | Permission：工具、计划、网址、提交中 |
| `askQuestionCard`、`askQuestionMultiple`、`askQuestionFreeText` | 提问：单选、多选、文字 |
| `questionReceipt`、`approvalReceipt`、`approvalDenied`、`approvalCancelled`、`pageOpenedReceipt` | 各种结果 |

**`blocks/harness-menu.elyx`** **新**：Agent 切换器

| 符号 | 状态 |
| --- | --- |
| `harnessControl`、`harnessControlHover`、`harnessControlOpen` | 输入框里的控件 |
| `harnessControlStaged`、`harnessControlFixed`、`harnessControlClaude` | 已预选、不能改、当前是 Claude |
| `harnessMenu`、`harnessMenuFast`、`harnessMenuPlain` | 面板：普通、有 Fast Mode、没有 Effort |
| `harnessMenuStaged`、`harnessMenuQueued` | 已选另一个 Agent、要排队 |
| `harnessMenuAgents`、`harnessMenuOlderHost` | 全部 Agent、主机太旧 |
| `harnessConfirm` | Main Chat 的确认 |

**`blocks/message-cards.elyx`**：消息、汇报、预览入口、分隔行。本次重点：

| 符号 | 状态 |
| --- | --- |
| `userMessageRow`、`userMessageShort`、`userMessageLong` | 用户气泡：有附件、短、长 |
| `workerCallbackRow`、`workerCallbackHover`、`workerCallbackBlocked`、`agentMailRow` | Worker 汇报：成功、悬停、失败；其他 Agent 的消息 |
| `dispatchCard`、`dispatchReopened`、`dispatchFollowUp`、`dispatchHandoff`、`dispatchCompleted`、`dispatchFailed`、`dispatchStopped`、`dispatchQuestion`、`dispatchWaiting`、`dispatchGroup`、`dispatchExpanded` | 派发卡片的各种状态 |
| `dispatchMail`、`dispatchMailExpanded`、`itemOwnerMail`、`unverifiedMail` | 合并的汇报、条目来信、来源不可信的消息 |
| `agentMailWaiting`、`agentMailSending`、`agentMailFailure`、`agentMailDelivered` | 等待中的 Agent Mail |
| `inlineVisualTrigger`、`inlineVisualTriggerHover`、`inlineVisualHover` | 预览入口和悬停小图 |
| `harnessSwitchedDivider`、`harnessQueuedDivider`、`forkedFromDivider`、`contextClearedDivider` | 分隔行 |
| `turnChanges`、`turnChangesExpanded` | 一轮的文件改动 |
| `turnWorking`、`turnReceipt`、`turnStopped`、`turnSuperseded`、`turnInterrupted`、`turnUnconfirmed` | 一轮的状态 |
| `assistantMessageRow`、`markdownReply`、`streamingTextLiquidInk`、`streamingTextReduced`、`assistantProtocolReply`、`imageReference` | 回答：普通、Markdown、流式、减弱动效、协议回复、图片 |
| `historyLoading`、`historyFailure`、`earlierMessages`、`jumpToLatest` | 历史记录和回到最新 |
| `rewindConfirm`、`rewindUnavailable`、`rewindResult` | Rewind |
| `usageLimitCard`、`usageResume`、`usageWaiting`、`usageFailed`、`interruptedResume`、`restartResume` | 用量上限和恢复 |
| `processEvent`、`processEventExpanded`，以及 `importDoneCard`、`toolAddedCard`、`agentStartedCard`、`agentHandoffCard`、`automationSavedCard`、`waitEndedCard`、`botItemNoteCard`、`automationRunCard`、`automationResultCard`、`threadGoalCard`、`botContextCard`、`tidyUpCard`、`tookOverCard`、`subagentCard`、`backgroundTaskCard`、`pullRequestCard` | 一行的过程记录 |
| `recoveryCard`、`failureRecoveryCard`，以及 `authCard`、`connectorOfferCard`、`importPlanCard`、`botRequestCard`、`createOfferCard`、`googleSetupCard`、`composioSetupCard`、`webhookCard`、`automationBlockedCard`、`unknownCard`、`approvalExpired`、`approvalReadOnly`、`approvalRetry` | 需要处理的卡片 |
| `sentSessionRequest`、`sentHandoff`、`hostLink`、`goalBanner`、`subagentHead`、`providerTasks`、`providerIncomplete` | 发出的请求、断开的连接器、目标、subagent 和后台任务 |

**其他组件**

| 文件 | 符号和状态 |
| --- | --- |
| `blocks/composer.elyx` | 编辑器：`composerIdle`、`composerFocused`、`composerWaiting`、`composerReadOnly`、`composerDropTarget`、`composerHarnessStaged`、`composerWithAttachments`、`composerWithModes`。运行中：`composerStreaming`、`composerStreamingEmpty`、`composerStopping`、`composerQueuePrimary`、`composerSteerOnly`、`composerQueueOnly`、`composerStreamingWithQueue`、`composerQueueEditing` |
| | 队列：`queueStrip`、`queuePaused`、`queueBusy`、`queueExpanded`、`queueEditor`、`queueFailed`、`queueChanged`、`queueLeaseExpired`、`queueGone`、`queueUndo`、`recoverDraft`、`queueUnconfirmed`。提示：`uploadProgress`、`uploadFailure`、`reconnectFeedback` |
| | 其他：`rootTaskDock`、`rootTaskDockExpanded`、`composerAttachments`、`permissionMenu`、`contextRing`、`contextRingWarning`、`contextRingCritical`、`contextUsageMenu`、`composerSuggestions`、`asyncQuestion`、`asyncQuestionSkipped` |
| `blocks/worker-approvals.elyx` | `workerApproval`、`workerApprovalOnce`、`workerApprovalSubmitting`、`workerApprovalRetry`、`workerApprovalReadOnly`、`workerApprovalExpired`、`workerApprovalElsewhere`、`workerApprovalQueued`、`workerApprovalStack`、`workerApprovalSwitched`、`workerApprovalReceipt`、`workerDenialReceipt`、`pairedServerAsk` |
| `blocks/terminal-follow.elyx` | 面板：`liveWildTerminalPanel`、`liveWorktreeTerminalPanel`、`terminalAgentPanel`（Worker 终端）、`terminalConnecting`、`terminalDisconnected`、`terminalReconnecting`、`terminalSnapshotSync`、`terminalRetryRequired`、`terminalReadOnly`、`terminalProcessExited`、`terminalSessionChanged` |
| | 运行测试的过程：`terminalTest`、`terminalTestIdle`、`terminalTestTyped`、`terminalTestResumed`、`terminalTestFinished`。光标：`terminalPrompt`、`terminalPromptUnfocused`、`terminalPromptBar`、`terminalPromptUnderline`、`terminalPromptWide` |
| | 查找：`terminalFind`、`terminalFindMatches`、`terminalFindNoMatches`。链接：`terminalLinkText`、`terminalOSC8`、`terminalURL`、`terminalLocalPath`、`terminalRemotePath`、`terminalPathUnavailable`。命令：`terminalCommandJump`、`terminalCommandPrevious`、`terminalCommandMenu`、`terminalCommandOutput` |
| | 选择：`terminalSelectedText`、`terminalWrappedLine`、`terminalScrollbackSelection`。输入法：`terminalMarkedText`、`terminalComposition`、`terminalCompositionCommitted`。右键菜单：`terminalContextMenu` |
| `blocks/file-drawer.elyx` | 抽屉：`fileTreeSidebar`、`fileTreeSidebarRemote`、`fileTreeSidebarLoading`、`fileTreeSidebarSearch`、`fileTreeSidebarError`、`fileTreeSidebarBinary`、`folderRow`、`fileRow`、`fileLoadingBar`。编辑器：`centerCodePreview`、`centerCodePreviewUnwrapped`、`centerCodePreviewReadOnly`、`editorLine`、`editorStatus`、`editorStatusDirty`、`editorStatusSaving`、`editorStatusSaved`、`editorStatusError` |
| | 媒体和其他：`centerMediaPreview`、`centerImagePreview`、`centerAudioPreview`、`centerVideoPreview`、`imagePreviewLoading`、`previewZoomControls`、`imageZoomControls`、`minimumZoomControls`、`maximumZoomControls`、`defaultAppCard`、`defaultAppOpening`、`defaultAppOpenFailed`、`centerDefaultAppPreview`、`centerFileTooLarge` |
| `blocks/bot-directory.elyx` **新** | `botDirectory`、`botDirectorySelected`、`botSoulEditor` |
| `blocks/new-task-panel.elyx` | 只把 `choiceRow` 和 `segmentPair` 改为导出，供切换器复用。其余导出和外观都不变 |

### 6.3 画板

| 文件 | 画板 | 状态 |
| --- | --- | --- |
| `screens/companion-main.elyx` | `companionMain` | Bot 的会话，正在输出，3 个 Worker，一轮里有两条轨迹条 |
| | `companionMainChat`、`companionMainChatOnly` | Main Chat：有其他会话、没有其他会话 |
| | `companionUsageOverflow` | 侧栏 Usage 溢出，与侧栏定稿一致 |
| `screens/companion-header.elyx` **新** | `companionChatSwitcher`、`companionMoreMenu`、`companionChatClosed` | 会话列表、More、关闭后的撤销 |
| `screens/companion-workers.elyx` | `companionWorkers`、`companionWorkersOpen` | 有 Worker、列表打开 |
| | `companionWorkerView`、`companionWorkerViewDone`、`companionWorkerViewReadOnly`、`companionWorkerTerminal` | Worker 视图的四种情况 |
| | `companionWorkersAttention`、`companionWorkerFailed`、`companionWorkersCleared` | 有 Worker 等决定、失败的汇报、全部结束 |
| | `companionProviderOnly`、`stickyWorkerSummary` | 只有 subagent、刘海下的小窗 |
| `screens/companion-activity.elyx` **新** | `companionActivityHover`、`companionActivityStep`、`companionActivityOpen`、`companionActivityLive` | 悬停整条、悬停图标、展开、运行中展开 |
| `screens/companion-needs-you.elyx` | `companionTaskItem`、`companionTaskItemChosen`、`companionTaskItemAnswered` | Task Item：等待、已选、已回答 |
| | `companionNeedsYou`、`companionNeedsYouPorts` | 主会话的 Permission，以及同时打开 Ports |
| | `companionWorkerApprovals`、`companionWorkerSwitch`、`companionWorkerSubmitting`、`companionWorkerReceipt`、`companionWorkerOverflow`、`companionMixedApprovals` | Worker 审批：等待、切换、提交中、结果、超出高度、与主会话同时出现 |
| `screens/companion-harness.elyx` **新** | `companionHarnessOpen`、`companionHarnessStaged`、`companionHarnessQueued`、`companionHarnessSwitched`、`companionHarnessConfirm` | 切换器：打开、已预选、排队、已切换、Main Chat 确认 |
| `screens/preview-window.elyx` **新** | `previewWindow`、`previewFullScreen`、`previewBesideChat` | 独立窗口、全屏、与聊天并排 |
| | `previewLoading`、`previewFailed`、`previewMissing`、`previewTooLarge` | 加载中、失败、文件没了、太大 |
| `screens/companion-files.elyx` | `companionBotDirectory`、`companionBotDirectoryFile` | Bot 目录、打开 `SOUL.md` |
| | `companionFileCodePreview`、`companionFileDrawerClosed`、`companionFileTerminalDrawer`、`companionFileMinimalSearch` | 代码、抽屉关闭、终端里打开抽屉、窄栏搜索 |
| | `companionFileMediaPreview`、`companionFileVideoPreview`、`companionFileBinaryPreview` | PDF、视频、二进制 |
| `screens/companion-terminal.elyx` | `companionTerminal`、`companionTerminalConnectHost`、`companionTerminalMinimalConnectHost` | 主机终端，以及选择主机 |
| | `terminalProjectIdle`、`terminalProjectTyped`、`terminalProjectRunning`、`terminalProjectReturned`、`terminalProjectFallbacks` | 工作区终端：空闲、输入中、运行中、运行结束、标题退回规则 |
| | `terminalHostIdle`、`terminalHostTyped`、`terminalHostRunning`、`terminalHostReturned`、`terminalHostSSH` | 主机终端：同上，以及纯 SSH |
| | `terminalHostReconnecting`、`terminalHostResumed`、`terminalHostSnapshotSync`、`terminalHostRetry`、`terminalHostReadOnly`、`terminalHostExited`、`terminalHostChanged` | 重连、恢复、同步快照、需要手动重连、只读、已退出、换了进程 |
| | `terminalSearchEmpty`、`terminalSearchMatches`、`terminalSearchNone` | 查找：刚打开、有结果、没有结果 |
| | `terminalLinkPlain`、`terminalLinkOSC8`、`terminalLinkURL`、`terminalLinkLocal`、`terminalLinkRemote`、`terminalLinkUnavailable` | 链接：普通文字、OSC 8、网址、本机路径、远端路径、打不开 |
| | `terminalPromptJump`、`terminalPromptPrevious`、`terminalPromptMenu`、`terminalPromptSelection` | 在命令之间跳转、命令菜单、选择输出 |
| | `terminalSoftWrap`、`terminalScrollback`、`terminalIME`、`terminalIMECommitted` | 折行选择、滚动中选择、输入法组字、上屏 |
| | `terminalMinimalHostIdle`、`terminalMinimalHostRunning`、`terminalMinimalHostReturned`、`terminalMinimalProjectIdle`、`terminalMinimalProjectRunning`、`terminalMinimalProjectReturned`、`terminalMinimalReconnecting`、`terminalMinimalFind` | 窄栏下的同一组状态 |
| `screens/terminal-contrast.elyx` | `overTerminalLaunch`、`overTerminalProjects`、`overTerminalHosts`、`overTerminalUsage`、`overTerminalWorkers`、`overTerminalPorts` | 浮层压在浅色终端上 |
| | `overTerminalLaunchDark`、`overTerminalProjectsDark`、`overTerminalHostsDark`、`overTerminalUsageDark`、`overTerminalWorkersDark`、`overTerminalPortsDark` | 浮层压在深色终端上 |
| | `terminalPalette`、`terminalPaletteDark` | 16 色样张 |
| `screens/chat-protocol-kit.elyx` | `orcaChatProtocolKit`、`orcaCardRegistry`、`orcaDecisionKit`、`orcaTranscriptKit`、`protocolProcessCards`、`protocolAttentionCards`、`protocolWorkerCallbacks`、`protocolInlineVisuals`、`protocolDispatchKit`、`protocolMailWaiting`、`protocolMailDelivered`、`protocolRecoveryKit` | 每一种记录的样张 |
| `screens/chat-agent-detail.elyx` | `chatAgentDetail`、`subagentSheet` | subagent 的记录 |
| `screens/motion-streaming-kit.elyx` | `motionStreamingKit`、`companionVisualHover`、`composerScrollEdges`、`composerRaisedEdge` | 流式动效、预览小图、渐隐位置 |
| `screens/glass-states.elyx` | `glassTierMatrix`、`glassAccessibility`、`glassHighContrastSolid`、`glassWindowFocus`、`glassUnfocused` | 材质和辅助功能 |
| `screens/companion-minimal.elyx` | `minimalCompanionZen`、`minimalCompanionMainChat`、`minimalCompanionMainOnly` | 窄栏：正在输出、Main Chat、没有其他会话的 Main Chat |
| | `companionBotOwnStatus`、`companionMiraApproval`、`companionIrisQuestion`、`companionItemQuestion` | 标准窗口：两个 Worker 在等人、在 Worker 自己的会话里回答审批和提问、Bot 自己的 Task Item |
| | `minimalCompanionHoverBot`、`minimalCompanionHoverProjects`、`minimalCompanionHoverTerm`、`minimalCompanionCreateBot`、`minimalCompanionCreateProject`、`minimalCompanionCreateLocked`、`minimalCompanionCreateTerminal`、`minimalUsageOverflow` | 窄栏的弹层，只有背后的中间栏变了 |
| `screens/companion-projects.elyx` | `projectWorktreeAgent`、`projectNoSelection`、`projectOffline`、`projectChatUnavailable`、`projectWorktreeTerminal` | 项目会话 |
| `screens/ambient-pills.elyx` | `notchStickyChat`、`notchClickSequence`、`notchReducedMotion` | 刘海下的临时聊天，去掉了麦克风 |
| | `menuPreview`、`macosDynamicIsland`、`ambientPillStates`、`morphSequence`、`notchPoppedOut`、`notchDragSequence`、`notchPendingRelease` | 刘海的其他状态，刘海本身不变。`notchPoppedOut`、`notchDragSequence`、`notchPendingRelease` 里展开的主窗口换成了新的中间栏 |

下面三个文件只有弹层背后的中间栏变了，弹层本身与 `5c089de` 相同：

| 文件 | 画板 |
| --- | --- |
| `screens/companion-new-task.elyx` | `launchScopes`、`projectOverlayBase`、`projectNewFromWorktree`、`projectNewFromProject`、`projectChooseWorktree`、`projectCreateWorktree`、`projectCreateWorktreeHosts`、`projectEmptyWorktree`、`projectAddPath`、`projectAddHosts`、`projectAddRemote`、`projectAddClone`、`projectAddCloning`、`projectAddCloneFailed` |
| `screens/companion-bot-add.elyx` | `companionOverlayBase`、`companionBotAdd`、`companionBotAddAgent`、`companionCreateBot`、`companionCreateBotHosts`、`companionCreateBotRemote` |
| `screens/companion-reorder.elyx` | `companionPopOut`、`companionReorderBots`、`companionReorderProjects`、`companionReorderWorktrees`、`companionReorderHosts`、`companionChatMenu`、`companionWorktreeMenu`、`reorderLevels` |

另外三个文件的源码没有改，但它们继承上面的画板，所以中间栏也跟着变了：`screens/companion-window.elyx`（绿灯和居中放大）、`screens/companion-subscriptions.elyx`（Usage 弹层）、`screens/companion-command-k.elyx`（`⌘K` 面板）。

`flows/overview.elyx` 有 183 张画板，中间栏在最上方连成一片。箭头只在这个文件里显示。

### 6.4 删除的内容

| 删除 | 原因 |
| --- | --- |
| `blocks/worker-dock.elyx` | Header 下的 Worker 横条。由 `blocks/workers-popover.elyx` 和 Header 里的 Keep Open 代替 |
| `resources/assets/mic.svg` | 没有麦克风 |
| `resources/assets/target.svg` | 没有靶心按钮 |
| `resources/assets/power-off.svg` | Ports 里的 Close 改用 ×，没有别处再用它。Swift 端自己的图标不受影响 |

需要时可以从 `5c089de` 取回。

---

## 7. 实施顺序与验收

每一步都能单独合并、单独回退。前三步不依赖网页。

### 第 1 步：协议层，没有界面变化

| 内容 | 说明 |
| --- | --- |
| **D1 发送时写明 Agent** | 最先做，单独提交。它影响现有版本 |
| 能力标志 | 3.1 的六个 |
| D3 的解析和提交 | `BotItemQuestionState`、三个拼接函数、`answerItem` |
| D2 的定位 | 四步定位、`workerView`、`workerRead` 解码 |
| 其余新接口 | `setTargetSelection`、`workerAutoClose`、`workerKeepOpen`、`session.tabs.reopenClosed` |

验收：`OrcaProtocolTests` 和 `ForcasCoreTests` 覆盖第 4 节列出的用例。旧主机上发出的字段与现在完全相同。新接口登记进 `ORCA_PROTOCOL_MANIFEST.md`，`make audit-chat` 通过。

### 第 2 步：终端配色

D4。验收：`terminalPalette` 和 `terminalPaletteDark` 里的每个颜色都能在真实终端里对上，切换外观时不重建终端，也不丢滚动位置。

### 第 3 步：Header 和 Worker 视图

D6、D2 的界面、D10 里与 Header 相关的部分。可以先用现有的 `ChatTranscript` 显示 Worker 的会话。

验收：5.2 的表格里每一种视图都有渲染样例（`make render`）。数量用混合数据测。`⌘W` 的五步各有一个测试。

### 第 4 步：网页消息区

用一个开关保留主窗口现在的原生消息列表（建议偏好键 `chatCanvas`，默认关闭），两边可以对比，出问题能退回。

| 小步 | 内容 | 先决条件 |
| --- | --- | --- |
| 4a | 宿主、消息协议、只读消息流、代码块、图片。**先在 Mac 上测帧率、内存、透明和启动时间，再往下做** | 1.8 的指标达标 |
| 4b | 分段规则、轨迹条、思考 | 分段函数的测试先写 |
| 4c | 决策卡、派发、汇报 | 第 1 步 |
| 4d | 预览窗，D7 | |

验收：同一份会话记录在新旧界面里的行数和顺序一致，除了合并成轨迹条的部分。跨段选择、滚动跟随、切换会话、网页进程退出后的恢复都要手动过一遍。全部达标后默认打开，再过一个版本去掉开关，主窗口不再用原生消息列表。`ChatTranscript` 要留着，刘海下的临时聊天还在用。

### 第 5 步：编辑器并入画布

D8、D9。编辑器和消息区是同一页面里的两个视图，删除独立的编辑器 WebView。GitHub 配色可以提前单独改。

### 第 6 步：Agent 切换器

D11、5.10。验收用测试 Bot 走一遍 3.4 的每一行：空会话、空闲、运行中、有后台任务、主机太旧、Main Chat 确认、切回原来的 Agent。

### 每次提交前

```sh
make format
make check          # 含 audit-chat、lint、build、test
make render         # 界面有变化时，对照 Elyx 渲染图看两个主题
make perf           # 改了消息区或终端时
```

Elyx 有改动时，另外在 `design/elyx/` 里运行 `elyx diagnostics`，结果必须是 0 errors、0 warnings。

---

## 8. 风险与未验证项

| 项 | 影响 | 处理 |
| --- | --- | --- |
| WKWebView 没有在 Mac 上跑过 | 帧率、内存、透明和启动时间都是推断 | 第 4a 步先实测，不达标就调整 1.7 的动效 |
| 协议没有对真实主机调用过 | 结论只来自源码 | 用测试 Bot 和测试会话先走通提交答案、切换 Agent、`partyOpen` |
| 主机版本不同 | 旧主机拒绝不认识的字段 | 每个新字段先查能力，没有就按旧行为 |
| `drawsBackground` 是私有接口 | 系统升级后可能失效 | 封装在一处。失效时底色用 `surface.sheet`，界面仍可用 |
| 网页层的玻璃 | `backdrop-filter` 能不能采到原生层未知 | 设计已改用 94% 的底，不依赖它 |
| Streamdown 的默认样式依赖 Tailwind | 不处理时加粗和表格按钮没有样式 | 自己写样式，或在构建时让 Tailwind 扫描它，并关闭用不到的 `controls` |
| 逐词动画的开销 | 长回复可能掉帧 | 设长度上限，或改用只过渡颜色的做法 |
| 首次挂载大量历史很慢 | 切换会话卡顿 | 首屏只画 10 到 20 轮 |
| 过渡文字靠位置判断 | 输出中的文字可能先当作回答显示，随后收进轨迹条 | 设计已接受这个变化。以后主机如果给出标记，改用标记 |
| 终端没有 Worker 数量 | Orca 把 Worker 挂在聊天会话上 | 设计已按此处理 |
| 设计图的字体 | 渲染图用的是后备字体，字宽与 SF Pro 和苹方不同 | 在 Mac 上用系统字体重看一遍，重点是 Header 标题、Workers 行、切换器和决策卡选项的截断 |
| 右侧抽屉另有设计分支 `ZinkLu/elyx-right-drawer-v4` | 它重画了文件树和 Bot 目录，并加入 Bot 的 Items | 它只新增文件，与本分支没有同名文件。先合并本分支，再合并它，然后按它的 `docs/right-drawer-design-and-impl-spec.md` 第 4 节接入。接入后，本文里的 `fileTreeSidebar` 系列和 `botDirectory` 由它的 `rightDrawer` 系列代替 |

---

## 附录 A 接口速查

| 动作 | 方法 | 关键参数 | 身份或能力 |
| --- | --- | --- | --- |
| 订阅 Worker | `orchestration.workerDockSubscribe` | `party`、`includeRows`、`currentOnly` | WebSocket |
| 停止 Worker 派发 | `orchestration.workerDockStop` | `party`、`dispatch` | owner，只限本机 Worker |
| Worker 的定位信息 | `orchestration.sessionWorkers` | `session` | |
| 查 Worker 在哪里 | `orchestration.partyLocation` | `address: "dispatch:<id>"` | 只问所在主机 |
| 打开 Worker 终端 | `orchestration.partyOpen` | `address: "dispatch:<id>"` | 只问所在主机，会启动进程 |
| 只读记录 | `orchestration.workerRead` | `dispatch`、`source`、`cursor`、`limit` | |
| 自动关闭时间 | `orchestration.workerAutoClose` | `sessionId`、`paneKey`、`terminal` 三选一 | `orchestration.worker-keep-open.v1` |
| 保留 Worker | `orchestration.workerKeepOpen` | 同上，加 `keep` | `orchestration.worker-keep-open.v1` |
| Worker 审批 | `orchestration.workerApprovalsSubscribe`、`orchestration.approvalAnswer` | `dispatchId`、`approvalId` | WebSocket |
| 读会话 | `agentSession.history`、`agentSession.subscribe` | `sessionId`、`cursor` | 订阅需要 WebSocket |
| 会话状态 | `agentSession.subscribeStatus` | | WebSocket |
| 完整输出 | `agentSession.item` | `sessionId`、`itemId` | `agent-session.item-detail.v1` |
| 关闭标签 | `session.tabs.close` | `worktree`、`tabId`、`reason: "user"` | |
| 关闭会话 | `agentSession.close` | `sessionId` | |
| 撤销关闭 | `session.tabs.reopenClosed` | `worktree` | |
| Agent 列表 | `bots.agentChoices`、`agentSession.agents` | | |
| 模型列表 | `agentSession.modelCatalog` | `agent`、`sessionId` 或 `worktree` | |
| 当前模型 | `agentSession.options`、`agentSession.setOption` | `sessionId` | |
| 预选 Agent | `agentSession.setTargetSelection` | `envelope`、`targetSelection` | `agent-session.staged-target-selection.v1` |
| 发送 | `agentSession.send` | `envelope`、`body`、`delivery`、`targetSelection`、`optionsAgent` | 后两个需要 `agent-session.switch-provider.v2` |
| 停止当前轮次 | `agentSession.cancel` | `sessionId` | |
| 回答 Permission | `agentSession.respondToApproval` | `itemId`、`optionId` | |
| 回答提问 | `agentSession.respondToQuestion` | `itemId`、`answers` | |
| 读 Task Item | `bots.items.owner.show` | `item`、`newest: true` | owner |
| 回答 Task Item | `bots.items.owner.comment` | `item`、`text`、`questionId`、`requestId` | owner，`bots.item-comment-question-id.v1` |
| 变更推送 | `runtime.clientEvents.subscribe` | | WebSocket |
| 文件 | `files.readDir`、`files.searchPaths`、`files.stat`、`files.readChunk`、`files.writeIfUnchanged` | `worktree`、`relativePath` | |
| 预览内容 | `agentSession.readVisual` | `sessionId`、`file` | |
| 新建终端 | `terminal.create` | `terminalColorQueryReplies` | |

---

## 附录 B 色板

数值与 `design/elyx/tokens/colors.elyx` 和 `design/elyx/tokens/colors-dark.elyx` 相同。改颜色先改那两个文件。

### B.1 浅色终端：Builtin Tango Light

底色 `#ffffff`，前景和光标 `#2e3434`，选区 `#accef7`，选中文字用前景色（7.8:1）。

“文字用”是修正到 4.5:1 以上的颜色。色块和背景仍用原色。

| ANSI | 名字 | 原色 | 对比度 | 文字用 | 对比度 |
| --- | --- | --- | --- | --- | --- |
| 0 | black | `#2e3436` | 12.65 | 原色 | |
| 1 | red | `#cc0000` | 5.89 | 原色 | |
| 2 | green | `#4e9a06` | **3.53** | `#3f7c04` | 5.13 |
| 3 | yellow | `#8e7700` | **4.39** | `#7f6b00` | 5.24 |
| 4 | blue | `#3465a4` | 5.93 | 原色 | |
| 5 | magenta | `#75507b` | 6.58 | 原色 | |
| 6 | cyan | `#05727e` | 5.65 | 原色 | |
| 7 | white | `#6a6a6a` | 5.41 | 原色 | |
| 8 | bright black | `#555753` | 7.31 | 原色 | |
| 9 | bright red | `#ef2929` | **4.18** | `#d72424` | 5.04 |
| 10 | bright green | `#1b7a1b` | 5.46 | 原色 | |
| 11 | bright yellow | `#6d5a00` | 6.75 | 原色 | |
| 12 | bright blue | `#204a87` | 8.78 | 原色 | |
| 13 | bright magenta | `#ad7fa8` | **3.29** | `#8b6687` | 4.83 |
| 14 | bright cyan | `#034b50` | 9.88 | 原色 | |
| 15 | bright white | `#3d3d3d` | 10.86 | 原色 | |

### B.2 深色终端

底色 `#07080b`，前景 `#f5f7fa`，光标 `#30d158`，选区 `#63a6ff` 32%。选中文字用前景色（10.6:1）。

| ANSI | 颜色 | 对比度 | ANSI | 颜色 | 对比度 |
| --- | --- | --- | --- | --- | --- |
| 0 black | `#15171d`，文字用 `#66686d` | 1.12，文字 3.59 | 8 bright black | `#8b909b` | 6.26 |
| 1 red | `#ff9e94` | 10.08 | 9 bright red | `#ff9e94` | 10.08 |
| 2 green | `#76dba1` | 11.84 | 10 bright green | `#76dba1` | 11.84 |
| 3 yellow | `#fac779` | 12.88 | 11 bright yellow | `#fac779` | 12.88 |
| 4 blue | `#91bdfc` | 10.38 | 12 bright blue | `#91bdfc` | 10.38 |
| 5 magenta | `#d7a6ef` | 10.10 | 13 bright magenta | `#d7a6ef` | 10.10 |
| 6 cyan | `#85d9dd` | 12.37 | 14 bright cyan | `#85d9dd` | 12.37 |
| 7 white | `#c7cbd4` | 12.32 | 15 bright white | `#f5f7fa` | 18.66 |

Orca 的默认深色是 Ghostty Default Style Dark，MVP 不用，列在这里供以后替换：底 `#282c34`，前景和光标 `#ffffff`，选区 `#5a7898`。0 到 7：`#1d1f21` `#cc6666` `#b5bd68` `#f0c674` `#81a2be` `#b294bb` `#8abeb7` `#c5c8c6`。8 到 15：`#666666` `#d54e53` `#b9ca4a` `#e7c547` `#7aa6da` `#c397d8` `#70c0b1` `#eaeaea`。

### B.3 代码：GitHub Light 与 GitHub Dark

编辑器和聊天代码块共用。最后两列是在 `syntax.bg` 上的对比度，在 `syntax.block` 上也都高于 4.5:1。轨迹条里的差异不做语法高亮，整行用 `accent.diff-add-*` 和 `accent.diff-del-*`。

| 用途 | 变量 | Light | Dark | Light | Dark |
| --- | --- | --- | --- | --- | --- |
| 底色 | `syntax.bg` | `#ffffff` | `#0d1117` | | |
| 代码块底、当前行 | `syntax.block`、`syntax.active` | `#f6f8fa` | `#151b23` | | |
| 正文 | `syntax.ink` | `#1f2328` | `#f0f6fc` | 15.80 | 17.39 |
| 注释、行号 | `syntax.comment`、`syntax.gutter` | `#59636e` | `#9198a1` | 6.11 | 6.50 |
| 关键字 | `syntax.keyword` | `#cf222e` | `#ff7b72` | 5.36 | 7.51 |
| 字符串 | `syntax.string` | `#0a3069` | `#a5d6ff` | 12.81 | 12.31 |
| 数字、常量 | `syntax.number` | `#0550ae` | `#79c0ff` | 7.59 | 9.73 |
| 函数 | `syntax.function` | `#6639ba` | `#d2a8ff` | 7.34 | 9.72 |
| 类型、声明的名字 | `syntax.type-name`、`syntax.definition` | `#953800` | `#ffa657` | 7.39 | 9.77 |
| 属性 | `syntax.property` | `#0550ae` | `#79c0ff` | 7.59 | 9.73 |
| 标签 | `syntax.tag` | `#0550ae` | `#7ee787` | 7.59 | 12.32 |
| 选区 | `syntax.selection` | `#54aeff` 40% | `#388bfd` 40% | | |
| Git 新增 | `syntax.added` | `#1a7f37` | `#3fb950` | 5.08 | 7.45 |
| Git 修改 | `syntax.modified` | `#9a6700` | `#d29922` | 4.87 | 7.50 |
