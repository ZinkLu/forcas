# Forcas 中间栏设计与实现规范

这份文档给实现中间栏的工程师和 Agent 使用。它说明每个区域的外观和状态、要用的 Orca 接口、现有代码里必须修的缺陷，以及实施顺序。

三个来源各管一件事：

| 来源 | 决定什么 |
| --- | --- |
| `design/elyx/` | 外观、尺寸、文案和状态。规则写在 `design/elyx/AGENTS.md`，与本文冲突时以它为准 |
| Orca 源码 | 协议。本文只收录在审计版本里逐行核对过的接口和字段 |
| 本文 | 两者怎么对应、现有代码差在哪里、先做什么 |

仓库里有三份规范。同一件事只在一份里写全，另外两份引用它：

| 规范 | 写全了什么 |
| --- | --- |
| 本文 | Header、消息区、输入框、终端、编辑器和预览窗。三份共用的部分也在这里：网页依赖（1.3）、动效（1.7）、身份与能力（3.1）、Worker 的定位（3.2）、Task Item 的提交（3.5）、Slash Command（3.10、3.11），以及合在一起的实施顺序（第 7 节） |
| `docs/right-drawer-design-and-impl-spec.md` | 右边栏：文件树、文件图标、Finder、上传下载、Bot 目录，以及 Bot 事项的列表和详情 |
| `docs/notch-and-edge-dock-spec.md` | Notch：停靠、菜单栏、监控槽位、拖动，以及单击展开的小窗 |

动手前先读第 0、1、2、4、7 节，再按要做的区域查第 3、5、6 节。附录 C 是已经跑通的网页代码，可以直接拿来用。

---

## 0. 基线与约定

### 0.1 审计基线

| 项 | 值 |
| --- | --- |
| 合流分支 | `ZinkLu/elyx-v4-unified`，包含左侧栏、中间栏、右边栏和 Notch 四份设计。从它开始实现 |
| 设计基线 | `5c089de`（`ZinkLu/elyx-middle-pane-base`），左侧栏已验收。中间栏是 `e7156e0` |
| Forcas 代码 | `501e8cdae1b538725e95360dd766af26f33a2452`。`Sources/` 和 `Tests/` 到合流分支没有变化，本文的 Swift 行号仍然有效 |
| Orca 审计版本 | `50dd64bfd0736a25d0fc39fb76cee4269d207ae2`，v1.4.214，2026-12-22 |
| Orca 复查版本 | `13691a1b83049a57529ecb9723d2f6963c21a088`。本文引用的文件里只有 `bot-launch-sync.ts` 和 `structured-agent-session-queued-target-commit.ts` 有小改动，结论不变 |
| Slash Command 的审计版本 | `ec2431473fdc8596b9e143bd796dbc544b4db686`，v1.4.214。3.10、3.11、D12 和 3.1 里相关的能力，Orca 行号以它为准。另外两份规范用的也是它 |
| 最低系统 | macOS 14，对应 Safari 17 的 WebKit |

### 0.2 写法

- `Sources/…`、`Tests/…`、`Scripts/…`、`design/…` 是本仓库路径。`orca:` 开头的是 Orca 仓库路径，行号以审计版本为准。
- `blocks/activity-stack.elyx#activityStack` 表示这个 Elyx 文件里的导出符号，路径从 `design/elyx/` 算起。
- 协议结论都来自源码，**没有对真实主机调用过**。其他没有验证的内容会写明“未验证”。
- 网页的数字来自一个能运行的原型，在 Linux 上用 WebKit 17.4、18.2、27.2 和 Chromium 153 测过。那台机器没有显卡加速，所以只能比较方案之间的快慢，不代表 Mac 上的 WKWebView。

### 0.3 用词

| 用词 | 含义 |
| --- | --- |
| Agent | 在会话里执行任务的程序，例如 Codex、Claude。界面一律写 Agent。协议和部分源码把它叫 harness |
| Worker | 父会话通过 Orca 派出的独立任务，有自己的 `dispatchId`。Agent 自带的 subagent 不是 Worker |
| 父会话 | 派出 Worker 的那个会话 |
| Main Chat | Bot 的主会话，满足 `bot.chatSessionId === sessionId`。Orca 界面叫 Home Chat |
| Task Item | Bot 的任务条目，接口是 `bots.items.*`。右边栏规范叫“事项”，是同一个东西 |
| 轨迹条 | Activity Stack，把连续的中间步骤收成一条的组件 |
| 预选 | 会话上记录的“下一条消息用哪个 Agent”，字段是 `stagedTargetSelection` |
| owner | 通过 WebSocket 配对的客户端身份。Orca 把它当作本人 |
| 固定区 | 输入框，以及它上方的审批、任务和队列 |
| 画布 | 主窗口的消息区，一个透明的 `WKWebView`，里面是 React |
| 原生列表 | 现有的 `ChatTranscript`。小窗一直用它，画布做好之前主窗口也用它 |
| 小窗 | 单击 Notch 展开的 420 × 400 面板，见 `docs/notch-and-edge-dock-spec.md` |

### 0.4 已定的决定

下面这些来自用户确认过的要求，实现时不要重新讨论。

| 主题 | 决定 |
| --- | --- |
| 分工 | 消息区换成透明的 `WKWebView` + React。窗口、侧栏、Header、弹层、终端、预览窗和**输入框**保持原生 |
| 协议 | Swift 是唯一的协议客户端。网页拿不到任何令牌、主机地址或 RPC 通道 |
| 网页依赖 | 1.3 的清单就是终版：React 19、两个 Radix 原语、CSS Modules，其余自己写。清单以外的包一律不装 |
| 液态玻璃 | 全部留在原生层。网页里没有玻璃，也不装任何网页玻璃库，见 1.1 |
| 流式文字 | 不做打字机。新文字成片地柔和渐现，画面平滑贴底，见 1.7 |
| 执行中的动效 | 每一种正在执行的步骤都有自己的小动效，做完后安静地变回灰色静止图标，见 1.7 |
| 动效 | 网页里由脚本或关键帧驱动的动效按 60 fps 验收，滚动跟随屏幕刷新率 |
| Slash Command | 目录和执行都优先用 Orca 服务端的能力，客户端不写死命令表，见 3.10 |
| `/resume` | 客户端自己做的第一个命令，见 3.11 |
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
| Open in Orca | 只留在四处：More 菜单；右边栏的事项详情；主机太旧、不能在这里回答的 Task Item；只有 Orca 能完成的步骤（登录、连接器、导入、被挡住的自动化、主机拒绝的 Rewind、来自 Bot 或配对服务器的请求、已过期或属于别人的审批） | 能在这里做完的事都不离开 Forcas |
| 等人决定的 Worker | 不计入数量，也不在下拉里。入口是派发卡片和输入框上方的审批 | 数量只报正在运行的 |
| 没有 Close 的视图 | Main Chat 和 Worker 视图的 More 里没有 Close | Main Chat 不能删除。关掉 Worker 的会话会让它停下 |
| `⌘W` | 依次关菜单、关文件、从 Worker 返回、关会话、隐藏窗口，见 5.2 | 现在的版本没有关会话这一步 |
| 撤销 | 关闭后显示 “Chat closed · Undo” 6 秒 | `⌘W` 容易误按，Orca 有恢复标签的接口 |
| 切换器的位置 | 紧跟在权限后面，空闲和运行时都在同一处 | 运行中也能切换，按钮不该跟着一轮的开始和结束左右移动 |
| Keep Open | Worker 完成后，Header 右侧显示它和倒计时 | Orca 约 2 分钟后自动关闭 Worker 的终端 |
| 队列没有 Pause | 运行时每条消息可以 Steer，主机扣住队列时显示 Resume，见 5.10 | 基线画了 Pause，但 Orca 没有暂停队列的接口，应用也从来没有显示过它 |
| 正在写的文字 | 轨迹条正下方的流式文字，先在条里显示成 “Writing 0:05”。后面还有步骤就收进条里，没有就是回答，见 5.5 | 主机不区分过渡文字和回答。这样两种结局都不会让画面跳动 |
| 列表的字号 | 列表、表格、公式和提示块用 12 号，正文是 13 号 | 设计稿这样画。现在界面里的列表也是 13 号，改完会小一号 |
| 动效的数值 | 1.7 的时长和幅度是起始值 | 用户定了方向，具体数值要在 Mac 上看过再定 |
| `/` 菜单 | 命令和 Skill 在同一个列表里，标题是 “Commands and Skills” | 在 Orca 里，除了 Codex，Skill 也用 `/` 打开 |
| `/resume` 的面板 | 在输入框上方的同一块面板里选，只列当前工作区里的会话 | 不离开输入框，也不用新做一个窗口 |

---

## 1. 架构边界与 MVP 技术栈

### 1.1 原生和网页怎么分

| 区域 | 技术 | 位置 |
| --- | --- | --- |
| 窗口、红绿灯 | AppKit + SwiftUI | `Sources/Forcas/`，本次不改 |
| Notch、四边停靠、小窗 | AppKit + SwiftUI | 见 `docs/notch-and-edge-dock-spec.md` 第 7 节 |
| 侧栏 240 pt 和窄栏 36 pt | SwiftUI | 设计已验收，本次不改 |
| Header 和它的下拉 | SwiftUI | `Sources/Forcas/Workspace/SheetHeader.swift`、`ContextActions.swift`、`PortPopover.swift` |
| **消息区** | 透明 `WKWebView` + React | 新增 `Sources/ForcasChatUI/Canvas/ChatCanvas.swift`（建议名） |
| “回到最新”圆钮 | SwiftUI 玻璃 | 盖在画布上面，贴着固定区。画布只报告该不该显示，见 1.4 的 `latest` |
| 输入框、附件、队列、`@` 和 `/` 菜单、输入法 | SwiftUI + AppKit | `Sources/ForcasChatUI/Composer/`，共 2,024 行，保留 |
| Worker 审批、根任务摘要 | SwiftUI | `Sources/ForcasChatUI/Transcript/WorkerApprovals.swift`、`ChatTasks.swift` |
| Agent 切换器 | SwiftUI | 新增 `Sources/ForcasChatUI/Composer/HarnessSwitcher.swift` |
| 终端 | GhosttyVt + SwiftUI `Canvas` | `Sources/ForcasCore/Terminal/`、`Sources/Forcas/Terminal/` |
| 文件编辑器 | CodeMirror 6，独立 `WKWebView` | `Sources/Forcas/Files/CodeEditor.swift`。第 5 步并入画布 |
| 预览窗 | `NSWindow` + 沙盒 `WKWebView` | 新增 `Sources/Forcas/Workspace/PreviewWindow.swift` |
| 右边栏 | SwiftUI | 见 `docs/right-drawer-design-and-impl-spec.md` 的 1.8、1.17 和 2.11 |

四条边界：

1. **玻璃只画在原生层。** 窗口、侧栏、Header 胶囊、弹层、输入框、“回到最新”都是原生玻璃，画布的背景透明，里面只有纯色。网页里不写 `backdrop-filter`，也不装任何网页玻璃库，原因是实测出来的：
   - 液态玻璃的“液态”来自折射，网页只能靠 `backdrop-filter: url(#…)` 做。WebKit 17.4、18.2、27.2 都不支持，写了以后连普通的模糊也一起失效。
   - 在 WebKit 主干上，这种写法会让 GPU 进程反复崩溃（[WebKit 245510](https://bugs.webkit.org/show_bug.cgi?id=245510)，没有修复）。
   - 普通模糊也靠不住：Safari 26 起才能采到画布后面的原生内容，更早的系统采不到。值里用了 `var()` 时，18.2 会整条失效（[WebKit 297620](https://bugs.webkit.org/show_bug.cgi?id=297620)）。
2. **网页里的浮层画成实色。** 轨迹条的速览卡和预览小图用 `surface.popover` 的颜色，不透明度改成 100%。没有模糊时，94% 的底会透出字影。改成实色后，和设计图相差不超过 1/255。
3. **分段在 Swift 里做。** 哪些步骤进同一条轨迹条、哪些卡片会断开它，由 `ChatRow.sections`（`Sources/ForcasChatUI/Transcript/ChatRegistry.swift:131`）决定。它是纯函数，已有 `ForcasChatUITests` 覆盖。画布和原生列表都只画它给出的行，所以两边不会各排各的。
4. **一个窗口一个画布。** 一个 `WKWebView` 不能同时出现在两个窗口，所以小窗一直用原生列表。它遵守同样的分段、流式和动效规则，见 `docs/notch-and-edge-dock-spec.md` 4.4。

### 1.2 Target 归属与打包

根目录 `AGENTS.md` 的四个 target 边界不变：

| Target | 本次新增 | 限制 |
| --- | --- | --- |
| `OrcaProtocol` | 新字段的解析、能力标志、请求参数 | 不能引入 AppKit、SwiftUI、WebKit。载荷只用 `JSONValue` |
| `ForcasCore` | 打开 Worker、提交答案、切换 Agent、命令目录、`/resume`、清理缓存的流程 | 不能引入 AppKit、SwiftUI、WebKit |
| `ForcasChatUI` | 画布宿主、分段、Agent 切换器、生成的颜色和图标 | 可以用 WebKit，**不能依赖 `ForcasCore`**。所有操作经过 `ChatCallbacks` |
| `Forcas` | Header、预览窗、菜单 | 不写协议调用 |

```text
Scripts/Canvas/                                 源码，和 Scripts/Editor/ 同级
├─ package.json  package-lock.json  tsconfig.json  vite.config.ts  index.html
├─ scripts/tokens.mjs                           从 design/elyx 生成网页和 Swift 用的颜色、尺寸、图标
├─ src/                                         组件和附录 C 的模块，每个组件配一个 *.module.css
│  └─ tokens.css  glyphs.tsx                    生成的文件，不手改
├─ code/index.ts                                代码高亮，出现代码块时才加载
└─ test/                                        合同测试、交互测试
Scripts/build-canvas.sh                         打包脚本
Sources/ForcasChatUI/Resources/Canvas/          产物：index.html  chat.js  chat.css  code.js  Licenses.txt
Sources/ForcasChatUI/Theme/DesignTokens.swift   生成的原生颜色
Sources/ForcasChatUI/Theme/DesignGlyphs.swift   生成的原生图标
Sources/ForcasChatUI/Canvas/
├─ ChatCanvas.swift                             WKWebView 宿主
├─ CanvasBridge.swift                           消息编解码、序号、动作分发
└─ CanvasProjection.swift                       会话记录转成行，分段沿用 ChatRow.sections
```

产物和生成的文件都提交进仓库，平时编译 Forcas 不需要 Node。这些 JavaScript 依赖只在构建时使用，不违反“零第三方 SPM 依赖”。

**打包时要改的六处。** 漏掉第 4 处最隐蔽：调试时一切正常，打包出来的应用里消息区是空白的。

| 位置 | 改什么 |
| --- | --- |
| `Scripts/build-canvas.sh`（新） | 照 `Scripts/build-editor.sh` 写：在临时目录里 `npm ci --ignore-scripts --no-audit --no-fund`，打包，生成 `Licenses.txt`，全部成功后再替换产物目录 |
| `Makefile` | 照 `editor` 加 `canvas` 目标，再加 `check-canvas` 跑合同测试（2.2）。两个都写进 `.PHONY` 和 `help` |
| `Package.swift:40` | ForcasChatUI 的资源加 `.copy("Resources/Canvas")` |
| **`Scripts/build-app.sh:47-55`** | 它逐个目录复制资源，**不会自动带上新目录**。照 `Render` 的写法加 `Canvas`：`ditto` 复制，再用 `test -s` 和 `cmp` 核对五个文件 |
| 资源查找 | 照 `Sources/ForcasChatUI/Visual/ChatRenderScripts.swift:22-31`：打包后的应用用 `Bundle.main`，调试和测试用 `Bundle.module`，子目录写 `Canvas` |
| `.github/workflows/ci.yml` | 重新打包一次，再用 `git diff --exit-code` 确认提交的产物和源码一致 |

- 用 Vite 8 打包成**普通脚本**（IIFE），目标 `safari17`，分两次：先 `chat.js` 和 `chat.css`，再 `code.js`。本地页面里的 `type="module"`、`import()` 和 `fetch` 都会被 WebKit 拦下，所以 `code.js` 也用插入 `<script>` 的方式加载。配置见附录 C.9。编辑器自己的 esbuild 脚本不变。
- `loadFileURL(_:allowingReadAccessTo:)` 的读取范围给到上一级 `Resources` 目录，画布就能直接用 `../Render/katex.min.js`，不用再带一份 KaTeX。
- 新用到的 RPC 要登记到 `Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md`，并通过 `make audit-chat`。

### 1.3 依赖

**下面就是终版清单，用户已经定下来了。** 版本写死，不用 `^`，`package-lock.json` 提交。要加清单以外的包，先改这一节并说明原因。

体积是按表中顺序逐个加入时增加的大小，单位 KB，括号里是 gzip。

| 包 | 版本 | 用在哪里 | 体积 | 许可 |
| --- | --- | --- | --- | --- |
| `react`、`react-dom` | 19.3.1 | 画布框架 | 223.7（69.2） | MIT |
| `@radix-ui/react-collapsible` | 1.2.6 | 轨迹条、派发卡、文件改动的展开 | 15.1（5.2） | MIT |
| `@radix-ui/react-hover-card` | 1.3.1 | 轨迹条的速览卡、预览小图 | 42.1（14.8） | MIT |
| `react-markdown` | 10.1.0 | Markdown 转成 React 元素 | 119.7（36.5） | MIT |
| `remark-gfm` | 4.0.1 | 表格、任务列表、删除线 | 46.8（14.0） | MIT |
| `remark-cjk-friendly` | 2.3.5 | 中文标点旁的加粗。不加它，`**加粗。**后面` 不会生效 | 23.5（9.0） | MIT |
| `remark-math` | 6.0.0 | 识别公式 | 5.8（1.8） | MIT |
| `remend` | 1.5.2 | 流式输出时补齐还没写完的标记 | 26.3（10.0） | Apache-2.0 |
| `marked` | 18.4.4 | 只用它把全文切成块 | 66.0（20.9） | MIT |
| KaTeX | 0.18.10 | 公式排版。用仓库里已有的 `Resources/Render/katex.min.js`，出现公式时才加载，不新增 | 273.9（76.7） | MIT |
| `@lezer/highlight` | 1.2.5 | 代码着色，出现代码块时才加载 | 26.0（9.1） | MIT |
| `@codemirror/language` | 6.13.1 | 语言解析，同上 | 227.0（73.4） | MIT |
| `@codemirror/lang-javascript` | 6.2.5 | JS、TS、JSX，同上 | 107.9（40.4） | MIT |
| `@codemirror/legacy-modes` | 6.5.5 | Swift、Shell、JSON、Python，同上。其余语言复用 `Scripts/Editor/editor.js` 里的解析器表 | 30.5（10.7） | MIT |

`remark-math` 会顺带装上 npm 版的 `katex`，打包时用不到，会被剔除。

| 只在构建时用 | 版本 | 用途 |
| --- | --- | --- |
| `vite`、`@vitejs/plugin-react` | 8.4.5、6.4.0 | 打包成普通脚本 |
| `typescript`、`@types/react`、`@types/react-dom` | 7.1.2、19.3.4、19.3.0 | 类型检查 |
| `@elyx-design/vite-plugin-tokens` | 1.0.2 | 只借用它把 token 转成 CSS 的部分 |
| `playwright-core`（可选） | 1.66 | 合同测试和交互测试 |

自己写的部分：样式全部用 CSS Modules，变量和图标从设计稿生成（2.1）；滚动跟随、文字渐现和平移这三个模块，去掉空行和注释一共 136 行，见附录 C.2 到 C.4。

| 产物 | 体积 |
| --- | --- |
| 首屏 `chat.js` | 579.4 KB（180.7 KB），已经包含公式识别 |
| `chat.css` | 43.4 KB（7.4 KB） |
| 出现代码块时才加载的 `code.js` | 387.6 KB（129.1 KB） |
| 现有 `editor.js`，第 5 步后删除 | 719 KB |

**禁止安装**

| 包 | 原因 |
| --- | --- |
| `shadcn/ui`、Tailwind | 带来第二套变量。类名写错不会报错，Elyx 的预览里也不生效 |
| `streamdown` 和 `@streamdown/*` | 比上面的组合多 183 KB，刷新速度一样，默认样式又是按 Tailwind 写的，要全部重做 |
| `@formkit/auto-animate` | 反复测量每个子元素，而且不能和展开动画同步 |
| `use-stick-to-bottom` | 跟随的阈值写死成 70 px。设计要的是 48 和 4 |
| `@radix-ui/react-tooltip` | 网页的 `title` 弹出的就是系统提示，和原生的 `.help()` 是同一种外观 |
| `lucide-react` | 图标直接从设计稿生成，图形必然一致 |
| `motion` 和其他动效库 | 只需要位移和透明度。`motion` 一个就 164 KB |
| assistant-ui、AI Elements、Prompt Kit 这类 AI 聊天库 | 自己管理会话状态，和 Orca 的状态冲突，样式也要全部重画 |
| Aceternity UI、Magic UI 这类特效库 | 营销页的风格，动的是高度和背景位置 |
| **任何网页液态玻璃库** | WebKit 里没有折射，还可能让 GPU 进程崩溃，见 1.1 |
| Shiki、Monaco | 体积太大，而且和编辑器各用一套解析器 |
| Base UI | 同样的三件套比 Radix 大三分之二 |
| 虚拟列表库 | 会移除屏幕外的行，跨段选区会断 |

Radix 只提供行为和键盘操作，不带样式，外观全部来自第 2 节。用它要绕开五个坑，附录 C.5 已经处理好：

| 现象 | 处理 |
| --- | --- |
| 箭头不跟着转。展开和悬停用的是同一个按钮，两个原语都写 `data-state`，后写的盖掉前面的 | 箭头看 `aria-expanded`，不看 `data-state` |
| 键盘聚焦或点击也会弹出速览卡 | 拦掉 `onFocus`。按下鼠标就关闭，指针离开前不再打开 |
| 速览卡忽上忽下 | 指针进入时选一次方向，设 `avoidCollisions={false}` |
| 展开过程中点不到轨迹条 | 轨迹条设 `position: relative; z-index: 1` |
| 高度量成 0 | 展开动画的规则里不要写 `!important` |

### 1.4 画布接口

Swift 到网页只有一个入口。一次只有一批在途，上一批执行完再发下一批，期间的变化先在 Swift 里合并，流式文字每 60 ms 合并一次。用 `callAsyncJavaScript` 把 JSON 当参数传进去，不要拼接脚本字符串。

```ts
window.forcas.apply({
  session: string,   // 会话 ID
  rev: number,       // 每批加 1
  ops: Op[]
})

type Op =
  | { op: "reset", rows: Row[], open: string[], older: boolean }  // 只能放第一个。整页换掉，停在末尾。open 是展开着的行
  | { op: "upsert", row: Row, after?: string }               // 已经有就原位更新。新行不写 after 就放到末尾
  | { op: "append", id: string, base: number, text: string } // 给回答接上文字。base 是接上之前的长度
  | { op: "remove", id: string }
  | { op: "prepend", rows: Row[], older: boolean }           // 更早的记录，阅读位置不动
  | { op: "latest" }                                         // 用户点了“回到最新”
  | { op: "asset", key: string, src: string | null, width: number, height: number }
                                                             // 图片和图表。src 是 data: 地址，null 表示读取失败
  | { op: "environment", theme: "light" | "dark",
      contrast: boolean,                                     // Increase Contrast
      solid: boolean,                                        // Reduce Transparency
      paused: boolean }                                      // 窗口看不见

type Row =
  | { kind: "user", id: string, text: string, images: ImageRef[], at: number, rewind: boolean }
  | { kind: "stack", id: string, steps: Step[], summary: string, totals: string, ms?: number }
  | { kind: "answer", id: string, markdown: string, streaming: boolean }
  | { kind: "taskItem", id: string, uid: string, number: number, title: string, state: TaskItemState,
      question?: Question, answer?: string, at?: number }
  | { kind: "approval" | "question", id: string, state: string, body: unknown }
  | { kind: "dispatch" | "report", id: string, dispatchId: string, body: unknown }
  | { kind: "visual", id: string, file: string, title: string, format: string }
  | { kind: "divider", id: string, type: "harness-switched" | "model-switched" | "forked" | "cleared", text: string }
  | { kind: "receipt" | "notice" | "changes" | "card", id: string, body: unknown }

type Step = {
  id: string, kind: StepKind, verb: string, target?: string,
  state?: "running" | "failed",   // 不写就是做完了
  detail?: string,                // 行尾的结果和耗时，例如 "48 passed · 12s"
  add?: number, del?: number,     // 编辑步骤增减的行数
  body?: unknown                  // 点开后的内容。失败的命令直接带上，其余等网页发 detail 再补
}
type StepKind = "thought" | "read" | "search" | "edit" | "run" | "web" | "mcp"
              | "subagent" | "tasks" | "text" | "compaction"
```

- 轨迹条的 `id` 用第一步的 `itemId`，新步骤加入时不变，展开状态才不会丢。
- `summary` 是收起时条上的字，例如 “8 steps · 42s”“Stopped · 5 steps · 12s”。`totals` 是速览卡，例如 “Thought 8s · Read 3 · Edited 1 · Ran 2”。两句都在 Swift 里拼好，原生列表和读屏用同一句。
- `ms` 是正在运行的那一步已经用了多久。网页从收到的时刻自己往上数，不需要每秒发一次消息。
- 只有到结尾仍然失败的步骤才标 `failed`，见 5.5。
- `base` 和 JavaScript 的字符串长度比较，单位是 UTF-16。Swift 里要用 `text.utf16.count`，用 `text.count` 遇到中文标点组合或表情就会对不上。
- `StepKind` 由 `ToolRun.displayName`（`Sources/ForcasChatUI/Transcript/ActivityCards.swift:149`）扩展而来。
- `body: unknown` 是示意，落地时为每种卡片写出具体类型。

**顺序和完整性。** 网页从不猜：

1. 比当前小或相同的 `rev` 直接丢弃。
2. `rev` 跳号、会话不是当前这个、`base` 对不上，都只回一个 `resync`，画面不变。Swift 收到后用 `reset` 重发整页，这时 `rev` 可以从任何数开始。
3. 一批里的所有 `op` 一起生效，只画一次。
4. `remove`，以及 Task Item、Permission、提问的更新，会让卡片收起。下面的内容从旧位置平移到新位置，不会跳。
5. `prepend` 之后，屏幕上第一行的位置不变。

网页到 Swift 用 `window.webkit.messageHandlers.canvas.postMessage(JSON.stringify({ action, … }))`。Swift 只认下表的动作，逐个校验参数，其余丢弃。

| `action` | 参数 | Swift 落点 |
| --- | --- | --- |
| `answerItem` | `uid`、`questionId`、`answers[]`，每题一个 `{picks: number[], reply?: string}` | 新增 `ChatCallbacks.answerItem`。提交的文字和 `requestId` 都由 Swift 生成，见 3.5 |
| `decide` | `itemId`、`optionId` | `decide` |
| `answerQuestion` | `itemId`、`answers[]` | `answer` |
| `openWorker` | `dispatchId`、`messageIds?` | `openWorker(WorkerLink)` |
| `openPreview` | `file`、`title` | 新增 `ChatCallbacks.openPreview`，由 `PreviewWindow` 打开 |
| `openFile` | `path`、`line?` | `openFile` |
| `openLink` | `url` | `openURL`，只放行 `https`、`http`、`mailto` |
| `copy` | `text` | `copy` |
| `loadOlder` | `session` | `earlier` |
| `asset` | `key`、`kind`（`image`、`mermaid`）、`text?`、`width?` | `loadImage` 或 `ChatVisualRenderer`，结果用 `asset` 发回 |
| `detail` | `itemId` | `viewDetails`，读取完整输出，再用 `upsert` 补上 `body` |
| `rewind` | `itemId` | `rewind` |
| `disclosure` | `key`、`open` | `disclosures`。下次 `reset` 时从 `open` 带回来 |
| `openOrca` | `itemId` | `openOrca` |
| `latest` | `show` | 显示或收起原生的“回到最新”圆钮 |
| `painted` | `session`、`rev` | 切换会话时撤下旧画面 |
| `resync` | `session` | 重新发一次 `reset` |

`ChatCallbacks` 在 `Sources/ForcasChatUI/Transcript/ChatCallbacks.swift:18`。

**公式和图表。** 公式直接在画布里排版：`remark-math` 识别，出现公式时才加载现有的 `katex.min.js`，输出 MathML，不需要字体和样式文件。这样公式里的文字可以选中。Mermaid 图表继续由 `ChatVisualRenderer`（`Sources/ForcasChatUI/Visual/ChatVisualRenderer.swift`）离屏渲染成图片，经 `asset` 传入。

**切换会话。** 保留旧画面，等网页回报 `painted` 再换。隐藏的页面不会触发绘制回调，所以加 300 ms 兜底。

**进程退出。** 在 `webViewWebContentProcessDidTerminate` 里重新加载并重发当前会话。`CodeEditor` 已有同样的处理。

### 1.5 安全

消息区会显示模型输出和文件内容，按不可信内容处理。

- 只用 `loadFileURL` 加载包内页面。CSP 写在 `index.html` 里，实测这样就够，不需要 `unsafe-inline`：`default-src 'none'; script-src 'self'; style-src 'self'; img-src data:; base-uri 'none'`。
- 拦截一切导航，参照 `Sources/Forcas/Files/CodeEditor.swift:134`。往网页里拖文件也会触发导航，同样被拦下。链接只能经 `openLink` 由 Swift 打开。
- 校验消息来源：同一个 `WKWebView`、主框架、包内页面地址、大小上限。参照 `CodeEditor.swift:162`。
- Markdown 里的原始 HTML 一律当文字显示，只有 `<br>` 保留换行的意思。**不要打开 `react-markdown` 的 `skipHtml`**：它会把 `Array<String>` 里的 `<String>` 整个删掉。`remend` 要传 `{ htmlTags: false }`，否则流式时会丢掉同样的内容。处理见附录 C.7。
- 图片先由 Swift 读好，以 `data:` 传入。Markdown 里的远程图片不会自动加载，显示成一个链接。
- KaTeX 设 `trust: false`，并限制展开次数和尺寸。
- Agent 生成的 HTML 预览**不进画布**，继续在独立的沙盒 WebView 里打开，见 3.9。
- 不把令牌、主机地址、完整的主机路径写进页面、日志或 `OSSignposter`。

### 1.6 透明、主题与尺寸

- **透明**：macOS 26 起用公开的 `webViewContentBackground`。更早的系统在首次加载前执行 `webView.setValue(false, forKey: "drawsBackground")`，这是私有接口，集中封装在一处。内容纸片的底色只由原生画一次，网页背景保持透明，否则会叠成更白的一层。
- **主题**：Swift 设置 `data-theme`，页面不重新加载。CSS 变量从 Elyx 生成，浅色和深色各一套，见 2.1。网页不看 `prefers-color-scheme`，免得两边换主题的时机不同。
- **辅助功能**：Increase Contrast、Reduce Transparency 由原生读取，经 `environment` 传入，网页写成 `data-contrast="more"` 和 `data-material="solid"`。Reduce Motion 不用传，网页自己看 `prefers-reduced-motion`。窗口看不见时传 `paused: true`，循环动画全部停住。
- **上下边界**：画布的上沿就是 Header 的下沿，**下沿就是固定区的上沿**，跟着输入框变高变矮。网页不需要知道输入框有多高，也不加底部留白。如果画布铺到输入框背后再加留白，历史文字会从输入框后面透出来，要遮住又会多出慢帧。
- **渐隐**：底边盖一条 24 pt 的渐变。不要给滚动容器加 `mask-image`，它会多出慢帧。
- **列宽**：跟着画布走，左右各 16 pt，上 12 pt，下 28 pt。正文宽 592（标准窗口）、652（窄栏）、848（居中放大）、600 和 660（打开右边栏时）。

如果在 Mac 上看到输入框长高时画布闪动，就让画布尺寸不变，改用一个底部偏移抬高滚动容器的下沿。

### 1.7 动效

方向由用户定：**不要打字机，新文字柔和地成片渐现，画面平滑贴底；每一种正在执行的步骤有自己的小动效，做完后安静地变回灰色静止图标。** 下面的数值是起始值，要在 Mac 上看过再定。样张是 `screens/motion-streaming-kit.elyx`，代码在附录 C。

#### 流式文字

| 项 | 起始值 | 说明 |
| --- | --- | --- |
| 合并 | 每 60 ms 一批 | Swift 合并后用 `append` 发出 |
| 渐现 | 透明度 0 到 1，180 ms | 一批最多分成 6 小段，起点均匀错开在 60 ms 里，正好接上下一批。看到的是匀速推进的一道淡边，看不出一批一批，也没有一个字一个字地蹦 |
| 墨滴 | 2 × 12，`ink.secondary` 52% | 跟在最后一个字后面，和那段文字一起出现，不会跑到文字前面。写完后 180 ms 淡出 |
| 贴底 | 时间常数 80 ms | 每一帧走完剩余距离的一部分，新行出现时画面滑过去，不会顶一下。最多落后一屏 |
| Reduce Motion | 全部关掉 | 文字直接出现，没有墨滴，贴底一步到位 |

不做逐字出现、逐词模糊和逐词上移：行内文字不响应 `transform`，模糊会让每个词多一个合成层。

跟随的规则：

- 往上滚一点就立刻停止跟随。回到离底 4 pt 以内恢复。离底超过 48 pt 时出现“回到最新”。
- 展开轨迹条时停止跟随，点过的那一条不动。
- 用户在正文里选文字时停止跟随。选中的正好是还在写的那一段，这一段先停住，取消选择后一次补上。
- 输入框长高时，画布跟着变矮，少掉的那部分立刻补上，只有新文字才滑动。

#### 正在执行

灰色的静止图标上面盖一个暖色的副本，会动的是副本。步骤做完时副本用 180 ms 淡出，原位露出灰色图标。没有对勾，没有弹跳，也不闪一下。

| 步骤 | 动效 | 一个来回 |
| --- | --- | --- |
| 思考 `thought` | 大星左右转 9 度，同时从 0.88 放大到 1；两颗小星轮流变暗 | 1.6 s，小星 0.8 s |
| 读取 `read` | 三行字从上到下依次亮起，相隔 0.2 s | 1.35 s |
| 搜索 `search` | 放大镜绕 1 pt 的小圈 | 1.6 s |
| 编辑 `edit` | 铅笔以笔尖为轴摆动，−5 到 4 度 | 0.9 s |
| 运行 `run` | 提示符后面的光标淡出再淡入 | 1.2 s |
| 过渡文字 `text` | 三行字依次从左往右写出，相隔 0.2 s | 1.8 s |
| 压缩 `compaction` | 上下两个箭头往中间压 1.75 pt | 0.8 s |
| 网页、MCP、subagent、任务 | 图标不动，底色从 100% 到 35% 呼吸 | 1.5 s |

- 一条轨迹条里**只有最新的一个正在运行的图标会动**，并行的工具也一样。
- 展开的列表里，正在运行的那一行是琥珀色，不动。
- 离开屏幕、窗口看不见时停住，回来接着动。
- 图标拆成几个 `<svg>`，每个只动 `opacity` 和 `transform`，文字解析再忙也不会带慢它。
- 小窗的原生列表用同一组数值，见 `docs/notch-and-edge-dock-spec.md` 4.4。

#### 其他

| 动效 | 规格 | 实现 |
| --- | --- | --- |
| 新步骤加入轨迹条 | 180 ms ease-out，透明度 0 到 1，缩放 0.8 到 1，右侧文字平移 20 pt。已有的图标不动 | CSS 关键帧 |
| “Writing” 变成回答 | 图标 90 ms 淡出，再等 60 ms，总计用 120 ms 淡入 | CSS 关键帧 |
| 速览卡 | 停留 300 ms 后出现，移开 120 ms 后消失。出现时 140 ms，上移 4 pt。同一条上换图标时没有延迟 | Radix HoverCard |
| 轨迹条展开和收起 | 220 ms ease-out，见下面 | Radix Collapsible + CSS + `shift.ts` |
| 回答后卡片收成一行 | 220 ms，下面的内容平移上来 | `shift.ts` |
| 预览页出现 | 180 ms 淡入 | 原生 |
| 发送和停止按钮互换 | 180 ms | 原生 |

**展开怎么做。** 高度只变一次，变完之后全靠位移揭开：列表外层从上方 100% 移到原位，里层反方向移动并淡入，看起来就是从上往下露出来；下面的行从旧位置平移到新位置。列表用的是 CSS 动画，下面的行用的是脚本动画，**两者必须在第一个绘制帧里设成同一个 `startTime`**，否则接缝会裂开。逐帧改高度时，同一次展开要重新排版 17 次，这样只要 5 次。

**通用规则**

- 只动 `opacity` 和 `transform`。高度、背景位置、阴影、模糊都不做动画。
- 时长和幅度集中在四处：`base.css` 的 `--fx-*`、`ink.ts`、`follow.ts`、`StepGlyph.module.css`。
- 在 Mac 上掉帧时，按这个顺序减：先让图标只剩底色呼吸，再去掉贴底的滑动，最后才动文字的渐现。原型里最花时间的是前两项。

### 1.8 性能验收

| 项 | 目标 | 怎么测 |
| --- | --- | --- |
| 动效 | 稳定 60 fps：95% 的帧间隔不超过 20 ms，没有超过 50 ms 的帧 | 在页面里用 `requestAnimationFrame` 记录 10 秒。场景：流式输出、连续加入 10 个步骤、展开 24 步的轨迹条 |
| 滚动 | 跟随屏幕刷新率 | Instruments 的 Core Animation 模板 |
| 单次流式更新 | 中位不超过 5 ms | 画布内打点。原型在 Linux 上是 WebKit 8 ms、Chromium 4 ms |
| 切换会话 | 首屏 10 到 20 轮，200 ms 内可读 | 从发出 `reset` 到收到 `painted`。原型在 Linux 的 WebKit 上，10 轮约 100 ms，20 轮约 230 ms，所以先画 10 轮，其余空闲时补 |
| 内存 | 画布进程常驻不超过 150 MB，打开编辑器后不超过 200 MB | 活动监视器 |
| 跟随 | 1.7 的每一条规则 | 手动滚动加自动化 |
| 展开的接缝 | 设计值 12 pt，偏差不超过 2 pt | 录屏逐帧看。**不要用 `getBoundingClientRect` 测**：WebKit 27.2 在动画途中偶尔读到旧位置，画面其实没有问题 |
| 设计一致 | 合同测试全部相等，见 2.2 | `node test/contract.mjs` |
| 颜色 | 网页和原生的同名颜色，每个通道相差不超过 1/255 | 截图取色 |

前六项的目标都还没有在 Mac 上测过。第一次跑通后先量一遍，再往下做。WKWebView 的页面更新默认贴近 60 fps，解除限制只有私有办法，所以只按“稳定 60 fps”验收，不写 120。

只重画最后一块：已完成的段落不再解析。更早的轮次在空闲时补上，补完前不改变阅读位置。

### 1.9 系统版本

最低支持 Safari 17。macOS 14 收不到 Safari 27，旧引擎的行为要一直照顾。下面的能力只能当增强，不能当前提：

| 能力 | 从哪个版本起 | 没有时 |
| --- | --- | --- |
| `@starting-style` | 17.5 | 用关键帧 |
| `content-visibility: auto` | 18 | 首屏本来就只画 10 到 20 轮 |
| `field-sizing` | 26.2 | 网页里的自定义回答用自动增高的 `textarea` |
| 不带前缀的 `user-select` | 27.3 | 同时写 `-webkit-user-select` |
| 高度从 0 到 `auto` 的过渡 | 正式版没有 | 不动高度，用 1.7 的揭开 |

反过来，有一项是新版本多出来的：Safari 27 起默认打开滚动锚定，会和自己的补偿叠加。给滚动容器设 `overflow-anchor: none`，统一由 `hold()` 处理。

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

**它是规格，不是能直接贴的样式。** 照着写的时候注意：

- 深色下变量名不变，只有后备值变。网页用同一份规则，切换 `data-theme` 就行。
- 变量名是 `--elyx-<组>-<名字>`，例如 `ink.agent-icon` 对应 `--elyx-ink-agent-icon`。
- **描边不占布局。** Elyx 的描边画在框里面，不会把内容往里推。导出里写的是 `border`，网页里要写成 `box-shadow: inset 0 0 0 0.5px <颜色>`，照抄的话尺寸和内边距都会差出描边的宽度。虚线和只有一边的线可以用 `border`，但要从内边距里减掉它。
- **行距。** 多行等宽文字在设计里是几层文字加 `gap`，在网页里是一整块文字，把 `gap` 加进 `line-height`。
- `font-family` 不要照抄。导出的 `"PingFang SC"` 和 `"Menlo"` 只是设计文件渲染时用的字体。网页里界面文字写 `-apple-system, "PingFang SC", system-ui, sans-serif`，等宽写 `ui-monospace, "SF Mono", Menlo, monospace`。原生用系统字体。
- 数字、时长和计数加 `font-variant-numeric: tabular-nums`，原生用 `.monospacedDigit()`。
- 弹层有两层底。`panel` 是取背景的玻璃层，只在原生画。`frostPass` 是 94% 的 `surface.popover`，网页没有玻璃层，所以画成 100%。
- `filePath` 是绝对路径，不要把 `--format json` 的输出提交进仓库。

#### 颜色、尺寸和图标由脚本生成

`Scripts/Canvas/scripts/tokens.mjs`（附录 C.10）读 `design/elyx/`，写出四个文件。都要提交，这样构建不需要安装 Elyx：

| 文件 | 内容 |
| --- | --- |
| `Scripts/Canvas/src/tokens.css` | 164 个颜色的浅色和深色两套，以及长度、字号和行高 |
| `Scripts/Canvas/src/glyphs.tsx` | 用到的图标，画成 `currentColor` 的路径 |
| `Sources/ForcasChatUI/Theme/DesignTokens.swift` | 同样的 164 个颜色，写成 `Glass` 的扩展，例如 `surfacePopover` |
| `Sources/ForcasChatUI/Theme/DesignGlyphs.swift` | 同一批图标，加上输入框、审批和决策卡用到的。每个图形单独一段 SVG |

官方的转换包有三个问题，脚本已经处理：长度没有单位，要补 `px`；行高给的是倍数，要乘以字号再取整；打开 `dts` 会把类型文件写进设计目录，所以不打开。

阴影和时长不在变量里，手写成 `base.css` 的 `--fx-*`，数值以 1.7 和设计稿为准。

**原生图标。** `ForcasChatUI` 里现在只有 SF Symbols，也读不到 `Sources/Forcas/Resources/Assets/`。`/` 菜单、Agent 切换器、SwiftUI 的问题表单和小窗的轨迹条都改用 `DesignGlyphs.swift`：

- 把要用的几段拼进 `DesignGlyph.frame`，用 `NSImage(data:)` 读成模板图。要像 `Sources/Forcas/Components/Glyph.swift:91` 的 `rasterize` 那样按 4 倍画一次，否则会发虚。
- 一个图标可以分几张画。附录 C.6 的 `moves` 写了每种步骤会动的是哪几段，原生的动效用同样的分法。
- Agent 的图标不在里面，由壳层提供。消息列表用现有的 `ChatCallbacks.workerIcon`（`Sources/ForcasChatUI/Transcript/ChatCallbacks.swift:37`），输入框的 `ChatComposerActions`（`Sources/ForcasChatUI/Composer/ComposerModel.swift:190`）照样加一个。

#### 原生颜色

`Sources/ForcasChatUI/Theme/Glass.swift` 里的颜色是手写的。和设计逐个比对，有五个已经不一样：

| `Glass` 里的名字 | 对应的变量 | 浅色 | 深色 |
| --- | --- | --- | --- |
| `overlay` | `surface.popover` | 不透明度 84% → 94% | 88% → 94% |
| `sheetEdge` | `border.sheet-edge` | `#D5DCE6` 62% → `#26385E` 10% | 白 8% → 白 9% |
| `track` | `surface.segment-track` | `#0F172E` 6.5% → `#0F1C3B` 7% | 白 6.5% → `#00050D` 22% |
| `quota` | `accent.quota-track` | 7% → 12% | 9% → 14% |
| `panelShadow` | `chrome.shadow-pill` | 不变 | 黑 48% → 黑 45% |

- 接入生成的文件时，手写的名字保留，改成指向生成的那一个，例如 `public var sheet: Color { surfaceSheet }`。`shell` 是 `surface.shell` 的不透明版本，垫在状态点后面，仍然手写。
- `track` 现在还被拿去当选中底色（`Sources/ForcasChatUI/Composer/ChatComposer.swift:214`、`:245`、`:257`、`:459`）。这几处按设计换成自己的变量，例如 `/` 菜单的选中行是 `surface.lens-active`，外面一圈 0.5 pt 的 `border.subtle`。
- **Increase Contrast 的颜色不在 Elyx 里**，只写在 `Glass.swift` 的 `increased` 分支。网页在 `base.css` 的 `[data-contrast="more"]` 里写同样的替换：

| 变量 | 换成 |
| --- | --- |
| `ink.secondary` | `ink.primary` |
| `ink.tertiary` | `#465064`，深色 `#C2C8D5` |
| `border.subtle`、`border.strong`、`border.glass-edge` | `ink.primary` 的 45% |
| `accent.needs-you-border` | `accent.needs-you` |
| `accent.primary-border` | `ink.primary` |
| `surface.shell-selected` | 不透明度 100%，深色 24% |

### 2.2 双向挂链

`meta.code` 的格式沿用 `elyx-code` 规范。这份规范没有装在本次使用的机器上，所以代码一侧的注释格式由本节定义。以后装上了，如果写法不同，以它为准并统一替换。

设计到代码：组件的 `meta.code` 写 Swift 实现的 `路径#符号`，`meta.web` 写网页实现，格式相同。还没有实现的加 ` (new)`。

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

1. 实现完成后去掉 ` (new)`。改名或移动文件时两边一起改。
2. `meta` 里的 `rpc`、`read`、`submit`、`motion`、`fps`、`primitive` 等键是给实现者的说明，用 `elyx tree` 读取。
3. 改动外观先改 Elyx，再改代码。提交前在 `design/elyx/` 运行 `elyx normalize -w <文件>` 和 `elyx diagnostics`，结果必须是 0 errors、0 warnings。
4. React 组件可以用 `elyx code preview` 渲染成图片，也可以用 `elyx code convert` 转成 Elyx 文件，和设计稿并排比较，见 `elyx man code`。

#### 合同测试

注释只说明两边是一对，合同测试检查它们真的一样。它从 `elyx tree --depth full` 取出设计值，从页面取出计算后的样式，逐项比较。登记表一行一个元素：

```js
// [设计组件, 图层, 网页选择器, 备注]
["activity-stack#activityStack", "chevron", "[aria-expanded] > :last-child svg"],
["activity-stack#activityOutput", "o1", "[class*=_output_]", { pitch: 2 }],
```

- 比较 12 项：底色、文字颜色、字号、字重、行高、圆角、描边的宽度和颜色、高度、左右内边距、间距。设计里写了的都要相等，长度误差 0.05 px 以内，颜色每个通道误差 1 以内。
- 原型登记了 87 个元素，浅色和深色一共 660 个值，全部相等，跑一次约 3 秒。
- 每个登记的组件，源码里都要有对应的 `// elyx:` 注释。让测试也查这一点，缺了就算失败。原型里还没有做。
- 它看不到描边在哪一边、阴影和动画。这三样用截图看。
- 核心函数在附录 C.11，放在 `Scripts/Canvas/test/contract-core.mjs`，登记表和启动代码写在同目录的 `contract.mjs`。它要用到 Elyx 和 Playwright 的 WebKit，所以单独做成 `make check-canvas`，不放进 `make check`。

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

#### 先查主机有没有

Orca 对请求做严格校验，旧主机遇到不认识的字段会拒绝整个请求。所以每个新字段都要先查 `status.get` 返回的 `capabilities`，解析在 `OrcaModelCapabilities`（`Sources/OrcaProtocol/Wire/ChatModels.swift:142`）。带 `probe: true` 的 `status.get` 不返回能力，要另读一次完整的。需要新增的标志：

| 能力 | 允许什么 | 没有时 |
| --- | --- | --- |
| `agent-session.switch-provider.v2` | `agentSession.send` 带 `targetSelection` 和 `optionsAgent` | 不带这两个字段。切换器里其他 Agent 变暗，底部写 “Update Orca on lab-1 to switch Agents” |
| `agent-session.staged-target-selection.v1` | `agentSession.setTargetSelection`，读取 `stagedTargetSelection` | 选择只留在本机，发送时带上 |
| `bots.item-comment-question-id.v1` | 回答时带 `questionId` | 卡片只显示 Open in Orca |
| `bots.item-comment-request-id.v1` | 回答时带 `requestId` | 不带。发送失败后先重读 item，再决定要不要重发 |
| `bots.item-comment-skipped.v1` | 多题时带 `skipped` | 不显示 Skip |
| `orchestration.worker-keep-open.v1` | `orchestration.workerAutoClose` 和 `workerKeepOpen` | 隐藏 Keep Open |
| `skills.discover-compact.v1` | `skills.discover` 带 `compact` 和 `agent` | 不扫描磁盘，只列会话报告的 Skill，见 3.10 |
| `aiVault.v1` | `aiVault.listSessions` | 没有 `/resume` |
| `agent-session.structured.resume-history.v1` | `agentSession.create` 带 `resumeFrom` | `/resume` 只列 Orca 里已有的会话。另外三个相关的标志见 3.11 |

能力定义在 `orca:src/shared/agent-session/capabilities/agent-session-runtime-capabilities.ts:186`、`:189`，`orca:src/shared/bot-runtime-capabilities.ts:44`、`:49`、`:61`，`orca:src/shared/orchestration/orchestration-runtime-capabilities.ts:24`，`orca:src/shared/agent-session/capabilities/structured-agent-session-surface-capabilities.ts:30`、`:76`。

#### 向主机声明

有些内容只有客户端声明过才会收到。声明写在 `Sources/OrcaProtocol/Wire/OrcaClientCapabilities.swift:16`。原则是**先能画，再声明**，否则会收到自己不认识的内容。

| 能力 | 声明后 | 什么时候加 |
| --- | --- | --- |
| `agent-session.commands-on-request.v1` | 能知道命令是不是还在加载。主机不再替客户端刷新，要自己读 | 和 D12 同一个改动 |
| `aiVault.chat-rows.v1` | 历史列表里同一个会话只有一行 | 和 `/resume` 同一个改动 |
| `bots.item-waiting.v1`、`bots.persistent-needs-you.v1`、`items.wait-ended.v1` | 右边栏的事项状态和数量才准 | 见 `docs/right-drawer-design-and-impl-spec.md` 2.6 |

新增的能力都写进 `Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md`。

#### 向哪台主机问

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

Notch 上的数字规则相同，但它数全部主机，用的是另一个接口，见 `docs/notch-and-edge-dock-spec.md` 3.1。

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

- 只有派发 ID、没有 `chatSessionId` 时，例如右边栏事项里的 Worker 链接，从第 2 步开始。`partyLocation` 返回 `kind: "chat"` 就按第 1 步打开那个会话。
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

网页里的卡片、原生列表、小窗和右边栏的事项详情，都按这一节读取和提交。**拼 `text`、生成 `requestId` 在 Swift 里只写一份**，几处表单只交回选了什么：每题一个 `{picks, reply}`，`picks` 是选项序号。

正在等的问题和 `question` 对不上时怎么办，以及事件里的旧问题怎么读，见 `docs/right-drawer-design-and-impl-spec.md` 2.10。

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

文件树、图标、Finder、上传下载和 Bot 目录写在 `docs/right-drawer-design-and-impl-spec.md` 第 1 节。这里只写中间栏打开和保存文件要用的部分。

| 用途 | 接口 |
| --- | --- |
| 内容 | `files.readChunk`，元信息 `files.stat` |
| 保存 | `files.writeIfUnchanged`，磁盘上的版本变了就拒绝 |

方法定义在 `orca:src/main/runtime/rpc/methods/files/files.ts`，保存在同目录 `files-mutation-methods.ts:74`。

**限制**（已在代码里）：文本 8,388,608 字节，预览 268,435,456 字节，编辑器消息 48 MB。超过文本上限时显示大小和 Open in Default App，不截断。下载不受这个限制，见右边栏规范 1.13。

**缓存**在 `Sources/ForcasCore/Workspace/RemoteFileCache.swift`，只存别的机器上的文件，包括只靠 SSH 连的主机：

- 位置 `~/Library/Caches/ai.forcas.app/Workspace`，目录权限 0700，文件 0600。
- 上限 256 MB 或 512 个文件，先删最久没访问的。
- `.env`、密钥和凭据文件只在内存里，从不写盘。
- 抽屉先显示缓存里的内容，再在后台刷新，打开期间每 30 秒刷新一次。
- 现在只缓存文件内容。目录列表没有写盘，要做到“先显示本地列表”，需要把上次的目录列表也按主机和路径存下来，同样受上限和清理约束。

**清理缓存**：Clear Cache 在右边栏空白处的右键菜单里，只在文件来自别的机器时出现（右边栏规范 1.9）。需要新增 `removeAll()`，只删缓存副本，不碰原文件。有未保存修改的文件不受影响。菜单里没有 Refresh：抽屉自己会刷新，读取失败时有重试图标。

**Bot 目录**：Bot 会话的右边栏显示 Bot 自己的目录，做法见右边栏规范 1.7 和 1.8。中间栏要配合两件事：`AGENTS.md`、`CLAUDE.md`、`bot.json` 会被 Orca 重写，只能用只读方式打开；`Sources/Forcas/Workspace/SheetHeader.swift:23` 里 Bot 不显示抽屉按钮的条件要去掉。

### 3.9 HTML 预览

- 内容来自 `ChatCallbacks.readVisual(file)`，背后是 `agentSession.readVisual`。上限 524,288 字节。
- 继续使用现有沙盒：非持久化的 `WKWebsiteDataStore`、CSP `default-src 'none'`、`iframe sandbox="allow-scripts"`、没有消息桥（`Sources/ForcasChatUI/Visual/ChatVisual.swift:171`）。
- “Open in Browser” 把内容写到应用自己的临时目录再交给默认浏览器，窗口关闭时删除。
- 新窗口是 `NSWindow`，样式含 `titled`、`closable`、`miniaturizable`、`resizable`，`collectionBehavior` 加 `fullScreenPrimary`。主窗口永远不进入系统全屏。

### 3.10 Slash Command 与 Skill

**目录和执行都优先用 Orca 服务端的能力。** 主机报告什么，菜单就列什么，客户端不写死命令表。Orca 以后加命令、加 Agent，Forcas 不用跟着改。客户端自己加的只有一条 `/resume`，见 3.11。

#### 数据从哪来

| 来源 | 给什么 |
| --- | --- |
| `agentSession.commands` | 这个会话能用的命令，以及 Agent 已经加载的 Skill。打开会话、打开菜单时各读一次 |
| 会话订阅的帧 | `commands` 是新的完整列表，`null` 表示清空，没有这个字段就是没变。`commandsChanged: true` 表示要重读上面那个 |
| `skills.discover` | 主机磁盘上装好的 Skill，主机已经按 Agent 过滤。会话还没报告 Skill 时用它 |

```jsonc
// agentSession.commands  { "sessionId": "…" }
{ "commands": [
    { "name": "compact", "kind": "command", "builtin": true,
      "description": "Summarize earlier messages", "argumentHint": "[instructions]" },
    { "name": "release-notes", "kind": "skill", "description": "…", "path": "/…/SKILL.md" },
    { "name": "linear:", "kind": "skill", "mcp": true,
      "unavailableReason": "Needs sign-in. Sign in from /mcp to use its skills." } ],
  "commandsPending": true }        // 还在加载，列表可能不全

// skills.discover  { "worktreeId": "<工作区 ID>", "agent": "claude", "compact": true, "afterSnapshotId": null }
{ "compact": true, "snapshotId": "…", "roots": [ "/…/.claude/skills" ],
  "skills": [ { "name": "release-notes", "description": "…", "sourceKind": "repo",
                "rootIndex": 0, "skillFilePath": "/release-notes/SKILL.md" } ] }
```

- 声明 `agent-session.commands-on-request.v1`（3.1）。声明后返回里才有 `commandsPending`，主机也不再替客户端刷新，所以要自己读。菜单开着、`commandsPending` 为真时，每 10 秒重读一次。
- Forcas 配对的身份是 `runtime`，主机会把完整列表直接放进帧里。手机类客户端只收到 `commandsChanged`。两种都处理，就不用区分自己是哪一种。
- `skills.discover` 带 `compact` 之前先查 `skills.discover-compact.v1`，没有就不扫描，只用会话报告的。`worktreeId` 不带 `id:` 前缀。下次带上拿到的 `snapshotId`，没变时主机只回 `{ "unchanged": true }`。
- 会话报告过 Skill 之后以会话为准，扫描结果只用来补说明。
- 旧主机没有 `agentSession.commands`，返回 `method_not_found`，之后不再问。加载失败是 `Command discovery unavailable`，这时保留旧列表，下次打开菜单再读。

#### 字段全部保留

| 字段 | 用处 |
| --- | --- |
| `kind` | 命令还是 Skill，决定图标和写法 |
| `kindUnspecified` | 主机还没分清。有同名 Skill 时按 Skill 显示，否则按命令显示 |
| `description`、`argumentHint` | 说明和参数提示，分开存。现在的代码拿后者顶替前者 |
| `builtin` | Agent 自带的命令 |
| `path` | 区分同名 Skill。发送时也靠它指明是哪一个 |
| `unavailableReason` | 这一行变灰，不能选。行尾写短句，例如 `Needs sign-in`，全文放在提示里 |
| `mcp` | 来自 MCP 服务器，只在草稿开头的 `/` 里列出 |

#### 怎么写

| Agent | 命令 | Skill |
| --- | --- | --- |
| Codex | `/name` | `$name` |
| Pi、Auggie、OMP | `/name` | `/skill:name` |
| 其他 | `/name` | `/name` |

- **只有 Codex 用 `$`。** 现在的代码给所有 Agent 都写 `$`，Claude 收到的只是一段普通文字。
- 会话报告的名字原样使用。扫描来的名字，Pi、Auggie、OMP 要补上 `skill:`；带 `pluginName` 的写成 `<pluginName>:<文件夹名>`，文件夹名在 `directoryPath` 里。
- 发送时，选中的 Skill 照旧放进 `body.skills`，每项是 `{name, path}`。

#### 菜单

| 输入 | 打开什么 |
| --- | --- |
| 草稿开头的 `/` | 命令在前，Skill 在后 |
| 空格后面的 `/` | 同一个列表，但没有 MCP 的行，选中只插入文字。再打一个 `/` 就关掉，因为那是路径 |
| `$`，只限 Codex | 只有 Skill。`$HOME`、`$5`、`$(pwd)` 这类写法不打开 |
| `@` | 文件，和现在一样 |

1. 命令最多 50 条，Skill 最多 500 条。现在只有 16 条，后面的直接丢掉。
2. `/resume` 排在第一条，Agent 自己报告的同名命令不再列出。
3. Skill 也用 `/` 的 Agent，同名时留下命令，隐藏 Skill。主机没分清种类的那条反过来，按 Skill 显示。Codex 的 `/review` 和 `$review` 是两样东西，都列。
4. 搜索时名字优先，说明在后。`$` 只搜名字。默认高亮最匹配的那一行，不一定是第一行。
5. 说明最多 240 字，参数提示最多 80 字。

#### 怎么执行

| 命令 | 怎么执行 |
| --- | --- |
| `/resume`、`/sessions` | 打开面板，见 3.11。永远不发给 Agent |
| `/clear`、`/fork`、`/compact`、`/model`、`/effort` | 主机报告了才列。Forcas 已经有对应的动作或菜单，就用它们 |
| 其他命令，以及全部 Skill | 作为一条消息发给 Agent，由 Agent 执行 |

- 选中 `/resume` 立刻打开面板。选中其他行只插入文字，按 Return 才执行。
- `ComposerModel.swift:176` 会在主机没报告时补一条 `/compact`。它看的是主机的能力，不算写死，保留。
- 没有给终端会话准备静态命令表，也不加 Orca 自己的 `/schedule`、`/teamwork`、`/swarm`。主机报告了就会出现。
- 小窗的一行输入框没有这个菜单，见 `docs/notch-and-edge-dock-spec.md` 4.5。

依据：

- 字段：`orca:src/shared/agent-session/agent-session-wire.ts:438`；读取：`orca:src/main/native-chat/agent-session-wire/options/structured-agent-session-command-reads.ts:29`；帧：`orca:src/main/native-chat/agent-session-wire/publication/subscribers/agent-session-subscriber-frame-fields.ts:93`
- Skill 扫描：`orca:src/main/runtime/rpc/methods/skills/skills.ts:82`，参数 `orca:src/shared/skills/discovery/skills.ts:123`，精简格式 `orca:src/shared/skills/discovery/compact-skill-discovery.ts:3`
- 每个 Agent 的写法：`orca:src/shared/native-chat/input/commands/native-chat-agent-profiles.ts:45`；补前缀：`orca:src/shared/native-chat/input/composer/native-chat-composer-autocomplete.ts:181`
- 合并和上限：`orca:src/shared/native-chat/input/composer/native-chat-picker-items.ts:82`；触发：`orca:src/shared/native-chat/input/composer/native-chat-picker-triggers.ts:10`；不能用的原因：`orca:src/shared/native-chat/input/composer/native-chat-reported-skill.ts:80`

### 3.11 `/resume`

重新打开这个工作区里、同一个 Agent 的历史会话。行为照 Orca 桌面端，面板见 5.10。

#### 触发

- 草稿的第一个词是 `/resume` 或 `/sessions`，不分大小写。后面的文字是搜索词。
- 打开面板时清掉这段文字，附件保留。关掉面板，焦点回到输入框。
- 它不发给 Agent。唯一的例外：用户从菜单里选了一个恰好叫 `resume` 的 Skill，这时照常发送。
- 会话正在运行时也能用，它只是切到另一个会话。
- 主机没有 `aiVault.v1`，或者工作区不在这台主机上（`focusedWorkspace.id.host` 不是 `local`，和 `/fork` 的条件一样），菜单里就没有这一行。

#### 列表

```jsonc
// aiVault.listSessions，超时 150 秒
{ "limit": 200, "scopePaths": [ "<工作区路径>" ], "scopeOnly": true, "afterFingerprint": null }
// 返回（节选）
{ "sessions": [
    { "agent": "claude", "sessionId": "…", "title": "Fix the scroll jump", "updatedAt": "2026-12-21T18:04:00Z",
      "cwd": "…", "cwdAliases": [], "filePath": "…", "codexHome": null, "messageCount": 48,
      "structuredSession": { "sessionId": "…", "workspaceId": "…" } } ],
  "issues": [], "scannedAt": "…", "fingerprint": "…" }
```

- 只列这个会话的 Agent，而且能在这里打开的行，按 `updatedAt` 从新到旧。当前会话自己不列。
- 声明 `aiVault.chat-rows.v1`（3.1），同一个会话才只有一行。
- 主机第一次扫描可能要很久。先显示上次的结果，再带上 `fingerprint` 去刷新，没变时主机只回 `unchanged: true`。
- 在本地按标题搜索。主机的全文搜索 `aiVault.searchSessions` 要用户先同意建立索引，第一版不用。
- `cwd`、`filePath`、`codexHome` 是主机上的真实路径，只放进请求，不显示，也不写日志。

#### 打开

| 行 | 怎么打开 |
| --- | --- |
| 有 `structuredSession`：Orca 里已经有这个会话 | `agentSession.reveal { "sessionId": "<structuredSession.sessionId>", "navigation": "caller" }`，再 `selectChat(sessionId:)`。带 `caller` 就不会动 Orca 的窗口 |
| 没有，但满足下面的条件：以前在终端里聊的 | 用 `agentSession.create` 新建一个会话，接着聊 |
| 其他 | 不列 |

接着聊的条件，要全部满足：

1. 主机有 `agent-session.structured.resume-history.v1`。Copilot 还要有 `agent-session.structured.copilot-resume.v1`。
2. Agent 是 `antigravity`、`claude`、`codex`、`copilot`、`droid`、`dsh`、`grok`、`hermes`、`kimi`、`omp`、`opencode`、`opencode2`、`pi` 之一。
3. 有内容：`messageCount` 大于 0，或者 `previewMessages` 里有用户或 Agent 的消息。
4. `cwd` 或者 `cwdAliases` 里的一个，就是工作区或者在工作区里面。`cwd` 和工作区不完全相同时，主机还要有 `agent-session.structured.resume-linked-cwd.v1`（Pi 不用）；在子文件夹里时，再加 `agent-session.structured.resume-subfolder-cwd.v1`。Codex、Copilot 和 Antigravity 不看这一条。
5. Grok 的行，`filePath` 的文件名要是 `summary.json`。

```jsonc
// agentSession.create，其余字段和 /fork 一样
{ "worktree": "id:<工作区 ID>", "agent": "claude",
  "resumeFrom": { "providerSessionId": "<这一行的 sessionId>" } }
```

- 写法照 `Sources/ForcasCore/Chat/Composer/ChatCommands.swift:54`，把 `forkFrom` 换成 `resumeFrom`，两个不能一起带。
- 只有 Codex 可能要先整理账号目录：`codexHome` 以 `codex-runtime-home/home` 或 `codex-accounts/<ID>/home` 结尾时，先调用 `aiVault.prepareSessionResume {agent, sessionId, filePath, codexHome}`，成功后再创建。
- `agentSession.reveal` 带 `navigation: "caller"` 只接受配对后的 WebSocket。

#### 失败时

| 主机返回 | 怎么办 |
| --- | --- |
| `agent_session_conflict`，带 `owner` | 不报错，直接打开 `owner.sessionId` |
| `agent_session_conflict`，原因是 `conversationHeldElsewhere` | “Claude is running this chat in a terminal. Quit it there, then try again.” |
| `agent_session_identity_required`，原因是 `transcriptNotFound` | “Claude hasn’t saved this chat yet. Try again after it replies.” |
| `agentSession.reveal` 被拒绝 | 显示主机给的那句话，例如 “This chat is no longer on this host.” |
| 其他 | “Couldn’t open this chat. Try again.” |

出错时面板留着，文字写在面板底部。Claude 换成当前 Agent 的名字。

依据：

- 触发：`orca:src/renderer/src/components/native-chat/composer/pickers/use-native-chat-resume-command.ts:61`；命令行：`orca:src/shared/native-chat/input/commands/native-chat-orca-commands.ts:9`
- 列表：`orca:src/main/runtime/rpc/methods/history/ai-vault.ts:115`，参数 `orca:src/shared/rpc-contract/ai-vault/ai-vault-params.ts:31`，行 `orca:src/shared/ai-vault/contracts/ai-vault-types.ts:118`
- 能不能接着聊：`orca:src/renderer/src/components/right-sidebar/ai-vault/session-actions/ai-vault-session-resume-in-chat.ts:33`、`:75`；支持的 Agent：`orca:src/shared/agent-session/view/structured-agent-cli-conversation-adoption.ts:8`
- 创建：`orca:src/shared/rpc-contract/structured-agent-session/structured-agent-session-resume-params.ts:6`；账号目录：`orca:src/shared/ai-vault/resume/ai-vault-resume-preparation.ts:79`
- 打开已有会话：`orca:src/main/runtime/rpc/methods/structured-sessions/conversation/structured-agent-session-reveal.ts:36`；失败时的文字：`orca:src/renderer/src/components/right-sidebar/ai-vault/session-actions/ai-vault-session-resume-in-chat-launch.ts:254`

---

## 4. 已知现网缺陷

行号对应 `5c089de`。P0 会把消息发错、打断用户，或者让用户没法回答，先修。P1 是设计落地的前提，或者是明显的错误。P2 随对应区域一起做。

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
| D12 | P1 | `/` 菜单只列 16 条、不会更新，Skill 一律写成 `$`，也没有 `/resume` | 第 7 步 |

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
3. `ChatCallbacks` 增加 `answerItem`，参数只有选项序号和自己写的文字。`ForcasCore` 里按 3.5 的顺序提交，`requestId` 在第一次点 Submit 时生成并保存，重试沿用。
4. 只在 WebSocket 连接上提交。
5. 表单按 5.6 画两份：网页一份，给主窗口；SwiftUI 一份，给原生列表、小窗和右边栏共用（`docs/right-drawer-design-and-impl-spec.md` 2.11）。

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
| `Sources/Forcas/ForcasApp.swift:91` | `⌘W` 依次关弹层、关文件、隐藏窗口 | 加入关会话，见 5.2。小窗打开时只收起小窗，见 `docs/notch-and-edge-dock-spec.md` 4.6 |

**验收。** 扩展 `Tests/ForcasTests/HeaderAndPopoversPolishTests.swift`。数量用包含 `needs-you`、`saving`、`agent`、`unavailable` 的混合数据测。

### D7 预览是应用内浮层（P1）

`Sources/ForcasChatUI/Visual/InlineVisual.swift:219` 的 `VisualPopup` 固定为 560 × 420，盖在聊天上面。改成独立的 `NSWindow`，见 5.9。悬停小图 320 × 220 保留。

### D8 编辑器不是 GitHub 配色（P2）

- 颜色在 `Sources/Forcas/Resources/Editor/index.html:9`，换成附录 B 的 GitHub Light 和 GitHub Dark。
- `Scripts/Editor/editor.js:77` 的 `palette` 里，`definition`、`propertyName`、`attributeName` 共用 `--name`。拆成两个：`definition` 用 `#953800`，`propertyName` 和 `attributeName` 用 `#0550ae`。`tagName` 单独一个，浅色 `#0550ae`、深色 `#7ee787`。`keyword` 的字重改回 400。
- 改完运行 `make editor`，把产物一起提交。

### D9 文件缓存不能清理（P2）

`Sources/ForcasCore/Workspace/RemoteFileCache.swift:77` 有 `removeHost`，没有 `removeAll()`。加上它，删除缓存目录里的全部文件，再由右边栏空白处菜单里的 Clear Cache 调用（3.8）。有未保存修改的文件不受影响。扩展 `Tests/ForcasCoreTests/RemoteFileCacheTests.swift`。

### D10 Open in Orca 出现得太多（P2）

只保留 0.4 列出的四处。其余按下表换掉：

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

### D12 `/` 菜单不完整，Skill 写错（P1）

**现状。** 打开会话时读一次命令，之后再也不更新。菜单只列同一类的前 16 条。每个 Agent 的 Skill 都写成 `$name`，但只有 Codex 认它，Claude 等 Agent 收到的是一段普通文字，Skill 不会执行。

| 位置 | 现状 | 改法 |
| --- | --- | --- |
| `Sources/OrcaProtocol/Wire/OrcaComposer.swift:4-31` | 类型就是记号，Skill 固定是 `$`。只留名字、说明和路径，参数提示会顶替说明 | 类型和记号分开，记号由 Agent 决定。3.10 列的字段全部保留 |
| `Sources/ForcasChatUI/Composer/ComposerModel.swift:41-47` | 只列同一类，`.prefix(16)` | `/` 同时列命令和 Skill，上限 50 和 500。同名和排序按 3.10 |
| `Sources/ForcasChatUI/Composer/ComposerModel.swift:31` | `/` 只在草稿开头有效 | 空格后面也有效，但只插入文字 |
| `Sources/ForcasChatUI/Composer/ChatComposer.swift:369` | 要求选中的类型和触发的记号相同 | `/` 可以插入 Skill。选中 `/resume` 时打开面板 |
| `Sources/ForcasChatUI/Composer/ChatReferences.swift:9`、`:19`<br>`Sources/ForcasChatUI/Composer/ComposerEditor.swift:103` | 只把 `$` 当作 Skill | 用选中时记下的名字识别 `/name` 和 `/skill:name` |
| `Sources/ForcasCore/Chat/Composer/ComposerOperations.swift:59-69` | 只在打开会话时读，失败就是空的 | 打开菜单、收到 `commandsChanged` 时重读。失败时保留旧列表 |
| `Sources/ForcasCore/Store/ForcasStore.swift:1370-1409` | 不看帧里的 `commands` 和 `commandsChanged` | 接上 |
| `Sources/OrcaProtocol/Wire/OrcaClientCapabilities.swift:16` | 没有声明能力 | 加 `agent-session.commands-on-request.v1` 和 `aiVault.chat-rows.v1` |
| 新增 | 没有调用 `skills.discover`、`aiVault.listSessions` | 按 3.10 和 3.11 实现。历史会话放进 `ForcasCore`，建议名 `Sources/ForcasCore/Chat/Composer/ChatResume.swift` |

`Sources/ForcasCore/Chat/Delivery/ChatDelivery.swift:145-151` 已经会把选中的 Skill 放进 `body.skills`，不用改。

**验收。** 扩展 `Tests/OrcaProtocolTests` 和 `Tests/ForcasChatUITests/MarkdownComposerTests.swift`：

| 用例 | 期望 |
| --- | --- |
| Codex、Claude、Pi 各选一个 Skill | 插入 `$name`、`/name`、`/skill:name` |
| 60 条命令和 520 个 Skill | 列出 50 条和 500 个 |
| 帧里带 `commands`、`null`、不带 | 替换、清空、不变 |
| 同名的命令和 Skill，已分类和没分类各一组 | 按 3.10 第 3 条 |
| 不能用的行 | 显示原因，方向键跳过，Return 不生效 |
| `/usr/local`、`$HOME`、`$5` | 不打开菜单 |
| `/resume scroll` | 打开面板并按 scroll 过滤，没有消息发出去 |
| 旧主机返回 `method_not_found` | 菜单里还有 `/resume`（主机有 `aiVault.v1` 时），不反复请求 |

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

这是主窗口的顺序。小窗打开时，`⌘W` 只收起小窗（`docs/notch-and-edge-dock-spec.md` 4.6）。预览窗在最前面时，只关预览窗。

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
4. 正在输出的末尾文字，见下面的“Writing”。
5. 一轮结束时不重排，已经画好的位置不变。

**“Writing”。** 文字正在写的时候，没人知道它是过渡文字还是回答。所以轨迹条正下方的流式文字，先同时出现在两处：条里多一个正在运行的 `text` 步骤，右侧写 “Writing 0:05”；文字本身照常在下面渐现。

| 接下来 | 画面 |
| --- | --- |
| 又来了步骤 | 文字收进条里。还是同一个图标，变成灰色，后面接上新步骤 |
| 一轮结束 | 文字就是回答，留在原地。条里的图标离开，右侧换回 “8 steps · 42s” |

两种结局里，文字上方的内容都不移动。这个临时步骤由 `ChatRow.sections` 给出，不计入步数、用时和速览卡。文字上方没有轨迹条时不这样做，和现在一样显示 Working 那一行。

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
| 正在写文字 | `activityStackWriting` | “Writing 0:05” |
| 有失败 | `activityStackFailed` | “1 failed” 用错误色，图标同色 |
| 被停止 | `activityStackStopped` | “Stopped · 5 steps · 12s”，没有警告色 |

- 整条不换行，最宽到正文边缘。放不下时截断命令或文件名的末尾，用时和箭头始终留着。
- 只有最新的一个正在运行的图标是琥珀色，带一块浅底，按 1.7 的表做自己的动效。做完后用 180 ms 变回灰色静止图标。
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
- 运行中也可以展开。新步骤加在末尾，已有的行不动（`activityStackLive`）。正在运行的那一行图标是琥珀色，动词是 `ink.primary`，用时一直在走，但图标不动。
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
- **回答**：13 号正文，没有气泡。列表、表格、公式和提示块用 12 号。代码块用编辑器同一套 GitHub 配色，底色是 `syntax.block`。在气泡里底色换成 `syntax.bg`，否则看不出边界。表格和代码块自己横向滚动，消息区不横向滚动。
- **恢复**（`usageResume`、`usageFailed`、`interruptedResume`、`restartResume`）：按钮靠右，依次是 Cancel、Switch、Continue。失败后最后一个是 Retry。没有核实过的去处时不显示 Switch。
- **流式输出**：不逐字、不逐词。新文字成片地柔和渐现，末尾跟着一粒 2 × 12 的墨滴，画面平滑贴底，写完后墨滴淡出。数值和规则见 1.7。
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

**`/` 菜单**（`composerCommands`）宽 288，在输入框上方 8 pt。标题 “Commands and Skills”，下面每行高 28：12 号图标、11 号名字，右边是 10 号说明，放不下就截断。最多显示 6 行，再多就滚动。数据和规则见 3.10。

| 行 | 图标 |
| --- | --- |
| `/resume` | `history` |
| Agent 自带的命令 | 有对应图标的用自己的，例如 `/compact` 是 `fold-vertical`。其余用 `terminal` |
| Skill | `sparkles` |
| MCP 服务器 | `plug` |

- 不能用的行变暗，右边写短句 `Needs sign-in`、`Connecting…`，不能选中，指上去看全文。
- 主机还在加载时先列已有的，新的到了就加进来，高亮的那一行不变。
- 上下键移动，Return 或 Tab 选中，Esc 关掉菜单但保留文字。
- 在 Codex 里打 `$`，用同一块面板，标题是 “Skills”。

**`/resume` 面板**（`composerResume`）和菜单是同一块面板，标题换成 “Past Chats”。每行是 Agent 图标、标题、时间（`2h`、`Yesterday`、`Dec 18`），从新到旧。输入框里 `/resume` 后面的字用来过滤标题。数据和打开方式见 3.11。

| 情况 | 显示 |
| --- | --- |
| 还没有任何结果 | 一行 “Loading…”，前面是小转圈 |
| 没有历史会话 | “No past chats in this workspace” |
| 过滤后没有 | “No matches” |
| 读取失败 | “Couldn’t load past chats”，右边是 Retry |
| 正在打开 | 这一行右边换成小转圈，其余变暗。失败时底部写原因，面板留着 |

Return 或点击打开会话，焦点进入那个会话的输入框。Esc 关掉面板，草稿变空，附件保留。

其余输入框状态（附件、插话、拖放、只读、重连）不变，画板都在 `blocks/composer.elyx`。

### 5.11 终端

画板：`blocks/terminal-follow.elyx`、`screens/companion-terminal.elyx`、`screens/terminal-contrast.elyx`。

- 浅色是白底 Tango Light，深色是 `#07080B`。Header 与终端同色，底边只有一条细线（`terminal.header-line`）。
- 浮层在两种终端上都是 94% 的底。验收画板是 `overTerminalLaunch`、`overTerminalProjects`、`overTerminalHosts`、`overTerminalUsage`、`overTerminalWorkers`、`overTerminalPorts`，以及各自的 `Dark`。文字对比度都要高于 4.5:1。
- 16 色样张是 `terminalPalette` 和 `terminalPaletteDark`。
- 选中的文字用前景色，不保留原来的颜色。绿色、黄色放在浅蓝选区上只有 2.2 到 2.7。
- 提示符、光标、查找、链接、重连、只读、退出的行为不变。`screens/companion-terminal.elyx` 共 45 张画板，跟随外观。

### 5.12 编辑器

画板：`blocks/file-drawer.elyx`、`blocks/bot-directory.elyx#botSoulEditor`、`screens/companion-files.elyx`。右边栏自己的画板和规格在 `docs/right-drawer-design-and-impl-spec.md`。

- **编辑器**：CodeMirror 6 + Lezer，只有 GitHub Light 和 GitHub Dark。12 号等宽，行高 20。有未保存修改时状态栏提示，`⌘S` 保存。行号旁的细条表示 Git 改动，正文没有差异底色。
- **只读**（`centerCodePreviewReadOnly`）：没有光标、保存和 Git 细条，仍可选择和复制。
- **太大**（`centerFileTooLarge`）：“24 MB · Too large to edit” 和 “Open in Default App”。
- **Bot 目录**：`companionBotDirectory` 是打开右边栏，`companionBotDirectoryFile` 是打开 `SOUL.md`。`AGENTS.md`、`CLAUDE.md`、`bot.json` 只读。
- 打开右边栏时窗口加宽 216，中间栏的宽度不变。
- Back 回到打开文件之前的会话，草稿和阅读位置不变。

### 5.13 键盘与无障碍

| 按键 | 作用 |
| --- | --- |
| Return、Shift-Return | 发送、换行 |
| `⌘W` | 见 5.2 |
| `⌥Space` | 开关主窗口。小窗打开时等于 Expand |
| `⌘O` | 小窗里的 Expand，打开主窗口。`⌘↩` 在运行时是 Queue，所以不用它 |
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

中间栏改动和新增的全部设计文件。右边栏的在 `docs/right-drawer-design-and-impl-spec.md` 第 3 节，Notch 和小窗的在 `docs/notch-and-edge-dock-spec.md` 第 8 节。路径从 `design/elyx/` 算起，**新**表示新增的文件。命令见 2.1，例如：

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
| `resources/assets/` | 新增 `message-square-text.svg`、`fold-vertical.svg`、`flag.svg`、`history.svg` | 来自 Lucide。过渡文字、压缩、目标、`/resume` |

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
| `activityStackThinking`、`activityStackRunning`、`activityStackWriting` | 正在思考、正在运行、正在写文字 |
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
| | 其他：`rootTaskDock`、`rootTaskDockExpanded`、`composerAttachments`、`permissionMenu`、`contextRing`、`contextRingWarning`、`contextRingCritical`、`contextUsageMenu`、`asyncQuestion`、`asyncQuestionSkipped`。菜单：`composerSuggestions`（`@` 文件）、`composerCommands`（`/`）、`composerResume`（`/resume`） |
| `blocks/worker-approvals.elyx` | `workerApproval`、`workerApprovalOnce`、`workerApprovalSubmitting`、`workerApprovalRetry`、`workerApprovalReadOnly`、`workerApprovalExpired`、`workerApprovalElsewhere`、`workerApprovalQueued`、`workerApprovalStack`、`workerApprovalSwitched`、`workerApprovalReceipt`、`workerDenialReceipt`、`pairedServerAsk` |
| `blocks/terminal-follow.elyx` | 面板：`liveWildTerminalPanel`、`liveWorktreeTerminalPanel`、`terminalAgentPanel`（Worker 终端）、`terminalConnecting`、`terminalDisconnected`、`terminalReconnecting`、`terminalSnapshotSync`、`terminalRetryRequired`、`terminalReadOnly`、`terminalProcessExited`、`terminalSessionChanged` |
| | 运行测试的过程：`terminalTest`、`terminalTestIdle`、`terminalTestTyped`、`terminalTestResumed`、`terminalTestFinished`。光标：`terminalPrompt`、`terminalPromptUnfocused`、`terminalPromptBar`、`terminalPromptUnderline`、`terminalPromptWide` |
| | 查找：`terminalFind`、`terminalFindMatches`、`terminalFindNoMatches`。链接：`terminalLinkText`、`terminalOSC8`、`terminalURL`、`terminalLocalPath`、`terminalRemotePath`、`terminalPathUnavailable`。命令：`terminalCommandJump`、`terminalCommandPrevious`、`terminalCommandMenu`、`terminalCommandOutput` |
| | 选择：`terminalSelectedText`、`terminalWrappedLine`、`terminalScrollbackSelection`。输入法：`terminalMarkedText`、`terminalComposition`、`terminalCompositionCommitted`。右键菜单：`terminalContextMenu` |
| `blocks/file-drawer.elyx` | 占位条：`fileLoadingBar`。编辑器：`centerCodePreview`、`centerCodePreviewUnwrapped`、`centerCodePreviewReadOnly`、`editorLine`、`editorStatus`、`editorStatusDirty`、`editorStatusSaving`、`editorStatusSaved`、`editorStatusError` |
| | 媒体和其他：`centerMediaPreview`、`centerImagePreview`、`centerAudioPreview`、`centerVideoPreview`、`imagePreviewLoading`、`previewZoomControls`、`imageZoomControls`、`minimumZoomControls`、`maximumZoomControls`、`defaultAppCard`、`defaultAppOpening`、`defaultAppOpenFailed`、`centerDefaultAppPreview`、`centerFileTooLarge` |
| `blocks/bot-directory.elyx` **新** | `botSoulEditor`：打开 `SOUL.md` 时的编辑器 |
| `blocks/new-task-panel.elyx` | 只把 `choiceRow` 和 `segmentPair` 改为导出，供切换器复用。其余导出和外观都不变 |
| `blocks/right-drawer-tree.elyx`、`blocks/bot-items-drawer.elyx`、`blocks/bot-item-detail.elyx` **新** | 右边栏的文件树和事项，见 `docs/right-drawer-design-and-impl-spec.md` 第 3 节 |
| `blocks/notch-dock.elyx` **新** | Notch 和小窗，见 `docs/notch-and-edge-dock-spec.md` 第 8 节 |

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
| | `companionProviderOnly`、`stickyWorkerSummary` | 只有 subagent、小窗里的 Worker 审批入口 |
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
| `screens/companion-right-drawer.elyx` **新** | 全部 | 右边栏的完整窗口，见 `docs/right-drawer-design-and-impl-spec.md` 第 3 节 |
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
| `screens/motion-streaming-kit.elyx` | `motionStreamingKit`、`companionVisualHover`、`composerScrollEdges`、`composerRaisedEdge` | 流式文字和八种执行动效、预览小图、渐隐位置 |
| `screens/glass-states.elyx` | `glassTierMatrix`、`glassAccessibility`、`glassHighContrastSolid`、`glassWindowFocus`、`glassUnfocused` | 材质和辅助功能 |
| `screens/companion-minimal.elyx` | `minimalCompanionZen`、`minimalCompanionMainChat`、`minimalCompanionMainOnly` | 窄栏：正在输出、Main Chat、没有其他会话的 Main Chat |
| | `companionBotOwnStatus`、`companionMiraApproval`、`companionIrisQuestion`、`companionItemQuestion` | 标准窗口：两个 Worker 在等人、在 Worker 自己的会话里回答审批和提问、Bot 自己的 Task Item |
| | `minimalCompanionHoverBot`、`minimalCompanionHoverProjects`、`minimalCompanionHoverTerm`、`minimalCompanionCreateBot`、`minimalCompanionCreateProject`、`minimalCompanionCreateLocked`、`minimalCompanionCreateTerminal`、`minimalUsageOverflow` | 窄栏的弹层，只有背后的中间栏变了 |
| `screens/companion-projects.elyx` | `projectWorktreeAgent`、`projectNoSelection`、`projectOffline`、`projectChatUnavailable`、`projectWorktreeTerminal` | 项目会话 |
| `screens/ambient-pills.elyx` | `menuPreview`、`notchPoppedOut`、`notchPendingRelease` | 桌面底图，以及从 Notch 打开的主窗口 |
| `screens/companion-notch-dock.elyx` **新** | 全部 | Notch 和小窗，见 `docs/notch-and-edge-dock-spec.md` 第 8 节 |

下面三个文件只有弹层背后的中间栏变了，弹层本身与 `5c089de` 相同：

| 文件 | 画板 |
| --- | --- |
| `screens/companion-new-task.elyx` | `launchScopes`、`projectOverlayBase`、`projectNewFromWorktree`、`projectNewFromProject`、`projectChooseWorktree`、`projectCreateWorktree`、`projectCreateWorktreeHosts`、`projectEmptyWorktree`、`projectAddPath`、`projectAddHosts`、`projectAddRemote`、`projectAddClone`、`projectAddCloning`、`projectAddCloneFailed` |
| `screens/companion-bot-add.elyx` | `companionOverlayBase`、`companionBotAdd`、`companionBotAddAgent`、`companionCreateBot`、`companionCreateBotHosts`、`companionCreateBotRemote` |
| `screens/companion-reorder.elyx` | `companionPopOut`、`companionReorderBots`、`companionReorderProjects`、`companionReorderWorktrees`、`companionReorderHosts`、`companionChatMenu`、`companionWorktreeMenu`、`reorderLevels` |

另外三个文件的源码没有改，但它们继承上面的画板，所以中间栏也跟着变了：`screens/companion-window.elyx`（绿灯和居中放大）、`screens/companion-subscriptions.elyx`（Usage 弹层）、`screens/companion-command-k.elyx`（`⌘K` 面板）。

`flows/overview.elyx` 有 200 张画板，中间栏在最上方连成一片，右边栏在最下方。箭头只在这个文件里显示。

### 6.4 删除的内容

| 删除 | 原因 |
| --- | --- |
| `blocks/worker-dock.elyx` | Header 下的 Worker 横条。由 `blocks/workers-popover.elyx` 和 Header 里的 Keep Open 代替 |
| `resources/assets/mic.svg` | 没有麦克风 |
| `resources/assets/target.svg` | 没有靶心按钮 |
| `resources/assets/power-off.svg` | Ports 里的 Close 改用 ×，没有别处再用它。Swift 端自己的图标不受影响 |
| `blocks/ambient-pill.elyx` | 旧的 Notch。由 `blocks/notch-dock.elyx` 代替，旧名字对照见 `docs/notch-and-edge-dock-spec.md` 12.2 |
| `blocks/file-drawer.elyx` 里的 `fileTreeSidebar` 系列、`folderRow`、`fileRow` | 旧的文件树。由 `blocks/right-drawer-tree.elyx` 代替，旧名字对照见 `docs/right-drawer-design-and-impl-spec.md` 4.2 |
| `blocks/bot-directory.elyx` 里的 `botDirectory`、`botDirectorySelected` | 旧的 Bot 目录，同上 |

需要时，前四行可以从 `5c089de` 取回，后三行可以从 `e7156e0` 取回。

---

## 7. 实施顺序与验收

每一步都能单独合并、单独回退。前三步不依赖网页。右边栏和 Notch 各有自己的步骤，三份规范合在一起怎么排，见这一节最后。

### 第 1 步：协议层和生成的颜色、图标，没有界面变化

| 内容 | 说明 |
| --- | --- |
| **D1 发送时写明 Agent** | 最先做，单独提交。它影响现有版本 |
| 能力标志 | 3.1 的第一张表。命令和 `/resume` 用的三个可以等到第 7 步 |
| D3 的解析和提交 | `BotItemQuestionState`、三个拼接函数、`answerItem` |
| D2 的定位 | 四步定位、`workerView`、`workerRead` 解码 |
| 其余新接口 | `setTargetSelection`、`workerAutoClose`、`workerKeepOpen`、`session.tabs.reopenClosed` |
| 生成的颜色和图标 | 附录 C.9 的 `package.json` 和 C.10 的脚本，提交 `DesignTokens.swift` 和 `DesignGlyphs.swift`，先不接到界面上。第 3、4、6、7 步和右边栏第 5 步都要用 |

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
| 4a | 打包脚本、`ChatCanvas` 和消息协议；气泡、流式文字、公式、代码块、图片；跟随、加载更早的记录、跨段选择 | 无 |
| 4b | 分段规则和“Writing”；轨迹条的图标动效、悬停和展开 | 4a **在 Mac 上达标**（1.8 的前六项）。分段函数的测试先写 |
| 4c | 决策卡、派发、汇报、其余卡片和分隔行 | 第 1 步 |
| 4d | 预览入口、悬停小图、预览窗（D7） | 4a |

- 附录 C 已经写好了 4a 和 4b 最难的部分。先原样跑起来，再按 1.4 补齐接口，缺什么列在 C.13。
- 从 4b 起，每做好一个组件就登记进合同测试（2.2）。
- `ChatRow.sections` 是网页和原生列表共用的。改分段的那个提交里，原生列表要一起跟上：过渡文字、“Writing”，以及 1.7 的动效数值。改哪几处见 `docs/notch-and-edge-dock-spec.md` 4.4。

验收：

- 1.8 的每一项达标，合同测试全部相等。
- 同一份会话记录在新旧界面里的行数和顺序一致，除了合并成轨迹条的部分。
- 手动过一遍：1.7 的跟随规则、跨段选择、切换会话、断线重连、网页进程退出后的恢复。
- Reduce Motion、Reduce Transparency、Increase Contrast 和 VoiceOver 各过一遍。

全部达标后默认打开，再过一个版本去掉开关，主窗口不再用原生列表。`ChatTranscript` 不能删，小窗一直用它。

### 第 5 步：编辑器并入画布

D8、D9。编辑器和消息区是同一页面里的两个视图，删除独立的编辑器 WebView。GitHub 配色可以提前单独改。`removeAll()` 也可以提前做，菜单项要等右边栏第 7 步的右键菜单。

验收：同一段代码在聊天和编辑器里颜色一致。保存和未保存提示的行为不变。

### 第 6 步：Agent 切换器

D11、5.10。验收用测试 Bot 走一遍 3.4 的每一行：空会话、空闲、运行中、有后台任务、主机太旧、Main Chat 确认、切回原来的 Agent。

### 第 7 步：Slash Command 和 `/resume`

D12、3.10、3.11。只依赖第 1 步，可以和第 2 到 6 步同时做。

| 小步 | 内容 |
| --- | --- |
| 7a | 命令目录：字段、写法、上限、刷新、扫描 Skill，以及 `composerCommands` 菜单。其中“只有 Codex 用 `$`”影响现有版本，可以先单独改 |
| 7b | `/resume`：列表、打开、接着聊、失败时的文字，以及 `composerResume` 面板 |

验收：D12 的用例全部通过。再用测试项目各走一遍：

- Codex、Claude、Pi 各发一个 Skill，确认 Agent 真的执行了它。
- `/resume` 打开一个 Orca 里已有的会话，Orca 的窗口不动。
- 接着聊一个以前在终端里的会话。
- 选一个正在终端里运行的会话，面板底部显示原因。

### 每次提交前

```sh
make format
make check          # 含 audit-chat、lint、build、test
make check-canvas   # 改了画布，或者它用到的设计文件时
make render         # 界面有变化时，对照 Elyx 渲染图看两个主题
make perf           # 改了消息区或终端时
```

Elyx 有改动时，另外在 `design/elyx/` 里运行 `elyx diagnostics`，结果必须是 0 errors、0 warnings。

### 三份规范合在一起的顺序

步骤编号是各自规范里的：右边栏在 `docs/right-drawer-design-and-impl-spec.md` 第 7 节，Notch 在 `docs/notch-and-edge-dock-spec.md` 第 11 节。同一批里，不同列互不依赖，可以分给不同的人。

| 批次 | 中间栏 | 右边栏 | Notch | 做完后能看到什么 |
| --- | --- | --- | --- | --- |
| 1 | 第 1 步 | 第 1、7 步 | 第 1 步 | 发消息不再误切 Agent。文件有类型图标，右键能在 Finder 里打开 |
| 2 | 第 2、3 步 | 第 2、3 步 | 第 2 步 | 浅色终端和新 Header，Worker 在中间栏打开。Bot 有文件和事项列表。Notch 换上新内容 |
| 3 | 第 4、7 步 | 第 4、5、6 步 | 第 3 步 | 新的消息区，问题能直接回答，完整的 `/` 菜单和 `/resume`。Notch 融进摄像头外壳和菜单栏 |
| 4 | 第 5、6 步 | 第 8、9 步 | 第 4 步 | 编辑器并入画布，能切换 Agent。能从服务器下载。新的小窗 |
| 5 | | 第 10、11 步 | 第 5、6 步 | 能上传到服务器。Notch 能停在四条边 |

跨规范的先后：

| 这一步 | 要等 | 因为 |
| --- | --- | --- |
| 右边栏第 4 步，点 Worker 链接 | 中间栏第 3 步 | 要在中间栏打开，用 D2 的 `workerView` |
| 右边栏第 5 步，直接作答 | 中间栏第 1 步 | 拼文字、`requestId` 和提交都在那里写好 |
| Notch 第 4 步，小窗 | 中间栏第 1 步和 4b，右边栏第 5 步 | 发送要写明 Agent，分段和动效用同一份，问题表单用右边栏做好的那份 SwiftUI |
| 中间栏第 3 步，Bot 的抽屉按钮 | 右边栏第 2 步 | 打开后要有内容。两步放在同一个版本里发布 |
| 中间栏 D9 的 Clear Cache | 右边栏第 7 步 | 它在那个右键菜单里 |

不止一份规范要改的文件，动手前先看另一份改什么：

| 文件 | 谁改什么 |
| --- | --- |
| `Sources/Forcas/ForcasApp.swift` 的 `closeWindow()` | 中间栏加“关会话”。Notch 加“小窗打开时只收起小窗” |
| `Sources/ForcasCore/Store/ForcasStore.swift` | 中间栏在 `handleChatStreamFrame` 里接命令列表。右边栏和 Notch 在 `handleClientEventFrame` 里各接一种通知 |
| `Sources/ForcasCore/Companion/CompanionStore.swift` | 中间栏加 `workerView`。右边栏放开 Bot 的抽屉。Notch 存停靠位置 |
| `Sources/OrcaProtocol/Wire/BotItemNote.swift`、`Sources/ForcasCore/Chat/Workers/BotItemQuestions.swift` | 中间栏补选项（D3）。右边栏在它上面加列表和详情 |
| `Sources/ForcasCore/Chat/Workers/WorkerNavigation.swift` | 中间栏去掉跳转（D2）。右边栏只调用 |
| `Sources/Forcas/Terminal/TerminalCanvas.swift` | 中间栏换配色（D4）。Notch 加“只看不控” |
| `Sources/OrcaProtocol/Wire/OrcaClientCapabilities.swift` | 中间栏加两个，右边栏加三个。每一个都和用到它的功能一起加 |
| `Scripts/build-app.sh` | 中间栏加 `Canvas`。右边栏加许可文件检查 |
| `Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md` | 每一份都登记自己用到的接口 |

---

## 8. 风险与未验证项

### 还没有验证的

都要在 Mac 上做。前四项影响最大，在 4a 里先测。

| 项 | 担心什么 | 怎么办 |
| --- | --- | --- |
| 帧率和耗电 | 原型在没有显卡加速的 Linux 上测，只能比较方案之间的快慢 | 按 1.8 测。不达标就按 1.7 最后写的顺序减动效 |
| 内存和启动时间 | 都是推断 | 同上 |
| 透明和底边的渐隐 | 渐隐用的是 `surface.sheet`，和原生底色对不上就会看到一条边 | 浅色和深色各看一遍 |
| 输入框长高 | 画布跟着变矮，两边可能不在同一帧 | 见 1.6 最后一段 |
| 展开动画的最后一帧 | WebKit 27.2 里脚本偶尔读到旧位置，截图没有问题。Mac 的合成方式不同 | 录屏逐帧看接缝 |
| 协议 | 没有对真实主机调用过，结论只来自源码 | 用测试 Bot 和测试会话先走通：提交答案、切换 Agent、`partyOpen`、读命令列表、`/resume` |
| 字的粗细 | 网页和 SwiftUI 的抗锯齿可能不同，同一个字号看起来一粗一细 | 并排截图比较 |
| 设计图的字体 | 渲染图用的是后备字体，字宽与 SF Pro 和苹方不同 | 用系统字体重看一遍，重点是 Header 标题、Workers 行、切换器和决策卡选项的截断 |
| 公式的字形 | MathML 用系统的数学字体，间距和 Linux 上不同 | 对着 `markdownReply` 看 |
| 跨段拖选 | Safari 26.4 才修好拖过伪元素时选错范围的问题 | 在 macOS 14 和 15 上拖一遍 |
| 惯性滚动时加载更早的记录 | 这时改滚动位置，可能打断惯性 | 真的会打断，就等滚动停下再插入 |
| 中文输入法 | 在自定义回答里按 Return 选候选词，不能变成提交 | 用系统拼音试一遍 |
| 回答后的焦点 | 网页把焦点移到收起的那一行，可能抢走输入框的焦点 | 回答完马上在输入框里打字，看字去了哪里 |
| 系统提示 | 应用不在前台时，网页的 `title` 提示可能不出现 | 检查窗口的 `allowsToolTipsWhenApplicationIsInactive` |
| Reduce Motion | WKWebView 里的 `prefers-reduced-motion` 会不会跟着系统设置变 | 开关一次看动效。不变就由原生经 `environment` 传入 |
| `DesignTokens.swift`、`DesignGlyphs.swift` | 只在 Linux 容器里用 Swift 6.1.2 编译通过，`Color` 和 `Glass` 是替身，没有在 Mac 上编译过 | 第 1 步提交前编译 |

### 已知的风险

| 项 | 影响 | 处理 |
| --- | --- | --- |
| 主机版本不同 | 旧主机拒绝不认识的字段 | 每个新字段先查能力，没有就按旧行为 |
| `drawsBackground` 是私有接口 | 系统升级后可能失效 | 封装在一处。失效时底色用 `surface.sheet`，界面仍可用 |
| 首次挂载大量历史很慢 | 切换会话卡顿 | 首屏只画 10 到 20 轮，其余空闲时补 |
| 历史会话第一次扫描很慢 | 第一次打开 `/resume` 可能要等很久 | 面板显示 “Loading…”，可以随时关掉。之后先显示上次的结果 |
| 主机不区分过渡文字和回答 | 文字会先显示成“正在写” | 5.5 的“Writing”已经处理。以后主机给出标记，就改用标记 |
| 终端没有 Worker 数量 | Orca 把 Worker 挂在聊天会话上 | 设计已按此处理 |
| 流式文字末尾正好是一个反引号 | 闪一下 | 影响很小，接受 |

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
| 命令和 Skill | `agentSession.commands` | `sessionId` | 声明 `agent-session.commands-on-request.v1` 后才有 `commandsPending` |
| 扫描 Skill | `skills.discover` | `worktreeId`、`agent`、`compact`、`afterSnapshotId` | `skills.discover-compact.v1` |
| 历史会话 | `aiVault.listSessions` | `limit`、`scopePaths`、`scopeOnly`、`afterFingerprint` | `aiVault.v1`，并声明 `aiVault.chat-rows.v1` |
| 打开已有的会话 | `agentSession.reveal` | `sessionId`、`navigation: "caller"` | WebSocket |
| 接着聊历史会话 | `agentSession.create` | `worktree`、`agent`、`resumeFrom` | `agent-session.structured.resume-history.v1` |
| 整理 Codex 的账号目录 | `aiVault.prepareSessionResume` | `agent`、`sessionId`、`filePath`、`codexHome` | 什么时候要用见 3.11 |
| 打开和保存文件 | `files.stat`、`files.readChunk`、`files.writeIfUnchanged` | `worktree`、`relativePath` | |
| 预览内容 | `agentSession.readVisual` | `sessionId`、`file` | |
| 新建终端 | `terminal.create` | `terminalColorQueryReplies` | |

列目录、上传下载和事项列表的接口在 `docs/right-drawer-design-and-impl-spec.md` 1.10 和 2.2，全部 Worker 的计数在 `docs/notch-and-edge-dock-spec.md` 3.1。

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

---

## 附录 C 网页代码

这些代码来自一个能运行的原型，在 WebKit 17.4、18.2、27.2 和 Chromium 153 上测过。把这一节原样抄出来就能安装和打包，已经试过。它包含最容易写错的部分：消息协议、跟随、渐现、展开、图标动效、Markdown、公式、高亮、打包和合同测试。测了什么、还缺什么，见 C.13。

文件放进 `Scripts/Canvas/`，路径和标题一致。`src/tokens.css` 和 `src/glyphs.tsx` 由 C.10 的脚本生成，不在这里列出。

| 小节 | 文件 |
| --- | --- |
| C.1 页面和消息协议 | `index.html`、`src/main.tsx`、`src/bridge.ts`、`src/types.ts`、`src/base.css` |
| C.2 跟随 | `src/follow.ts` |
| C.3 文字渐现 | `src/ink.ts` |
| C.4 平移 | `src/shift.ts` |
| C.5 轨迹条 | `src/ActivityStack.tsx`、`src/ActivityStack.module.css`、`src/Strip.tsx`、`src/steps.ts` |
| C.6 步骤图标 | `src/StepGlyph.tsx`、`src/StepGlyph.module.css`、`src/glyph.tsx` |
| C.7 Markdown 和公式 | `src/Markdown.tsx`、`src/Markdown.module.css`、`src/math.tsx` |
| C.8 代码高亮 | `src/CodeBlock.tsx`、`src/CodeBlock.module.css`、`src/script.ts`、`code/index.ts` |
| C.9 打包 | `package.json`、`tsconfig.json`、`vite.config.ts` |
| C.10 从设计稿生成 | `scripts/tokens.mjs` |
| C.11 合同测试的核心 | `test/contract-core.mjs` |
| C.12 气泡和决策卡 | `src/Bubbles.tsx`、`src/Bubbles.module.css`、`src/DecisionCard.tsx`、`src/DecisionCard.module.css` |
| C.13 | 测过什么，还缺什么 |

### C.1 页面和消息协议

`main.tsx` 里引用的 `Bubbles.tsx` 和 `DecisionCard.tsx` 在 C.12。

**`index.html`**

```html
<!doctype html>
<html lang="en" data-theme="light">
  <meta charset="utf-8">
  <meta http-equiv="Content-Security-Policy"
    content="default-src 'none'; script-src 'self'; style-src 'self'; img-src data:; base-uri 'none'">
  <link rel="stylesheet" href="./chat.css">
  <div id="root"></div>
  <script src="./chat.js"></script>
</html>
```

**`src/main.tsx`**

```tsx
import "./tokens.css";
import "./base.css";
import { useLayoutEffect, useRef, useSyncExternalStore } from "react";
import { flushSync } from "react-dom";
import { createRoot } from "react-dom/client";
import { ActivityStack } from "./ActivityStack";
import { apply, post, store } from "./bridge";
import { PreviewTrigger, UserBubble, WorkerReport } from "./Bubbles";
import { DecisionCard, type Answer } from "./DecisionCard";
import { follow } from "./follow";
import { Markdown } from "./Markdown";
import type { Batch, Row } from "./types";

const answer = (a: Answer) => post({ action: "answerItem", ...a });

function View({ r, onFold }: { r: Row; onFold: () => void }) {
  switch (r.kind) {
    case "user": return <UserBubble text={r.text} />;
    case "answer": return <Markdown source={r.markdown} streaming={r.streaming} />;
    case "stack": return <ActivityStack strip={r} live={r.live} onFold={onFold} />;
    case "taskItem": return <DecisionCard item={r} onAnswer={answer} />;
    case "report": return <WorkerReport r={r} />;
    case "visual": return <PreviewTrigger p={r} />;
  }
}
let tail: ReturnType<typeof follow>;
const stop = () => tail.stop();

function App() {
  const rows = useSyncExternalStore(store.sub, store.get);
  const box = useRef<HTMLDivElement>(null), stream = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    tail = follow(box.current!, stream.current!, show => post({ action: "latest", show }));
    return tail.dispose;
  }, []);
  return (
    <div id="scroll" ref={box}>
      <div id="stream" ref={stream}>{rows.map(r => <View key={r.id} r={r} onFold={stop} />)}</div>
    </div>
  );
}

// Drawn at once, so `tail` exists before Swift can call apply().
flushSync(() => createRoot(document.getElementById("root")!).render(<App />));
Object.assign(window, { forcas: { apply: (m: Batch) => apply(m, tail) } });
```

**`src/bridge.ts`**

```ts
import { hold, shift } from "./shift";
import type { Action, Batch, Op, Row } from "./types";

type Host = { webkit?: { messageHandlers?: { canvas?: { postMessage(m: string): void } } } };
export const post = (a: Action) =>
  (window as unknown as Host).webkit?.messageHandlers?.canvas?.postMessage(JSON.stringify(a));

let rows: Row[] = [], session = "", rev = -1;
const subs = new Set<() => void>();
export const store = {
  get: () => rows,
  sub: (f: () => void) => { subs.add(f); return () => { subs.delete(f); }; },
};

const place = (list: Row[], row: Row, after?: string) => {
  const old = list.find(r => r.id === row.id);
  if (old) return list.map(r => (r === old ? { ...row, live: old.live } : r));
  const at = after === undefined ? list.length : list.findIndex(r => r.id === after) + 1;
  return [...list.slice(0, at), { ...row, live: true }, ...list.slice(at)];
};

/** Swift owns the order. A gap in `rev`, or text of another length, asks for a full reset instead of guessing.
 *  `tail` is what follow() returns. */
export function apply(m: Batch, tail: { snap(): void; jump(): void }) {
  const has = (...kinds: Op["op"][]) => m.ops.some(o => kinds.includes(o.op));
  const reset = m.ops[0]?.op === "reset";
  if (!reset && m.session === session && m.rev <= rev) return;
  const resync = () => { post({ action: "resync", session: m.session }); };
  if (!reset && (m.session !== session || m.rev !== rev + 1)) return resync();

  let next = rows;
  for (const o of m.ops) {
    if (o.op === "reset") next = o.rows;
    else if (o.op === "prepend") next = [...o.rows, ...next];
    else if (o.op === "remove") next = next.filter(r => r.id !== o.id);
    else if (o.op === "upsert") next = place(next, o.row, o.after);
    else if (o.op === "append") {
      const row = next.find(r => r.id === o.id);
      if (row?.kind !== "answer" || row.markdown.length !== o.base) return resync();
      next = next.map(r => (r === row ? { ...row, markdown: row.markdown + o.text } : r));
    } else if (o.op === "environment") {
      const { theme, contrast, solid, paused } = o;
      const flags = { contrast: contrast ? "more" : "", material: solid ? "solid" : "", motion: paused ? "off" : "" };
      Object.assign(document.documentElement.dataset, { theme, ...flags });
    }
  }
  session = m.session;
  rev = m.rev;
  if (reset) tail.snap();
  const folds = (o: Op) => o.op === "upsert" && ["taskItem", "approval", "question"].includes(o.row.kind);
  const notify = () => { rows = next; subs.forEach(f => f()); };
  if (reset) notify();
  else if (has("prepend")) hold(notify);
  else if (has("remove") || m.ops.some(folds)) shift(notify);
  else if (next !== rows) notify();
  if (has("latest")) tail.jump();
  requestAnimationFrame(() => post({ action: "painted", session, rev }));
}
```

**`src/types.ts`**

```ts
import type { Report, Visual } from "./Bubbles";
import type { Answer, Item } from "./DecisionCard";
import type { Strip } from "./steps";
export type Row = { id: string; live?: boolean } & (
  | { kind: "user"; text: string }
  | { kind: "answer"; markdown: string; streaming?: boolean }
  | ({ kind: "stack" } & Strip)
  | ({ kind: "taskItem" } & Item)
  | ({ kind: "report" } & Report)
  | ({ kind: "visual" } & Visual)
);
export type Op =
  | { op: "reset"; rows: Row[] }
  | { op: "upsert"; row: Row; after?: string }
  | { op: "append"; id: string; base: number; text: string }
  | { op: "remove"; id: string }
  | { op: "prepend"; rows: Row[] }
  | { op: "latest" }
  | { op: "environment"; theme: "light" | "dark"; contrast: boolean; solid: boolean; paused: boolean };
export type Batch = { session: string; rev: number; ops: Op[] };
export type Action =
  | ({ action: "answerItem" } & Answer)
  | { action: "openLink"; url: string }
  | { action: "openWorker"; dispatchId: string }
  | { action: "openPreview"; file: string; title: string }
  | { action: "copy"; text: string }
  | { action: "painted"; session: string; rev: number }
  | { action: "latest"; show: boolean }
  | { action: "resync"; session: string };
```

**`src/base.css`**

```css
:root {
  --fx-ui: -apple-system, "PingFang SC", system-ui, sans-serif;
  --fx-mono: ui-monospace, "SF Mono", Menlo, monospace;
  --fx-out: cubic-bezier(.22, 1, .36, 1);
  --fx-shift: 220ms;
  --fx-append: 180ms;
  --fx-pop-shadow: 0 8px 20px -4px rgb(15 23 42 / .14);
  --fx-popover: rgb(from var(--elyx-surface-popover) r g b / 1);
}
[data-theme="dark"] { --fx-pop-shadow: 0 8px 20px -4px rgb(0 0 0 / .45); }
*, ::before, ::after { box-sizing: border-box; }
html { background: transparent; -webkit-text-size-adjust: none; }
body {
  margin: 0; font-weight: 400; font-size: var(--elyx-typeSize-body); line-height: var(--fx-line-body);
  font-family: var(--fx-ui); color: var(--elyx-ink-primary); cursor: default;
}
button, input { font: inherit; color: inherit; background: none; border: 0; padding: 0; margin: 0; }
#scroll { position: fixed; inset: 0; overflow-y: auto; overflow-anchor: none; }
/* Ends where the native controls start. A mask on the scroller costs frames. */
body::after {
  content: ""; position: fixed; inset: auto 0 0; height: 24px;
  background: linear-gradient(to top, var(--elyx-surface-sheet), transparent); pointer-events: none;
}
#stream {
  max-width: 880px; margin: 0 auto; padding: 12px 16px 28px; display: flex; flex-direction: column; gap: 12px;
}
em { font-style: normal; }
.chrome { user-select: none; -webkit-user-select: none; }
.g {
  flex: none; width: var(--elyx-size-icon); height: var(--elyx-size-icon); color: var(--elyx-ink-secondary);
}
@media (prefers-reduced-motion: reduce) { :root { --fx-shift: 1ms; } }
```

### C.2 跟随

**`src/follow.ts`**

```ts
const TAU = 80;
const still = matchMedia("(prefers-reduced-motion: reduce)");

/** Keeps the end of the stream in view. New text pulls the view down in one smooth glide.
 *  Any upward scroll leaves the end, coming back within 4 px resumes, "Latest" is offered past 48 px. */
export function follow(box: HTMLElement, stream: HTMLElement, onLatest: (show: boolean) => void) {
  let on = true, shown = false, snap = true;
  let frame = 0, then = 0;
  let y = 0, put = -1;                                       // WebKit keeps whole points, so `y` carries the fraction

  const end = () => box.scrollHeight - box.clientHeight;
  const read = () => ({
    top: box.scrollTop, height: box.scrollHeight, view: box.clientHeight,
    gap: Math.max(0, end() - box.scrollTop),
  });
  let last = read();

  const settle = () => {
    last = read();
    const show = !on && last.gap > 48;
    if (show !== shown) onLatest((shown = show));
  };
  const selecting = () => {
    const s = getSelection();
    return !!s && !s.isCollapsed && stream.contains(s.anchorNode);
  };

  const glide = (now: number) => {
    frame = 0;
    if (!on) return;
    const to = end(), at = box.scrollTop;
    if (at !== put) y = at;                                  // someone else moved the view, go on from there
    const step = 1 - Math.exp(-Math.min(50, now - then) / TAU);
    y = Math.max(y + (to - y) * step, to - box.clientHeight); // never more than one screen behind
    if (to - y < 0.5) y = to;
    then = now;
    box.scrollTop = y;
    put = box.scrollTop;
    last = read();
    if (y < to) frame = requestAnimationFrame(glide);
  };
  const chase = () => {
    if (snap || still.matches) {
      snap = false;
      box.scrollTop = box.scrollHeight;
    } else if (!frame) {
      put = -1;
      then = performance.now();
      frame = requestAnimationFrame(glide);
    }
  };

  const onScroll = () => {
    const now = read(), resized = now.height !== last.height || now.view !== last.view;
    if (on && !resized && now.top < last.top && now.gap > 4) on = false;
    else if (!on && now.gap <= 4 && now.gap <= last.gap) on = true;
    settle();
  };
  const onWheel = (e: WheelEvent) => {
    if (e.deltaY >= 0 || box.scrollTop <= 0) return;
    on = false;                                              // leave before the next frame can pull back
    settle();
  };
  const size = new ResizeObserver(() => {
    if (on && selecting()) on = false;
    if (on) {
      // The input box grew: its share moves at once, only new text glides.
      box.scrollTop += last.view - box.clientHeight;
      chase();
    } else if (read().gap <= 4) on = true;
    settle();
  });

  box.addEventListener("scroll", onScroll, { passive: true });
  box.addEventListener("wheel", onWheel, { passive: true });
  size.observe(box);
  size.observe(stream);
  return {
    stop: () => { on = false; },                             // before a strip opens
    jump: () => { on = true; chase(); settle(); },           // "Latest"
    snap: () => { on = snap = true; },                       // another chat: start at the end, no glide
    dispose: () => {
      cancelAnimationFrame(frame);
      size.disconnect();
      box.removeEventListener("scroll", onScroll);
      box.removeEventListener("wheel", onWheel);
    },
  };
}
```

### C.3 文字渐现

**`src/ink.ts`**

```ts
/** Swift sends text about every 60 ms. Each part fades in over 180 ms, and the parts of one flush start
 *  spread over the 60 ms until the next one, so the edge moves evenly and never types letter by letter. */
export const INK_MS = 180, FLUSH_MS = 60;
export type Chunk = { from: number; to: number; born: number };

export class InkLedger {
  private text = "";
  private chunks: Chunk[] = [];
  latest = 0;

  /** `visible` is the rendered text of the last block, not its Markdown source. */
  update(visible: string, now = performance.now()): Chunk[] {
    const kept = this.chunks.filter(c => now - c.born < INK_MS);
    const from = this.text.length, count = visible.length - from;
    if (!visible.startsWith(this.text)) {
      this.chunks = kept.filter(c => c.to <= visible.length); // the text was rewritten: show it at once
    } else {
      const parts = Math.min(6, Math.ceil(count / 8));
      const at = (i: number) => from + Math.round((count * i) / parts);
      const fresh = Array.from({ length: parts }, (_, i) => ({
        from: at(i), to: at(i + 1), born: now + (FLUSH_MS * i) / parts,
      }));
      this.chunks = [...kept, ...fresh];
    }
    this.latest = this.chunks.at(-1)?.born ?? this.latest;
    this.text = visible;
    return this.chunks;
  }
}
```

### C.4 平移

`shift` 用在展开、收起和卡片收成一行。`hold` 用在加载更早的记录。

**`src/shift.ts`**

```ts
import { flushSync } from "react-dom";

const near = (b: DOMRect) => b.bottom > -innerHeight && b.top < innerHeight * 2;
let slides: Animation[] = [];

/** Runs a state change, then slides every row from where it was to where it is.
 *  One extra layout, then transform only. */
export function shift(update: () => void, ms = 220) {
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return update();
  const rows = [...document.querySelectorAll<HTMLElement>("[data-row]")];
  const boxes = () => rows.map(r => r.getBoundingClientRect());
  const before = boxes();                                    // includes a slide that is still running
  flushSync(update);
  slides.forEach(a => a.cancel());
  const after = boxes();
  slides = rows.flatMap((r, i) => {
    const dy = before[i]!.top - after[i]!.top;
    const seen = near(before[i]!) || near(after[i]!);        // closing a long list brings rows back from far below
    if (!r.isConnected || !seen || Math.abs(dy) < 0.5) return [];
    return r.animate([{ transform: `translateY(${dy}px)` }, { transform: "none" }], {
      duration: ms, easing: "cubic-bezier(.22, 1, .36, 1)",
    });
  });
  // The list's CSS animation and these slides must share one start time,
  // taken in the frame that first paints them.
  const fresh = document.getAnimations().filter(a => a.pending);
  requestAnimationFrame(() => {
    const start = document.timeline.currentTime;
    for (const a of fresh) if (a.playState !== "idle") a.startTime = start;
  });
}

/** Older rows arrive above the reader. The first visible row must not move,
 *  so the scroller moves by the same amount. */
export function hold(update: () => void) {
  const box = document.querySelector("#scroll")!;
  const row = [...box.querySelectorAll("[data-row]")].find(r => r.getBoundingClientRect().bottom > 0);
  const top = row?.getBoundingClientRect().top ?? 0;
  flushSync(update);
  if (row?.isConnected) box.scrollTop += row.getBoundingClientRect().top - top;
}
```

### C.5 轨迹条

1.3 列的五个坑，处理都在这里：

| 坑 | 在哪里处理 |
| --- | --- |
| 箭头看错状态 | CSS 里的 `.strip[aria-expanded="true"] .chevron` |
| 聚焦或点击也弹出速览卡 | `useCard` 里的 `onFocus`、`onPointerDown` 和 `muted` |
| 速览卡忽上忽下 | `onPointerEnter` 里选一次方向，加上 `avoidCollisions={false}` |
| 展开时点不到 | `.strip` 的 `position: relative; z-index: 1` |
| 高度量成 0 | `.events` 的动画规则里没有 `!important` |

**`src/ActivityStack.tsx`**

```tsx
import * as Collapsible from "@radix-ui/react-collapsible";
import * as HoverCard from "@radix-ui/react-hover-card";
import { memo, useRef, useState, type FocusEvent, type PointerEvent } from "react";
import { shift } from "./shift";
import type { Strip } from "./steps";
import { CardBody, Events, spoken, StripBody } from "./Strip";
import s from "./ActivityStack.module.css";

/** One card per strip. Radix gives the timing, the portal and the edge flip; focus and clicks never open it. */
function useCard() {
  const [open, setOpen] = useState(false), [at, setAt] = useState<string>();
  const [side, setSide] = useState<"top" | "bottom">("top");
  const muted = useRef(false);
  return {
    at, side,
    root: {
      open, openDelay: 300, closeDelay: 120,
      onOpenChange: (next: boolean) => setOpen(next && !muted.current),
    },
    trigger: {
      onFocus: (e: FocusEvent) => e.preventDefault(),
      // The side is chosen once, so taller text never flips the card.
      onPointerEnter: (e: PointerEvent) =>
        setSide(e.currentTarget.getBoundingClientRect().top < 88 ? "bottom" : "top"),
      onPointerOver: (e: PointerEvent) =>
        setAt((e.target as Element).closest<HTMLElement>("[data-step]")?.dataset.step),
      onPointerDown: () => { muted.current = true; setOpen(false); },
      onPointerLeave: () => { muted.current = false; },
    },
  };
}

// elyx: blocks/activity-stack.elyx#activityStack
type Props = { strip: Strip; live?: boolean; onFold?: () => void };
export const ActivityStack = memo(function ActivityStack({ strip, live, onFold }: Props) {
  const [open, setOpen] = useState(false), [all, setAll] = useState(false);
  const base = useRef(live ? 0 : strip.steps.length), card = useCard();
  const toggle = (o: boolean) => { onFold?.(); shift(() => setOpen(o)); };
  return (
    <Collapsible.Root className={s.row} data-row open={open} onOpenChange={toggle}>
      <HoverCard.Root {...card.root}>
        <HoverCard.Trigger asChild {...card.trigger}>
          <Collapsible.Trigger className={`${s.strip} chrome`} aria-label={spoken(strip)}>
            <StripBody strip={strip} base={base.current} />
          </Collapsible.Trigger>
        </HoverCard.Trigger>
        <HoverCard.Portal>
          <HoverCard.Content
            className={`${s.card} chrome`} side={card.side} align="start" sideOffset={4} avoidCollisions={false}
          >
            <CardBody strip={strip} at={card.at} />
          </HoverCard.Content>
        </HoverCard.Portal>
      </HoverCard.Root>
      <Collapsible.Content
        className={s.events} onAnimationEnd={e => { if (e.target === e.currentTarget) setAll(open); }}
      >
        <Events steps={strip.steps} ms={strip.ms} all={all} />
      </Collapsible.Content>
    </Collapsible.Root>
  );
});
```

**`src/ActivityStack.module.css`**

```css
.row { position: relative; }
.strip {
  position: relative; z-index: 1; display: inline-flex; align-items: center; gap: 8px; max-width: 100%;
  height: var(--elyx-size-subrow-h); padding: 0 8px 0 4px; border-radius: var(--elyx-radius-sm);
  background: var(--elyx-surface-sheet-subtle); font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label); color: var(--elyx-ink-secondary);
}
.strip:hover { background: var(--elyx-surface-sheet-hover); }
.strip:focus-visible { outline: 2px solid var(--elyx-accent-primary-border); outline-offset: 1px; }
.steps, .tail, .now { display: inline-flex; align-items: center; }
.steps { position: relative; }
.tail { gap: 8px; min-width: 0; font-variant-numeric: tabular-nums; }
.now { gap: 4px; min-width: 0; color: var(--elyx-ink-primary); }
.now b { font-weight: 500; }
.now code {
  font-weight: 400; font-size: var(--elyx-typeSize-caption); line-height: var(--fx-line-caption);
  font-family: var(--fx-mono); overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
}
.row small, .card small {
  display: inline-flex; gap: 8px; font-size: var(--elyx-typeSize-caption); line-height: var(--fx-line-caption);
  color: var(--elyx-ink-secondary);
}
.more {
  display: grid; align-items: center; height: 20px; padding: 0 4px; line-height: var(--fx-line-caption);
  font-weight: 500; font-size: var(--elyx-typeSize-caption);
}
.failed { font-weight: 500; color: var(--elyx-accent-error); }
.step {
  position: relative; display: grid; place-items: center; width: 20px; height: 20px;
  border-radius: var(--elyx-radius-avatar);
}
.step:hover { background: var(--elyx-surface-sheet-hover); }
.step > * { position: relative; }
.step[data-enter] { animation: step-in var(--fx-append) var(--fx-out); }
.tail[data-enter] { animation: slide-in var(--fx-append) var(--fx-out); }
.tail[data-enter="back"] { animation: fade 120ms linear 60ms backwards; }
.step.gone { position: absolute; left: 100%; animation: leave 90ms linear forwards; }
.chevron { display: grid; }
.strip[aria-expanded="true"] .chevron { rotate: 90deg; }

.card {
  display: grid; gap: 2px; max-width: 320px; padding: 6px 12px; border-radius: var(--elyx-radius-card);
  background: var(--fx-popover); box-shadow: 0 0 0 .5px var(--elyx-border-glass-edge), var(--fx-pop-shadow);
  pointer-events: none; font-size: var(--elyx-typeSize-label); line-height: var(--fx-line-label);
}
.card[data-state="open"] { animation: card-in 140ms var(--fx-out); }
.totals { font-size: var(--elyx-typeSize-caption); line-height: var(--fx-line-caption); font-weight: 500; }
.add { color: var(--elyx-accent-diff-add-ink); }
.del { color: var(--elyx-accent-diff-del-ink); }

.events { overflow: hidden; }
.rows { padding-top: 4px; }
.events[data-state="open"] { animation: clip-in var(--fx-shift) var(--fx-out); }
.events[data-state="closed"] {
  position: absolute; top: 100%; left: 0; right: 0; animation: clip-out var(--fx-shift) var(--fx-out) forwards;
}
.events[data-state="open"] > .rows { animation: counter-in var(--fx-shift) var(--fx-out); }
.events[data-state="closed"] > .rows { animation: counter-out var(--fx-shift) var(--fx-out) forwards; }
.event {
  display: grid; grid-template-columns: 20px minmax(0, 1fr); column-gap: 8px; padding: 0 8px 0 4px;
  border-radius: var(--elyx-radius-sm); min-height: var(--elyx-size-subrow-h);
  font-size: var(--elyx-typeSize-label); line-height: var(--fx-line-label); color: var(--elyx-ink-secondary);
}
.rail { position: relative; display: grid; justify-items: center; align-content: start; padding-top: 8px; }
.rail::after {
  content: ""; position: absolute; top: 22px; bottom: -6px; width: 1px; background: var(--elyx-border-strong);
}
.event:last-child .rail::after { display: none; }
.line {
  display: flex; align-items: center; justify-content: space-between; gap: 12px;
  height: var(--elyx-size-subrow-h);
}
.line .now > span { color: var(--elyx-ink-secondary); }
.event[data-state="running"] .now > span { color: var(--elyx-ink-primary); }
.event[data-state="running"] .rail > svg { color: var(--elyx-accent-running); }
.event[data-state="failed"] .rail > svg, .event[data-state="failed"] .line > small {
  color: var(--elyx-accent-error);
}
/* 16 px lines 2 px apart */
.output {
  margin: 0 0 8px; padding: 7px 12px; border-radius: var(--elyx-radius-sm);
  background: var(--elyx-surface-sheet-subtle); font-weight: 400; font-size: var(--elyx-typeSize-caption);
  line-height: 18px; font-family: var(--fx-mono); white-space: pre-wrap; user-select: text;
  -webkit-user-select: text;
}
.output b { font-weight: inherit; color: var(--elyx-ink-primary); }

@keyframes step-in { from { opacity: 0; transform: scale(.8); } }
@keyframes slide-in { from { transform: translateX(-20px); } }
@keyframes leave { to { opacity: 0; } }
@keyframes card-in { from { opacity: 0; transform: translateY(4px); } }
@keyframes clip-in { from { transform: translateY(-100%); } }
@keyframes clip-out { to { transform: translateY(-100%); } }
@keyframes counter-in { from { transform: translateY(100%); opacity: 0; } }
@keyframes counter-out { to { transform: translateY(100%); opacity: 0; } }
@media (prefers-reduced-motion: reduce) {
  .step[data-enter] { animation: fade 120ms linear; }
  .tail[data-enter] { animation: none; }
  .step.gone { display: none; }
  .events[data-state], .events[data-state] > .rows { animation: none; }
  .card[data-state="open"] { animation: fade 120ms linear; }
}
@keyframes fade { from { opacity: 0; } }
```

**`src/Strip.tsx`**

```tsx
import { memo, useEffect, useReducer, useRef, useState } from "react";
import { Glyph } from "./glyph";
import { StepGlyph } from "./StepGlyph";
import { icon, type Step, type Strip } from "./steps";
import s from "./ActivityStack.module.css";

const MAX = 10;

/** What a screen reader says: the state, then what the hover card shows. The glyphs alone say nothing. */
export function spoken({ steps, summary, totals }: Strip) {
  const last = steps.at(-1);
  const now = last?.state === "running" ? `${last.verb} ${last.target ?? ""}`.trim() : summary;
  return `${now}. ${totals}`;
}

const clock = (ms: number) => {
  const s = Math.floor(ms / 1000), m = Math.floor(s / 60);
  const two = (n: number) => String(n % 60).padStart(2, "0");
  return m < 60 ? `${m}:${two(s)}` : `${Math.floor(m / 60)}:${two(m)}:${two(s)}`;
};
/** Counts on from the time Swift sent, so a running step costs no message per second. */
function Clock({ ms }: { ms: number }) {
  const sent = useRef({ ms, at: performance.now() });
  const [, tick] = useReducer((n: number) => n + 1, 0);
  if (sent.current.ms !== ms) sent.current = { ms, at: performance.now() };
  const now = sent.current.ms + performance.now() - sent.current.at;
  useEffect(() => {
    const t = setTimeout(tick, 1000 - (now % 1000));
    return () => clearTimeout(t);
  });
  return <small>{clock(now)}</small>;
}

/** The step that just left, kept while it fades. Only text that turned out to be the answer ever leaves.
 *  `back` outlives the glyph, or the label would come in a second time. */
function useLeaving(steps: Step[]) {
  const [seen, setSeen] = useState(steps);
  const [gone, setGone] = useState<Step>(), [back, setBack] = useState(false);
  if (steps !== seen) {
    const last = seen.at(-1);
    const left = last && !steps.some(x => x.id === last.id) ? last : undefined;
    setSeen(steps);
    setGone(left);
    setBack(!!left);
  }
  useEffect(() => {
    if (!gone) return;
    const t = setTimeout(() => setGone(undefined), 180);
    return () => clearTimeout(t);
  }, [gone]);
  return { gone, back };
}

/** The glyphs and the label. `base` is how many steps history brought along; only later ones animate. */
export function StripBody({ strip, base }: { strip: Strip; base: number }) {
  const { steps } = strip, last = steps.at(-1), { gone, back } = useLeaving(steps);
  const hidden = Math.max(0, steps.length - MAX), failed = steps.filter(x => x.state === "failed").length;
  const active = last?.state === "running" ? last : undefined;
  return (
    <>
      <span className={s.steps}>
        {hidden > 0 && <span className={s.more}>+{hidden}</span>}
        {steps.slice(hidden).map((x, i) => (
          <span
            key={x.id} className={s.step} data-step={x.id} data-state={x.state}
            data-enter={i + hidden >= base || undefined}
          >
            <StepGlyph kind={x.kind} state={x.state} />
          </span>
        ))}
        {gone && (
          <span key={gone.id} className={`${s.step} ${s.gone}`} aria-hidden>
            <StepGlyph kind={gone.kind} state={undefined} />
          </span>
        )}
      </span>
      <span key={steps.length} className={s.tail} data-enter={back ? "back" : steps.length > base || undefined}>
        {failed > 0 && <b className={s.failed}>{failed} failed</b>}
        {active ? (
          <>
            <span className={s.now}><b>{active.verb}</b>{active.target && <code>{active.target}</code>}</span>
            <Clock ms={strip.ms ?? 0} />
          </>
        ) : <span>{strip.summary}</span>}
        <span className={s.chevron}><Glyph name="chevron-right" tone="ink-tertiary" /></span>
      </span>
    </>
  );
}

// elyx: blocks/activity-stack.elyx#activitySummary, #activityStepDetail
/** The step under the pointer, or the totals. */
export function CardBody({ strip, at }: { strip: Strip; at?: string }) {
  const step = strip.steps.find(x => x.id === at);
  if (!step) return <span className={s.totals}>{strip.totals}</span>;
  return (
    <>
      <span className={s.now}><b>{step.verb}</b>{step.target && <code>{step.target}</code>}</span>
      <small>
        {step.add !== undefined && <span className={s.add}>+{step.add}</span>}
        {step.del !== undefined && <span className={s.del}>−{step.del}</span>}
        {step.detail}
      </small>
    </>
  );
}

// elyx: blocks/activity-stack.elyx#activityOutput
/** The newest line is the one worth reading, so it alone is in primary ink. */
function Output({ text }: { text: string }) {
  const cut = text.lastIndexOf("\n") + 1;
  return <pre className={s.output}>{text.slice(0, cut)}<b>{text.slice(cut)}</b></pre>;
}

// elyx: blocks/activity-stack.elyx#activityStackOpen, #activityEvent
/** Its own memo, so a toggle never walks the rows again.
 *  The first screen mounts at once, the rest after the slide. */
export const Events = memo(function Events({ steps, ms = 0, all }: { steps: Step[]; ms?: number; all: boolean }) {
  return (
    <div className={s.rows}>
      {(all ? steps : steps.slice(0, Math.ceil(innerHeight / 28) + 8)).map(x => (
        <div key={x.id} className={s.event} data-state={x.state}>
          <span className={s.rail}><Glyph name={icon[x.kind]} /></span>
          <div>
            <div className={s.line}>
              <span className={s.now}><span>{x.verb}</span>{x.target && <code>{x.target}</code>}</span>
              {x.state === "running" && x === steps.at(-1) ? <Clock ms={ms} /> : <small>{x.detail}</small>}
            </div>
            {x.body && <Output text={x.body} />}
          </div>
        </div>
      ))}
    </div>
  );
});
```

**`src/steps.ts`**

```ts
export const icon = {
  thought: "sparkles", read: "file-text", search: "search", edit: "edit", run: "terminal", web: "port-globe",
  mcp: "plug", subagent: "bot", tasks: "list-checks", text: "message-square-text", compaction: "fold-vertical",
} as const;
export type Step = {
  id: string; kind: keyof typeof icon; verb: string; target?: string; detail?: string;
  add?: number; del?: number; body?: string; state?: "running" | "failed";
};
export type Strip = { id: string; steps: Step[]; summary: string; totals: string; ms?: number };
```

### C.6 步骤图标

图标按 SVG 里图形的顺序拆开，每一份是单独的 `<svg>`。换图标时要一起改 `moves` 和对应的 `:nth-child`。

**`src/StepGlyph.tsx`**

```tsx
import { Children, memo, useEffect, useState, type ReactElement } from "react";
import { Glyph } from "./glyph";
import { glyphs } from "./glyphs";
import { icon, type Step } from "./steps";
import s from "./StepGlyph.module.css";

type Name = keyof typeof glyphs;
/** Which shapes of an icon move while its step runs, by their order in the SVG.
 *  Icons without an entry stay still, only their wash breathes. */
const moves: Partial<Record<Name, number[][]>> = {
  sparkles: [[0], [1, 2], [3]],
  "file-text": [[2], [3], [4]],
  search: [[0, 1]],
  edit: [[0, 1]],
  terminal: [[0]],
  "message-square-text": [[3], [1], [2]],
  "fold-vertical": [[2, 4], [1, 3]],
};
const stroke = {
  fill: "none", stroke: "currentColor", strokeWidth: 1.85, strokeLinecap: "round", strokeLinejoin: "round",
} as const;
const shapes = (name: Name) =>
  Children.toArray((glyphs[name] as ReactElement<{ children: ReactElement[] }>).props.children);
const Part = ({ name, only }: { name: Name; only: (i: number) => boolean }) => (
  <svg viewBox="0 0 24 24" {...stroke}>{shapes(name).filter((_, i) => only(i))}</svg>
);

/** Loops pause while they are off screen. */
const watcher = new IntersectionObserver(seen => {
  for (const e of seen) e.target.toggleAttribute("data-away", !e.isIntersecting);
});
const watch = (e: HTMLElement | null) => {
  if (!e) return;
  watcher.observe(e);
  return () => watcher.unobserve(e);
};

// elyx: blocks/activity-stack.elyx#activityStep, #activityStepActive
/** A still icon in secondary ink. While the step runs, a warm copy moves above it.
 *  It fades out in place when the step ends. */
export const StepGlyph = memo(function StepGlyph({ kind, state }: Pick<Step, "kind" | "state">) {
  const name = icon[kind], parts = moves[name] ?? [], running = state === "running";
  const [live, setLive] = useState(running);
  if (running && !live) setLive(true);
  useEffect(() => {
    if (running) return;
    const t = setTimeout(() => setLive(false), 200);
    return () => clearTimeout(t);
  }, [running]);
  return (
    <>
      <span className={s.still}><Glyph name={name} tone={state === "failed" ? "accent-error" : undefined} /></span>
      {live && (
        <span ref={watch} className={s.live} data-kind={kind} data-parts={parts.length || undefined} aria-hidden>
          <Part name={name} only={i => !parts.flat().includes(i)} />
          {parts.map((p, i) => <Part key={i} name={name} only={n => p.includes(n)} />)}
        </span>
      )}
    </>
  );
});
```

**`src/StepGlyph.module.css`**

```css
/* Every part is its own <svg>, so the motion is opacity and transform on a layer.
   It keeps 60 fps while text is parsed. */
.still { display: grid; transition: opacity 180ms linear; }
.live {
  position: absolute !important; inset: 0; display: grid; place-items: center; border-radius: inherit;
  color: var(--elyx-accent-running); transition: opacity 180ms linear;
}
.live::before {
  content: ""; position: absolute; inset: 0; border-radius: inherit;
  background: var(--elyx-accent-needs-you-soft);
}
.live > svg {
  position: relative; grid-area: 1 / 1; width: var(--elyx-size-icon); height: var(--elyx-size-icon);
}
[data-state="running"] > .still, :not([data-state="running"]) > .live { opacity: 0; }

.live:not([data-parts])::before { animation: breathe 1.5s ease-in-out infinite alternate; }
.live[data-kind="thought"] > :nth-child(2) { animation: twinkle 1.6s ease-in-out infinite alternate; }
.live[data-kind="thought"] > :nth-child(3) { animation: dim .8s ease-in-out infinite alternate; }
.live[data-kind="thought"] > :nth-child(4) { animation: dim .8s ease-in-out -.8s infinite alternate; }
.live[data-kind="read"] > :nth-child(n + 2) { animation: scan 1.35s ease-in-out infinite; }
.live[data-kind="read"] > :nth-child(3), .live[data-kind="text"] > :nth-child(3) { animation-delay: .2s; }
.live[data-kind="read"] > :nth-child(4), .live[data-kind="text"] > :nth-child(4) { animation-delay: .4s; }
.live[data-kind="search"] > :nth-child(2) { animation: orbit 1.6s linear infinite; }
.live[data-kind="edit"] > :nth-child(2) {
  transform-origin: 12% 88%; animation: write .9s ease-in-out infinite alternate;
}
.live[data-kind="run"] > :nth-child(2) { animation: cursor 1.2s ease-in-out infinite; }
.live[data-kind="text"] > :nth-child(n + 2) {
  transform-origin: 29% 50%; animation: line 1.8s cubic-bezier(.33, 1, .68, 1) infinite backwards;
}
.live[data-kind="compaction"] > :nth-child(2) { animation: press .8s ease-in-out infinite alternate; }
.live[data-kind="compaction"] > :nth-child(3) { animation: press .8s ease-in-out infinite alternate; --to: -1; }

@keyframes breathe { to { opacity: .35; } }
@keyframes twinkle { from { transform: rotate(-9deg) scale(.88); } to { transform: rotate(9deg) scale(1); } }
@keyframes dim { to { opacity: .2; } }
@keyframes scan { 0%, 60%, 100% { opacity: .3; } 25% { opacity: 1; } }
@keyframes orbit {
  from { transform: rotate(0deg) translateX(1px) rotate(0deg); }
  to { transform: rotate(360deg) translateX(1px) rotate(-360deg); }
}
@keyframes write {
  from { transform: translate(-.5px, .5px) rotate(-5deg); }
  to { transform: translate(.75px, -.25px) rotate(4deg); }
}
@keyframes cursor { 0%, 45%, 100% { opacity: 1; } 70%, 80% { opacity: .1; } }
@keyframes line {
  from { transform: scaleX(0); opacity: 0; }
  35%, 75% { transform: none; opacity: 1; }
  to { transform: none; opacity: 0; }
}
@keyframes press {
  from { transform: translateY(calc(-.5px * var(--to, 1))); }
  to { transform: translateY(calc(1.25px * var(--to, 1))); }
}

/* Off screen, or the window is hidden (Swift sets data-motion="off").
   The `animation` shorthands above would win without !important. */
.live[data-away]::before, .live[data-away] > svg, :global([data-motion="off"]) .live::before,
:global([data-motion="off"]) .live > svg {
  animation-play-state: paused !important;
}
@media (prefers-reduced-motion: reduce) {
  .still, .live { transition: none; }
  .live::before, .live > svg { animation: none; }
}
```

**`src/glyph.tsx`**

```tsx
import { memo } from "react";
import { glyphs } from "./glyphs";

export const Glyph = memo(({ name, tone }: { name: keyof typeof glyphs; tone?: string }) => (
  <svg
    className="g" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.85"
    strokeLinecap="round" strokeLinejoin="round" aria-hidden
    style={tone ? { color: `var(--elyx-${tone})` } : undefined}
  >
    {glyphs[name]}
  </svg>
));
```

### C.7 Markdown 和公式

原始 HTML 由 `literal` 变成文字，`skipHtml` 不能打开。只有最后一块重新解析。

**`src/Markdown.tsx`**

```tsx
import { marked } from "marked";
import { memo, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import ReactMarkdown, { type Components, type Options } from "react-markdown";
import remarkCjk from "remark-cjk-friendly";
import remarkGfm from "remark-gfm";
import remarkMath from "remark-math";
import remend from "remend";
import { post } from "./bridge";
import { CodeBlock } from "./CodeBlock";
import { FLUSH_MS, INK_MS, InkLedger } from "./ink";
import { Formula, math } from "./math";
import s from "./Markdown.module.css";

type Node = {
  type: string; value?: string; tagName?: string;
  properties?: Record<string, unknown>; data?: unknown; children?: Node[];
};
const text = (n: Node): string => n.value ?? (n.children ?? []).map(text).join("");
const element = (tagName: string, properties: Node["properties"], children: Node[]): Node =>
  ({ type: "element", tagName, properties, children });
const words = (value: string): Node => ({ type: "text", value });

/** `> [!NOTE]` becomes a callout, as on GitHub. */
const callouts = () => (tree: Node) => {
  for (const quote of tree.children ?? []) {
    const first = quote.type === "blockquote" ? quote.children?.[0]?.children?.[0] : undefined;
    const kind = first?.value?.match(/^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/i);
    if (!first || !kind) continue;
    first.value = first.value!.slice(kind[0].length);
    const title = kind[1]![0]!.toUpperCase() + kind[1]!.slice(1).toLowerCase();
    quote.data = { hName: "aside", hProperties: { title } };
  }
};
const plugins = [
  remarkGfm, remarkCjk, [remarkMath, { singleDollarTextMath: false }], callouts,
] as Options["remarkPlugins"];

/** Raw HTML shows as text, so `Array<String>` stays whole and nothing runs. Only `<br>` keeps its meaning. */
const literal = () => (tree: Node) => {
  const walk = (n: Node) => {
    n.children = n.children?.map(c => {
      if (c.type !== "raw") { walk(c); return c; }
      if (/^<br\s*\/?>$/i.test(c.value!)) return element("br", {}, []);
      return n === tree ? element("p", {}, [words(c.value!)]) : words(c.value!);
    });
  };
  walk(tree);
};

const isBlock = (n: Node) =>
  n.type === "element" && /^(p|h[1-6]|[uo]l|li|blockquote|aside|pre|table|hr)$/.test(n.tagName!);

/** Wraps the newest characters of the last block in spans and puts the bead behind them. Code is left alone. */
const ink = (ledger: InkLedger) => () => (tree: Node) => {
  const chunks = ledger.update(text(tree));
  let at = 0;
  const cut = (value: string): Node[] => {
    const start = at, end = (at += value.length), out: Node[] = [];
    let p = start;
    for (const c of chunks) {
      const a = Math.max(c.from, p), b = Math.min(c.to, end);
      if (a >= b) continue;
      if (a > p) out.push(words(value.slice(p - start, a - start)));
      out.push(element("span", { "data-ink": c.born }, [words(value.slice(a - start, b - start))]));
      p = b;
    }
    if (p < end) out.push(words(value.slice(p - start)));
    return out;
  };
  const walk = (n: Node) => {
    if (n.tagName === "pre") { at += text(n).length; return; }
    n.children = n.children?.flatMap(c => {
      if (c.type === "text") return cut(c.value!);
      walk(c);
      return [c];
    });
  };
  walk(tree);
  // The bead ends the last line and arrives with it, so it never runs ahead of text that is still clear.
  let end: Node = tree;
  for (let next: Node | undefined = tree; next; next = next.children?.findLast(isBlock)) end = next;
  if (end === tree || /^(pre|table|hr)$/.test(end.tagName!)) return;
  end.children!.push(element("span", { "data-bead": ledger.latest }, []));
};

/** The delay is negative for text that was mounted again, so a new parse never restarts a fade. */
function Ink({ born, children }: { born: number; children?: ReactNode }) {
  const [delay] = useState(() => born - performance.now());
  if (delay <= -INK_MS) return children;
  return <span className={s.ink} style={{ animationDelay: `${delay}ms` }}>{children}</span>;
}
function Bead({ born }: { born: number }) {
  const [delay] = useState(() => born - performance.now());
  return <span className={s.bead} style={{ animationDelay: `${delay}ms` }} aria-hidden />;
}

/** The last flush finishes its fade before the block turns into plain text. */
function useLinger(on: boolean, ms: number) {
  const [late, setLate] = useState(on);
  if (on && !late) setLate(true);
  useEffect(() => {
    if (on) return;
    const t = setTimeout(() => setLate(false), ms);
    return () => clearTimeout(t);
  }, [on, ms]);
  return on || late;
}

const Link = ({ url, children }: { url: string; children?: ReactNode }) => (
  <a href={url} onClick={e => { e.preventDefault(); if (url) post({ action: "openLink", url }); }}>{children}</a>
);
const components: Components = {
  a: ({ href, children }) => <Link url={href ?? ""}>{children}</Link>,
  img: ({ src, alt }) => <Link url={String(src)}>{alt || String(src)}</Link>, // a remote image is never fetched
  aside: ({ title, children }) => <aside className={s.callout}><b>{title}</b><div>{children}</div></aside>,
  table: ({ children }) => <div className={s.table}><table>{children}</table></div>,
  code: ({ node, className, children }) =>
    className?.includes("math-inline") ? <Formula tex={text(node as Node)} /> : <code>{children}</code>,
  pre: ({ node }) => {
    const code = node?.children[0] as Node | undefined, names = (code?.properties?.className ?? []) as string[];
    if (names.includes("math-display")) return <Formula tex={text(code!)} display />;
    return <CodeBlock lang={names[0]?.slice("language-".length)} code={code ? text(code).replace(/\n$/, "") : ""} />;
  },
  span: ({ node, children }) => {
    const { "data-ink": born, "data-bead": bead } = (node?.properties ?? {}) as Record<string, unknown>;
    if (typeof bead === "number") return <Bead key={bead} born={bead} />;
    return typeof born === "number" ? <Ink key={born} born={born}>{children}</Ink> : <span>{children}</span>;
  },
};

const Block = memo(({ source, tail, ledger }: { source: string; tail: boolean; ledger: InkLedger }) => {
  const rehype = useMemo(() => (tail ? [literal, ink(ledger)] : [literal]), [tail, ledger]);
  return (
    <ReactMarkdown remarkPlugins={plugins} rehypePlugins={rehype} components={components}>
      {tail ? remend(source, { htmlTags: false }) : source}
    </ReactMarkdown>
  );
});

/** Lines inside `$$` can look like a list, so an open formula takes the next block along. */
const split = (source: string) => {
  const out: string[] = [];
  for (const t of marked.lexer(source, { gfm: true })) {
    const open = t.type !== "code" && out.at(-1)?.match(/^\$\$$/gm)?.length === 1;
    if (open) out[out.length - 1] += t.raw;
    else if (t.raw.trim()) out.push(t.raw);
  }
  return out;
};

/** Text marked inside the block being written stays put until it is released.
 *  Otherwise a new parse would drop the selection. */
function useHeld(latest: string, streaming: boolean, box: { current: HTMLElement | null }) {
  const now = useRef(latest), [held, hold] = useState<string>();
  now.current = latest;
  useEffect(() => {
    if (!streaming && held === undefined) return;
    const check = () => {
      const m = getSelection(), end = box.current?.lastElementChild;
      const inside = m && !m.isCollapsed && end && (end.contains(m.anchorNode) || end.contains(m.focusNode));
      hold(h => (inside ? h ?? now.current : undefined));
    };
    document.addEventListener("selectionchange", check);
    return () => document.removeEventListener("selectionchange", check);
  }, [streaming, held, box]);
  return held ?? latest;
}

// elyx: blocks/message-cards.elyx#markdownReply, #streamingTextLiquidInk
/** Finished blocks keep their React element. Only the last block is parsed again. */
type Props = { source: string; streaming?: boolean };
export const Markdown = memo(function Markdown({ source, streaming = false }: Props) {
  const box = useRef<HTMLDivElement>(null), shown = useHeld(source, streaming, box);
  const blocks = useMemo(() => split(math(shown)), [shown]);
  const ledgers = useRef<InkLedger[]>([]), inking = useLinger(streaming, INK_MS + FLUSH_MS);
  return (
    <div className={s.md} data-row data-live={streaming || undefined} ref={box}>
      {blocks.map((b, i) => (
        <Block
          key={i} source={b} tail={inking && i === blocks.length - 1}
          ledger={(ledgers.current[i] ??= new InkLedger())}
        />
      ))}
    </div>
  );
});
```

**`src/Markdown.module.css`**

```css
.md { display: grid; gap: 12px; min-width: 0; overflow-wrap: anywhere; }
.md > * { margin: 0; min-width: 0; }
.md > ul, .md > ol {
  padding-left: 20px; display: grid; gap: 4px; font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label);
}
.md > :global(.contains-task-list) { padding-left: 0; list-style: none; }
.md > h1, .md > h2, .md > h3 {
  font-size: var(--elyx-typeSize-heading); line-height: var(--fx-line-heading); font-weight: 500;
}
.md strong { font-weight: 600; }
.md a { color: var(--elyx-accent-link, var(--elyx-ink-primary)); text-underline-offset: 2px; }
.md blockquote {
  padding: 4px 12px; box-shadow: inset 2px 0 var(--elyx-accent-primary-border);
  color: var(--elyx-ink-secondary);
}
.md blockquote p { margin: 0; }
.md :not(pre) > code {
  padding: 1px 4px; border-radius: 4px; box-shadow: inset 0 0 0 99px var(--elyx-surface-sheet-code);
  font-weight: 400; font-size: 12px; font-family: var(--fx-mono);
}
.table {
  overflow-x: auto; outline: .5px solid var(--elyx-border-strong); outline-offset: -.5px;
  border-radius: var(--elyx-radius-sm);
}
.table table {
  width: 100%; border-collapse: collapse; font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label);
}
.table th, .table td { height: 32px; padding: 0 12px; text-align: left; }
.table thead tr { background: var(--elyx-surface-sheet-hover); }
.table th { font-weight: 500; }
.table tbody tr { box-shadow: inset 0 .5px var(--elyx-border-strong); }
.callout {
  display: flex; gap: 8px; padding: 12px; border-radius: 8px; background: var(--elyx-surface-sheet-subtle);
  font-size: var(--elyx-typeSize-label); line-height: var(--fx-line-label); color: var(--elyx-ink-secondary);
}
.callout b { font-weight: 500; color: var(--elyx-ink-primary); }
.callout > div { display: grid; gap: 4px; min-width: 0; }
.callout p { margin: 0; }
.formula {
  font-size: var(--elyx-typeSize-label); line-height: var(--fx-line-label); font-family: var(--fx-mono);
}
.formula[data-display] { display: grid; place-items: center; min-height: 32px; overflow-x: auto; }
.formula math { font-size: 1.25em; }
.ink { animation: ink 180ms cubic-bezier(.33, 1, .68, 1) backwards; }
@keyframes ink { from { opacity: 0; } }
@media (prefers-reduced-motion: reduce) { .ink { animation: none; } }
/* Takes no width, so it never wraps a line */
.bead {
  display: inline-block; width: 2px; height: 12px; margin: 0 -5px 0 3px; border-radius: 1px;
  background: var(--elyx-ink-secondary); opacity: .52; vertical-align: -2px; transition: opacity 180ms linear;
  animation: ink 180ms cubic-bezier(.33, 1, .68, 1) backwards;
}
.md:not([data-live]) .bead { opacity: 0; }
@media (prefers-reduced-motion: reduce) { .bead { display: none; } }
```

**`src/math.tsx`**

```tsx
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { script } from "./script";
import s from "./Markdown.module.css";

/** `$…$`, `\(…\)` and `\[…\]` turn into `$$…$$`, so remark-math never has to guess.
 *  Code and finished `$$…$$` stay. No space just inside the marks and no letter, digit or `$`
 *  just outside, so prices and shell variables stay text. */
const marks = new RegExp(
  [
    /(?<fence>^ {0,3}(?<f>`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^ {0,3}\k<f>[`~]*[ \t]*$|$(?![\s\S])))/, // finished or not
    /(?<code>(?<!`)(?<c>`+)(?!`)[\s\S]{0,2000}?[^`]\k<c>(?!`))/,
    /(?<done>\$\$[^$]{1,2000}\$\$)/,
    /\\\[(?<block>[\s\S]{1,2000}?)\\\]/,
    /\\\((?<paren>\S|\S[^\n]{0,500}?\S)\\\)/,
    /(?<![\w$])\$(?<dollar>[^\s$]|[^\s$][^$\n]{0,500}?\S)\$(?![\w$])/,
    /\\[\s\S]/,
    /(?<stray>\$\$)/,
  ].map(r => r.source).join("|"),
  "gm",
);
export function math(source: string) {
  if (!/\$|\\[([]/.test(source)) return source;
  return source.replace(marks, (all, ...rest) => {
    const { block, paren, dollar, stray } = rest.at(-1) as Record<string, string | undefined>;
    const inline = paren ?? dollar;
    if (block) return `\n$$\n${block.trim()}\n$$\n`;
    if (inline) return `$$${inline}$$`;
    return stray ? "\\$\\$" : all;
  });
}

declare global { interface Window { katex?: { render(tex: string, at: HTMLElement, options: object): void } } }
const options = { output: "mathml", trust: false, throwOnError: false, maxExpand: 500, maxSize: 12 };

/** MathML needs no fonts and no stylesheet. The source stays readable until the script is in. */
export function Formula({ tex, display = false }: { tex: string; display?: boolean }) {
  const at = useRef<HTMLSpanElement>(null), [ready, setReady] = useState(!!window.katex);
  useEffect(() => {
    if (!ready) void script("../Render/katex.min.js").then(() => setReady(!!window.katex));
  }, [ready]);
  useLayoutEffect(() => {
    if (ready) window.katex!.render(tex, at.current!, { ...options, displayMode: display });
  }, [ready, tex, display]);
  const state = ready ? "math" : "tex"; // another key, so KaTeX never writes into a node React owns
  return (
    <span key={state} ref={at} className={s.formula} data-display={display || undefined}>
      {ready ? null : tex}
    </span>
  );
}
```

### C.8 代码高亮

`code/index.ts` 单独打包。第 5 步把编辑器并进来时，编辑器用同一张 `roles` 表。

**`src/CodeBlock.tsx`**

```tsx
import { memo, useEffect, useState } from "react";
import { post } from "./bridge";
import { Glyph } from "./glyph";
import { script } from "./script";
import s from "./CodeBlock.module.css";

type Part = [text: string, role: string];
declare global { interface Window { ForcasCode?: { highlight(code: string, lang?: string): Part[] } } }

// elyx: blocks/message-cards.elyx#markdownReply
export const CodeBlock = memo(function CodeBlock({ code, lang }: { code: string; lang?: string }) {
  const [ready, setReady] = useState(!!window.ForcasCode);
  useEffect(() => {
    if (!ready) void script("./code.js").then(() => setReady(!!window.ForcasCode));
  }, [ready]);
  const parts = ready && code.length < 100_000 ? window.ForcasCode!.highlight(code, lang) : undefined;
  return (
    <figure className={s.box}>
      <figcaption className="chrome">
        <span>{lang ?? "text"}</span>
        <button
          type="button" title="Copy" aria-label="Copy code" onClick={() => post({ action: "copy", text: code })}
        >
          <Glyph name="copy" />
        </button>
      </figcaption>
      <pre><code>
        {parts?.map(([text, role], i) => (
          role ? <span key={i} data-syntax={role} style={{ color: `var(--elyx-syntax-${role})` }}>{text}</span> : text
        )) ?? code}
      </code></pre>
    </figure>
  );
});
```

**`src/CodeBlock.module.css`**

```css
.box {
  margin: 0; border-radius: var(--elyx-radius-sm); background: var(--elyx-syntax-block);
  color: var(--elyx-syntax-ink); overflow: hidden;
}
.box figcaption {
  display: flex; justify-content: space-between; align-items: center; gap: 8px; height: 28px; padding: 0 12px;
  box-shadow: inset 0 -.5px var(--elyx-border-strong); font-weight: 400; font-size: var(--elyx-typeSize-micro);
  line-height: var(--fx-line-micro); font-family: var(--fx-mono); color: var(--elyx-ink-secondary);
}
.box button {
  display: grid; place-items: center; width: 24px; height: 24px; margin-right: -6px; border-radius: 999px;
}
.box button:hover { background: var(--elyx-surface-sheet-hover); }
/* 16 px lines 4 px apart, so the padding gives 2 px back */
.box pre {
  margin: 0; padding: 10px 12px; overflow-x: auto; font-weight: 400; font-size: var(--elyx-typeSize-caption);
  line-height: 20px; font-family: var(--fx-mono); tab-size: 4;
}
```

**`src/script.ts`**

```ts
const loading = new Map<string, Promise<void>>();

/** A plain <script> on purpose: modules, import() and fetch() are blocked on file:// pages in WebKit.
 *  A failed load can be tried again. */
export function script(src: string) {
  const known = loading.get(src);
  if (known) return known;
  const load = new Promise<void>(done => {
    const e = document.createElement("script");
    e.src = src;
    e.onload = () => done();
    e.onerror = () => { loading.delete(src); done(); };
    document.head.append(e);
  });
  loading.set(src, load);
  return load;
}
```

**`code/index.ts`**

```ts
import { javascriptLanguage, tsxLanguage, typescriptLanguage } from "@codemirror/lang-javascript";
import { StreamLanguage, type Language } from "@codemirror/language";
import { json } from "@codemirror/legacy-modes/mode/javascript";
import { python } from "@codemirror/legacy-modes/mode/python";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { highlightCode, tagHighlighter, tags as t } from "@lezer/highlight";

/** One table for chat and editor: Lezer tag -> the name after `syntax.` in tokens/colors.elyx. */
export const roles = tagHighlighter([
  { tag: [t.comment, t.meta, t.quote], class: "comment" },
  { tag: [t.keyword, t.macroName, t.deleted], class: "keyword" },
  { tag: [t.string, t.regexp, t.special(t.string)], class: "string" },
  { tag: [t.number, t.bool, t.null, t.atom, t.escape], class: "number" },
  {
    tag: [t.function(t.variableName), t.function(t.propertyName), t.function(t.definition(t.variableName))],
    class: "function",
  },
  { tag: [t.typeName, t.className, t.namespace], class: "type-name" },
  { tag: t.definition(t.variableName), class: "definition" },
  { tag: [t.propertyName, t.attributeName], class: "property" },
  { tag: t.tagName, class: "tag" },
  { tag: t.inserted, class: "added" },
]);

/** The Swift mode knows no types and no calls. A capitalized name is a type, a name before "(" is a call. */
const swiftMode: typeof swift = {
  ...swift,
  token(stream, state) {
    const kind = swift.token(stream, state);
    if (kind !== "variable" && kind !== "def") return kind;
    if (/^[A-Z]/.test(stream.current())) return "typeName";
    return stream.peek() === "(" ? "variableName.function" : kind;
  },
};
const shellLanguage = StreamLanguage.define(shell), pythonLanguage = StreamLanguage.define(python);
const languages: Record<string, Language> = {
  swift: StreamLanguage.define(swiftMode), json: StreamLanguage.define(json),
  python: pythonLanguage, py: pythonLanguage,
  sh: shellLanguage, bash: shellLanguage, zsh: shellLanguage,
  js: javascriptLanguage, ts: typescriptLanguage, tsx: tsxLanguage, jsx: tsxLanguage,
};

function highlight(code: string, lang = "") {
  const language = languages[lang.toLowerCase()], out: [text: string, role: string][] = [];
  if (!language) return [[code, ""]];
  highlightCode(
    code, language.parser.parse(code), roles,
    (text, role) => out.push([text, role]), () => out.push(["\n", ""]),
  );
  return out;
}
Object.assign(window, { ForcasCode: { highlight } });
```

### C.9 打包

`npm run build` 写出 `dist/chat.js`、`chat.css` 和 `code.js`。`index.html` 由 `Scripts/build-canvas.sh` 一起复制到产物目录。

**`package.json`**

```json
{
  "name": "forcas-canvas",
  "private": true,
  "type": "module",
  "scripts": {
    "tokens": "node scripts/tokens.mjs ../../design/elyx src ../../Sources/ForcasChatUI/Theme bot,check,chevron-right,copy,edit,external-open,file-text,fold-vertical,list-checks,message-square-text,plug,port-globe,search,sparkles,terminal chat-bubble,chevron-down,diff-file,flag,grip-vertical,history,paperclip,send-up,server,shield,x-close",
    "types": "tsc -p tsconfig.json",
    "build": "vite build && PART=code vite build",
    "contract": "node test/contract.mjs"
  },
  "dependencies": {
    "@codemirror/lang-javascript": "6.2.5",
    "@codemirror/language": "6.13.1",
    "@codemirror/legacy-modes": "6.5.5",
    "@lezer/highlight": "1.2.5",
    "@radix-ui/react-collapsible": "1.2.6",
    "@radix-ui/react-hover-card": "1.3.1",
    "marked": "18.4.4",
    "react": "19.3.1",
    "react-dom": "19.3.1",
    "react-markdown": "10.1.0",
    "remark-cjk-friendly": "2.3.5",
    "remark-gfm": "4.0.1",
    "remark-math": "6.0.0",
    "remend": "1.5.2"
  },
  "devDependencies": {
    "@elyx-design/vite-plugin-tokens": "1.0.2",
    "@types/react": "19.3.4",
    "@types/react-dom": "19.3.0",
    "@vitejs/plugin-react": "6.4.0",
    "playwright-core": "1.66.1",
    "typescript": "7.1.2",
    "vite": "8.4.5"
  }
}
```

**`tsconfig.json`**

```json
{
  "compilerOptions": {
    "target": "ES2022", "lib": ["ES2023", "DOM", "DOM.Iterable"], "module": "ESNext",
    "moduleResolution": "bundler", "jsx": "react-jsx", "strict": true, "noUncheckedIndexedAccess": true,
    "skipLibCheck": true, "noEmit": true, "types": ["vite/client"]
  },
  "include": ["src", "code"]
}
```

**`vite.config.ts`**

```ts
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

// vite build && PART=code vite build
const code = process.env.PART === "code";
export default defineConfig({
  plugins: [react()],
  define: { "process.env.NODE_ENV": '"production"' }, // library mode leaves it in, and it throws in a page
  build: {
    outDir: process.env.OUT ?? "dist",
    emptyOutDir: !code,
    copyPublicDir: false,
    target: "safari17",
    cssCodeSplit: false,
    lib: {
      entry: code ? "code/index.ts" : "src/main.tsx",
      formats: ["iife"],
      name: code ? "ForcasCodeBundle" : "ForcasChat",
      fileName: () => (code ? "code.js" : "chat.js"),
      cssFileName: "chat",
    },
  },
});
```

### C.10 从设计稿生成

要先装好 `elyx` 命令。用到新图标时，把名字加进 `package.json` 里 `tokens` 的参数。倒数第二个是网页和原生都用的，最后一个是只有原生用的。

**`scripts/tokens.mjs`**

```js
// design/elyx -> src/tokens.css, src/glyphs.tsx, DesignTokens.swift and DesignGlyphs.swift.
// One source, so web and native cannot drift.
// node scripts/tokens.mjs <design/elyx> <src folder> <Swift folder> <icon,icon,…> <icons only Swift needs>
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ElyxTokenStylesheetGenerator } from "@elyx-design/vite-plugin-tokens";

const [design, out, swift, icons, native] = process.argv.slice(2);
const note = "Generated by Scripts/Canvas/scripts/tokens.mjs from design/elyx. Do not edit.";

// CSS. The Elyx generator leaves out units, and gives line heights as factors.
const temp = mkdtempSync(join(tmpdir(), "tokens-")), css = {};
const generator = new ElyxTokenStylesheetGenerator({
  prefix: "elyx", appearanceSelector: a => `[data-theme='${a}']`,
});
for (const file of ["colors", "lengths", "numbers"]) {
  await generator.generate(`${design}/tokens/${file}.elyx`, join(temp, file));
  css[file] = readFileSync(join(temp, file), "utf8");
}
rmSync(temp, { recursive: true });
const plain = /^(\s*--elyx-[\w-]+): (-?[\d.]+);$/gm;
const number = Object.fromEntries([...css.numbers.matchAll(plain)].map(m => [m[1].trim().slice(7), +m[2]]));
// type size -> line height
const roles = { caption: "caption", label: "label", micro: "micro", body: "relaxed", heading: "tight" };
const sizes = Object.keys(number).filter(key => key.startsWith("typeSize-"));
const type = [
  ...sizes.map(key => `--elyx-${key}: ${number[key]}px;`),
  ...Object.entries(roles).map(([size, role]) => {
    return `--fx-line-${size}: ${Math.round(number["typeSize-" + size] * number["lineHeight-" + role])}px;`;
  }),
];
const lengths = css.lengths.replace(plain, "$1: $2px;");
const root = `:root {\n  ${type.join("\n  ")}\n}`;
writeFileSync(join(out, "tokens.css"), `/* ${note} */\n${css.colors}\n${lengths}\n${root}\n`);

// Icons. The page gets inline shapes in `currentColor`, Swift the same shapes one by one.
const attributes = svg => svg.replace(/([a-z])-([a-z])(?=[a-z]*=)/g, (_, a, b) => a + b.toUpperCase());
const frame = ["fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin"];
const style = 'fill="none" stroke="#000000" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round"';
const shapes = name => {
  const svg = readFileSync(`${design}/resources/assets/${name}.svg`, "utf8").replace(/\s+/g, " ");
  const start = svg.indexOf("<svg"), end = svg.indexOf(">", start), root = svg.slice(start, end);
  const own = frame.map(key => root.match(new RegExp(` ${key}="[^"]*"`))?.[0].trim()).join(" ");
  if (own !== style || !root.includes('viewBox="0 0 24 24"')) throw Error(`${name}.svg has another frame`);
  return svg.slice(end + 1, svg.lastIndexOf("</svg>")).trim();
};
const web = icons.split(",").sort(), all = [...web, ...native.split(",")].sort();
const tsx = web.map(name => `  ${JSON.stringify(name)}: <>${attributes(shapes(name))}</>,`);
writeFileSync(join(out, "glyphs.tsx"), `// ${note}\nexport const glyphs = {\n${tsx.join("\n")}\n};\n`);
const inked = style.replace("#000000", "black"); // `"#` would end the raw string
const cases = all.map(name => {
  return `    "${name}": [\n${shapes(name).match(/<[^>]+>/g).map(s => `      #"${s}"#,\n`).join("")}    ],`;
});
writeFileSync(join(swift, "DesignGlyphs.swift"), `// ${note}
// swift-format-ignore-file

/// The design's icons, one string per shape. Draw some or all of them inside \`frame\`.
enum DesignGlyph {
  static func frame(_ shapes: [String]) -> String {
    #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" ${inked}>"#
      + shapes.joined() + "</svg>"
  }

  static let shapes: [String: [String]] = [
${cases.join("\n")}
  ]
}
`);

// Swift. `ink(light, dark, alpha, darkAlpha)` is the helper that Glass.swift already has.
const list = execFileSync("elyx", ["tokens", `${design}/tokens/colors.elyx`], {
  encoding: "utf8", maxBuffer: 1e8,
});
const colors = { light: new Map(), dark: new Map() }, name = t => `${t.rootScope[0]}.${t.name}`;
for (const t of JSON.parse(list).tokens) {
  if (t.type === "color") colors[t.context?.appearance ?? "light"].set(name(t), t);
}
const hex = v => Math.round(v).toString(16).padStart(2, "0").toUpperCase();
const resolve = (key, mode) => {
  const t = colors[mode].get(key) ?? colors.light.get(key); // no dark value means the light one
  if (t.alias) return resolve(name(t.alias), mode);
  const [r, g, b, alpha] = t.value.match(/[\d.]+/g).map(Number);
  return { hex: "0x" + [r, g, b].map(hex).join(""), alpha };
};
const camel = key => key.replace(/[.-](\w)/g, (_, c) => c.toUpperCase());
const members = [...colors.light.keys()].sort().map(key => {
  const light = resolve(key, "light"), dark = resolve(key, "dark"), alphas = [light.alpha, dark.alpha];
  if (light.alpha === dark.alpha) alphas.pop();
  if (alphas.join() === "1") alphas.pop();
  const args = [light.hex, dark.hex, ...alphas].join(", ");
  return `  /// \`${key}\`\n  public var ${camel(key)}: Color { ink(${args}) }`;
});
writeFileSync(join(swift, "DesignTokens.swift"),
  `// ${note}\nimport SwiftUI\n\nextension Glass {\n${members.join("\n")}\n}\n`);
console.log(`${members.length} colors, ${web.length} icons for the page, ${all.length} for Swift`);
```

### C.11 合同测试的核心

登记表和启动代码写在同目录的 `contract.mjs`，步骤是：

1. 用 Playwright 的 WebKit 打开 `index.html`，调用 `window.forcas.apply` 放进一份样例记录。
2. 对登记表里的每个组件运行一次 `elyx tree <文件> --ref <组件> --depth full`，浅色和深色各一次。
3. 在页面里运行 `read`，再逐行 `compare`。有不相等的就列出来，以非零状态退出。

**`test/contract-core.mjs`**

```js
const num = v => (v !== null && typeof v === "object" ? v.value : v);
const rgba = s => s.match(/[\d.]+/g).map(Number).concat(1).slice(0, 4);
const isIcon = n => !!n.asset || ["glyph", "chevron", "open", "mark"].includes(n.name);
const weights = { Regular: 400, Medium: 500, Semibold: 600 };

/** What the design sets on a layer of `elyx tree --depth full`.
 *  `tall`, `pitch` and `skip` come from the pair's notes. */
export function wanted(n, { tall, pitch = 0, skip = [] } = {}) {
  const out = {}, box = n.layout ?? {}, font = n.text?.font, height = n.resolvedSize.height;
  const { borders, cornerRadius, fills } = n.style;
  const fill = fills.findLast(f => f.visible && f.color), line = borders.find(b => b.visible);
  const kids = n.children.filter(c => !c.hidden && !c.ignoreStack), gap = box.gap ?? box.columnGap;
  if (fill) out[font || isIcon(n) ? "ink" : "fill"] = rgba(fill.color.value);
  if (font) {
    out.size = num(font.size);
    out.weight = weights[font.style];
    out.line = Math.round(num(font.size) * num(font.lineHeight)) + pitch;
  }
  if (cornerRadius) out.radius = Math.min(num(cornerRadius), height / 2);
  if (line) {
    out.strokeWidth = num(line.width);
    out.strokeColor = rgba(line.color.value);
  }
  if (tall || (!font && Number.isFinite(num(n.size.height)))) out.height = height;
  if (box.padding?.left || box.padding?.right) {
    out.left = num(box.padding.left);
    out.right = num(box.padding.right);
  }
  if (kids.length > 1 && gap) out.gap = gap;
  for (const key of skip) delete out[key];
  return out;
}

/** The same facts from the page. Runs in the browser.
 *  A CSS border counts as padding, because it pushes the content in. */
export const read = selectors => selectors.map(selector => {
  const e = document.querySelector(selector);
  if (!e) return null;
  const c = getComputedStyle(e), px = k => parseFloat(c[k]) || 0, height = e.getBoundingClientRect().height;
  const ring = /((?:rgba?|color)\([^)]*\)) (-?[\d.]+)px (-?[\d.]+)px 0px (-?[\d.]+)px inset/;
  const inset = c.boxShadow.match(ring);
  const side = ["Top", "Left", "Bottom", "Right"].find(k => px(`border${k}Width`));
  let strokeWidth = 0, strokeColor = "rgb(0 0 0 / 0)";
  if (inset) [strokeWidth, strokeColor] = [Math.max(...inset.slice(2).map(v => Math.abs(v))), inset[1]];
  else if (c.outlineStyle !== "none") [strokeWidth, strokeColor] = [px("outlineWidth"), c.outlineColor];
  else if (side) [strokeWidth, strokeColor] = [px(`border${side}Width`), c[`border${side}Color`]];
  return {
    fill: c.backgroundColor, ink: c.color, size: px("fontSize"), weight: +c.fontWeight, line: px("lineHeight"),
    radius: Math.min(px("borderTopLeftRadius"), height / 2), strokeWidth, strokeColor, height,
    left: px("borderLeftWidth") + px("paddingLeft"), right: px("borderRightWidth") + px("paddingRight"),
    gap: c.columnGap === "normal" ? px("rowGap") : px("columnGap"),
  };
});

/** Lengths must match to 0.05 px. Colors may differ by one step, since WebKit keeps alpha in 8 bits. */
export function compare(node, seen, notes) {
  return Object.entries(wanted(node, notes)).map(([key, want]) => {
    const got = typeof want === "number" ? seen[key] : rgba(seen[key]);
    const near = (v, i) => Math.abs(v - got[i]) <= (i < 3 ? 1 : 0.006);
    const equal = typeof want === "number" ? Math.abs(got - want) < 0.05 : want.every(near);
    return { key, want: String(want), got: String(got), equal };
  });
}
```

### C.12 气泡和决策卡

这两个组件能用，但只是起点。气泡有用户消息、Worker 汇报和预览入口，决策卡只有单题单选的 Task Item，字段也比 1.4 少。按 5.6 到 5.9 补全，字段以 1.4 为准。

决策卡里有三处不要丢：数字键不在输入框里生效，拼音组字时不响应按键，回答后焦点落在收起的那一行。

**`src/Bubbles.tsx`**

```tsx
import { memo } from "react";
import { Glyph } from "./glyph";
import { post } from "./bridge";
import s from "./Bubbles.module.css";

export type Report = {
  dispatchId: string; from: string; meta: string; title: string; text: string; outcome: string;
};
export type Visual = { file: string; title: string; format: string };

// elyx: blocks/message-cards.elyx#userMessageRow
export const UserBubble = memo(({ text }: { text: string }) => <div data-row className={s.user}>{text}</div>);

// elyx: blocks/message-cards.elyx#workerCallbackRow
export const WorkerReport = memo(({ r }: { r: Report }) => (
  <div data-row className={s.worker}>
    <div className={s.report}>
      <header>
        <b>{r.from}</b><small>{r.meta}</small><em>{r.outcome}</em>
        <button
          type="button" className="chrome" aria-label="Open Worker" title="Open Worker"
          onClick={() => post({ action: "openWorker", dispatchId: r.dispatchId })}
        >
          <Glyph name="chevron-right" />
        </button>
      </header>
      <div><b>{r.title}</b><p>{r.text}</p></div>
    </div>
    <span className={`${s.avatar} chrome`}><Glyph name="bot" tone="ink-agent-icon" /></span>
  </div>
));

// elyx: blocks/message-cards.elyx#inlineVisualTrigger
export const PreviewTrigger = memo(({ p }: { p: Visual }) => (
  <div data-row>
    <button
      type="button" className={`${s.preview} chrome`}
      onClick={() => post({ action: "openPreview", file: p.file, title: p.title })}
    >
      <Glyph name="file-text" /><b>{p.title}</b><small>{p.format}</small>
      <Glyph name="external-open" tone="ink-tertiary" />
    </button>
  </div>
));
```

**`src/Bubbles.module.css`**

```css
.user {
  width: fit-content; max-width: 456px; margin-left: auto; padding: 8px 12px; border-radius: 12px;
  background: var(--elyx-surface-sheet-hover); white-space: pre-wrap; overflow-wrap: anywhere;
}
.worker { display: flex; justify-content: flex-end; gap: 8px; }
.report {
  display: grid; gap: 8px; max-width: 428px; padding: 8px 12px 12px;
  box-shadow: inset 0 0 0 .5px var(--elyx-accent-primary-border); border-radius: 12px;
  background: var(--elyx-surface-lens); font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label);
}
.report header { display: flex; align-items: center; gap: 8px; height: 20px; }
.report > div { display: grid; gap: 4px; }
.report b { font-weight: 500; }
.report p {
  margin: 0; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 8; overflow: hidden;
}
.report small, .report em {
  font-weight: 400; font-size: var(--elyx-typeSize-micro); line-height: var(--fx-line-micro);
  font-family: var(--fx-ui); color: var(--elyx-ink-secondary);
}
.report em {
  margin-left: auto; padding: 0 8px; border-radius: 8px; background: var(--elyx-surface-group-inset);
  font-weight: 500;
}
.avatar {
  display: grid; place-items: center; flex: none; width: 20px; height: 20px;
  border-radius: var(--elyx-radius-avatar); box-shadow: inset 0 0 0 .5px var(--elyx-accent-primary-border);
  background: var(--elyx-surface-lens);
}
.preview {
  display: inline-flex; align-items: center; gap: 8px; height: 28px; padding: 0 8px;
  box-shadow: inset 0 0 0 .5px var(--elyx-border-strong); border-radius: var(--elyx-radius-sm);
  background: var(--elyx-surface-sheet-subtle); font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label);
}
.preview b { font-weight: 500; }
.preview small {
  font-size: var(--elyx-typeSize-micro); line-height: var(--fx-line-micro); color: var(--elyx-ink-secondary);
}
```

**`src/DecisionCard.tsx`**

```tsx
import { memo, useId, useLayoutEffect, useRef, useState } from "react";
import { Glyph } from "./glyph";
import s from "./DecisionCard.module.css";

export type Item = {
  uid: string; number: number; title: string; questionId: string; prompt: string;
  options: { label: string; detail?: string; recommended?: boolean }[];
  phase: "open" | "submitting" | "answered"; answer?: string; time?: string;
  note?: string; // "Reconnecting…", "The question changed. Choose again."
};
/** One entry per question. Swift builds the text and owns the request id, so a retry never answers twice. */
export type Answer = {
  uid: string; questionId: string; answers: { picks: number[]; reply?: string }[];
};
type Props = { item: Item; onAnswer: (a: Answer) => void };

// elyx: blocks/decision-cards.elyx#taskItemCard, #taskItemChosen, #taskItemSubmitting, #taskItemAnswered
export const DecisionCard = memo(function DecisionCard({ item, onAnswer }: Props) {
  const [pick, setPick] = useState<number>(), [reply, setReply] = useState("");
  const sent = useRef(false);
  const id = useId(), seen = useRef(item.phase !== "answered");
  const answered = item.phase === "answered", busy = item.phase === "submitting";
  const own = reply.trim(), ready = !!own || pick !== undefined;

  // The form is gone once answered, so focus moves to the line that replaced it.
  const receipt = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (answered && sent.current && document.activeElement === document.body) {
      receipt.current?.focus({ preventScroll: true });
    }
  }, [answered]);

  if (answered) {
    return (
      <div data-row ref={receipt} tabIndex={-1} className={`${s.receipt} ${seen.current ? s.fold : ""}`}>
        <Glyph name="check" /><span>{item.title}</span><b>{item.answer}</b><small>{item.time}</small>
      </div>
    );
  }
  return (
    <div data-row>
      <form
        className={s.card} tabIndex={-1} aria-labelledby={id} data-busy={busy || undefined}
        onSubmit={e => {
          e.preventDefault();
          if (!ready || busy) return;
          sent.current = true;
          onAnswer({
            uid: item.uid, questionId: item.questionId,
            answers: [own ? { picks: [], reply: own } : { picks: [pick!] }],
          });
        }}
        onKeyDown={e => {
          if (e.metaKey || e.ctrlKey || e.altKey || e.repeat || e.nativeEvent.isComposing) return;
          if (e.key === "Escape") return e.currentTarget.focus();
          if (e.key === "Enter" && e.target === e.currentTarget) return e.currentTarget.requestSubmit();
          const n = +e.key;
          if (
            !(e.target instanceof HTMLInputElement && e.target.type === "text")
            && n >= 1 && n <= item.options.length
          ) {
            setPick(n - 1);
            setReply("");
            e.preventDefault();
          }
        }}
      >
        <div className={s.heading}>
          <header className={s.head}>
            <Glyph name="list-checks" tone="ink-primary" />
            <b id={id}>{item.title}</b><small>#{item.number}</small>
            <span className={s.status}><i />{busy ? "Submitting…" : "Needs You"}</span>
          </header>
          <p className={s.prompt}>{item.prompt}</p>
        </div>
        <fieldset className={s.options} disabled={busy}>
          {item.options.map((o, i) => (
            <label key={o.label} className={s.option}>
              <input
                type="radio" name={id} checked={pick === i}
                onChange={() => { setPick(i); setReply(""); }}
              />
              <kbd>{i + 1}</kbd><span><b>{o.label}</b>{o.detail && <small>{o.detail}</small>}</span>
              {o.recommended && <em>Recommended</em>}<Glyph name="check" tone="ink-primary" />
            </label>
          ))}
          <label className={s.reply}>
            <Glyph name="edit" />
            <input
              type="text" value={reply} placeholder="Something else…"
              onChange={e => { setReply(e.target.value); if (e.target.value) setPick(undefined); }}
            />
          </label>
        </fieldset>
        <footer className={s.foot}>
          <small role="status">{item.note}</small>
          <button type="submit" className={s.submit} disabled={!ready || busy}>Submit</button>
        </footer>
      </form>
    </div>
  );
});
```

**`src/DecisionCard.module.css`**

```css
.card {
  display: grid; gap: 12px; padding: 16px; box-shadow: inset 0 0 0 1px var(--elyx-accent-needs-you-border);
  border-radius: var(--elyx-radius-card); background: var(--elyx-surface-sheet);
}
.card small, .receipt small {
  font-size: var(--elyx-typeSize-caption); line-height: var(--fx-line-caption);
  color: var(--elyx-ink-secondary); font-weight: 400;
}
.heading { display: grid; gap: 4px; }
.head { display: flex; align-items: center; gap: 8px; height: 20px; }
.head b { font-weight: 500; font-size: var(--elyx-typeSize-title); }
.status {
  height: 20px; margin-left: auto; display: flex; align-items: center; gap: 4px; font-weight: 500;
  font-size: var(--elyx-typeSize-caption); line-height: var(--fx-line-caption); font-family: var(--fx-ui);
}
.status i {
  width: 6px; height: 6px; margin: 3px; border-radius: 50%; background: var(--elyx-accent-needs-you);
}
.card[data-busy] .status i {
  width: 8px; height: 8px; margin: 2px; background: none;
  box-shadow: inset 0 0 0 2px var(--elyx-accent-running);
}
.prompt { margin: 0; white-space: pre-wrap; }
.options { display: grid; gap: 4px; margin: 0; padding: 0; border: 0; min-width: 0; }
.option, .reply {
  display: grid; grid-template-columns: 20px minmax(0, 1fr) auto 12px; align-items: center; column-gap: 8px;
  height: 36px; padding: 0 12px 0 8px; box-shadow: inset 0 0 0 .5px var(--elyx-border-strong);
  border-radius: var(--elyx-radius-sm); font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label);
}
.option:hover { background: var(--elyx-surface-sheet-hover); }
.option input { position: absolute; opacity: 0; pointer-events: none; }
.option:has(input:checked) {
  background: var(--elyx-accent-primary-soft); box-shadow: inset 0 0 0 1px var(--elyx-accent-primary-border);
}
.card:focus-visible, .receipt:focus-visible, .option:has(input:focus-visible) {
  outline: 2px solid var(--elyx-accent-primary-border); outline-offset: 1px;
}
.option b { font-weight: 500; }
.option span small { margin-left: 8px; }
.option > :last-child { grid-column: 4; opacity: 0; }
.option:has(input:checked) > :last-child { opacity: 1; }
.option kbd {
  display: grid; place-items: center; height: 16px; padding: 0 4px;
  box-shadow: inset 0 0 0 .5px var(--elyx-border-subtle); border-radius: 4px; color: var(--elyx-ink-on-glass);
  background: var(--elyx-surface-sheet-subtle); font-weight: 500; font-size: var(--elyx-typeSize-micro);
  line-height: var(--fx-line-micro); font-family: var(--fx-ui);
}
.option em {
  height: 16px; padding: 0 8px; box-shadow: inset 0 0 0 .5px var(--elyx-border-strong); border-radius: 999px;
  font-weight: 500; font-size: var(--elyx-typeSize-micro); line-height: var(--fx-line-micro);
  font-family: var(--fx-ui); color: var(--elyx-ink-secondary);
}
.reply { grid-template-columns: 20px minmax(0, 1fr); justify-items: start; }
.reply > :first-child { justify-self: center; }
.reply input { width: 100%; outline: none; }
.reply input::placeholder { color: var(--elyx-ink-secondary); opacity: 1; }
.reply:focus-within { box-shadow: inset 0 0 0 1px var(--elyx-accent-primary-border); }
.reply:focus-within > svg { color: var(--elyx-ink-primary); }
.card[data-busy] .options { opacity: .55; }
.foot { display: flex; align-items: center; justify-content: space-between; gap: 8px; height: 28px; }
.submit {
  min-width: 80px; height: 28px; padding: 0 12px; border-radius: 999px;
  background: var(--elyx-surface-lens-tint); box-shadow: inset 0 0 0 .5px var(--elyx-border-glass-edge);
  color: var(--elyx-ink-on-accent); font-weight: 500; font-size: var(--elyx-typeSize-label);
  line-height: var(--fx-line-label); font-family: var(--fx-ui); transition: transform .12s, opacity .12s;
}
.submit:active { transform: scale(.96); opacity: .75; }
.submit:disabled {
  background: var(--elyx-surface-sheet-subtle); box-shadow: inset 0 0 0 .5px var(--elyx-border-subtle);
  color: var(--elyx-ink-disabled); opacity: .92;
}
.receipt {
  display: inline-flex; align-self: flex-start; align-items: center; gap: 8px; height: 28px; max-width: 100%;
  padding: 0 12px 0 8px; border-radius: var(--elyx-radius-sm); background: var(--elyx-surface-sheet-subtle);
  color: var(--elyx-ink-secondary); font-size: var(--elyx-typeSize-label);
}
.receipt b { font-weight: 500; color: var(--elyx-ink-primary); }
.fold { animation: in var(--fx-shift) var(--fx-out); }
@keyframes in { from { opacity: 0; } }
```

### C.13 测过什么，还缺什么

| 检查 | 内容 | 引擎 | 结果 |
| --- | --- | --- | --- |
| 行为 | 展开和收起、速览卡、数字键、回答、键盘和焦点 | 四个 | 每个引擎 19 项通过。例外见表下 |
| 消息协议 | 旧编号丢弃、跳号、长度对不上、换会话、暂停和恢复 | 四个 | 15 项通过 |
| 流式文字 | 标记不闪、完成的段落不重建、跨段选择、Reduce Motion、中文加粗 | 四个 | 14 项通过 |
| 富文本 | 公式、价格和变量不误认、提示块、原始 HTML、图片不联网 | 四个 | 26 项通过 |
| 跟随 | 1.7 的规则 | 四个 | 14 项通过。平滑贴底从不往回走，停下时正好在末尾 |
| 加载更早的记录 | 静止、连续两次、正在输出时 | 四个 | 阅读位置移动 0 px |
| 图标动效 | 每种步骤的一个来回，做完后的淡出 | WebKit 27.2 | 通过，没有残留的动画 |
| 展开的列表 | 运行中、失败、完成的行，新行加入 | WebKit 27.2、Chromium | 通过 |
| 放不下的命令 | 截断末尾，用时和箭头留在条里，正文宽 352 和 592 各一次 | 四个 | 通过 |
| “Writing” | 文字变成步骤，或者变成回答 | WebKit 27.2、Chromium | 文字移动 0 px |
| 合同测试 | 87 个元素，两个主题共 660 个值 | WebKit 27.2 | 全部相等 |

例外：在 WebKit 27.2 上，用 `getBoundingClientRect` 测展开接缝的那一项时好时坏，原因见 1.8，要改成看录屏。

**原型里还没有的**，按 1.4 和第 5 节补上：

- 消息：`reset` 的 `open` 和 `older`，`prepend` 的 `older`，`asset`。
- 动作：`decide`、`answerQuestion`、`openFile`、`loadOlder`、`asset`、`detail`、`rewind`、`disclosure`、`openOrca`。
- 记录：Permission、提问、派发、分隔行、文件改动和其他卡片。Task Item 只有单题单选，自己写的回答只有一行，不会随内容增高。
- 轨迹条展开后，只有命令输出能看。思考、差异、任务和 “Show All” 还没有。
- 展开状态没有保存，切换会话后会收起。
- `data-contrast` 和 `data-material` 已经写到页面上，但还没有对应的样式，替换表见 2.1。
- 新消息和状态变化的 `aria-live`（5.13）。
- 空闲时补画更早的轮次（1.8）。
- 预览的悬停小图。
- 合同测试还不检查源码里的 `// elyx:` 注释。
