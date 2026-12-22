# Forcas 右边栏：调研、设计规格与合并清单

供后续 Swift 实现和三分支合并使用。范围：右边栏（Right Drawer）里的文件树 Files、在 Finder 中打开、和服务器之间的上传下载，以及 Bot 的事项列表 Items。

## 审计基线

| 项 | 值 |
|---|---|
| Orca 审计 commit | `ec2431473fdc8596b9e143bd796dbc544b4db686`，2026-12-22T01:13:44-08:00，版本 1.4.214 |
| Forcas 基线 commit | `5c089de`，分支 `ZinkLu/elyx-middle-pane-base` |
| 中间栏对照 | `e7156e0`，分支 `ZinkLu/elyx-middle-pane-v4` |
| 图标来源 | Material Icon Theme v5.41.0（MIT）、lucide-static v1.95.0（ISC） |
| 改动范围 | 相对 `5c089de` 只新增文件。`orca-repo`、中间栏工作区和本仓库的已有文件都没有改动 |

阅读说明：

- `src/`、`mobile/` 开头的路径属于 `orca-repo`；`Sources/`、`Tests/`、`Scripts/`、`Resources/`、`design/` 开头的属于本仓库。行号以上面的 commit 为准。
- 本次新增的 `.elyx` 文件只写 symbol，不写行号。
- “抽屉”指右边栏，“事项”指 Orca 的 Bot Item。
- 接口结论都来自源码。只有能力列表在真机上看过：对一台 1.4.293 的服务器执行了只读的 `orca status`。没验证的内容集中在第 6 节。

---

## 0. 结论速览

| 主题 | 结论 | Forcas 还差什么 |
|---|---|---|
| 文件类型图标 | 主推 Material Icon Theme 精选 17 个，加 Lucide 2 个。单色剪影配淡彩，14 pt。不用 `NSWorkspace` | 现在所有代码文件共用一个图标。要加 19 个 SVG 和一个按文件名匹配的函数 |
| 去掉箭头 | 可以。层级只靠开合文件夹图标和每级 12 pt 缩进，整行点击开合 | 改 `FileTree.swift` 的一行布局 |
| Bot 的 Files | 可以。Bot 工作目录走现有的 `files.readDir` | 进入 Bot 会话时抽屉会被强制关闭，要放开；`bindFiles()` 要加 Bot 分支 |
| 在 Finder 中打开 | 可以，只限本机目录。页头图标打开根目录，右键 `Reveal in Finder` 或 `Open in Finder` | 文件树没有右键菜单，要新加 |
| 从服务器下载 | 可以。`files.readChunk` 分块读，服务端不限文件大小。右键下载和拖出到 Finder 共用一个过程 | 现在只能整个读进内存，上限 256 MiB，没有进度 |
| 上传到服务器 | 可以。先进服务器的暂存区，提交时才落盘，从不覆盖。单个文件上限 50 MiB，更大的走另一组接口 | 没有上传代码，也不接收拖入 |
| 传整个文件夹 | Orca 没有接口。由 Forcas 逐层列目录、逐个文件传 | 同上。服务端缺口和建议见 1.11 |
| Items 列表 | 可以。`bots.items.owner.list` 一次返回全部未完成事项 | 没有对应的类型、client 和 store |
| Items 详情 | 可以。`bots.items.owner.show` 一次返回目标、问题、关联和最近 50 条活动 | 同上 |
| Needs You 直接作答 | 可以。`bots.items.owner.comment` 带上 `questionId`，Bot 会自动继续 | 已经读到了问题，但丢掉了选项；没有提交调用 |
| 三分支合并 | 本分支全是新文件，合并 0 冲突。接入步骤在中间栏 `e7156e0` 上完整演练过，结果 0 errors / 0 warnings | 按第 4 节的顺序做 |

最容易踩的八个坑：

1. **列表要读 `bots.items.owner.list`，不是 `bots.items.list`。** 后者给 Bot 和 CLI 自己用，未完成事项也分页，而且没有已读游标。
2. **不声明 `bots.item-waiting.v1`，就永远看不到 Waiting。** Orca 会把它改写成 In progress，计数和历史事件也一起改。
3. **只有 Unix socket 的连接读不了事项。** 它在 Orca 眼里等同 agent，所有 `bots.items.owner.*` 都会被拒绝。
4. **`counts` 把 Snoozed 也算在内。** 琥珀点要用 `needsYou`，它不算 Snoozed。
5. **列表带 `summary: true` 时没有 `doneMeans`，任何列表都没有 `waitingAsk`。** 这两项只能从 `show` 拿。
6. **文件链接的路径是 Bot 写的。** 用户点它不等于授权读取任意位置，只打开 Bot 文件夹里的文件。
7. **传输不能和会话共用连接。** Forcas 一次写超过 8 秒就断开整条连接，网慢时上传一块就可能触发，会话会一起断掉。
8. **提交上传后断线，不能直接重传。** 服务器会把它做完，重传会多出一份 ` copy`。先查文件在不在。

---

## 1. 文件树

### 1.1 现有图标覆盖

基线的 `design/elyx/resources/assets/` 里，和文件有关的有 8 个：`file`、`file-text`、`file-media`、`file-video`、`file-audio`、`folder`、`folder-open`、`diff-file`。`swift`、`vite`、`docker` 是命令图标，只用在侧栏、窄栏和终端，不进文件树。

| 文件 | 现在的图标 | 能否分辨 |
|---|---|---|
| `.swift`、`.ts`、`.tsx`、`.json`、`.md`、`.elyx`、`.sh`、`.txt` | `file-text` | 不能，全都一样 |
| 图片、PDF | `file-media` | 图片和 PDF 一样 |
| 视频、音频 | `file-video`、`file-audio` | 能 |
| 压缩包、二进制 | `file` | 不能 |
| 文件夹 | 箭头，加 `folder` 或 `folder-open` | 能，但多一列箭头 |

依据：

- `Sources/Forcas/Files/FileTree.swift:199-210`（图标）、`:218-222`（箭头）
- App 内的资源在 `Sources/Forcas/Resources/Assets/`，比设计稿少 `diff-file`，多 `file-image`

### 1.2 两条路线对比

| 维度 | ① macOS 系统图标（`NSWorkspace`） | ② 开源 SVG 精选子集（主推） |
|---|---|---|
| 接口 | `icon(for: UTType)`，macOS 11 起。`icon(forFileType:)` 从 macOS 12 起弃用 | 现有的 `Glyph(name, size: 14)`，不用新写渲染 |
| 体积 | 0 | 19 个 SVG 共 9,897 字节，许可文件 1,085 字节 |
| 视觉重量 | 彩色写实的整张文档图标。放进玻璃抽屉，每行都是一块不透明的亮色 | 单色剪影。颜色柔和，压得住 |
| 一致性 | 图标来自声明该类型的 App，会随这台 Mac 装了什么而变 | 每台机器一样 |
| 远程文件 | 没有本地文件可读，只能先由扩展名推导 `UTType` | 只看文件名，本地和远程一样 |
| 类型识别 | `.elyx` 这类没声明过的扩展名只能得到动态类型，显示通用图标。`.ts` 有可能被当成 MPEG 传输流 | 匹配表自己写，可以单元测试 |
| 深浅色 | 不能改色 | 一套 SVG 配两套颜色 |
| 维护 | 无 | 新类型要加一行匹配 |

**主推 ②**：Material Icon Theme 精选子集，缺的用 Lucide 补，全部改成淡彩单色。

**备选：Lucide 单色**。这是 Orca 自己的做法，也最安静，但 `.swift`、`.ts`、`.tsx` 共用一个 `file-code`，只能靠扩展名分辨。如果觉得主推方案颜色偏多，先把 `fileTint` 的各项都指到 `neutral`。形状仍然不同，不用换图标。

**不采用 ①**。它零体积，也眼熟，但在 14 pt 下最重，还会随机器变化，远程文件也用不好。另外，`icon(forFileType:)` 已经弃用。Forcas 最低支持 macOS 14，编译又带 `-warnings-as-errors`，弃用警告会变成编译错误。

其他候选：VS Code Codicons v0.0.46-24（CC-BY-4.0）没有 Swift、TypeScript、React 图标，不够用。

依据：

- Apple 文档：[`icon(forFileType:)`](https://developer.apple.com/documentation/appkit/nsworkspace/icon(forfiletype:))、[`icon(for:)`](https://developer.apple.com/documentation/appkit/nsworkspace/icon(for:))、[`UTType(filenameExtension:conformingTo:)`](https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/init(filenameextension:conformingto:))
- 最低系统和编译选项：`Package.swift:7`、`Makefile:35`、`Scripts/build-app.sh:25`、`Scripts/run-tests.sh:12`
- Orca 的做法：`src/renderer/src/components/icons/FileTypeIcon.tsx:27-60`；按名字匹配，远程工作区结果才稳定：`src/renderer/src/lib/file-icons/file-type-icons.ts:33-59`
- Orca 的匹配表：`src/renderer/src/lib/file-icons/file-type-icon-extension-table.ts:24-203`，其中 `:165` 是 swift，`:178-179` 是 ts 和 tsx；文件名表 `src/renderer/src/lib/file-icons/file-type-icon-name-table.ts:13-87`

### 1.3 图标清单

匹配规则：先比完整文件名，再比最长的扩展名；不分大小写；只看名字，不读内容。

| 图标 `file-type-*` | 匹配 | 上游图标 | 原始字节 | 入库字节 |
|---|---|---|---|---|
| `folder` | 收起的文件夹 | Material `folder` | 224 | 300 |
| `folder-open` | 展开的文件夹 | Material `folder-open` | 272 | 348 |
| `swift` | swift | Material `swift` | 502 | 578 |
| `typescript` | ts、mts、cts | Material `typescript` | 267 | 343 |
| `react` | tsx、jsx | Material `react_ts` | 1,104 | 1,180 |
| `javascript` | js、mjs、cjs | Material `javascript` | 291 | 367 |
| `json` | json、jsonc、json5 | Material `json` | 540 | 616 |
| `markdown` | md、mdx、markdown | Material `markdown` | 161 | 237 |
| `elyx` | elyx | Lucide `component` | 842 | 838 |
| `shell` | sh、bash、zsh、fish、Makefile | Material `console` | 223 | 299 |
| `code` | py、go、rs、rb、java、kt、c、cpp、h、css、html、vue、sql | Lucide `code-xml` | 372 | 368 |
| `config` | yml、yaml、toml、plist、ini、conf、env、lock | Material `settings` | 1,334 | 1,410 |
| `image` | png、jpg、jpeg、gif、webp、heic、avif、svg、icns | Material `image` | 346 | 422 |
| `pdf` | pdf | Material `pdf` | 976 | 1,052 |
| `video` | mp4、mov、m4v、webm | Material `video` | 191 | 267 |
| `audio` | mp3、m4a、wav、flac、aac | Material `audio` | 185 | 261 |
| `archive` | zip、gz、tar、7z、dmg | Material `zip` | 230 | 306 |
| `text` | txt、log、csv、LICENSE 和其他能读的文本 | Material `document` | 234 | 310 |
| `unknown` | 不认识的扩展名、二进制 | Material `file` | 319 | 395 |
| **合计** | 19 个 | 17 个 Material，2 个 Lucide | 8,613 | 9,897 |

另有两个事项状态图标：`item-waiting`（Lucide `clock`，342 字节）和 `item-cancelled`（Lucide `circle-slash`，363 字节）。

还有四个传输图标，都来自 Lucide，同名：`download`（392 字节）、`upload`（390）、`folder-down`（473）、`folder-up`（470）。页头用 `folder-up`，不用 `upload`，因为后者很像 macOS 的分享图标。

- 没有手绘。颜色统一换成黑色以便着色；Material 图标另外补了许可注释和宽高属性。路径数据与上游逐一比对过，没有变化。
- `.elyx` 没有官方图标，暂用 Lucide `component`。以后有官方图标，换掉 `file-type-elyx.svg` 即可。
- 许可文件是 `design/elyx/resources/assets/MATERIAL-ICON-THEME-LICENSE.txt`。

### 1.4 颜色

每种类型一个淡色。浅色下亮度都在 OKLCH 0.574 左右，深色下都在 0.725 左右，所以没有哪一种特别跳。

| 图标 | 浅色 | 深色 |
|---|---|---|
| swift | `#AA6350` | `#D49483` |
| typescript | `#517BAE` | `#84A9D7` |
| react | `#388594` | `#74B2BE` |
| javascript | `#857941` | `#B1A777` |
| json | `#83794C` | `#AFA780` |
| markdown | `#667A97` | `#96A7C2` |
| elyx | `#826CA4` | `#AF9BCD` |
| shell | `#687F74` | `#97ACA2` |
| image | `#50866A` | `#84B399` |
| pdf | `#A86262` | `#D39392` |
| video、audio（`media`） | `#976882` | `#C298AF` |
| code、config、archive、text、unknown（`neutral`） | `#727985` | `#A0A6B1` |
| folder | `#7F8694` | `#7C8393` |
| folder-open | `#686F7E` | `#AAB1C0` |
| Git M | `#926200` | `#D29922` |
| Git A | `#197B35` | `#3FB950` |

图标的对比度，按每种行的实际底色量：

| 底色 | 浅色 | 深色 |
|---|---|---|
| 抽屉 | 3.41–4.70 | 4.34–7.66 |
| 悬停 | 3.12–4.31 | 3.73–6.59 |
| 选中 | 3.59–4.95 | 3.12–5.51 |
| 拖入高亮，文件夹 | 3.59–4.96 | 3.06–5.40 |
| 拖入高亮，根目录 | 3.56–4.91 | 3.58–6.32 |

都高于 3:1，最低的总是收起的文件夹。Git 字母按文字要求 4.5:1，最低是浅色悬停行上的 M，4.52。

### 1.5 无箭头规则

1. **文件夹行只有图标和名字。** 没有 `>` 和 `v`，也不留它们的空位。收起用 `folder`，展开用 `folder-open`。空文件夹点开后同样换成 `folder-open`，让点击有反馈。
2. **整行都能点。** 点文件夹是展开或收起，点文件是在中间栏打开。
3. **缩进只有一个公式：`8 + 12 × 深度`。** 文件和文件夹相同，最多缩进 6 级；更深的行按第 6 级画，tooltip 显示完整路径。图标 14 pt，间隔 6 pt，所以名字落在 28、40、52、64 pt。
4. **行高统一 24 pt。** 现在文件是 28，文件夹是 24。
5. **颜色只给图标和 Git 字母。** 文件夹名用 `ink.primary`，文件名用 `ink.secondary`。改动过的文件名不再变琥珀色，琥珀色只留给 Needs You 和 In Progress。
6. **选中**：`surface.shell-selected` 加 0.5 pt `border.subtle`，名字变 `ink.primary`，字重不变。**悬停**：`surface.shell-hover`。
7. **长名字从中间省略**，保住扩展名。
8. **键盘**：上下键移动；→ 展开；← 收起，已收起时跳到父文件夹；Return 打开；直接输入字母可定位。
9. **VoiceOver**：箭头没了，展开状态要用 `accessibilityValue` 读出来。
10. **排序不变**：文件夹在前，其余按名称。

Orca 的桌面端和移动端都保留了箭头，去掉箭头是 Forcas 自己的决定。依据：`src/renderer/src/components/right-sidebar/file-explorer/panel/FileExplorerRow.tsx:232`、`mobile/src/files/explorer/mobile-file-explorer-row.tsx:404-406`。

### 1.6 各种状态

| 状态 | symbol | 规则 |
|---|---|---|
| 本地 | `rightDrawerFiles` | 44 pt 页头：主机图标、根路径、`Open in Finder`、搜索 |
| 远程 | `rightDrawerFilesRemote` | 主机图标换成 `server`，`Open in Finder` 换成 `Upload Files…` |
| 加载中 | `rightDrawerFilesLoading` | 超过 140 ms 才显示页头下方的加载线，旧列表留在原位 |
| 搜索 | `rightDrawerFilesSearch` | 停止输入 140 ms 后搜索。结果平铺，不缩进。Return 打开第一条，Escape 只关搜索 |
| 刷新失败 | `rightDrawerFilesError` | 保留旧列表，加一行 `Couldn’t refresh files` 和刷新图标 |
| 选中二进制文件 | `rightDrawerFilesBinary` | 列表照常 |
| Bot 工作目录 | `rightDrawerBotFiles`、`rightDrawerBotFilesSelected` | 页头换成 Files 和 Items 切换 |
| 服务器上的 Bot | `rightDrawerBotFilesRemote` | 页头图标换成 `Upload Files…` |
| 拖入文件夹 | `rightDrawerFilesDrop` | 见 1.12 |
| 拖入根目录 | `rightDrawerFilesDropRoot` | 同上 |
| 传输中 | `rightDrawerFilesTransfers` | 见 1.14 |
| 下载完成 | `rightDrawerFilesDownloaded` | 同上 |
| 传输失败 | `rightDrawerFilesTransferFailed` | 见 1.15 |
| 拖出下载 | `rightDrawerFilesDragOut` | 见 1.13 |

30 秒自动刷新沿用现状：`Sources/Forcas/Files/FileTree.swift:86`。

### 1.7 Bot 工作目录

目录是 `~/.orca/bots/<bot.folder>`。不管打开这个 Bot 的哪个会话，Files 都显示同一个目录。

| 内容 | 谁写 | 抽屉怎么处理 |
|---|---|---|
| `SOUL.md`、`MEMORY.md` | Orca 只在缺失时写入初稿，之后归用户和 Bot | 可看可改 |
| `memory/`、`skills/` | Bot | 可看可改 |
| `AGENTS.md`、`CLAUDE.md`、`bot.json` | Orca 生成，内容不一致就重写 | **只读打开**，否则用户的修改会被静默覆盖 |

依据：

- 目录位置：`src/main/bots/bot-home.ts:99-101`、`:126-131`
- 生成的文件：`src/main/bots/bot-home.ts:215-257`，`:229` 写明了 “edits to them are replaced”
- 初稿：`src/main/bots/bot-home.ts:261-269`；`memory/`：`src/main/bots/bot-home.ts:281`；`skills/`：`src/main/bots/bot-own-skills-dir-link.ts:89`
- 读目录：`src/main/runtime/rpc/methods/files/files.ts:206-226`

### 1.8 Swift 落点

| 位置 | 改动 |
|---|---|
| `Sources/ForcasCore/Workspace/FileKind.swift`（新） | `FileKind` 枚举和按文件名匹配的纯函数，照 1.3 的表写单元测试 |
| `Sources/Forcas/Files/FileTree.swift` | 删箭头 `:218-222`；缩进公式 `:215`；行高 `:239`；图标改用 `FileKind`，替换 `:199-210`；去掉文件名着色 `:194-198` |
| `Sources/Forcas/Components/Glyph.swift` | 不用改。它本来就把 SVG 按单色模板绘制（`:62-124`），用 `Glyph("file-type-swift", size: 14).foregroundStyle(…)` 着色即可 |
| `Sources/Forcas/Resources/Assets/` | 复制 21 个 SVG 和许可文件 |
| `Resources/ThirdPartyNotices.txt` | 在 Lucide（`:205-208`）旁加 Material Icon Theme |
| `Scripts/build-app.sh` | 照 `:67` 加一行许可文件检查 |
| `Sources/ForcasCore/Companion/CompanionActions.swift:177`<br>`Sources/ForcasCore/Companion/CompanionNavigation.swift:138`<br>`Sources/ForcasCore/Companion/CompanionStore.swift:374-379` | 去掉“进入 Bot 就关抽屉”的限制 |
| `Sources/ForcasCore/Companion/CompanionTerminals.swift:272-297` | `bindFiles()` 加 Bot 分支：用 `catalog.workspace(for: bot)` 找到工作目录，再走 `explorer(for:source:)` |

现成可用：`Sources/OrcaProtocol/Wire/WorkspaceModels.swift:211-217`（Bot 对应的文件夹工作区）、`Sources/OrcaProtocol/Clients/OrcaFiles.swift:71-73`（`folder:` 前缀直接可用）、`Sources/ForcasCore/Workspace/RemoteFileCache.swift:6-60`（远程文件缓存）。

### 1.9 Finder、上传和下载：入口对照

是本机还是远程，只看 `FileScope.localRoot`（`Sources/ForcasCore/Workspace/WorkspaceFiles.swift:5-17`）。它有值才出现 Finder 动作。没有值就是服务器，它的路径绝不交给 `NSWorkspace`。项目 worktree 和 Bot 工作目录用同一套规则。

| 位置 | 本机 | 远程服务器（配对的 Orca） |
|---|---|---|
| 页头图标 | `folder-open`，`Open in Finder`，打开根目录 | `folder-up`，`Upload Files…`，传到根目录 |
| 文件右键 | `Reveal in Finder`、`Copy Path` | `Download`、`Download to…`、`Copy Path` |
| 文件夹右键 | `Open in Finder`、`Copy Path` | `Download`、`Download to…`、`Upload Files…`、`Copy Path` |
| 空白处右键，作用于根目录 | `Open in Finder`、`Copy Path` | `Upload Files…`、`Copy Path` |
| 从 Finder 拖进来 | 不接收 | 上传到指针所在的文件夹 |
| 把一行拖出去 | 这次不做 | 下载到松手的位置 |
| 下载完成后 | — | 传输条上的 `Reveal in Finder` |

**每个动作怎么做**

- **`Reveal in Finder`**：[`activateFileViewerSelecting(_:)`](https://developer.apple.com/documentation/appkit/nsworkspace/activatefileviewerselecting(_:))。先例在 `Sources/Forcas/Terminal/TerminalLinkInteraction.swift:58-66`。
- **`Open in Finder`**：[`open(_:)`](https://developer.apple.com/documentation/appkit/nsworkspace/open(_:))，只给普通文件夹。`.app` 这类 package 也是目录，`open` 会直接运行它，所以这种行改用 `Reveal in Finder`。
- 执行前重新确认：路径还在根目录里，而且不是符号链接。现有的 `resolve`（`Sources/ForcasCore/Workspace/WorkspaceFiles.swift:120-166`）还会拒绝点开头的文件和可执行文件，对“在 Finder 里显示”太严，要另写一个只查边界的版本。
- **`Download`**：存到 `~/Downloads`。重名时存成 `name copy.ext`，从不覆盖。
- **`Download to…`**：文件用 `NSSavePanel`，重名由系统面板询问；文件夹用 `NSOpenPanel` 选位置。
- **`Upload Files…`**：`NSOpenPanel`，文件和文件夹都能选，可以多选。
- **`Copy Path`**：复制它在自己那台机器上的绝对路径。

系统面板都要设 `panel.level = .modalPanel`，否则会被悬浮的窗口挡住（`Sources/Forcas/Chat/SessionChat.swift:441-455`）。

**菜单**和行同宽（192 pt），在行下方 4 pt；下面放不下就翻到上方。外观沿用侧栏的行菜单（`Sources/Forcas/Workspace/ContextActions.swift:6-49`）。

**什么时候不出现**

- 服务器不支持上传，或者这是同事共享的 Bot 文件夹（只读）：没有 `Upload Files…`，也不接收拖入。
- 正在搜索：没有页头图标，也不接收拖入。
- 没装 Orca、只靠 SSH 连的主机（Term 里）：第一版只有 `Copy Path`。`SSHFileTransport` 的每次请求都是一次性的 `python3`，没有上传，也不能建文件夹（`Sources/ForcasCore/Workspace/SSHFileTransport.swift:55-71`）。

### 1.10 Orca 现成的接口

**下载**用 `files.readChunk`：按偏移分块读，二进制安全，服务端不限文件总大小。

**上传**有两组：

- **暂存上传**（主推，单个文件不超过 50 MiB）：`files.uploadBegin` → `files.saveChunk` → `files.uploadCommit`。字节先放在服务器的私有目录，提交时才一次性出现在目标文件夹。
- **直写上传**（超过 50 MiB 时用）：`files.writeBase64Chunk` → `files.commitUpload`。先在目标文件夹里写一个隐藏的临时文件，再换成正式名字。Orca 桌面端现在就用这一组。

**没有的**：HTTP 文件接口（HTTP 只发网页客户端自己的文件）、给工作目录用的二进制流、一次传整个文件夹的接口。

| 接口 | 参数 → 返回 | 限制 |
|---|---|---|
| `files.stat` | `worktree`、`relativePath` → `size`、`isDirectory`、`mtime` | |
| `files.readDir` | 同上，另加 `after`、`limit` → `entries`、`hasMore` | 每页最多 5,000 项。每项只有名字、是否文件夹、是否符号链接，**没有大小** |
| `files.readChunk` | 同上，另加 `offset`、`length` → `contentBase64`、`bytesRead`、`eof`、`size`、`mtime`、`ctime` | 每块最多 512 KiB。只读普通文件 |
| `files.pathsExist` | `worktree`、`relativePaths` → 每个路径是否存在 | 一次最多 128 个 |
| `files.uploadBegin` | `worktree`、`relativePath`、`totalBytes`、`expectedExecutionHostId` → `saveId` | 50 MiB。重名或文件夹不存在时当场拒绝 |
| `files.saveChunk` | `saveId`、`offset`、`contentBase64` | 必须按顺序，一次只能有一块在途 |
| `files.uploadCommit` | `saveId` | 重名就拒绝，从不覆盖。不支持硬链接的盘（如 exFAT）也会拒绝 |
| `files.saveAbort` | `saveId` | 提交开始后不再生效 |
| `files.writeBase64Chunk` | `worktree`、`relativePath`、`contentBase64`、`append`、`expectedExecutionHostId` | 服务端不限大小。第一块独占创建，之后只管追加，**不核对偏移** |
| `files.commitUpload` | `worktree`、`tempRelativePath`、`finalRelativePath`、`expectedExecutionHostId` | 重名就拒绝 |
| `files.createDirNoClobber` | `worktree`、`relativePath`、`expectedExecutionHostId` | 已存在就失败，不会自动建上层 |

暂存上传另有四条上限：每条连接同时 2 个、合计 100 MiB；每台服务器同时 8 个；闲置 2 分钟作废；断线作废。

**能力开关。** 暂存上传看 `files.upload.staged.v1`，2026-11-27 才加入。所有写操作还要看 `files.mutation-ownership.v1`：更旧的服务器会忽略 `expectedExecutionHostId`，可能写到别的主机上。没有它就不提供上传；只有它、没有暂存上传时，全部走直写上传。Forcas 现在不读任何 `files.*` 能力，要加在 `Sources/OrcaProtocol/Wire/ChatModels.swift:172-202` 旁边。

**项目和 Bot 共用这些接口**，只靠 `worktree` 参数区分：项目是 `id:<worktreeId>`，Bot 是 `folder:…`，Forcas 已经这样拼（`Sources/OrcaProtocol/Clients/OrcaFiles.swift:71-73`）。同事共享的 Bot 文件夹只开放读接口。

**路径边界由服务器把关**：

- 只收相对路径。绝对路径、`.` 和 `..` 都报 `invalid_relative_path`。
- 再按真实路径核对授权范围，指到外面的符号链接会被拒绝。
- 写操作核对执行主机，不一致就拒绝。
- 挂在 Orca 下面的 SSH 主机不提供文件服务，报 `ssh_host_not_served`。

依据：

- 读：`src/main/runtime/rpc/methods/files/files.ts:192-205`（readChunk）、`:206-226`（readDir）、`:260-268`（pathsExist）、`:278-289`（stat）；参数 `src/shared/rpc-contract/filesystem/files-params.ts:137-146`；512 KiB `src/main/filesystem/local-file-io/local-file-range-read.ts:46-57`；每页 5,000 项 `src/shared/file-listing/file-dir-page.ts:60`；列表字段 `src/shared/file-listing/directory-entry.ts:1-5`；128 个 `src/shared/file-access/path-existence-batch.ts:1`
- 暂存上传：接口和上限 `src/shared/file-write/staged-file-save.ts:15-35`；参数 `src/shared/rpc-contract/filesystem/files-staged-save-params.ts:12-36`；服务端 `src/main/runtime/files/staged-file-saves.ts:67-126`（开始）、`:128-151`（按顺序收）、`:171-219`（提交）、`:222-245`（取消）、`:247-251`（断线）；私有目录 `src/main/runtime/files/staged-file-save-commands.ts:17-24`；不覆盖 `src/main/filesystem/local-file-io/filesystem-create-path.ts:39-84`
- 直写上传：`src/main/runtime/rpc/methods/files/files-mutation-methods.ts:103-116`、`:141-152`、`:153-165`；服务端 `src/main/providers/filesystem/local-provider.ts:80-98`、`:156-160`、`src/main/runtime/files/file-mutations.ts:184-212`；桌面端 `src/renderer/src/runtime/files/imports/runtime-file-upload-client.ts:32-92`
- 开关：`src/shared/file-access/files-runtime-capabilities.ts:14-16`、`:31-49`
- 边界：`src/main/runtime/files/paths/runtime-relative-paths.ts:14-35`、`src/main/runtime/files/chat-scratch-file-root.ts:20-31`、`src/main/runtime/files/file-mutation-expectation.ts:13-31`、`src/main/runtime/files/file-target.ts:61-69`；共享文件夹只读 `src/main/runtime/rpc/methods/files/files-bot-folder-read.ts:12`
- 没有 HTTP 文件接口：`src/main/runtime/rpc/transports/websocket/static-web-client-handler.ts:8-9`

**Orca 自己怎么做，可以参考**

- 桌面端下载只支持单个文件，没有进度：`src/renderer/src/runtime/files/reads/runtime-remote-file-download.ts:14`、`:68-82`、`:115-151`。文件夹不提供下载：`src/renderer/src/components/right-sidebar/file-explorer/panel/file-explorer-row-action-visibility.ts:20-31`。
- 桌面端上传文件夹是客户端自己逐层建目录、逐个传：`src/renderer/src/runtime/files/imports/runtime-file-import-client.ts:102-189`。
- 手机端用的正是暂存上传，带进度。超时取 15 秒（开始）、30 秒（每块）、60 秒（提交）：`mobile/src/files/explorer/mobile-file-explorer-upload.ts:22-25`、`:86-149`。实现时照它写最省事。

### 1.11 服务端缺口和建议

| 缺口 | 影响 | 建议 Orca 改什么 | Forcas 先怎么办 |
|---|---|---|---|
| 暂存上传单个文件最多 50 MiB | 视频、安装包传不了 | 给上传单独设上限，例如 2 GiB，由 `files.uploadBegin` 返回 | 超过的走直写上传 |
| 断线就清空已收的字节 | 只能从头传 | 保留几分钟，加一个查询已收字节数的接口 | 当前文件从 0 重传 |
| 没有文件夹传输，列表里没有大小 | 每个文件至少三次往返；下载文件夹只能按个数算进度 | `files.readDir` 加可选的 `size` | 客户端逐层走 |
| 字节走 Base64 JSON，加密后又编一次 Base64 | 多传约 78% | 给工作目录加上传、下载两条二进制流 | 接受这个开销 |
| 暂存上传一次只能有一块在途 | 延迟 100 ms 时最快约 3.9 MB/s | 同上。二进制流可以有 2 MiB 在途 | 两个文件同时传 |
| 错误码都是 `runtime_error`，原因只在英文句子里 | 只能靠文字判断重名、没权限 | 给每种原因一个固定的错误码 | 只认 1.15 列出的几句，其余显示通用文案 |

二进制流有两个现成的样板，都是每帧 256 KiB、最多 8 帧在途，照着做就行：

- 上传：`agentSessionAttachment.uploadStream`，边收边报已写入的字节数。只收会话附件：`src/shared/agent-session/agent-session-attachment-upload-stream.ts:1-13`、`src/main/runtime/rpc/methods/structured-sessions/attachments/structured-agent-session-attachments.ts:91-112`。
- 下载：`browser.downloadCopyStream`。只发服务器上的浏览器下载过的文件：`src/shared/browser/downloads/browser-download-copy-stream.ts:1-10`。

错误码的依据：`src/main/runtime/rpc/responses/rpc-response.ts:279-285`。

### 1.12 拖入上传

**落点**

| 指针在 | 传到 | 高亮 |
|---|---|---|
| 文件夹 | 这个文件夹 | 这一行和它展开的内容 |
| 文件 | 它所在的文件夹 | 那个文件夹和它展开的内容 |
| 空白处 | 根目录 | 整个列表 |

- 只接收文件 URL，一次最多 256 项，动作固定是复制。加号和数量由 macOS 画。
- 底部浮出一个胶囊写明落点，例如 `Upload to Docs`。它不占位，列表不会在指针下移动。有传输条时，它浮在传输条上方 12 pt。
- 在收起的文件夹上停 500 ms 就展开；拖走后重新收起。
- 靠近列表上下边缘时自动滚动。
- 自己这棵树拖出去的行，不能又拖回来当上传。

**步骤**

1. **在本机清点。** 逐层列出文件和大小。跳过符号链接、管道这类特殊文件和 `.DS_Store`。
2. **定名字。** 用 `files.pathsExist` 一次查 10 个候选：`a.md`、`a copy.md`、`a copy 2.md`……取第一个没被占的。文件夹只有最外一层需要改名。
3. **建文件夹。** 从外到内调用 `files.createDirNoClobber`。
4. **传文件。** 不超过 50 MiB 用暂存上传，更大的用直写上传，临时名是 `.forcas-upload-<uuid>`。
5. **刷新目标文件夹**，新的一行高亮 2 秒。

边传边核对本机文件：大小或修改时间变了就停，报 `File changed`。

**提交之后断线，不能直接重传。** 服务器会把已经开始的提交做完（`src/main/runtime/files/staged-file-saves.ts:167-170`），重传会多出一份 ` copy`。重连后先用 `files.stat` 查目标：大小一致就算完成；没有就过 2 秒再查一次，还没有才重传。手机端的做法是让用户自己去看。

依据：256 项 `src/shared/file-import/native-file-drop.ts:5-6`；500 ms `src/renderer/src/components/right-sidebar/file-explorer/mutations/useFileExplorerRowDrag.ts:9`；命名 `src/shared/file-import/import-copy-name.ts:4-33`；一次查 10 个 `mobile/src/files/explorer/mobile-file-explorer-mutations.ts:24-25`、`:247-260`；提交没有回音 `mobile/src/files/explorer/mobile-file-explorer-upload.ts:74-80`。

### 1.13 右键下载和拖出下载

两个入口走同一个下载过程，只是目的地不同。

**下载过程**

1. `files.stat` 拿到大小。先看本机剩余空间（[`volumeAvailableCapacityForImportantUsage`](https://developer.apple.com/documentation/foundation/urlresourcevalues/volumeavailablecapacityforimportantusage)）。
2. 预览缓存里有同一版本就直接复制，不再下载（`Sources/ForcasCore/Workspace/RemoteFileCache.swift:65-74`）。
3. 在目的地所在的卷上建临时目录：`FileManager.url(for:in:appropriateFor:create:)` 加 [`itemReplacementDirectory`](https://developer.apple.com/documentation/foundation/filemanager/searchpathdirectory/itemreplacementdirectory)。
4. 循环 `files.readChunk`，每块 512 KiB，同时 2 块，按偏移写进临时文件。每块都带 `size`、`mtime`、`ctime`，和第一块不一致就停，报 `File changed`。
5. 打上隔离标记（见 1.16），再移到正式名字。`moveItem` 遇到重名会失败，换下一个名字再移。

文件夹：先用 `files.readDir` 逐层列完，在临时目录里建好整棵树，最后整个移过去。中途取消，目的地什么都不会留下。

现有的 `data(_:size:)`（`Sources/OrcaProtocol/Clients/OrcaFiles.swift:118-136`）把整个文件放在内存里，上限 256 MiB，只适合预览。下载要另写一个直接落盘的版本，不受这个上限约束。

**拖出**用 [`NSFilePromiseProvider`](https://developer.apple.com/documentation/appkit/nsfilepromiseprovider)，一行一个：

- `fileType` 取文件自己的类型，认不出用 `public.data`；文件夹用 `public.folder`。文档要求类型属于 data 或 directory，所以文件夹也可以。
- [`fileNameForType`](https://developer.apple.com/documentation/appkit/nsfilepromiseproviderdelegate/filepromiseprovider(_:filenamefortype:)) 只返回清理过的名字，要立刻返回，不能发请求。
- [`operationQueue(for:)`](https://developer.apple.com/documentation/appkit/nsfilepromiseproviderdelegate/operationqueue(for:)) 给一个后台队列。不实现就用主队列，会卡住界面。
- [`writePromiseTo`](https://developer.apple.com/documentation/appkit/nsfilepromiseproviderdelegate/filepromiseprovider(_:writepromiseto:completionhandler:)) 在松手之后才被调用。这时才建任务、出现传输条，拖动途中不发请求。最后一步移动放在 `NSFileCoordinator` 里做。它不在主线程上，别在里面直接改界面状态。
- 在传输条上取消，就用 `CocoaError(.userCancelled)` 结束这个承诺。
- SwiftUI 的 `onDrag` 只能给 `NSItemProvider`，所以要用一层 `NSViewRepresentable` 发起拖动。移动超过 5 pt 才算拖，否则照常是点击。

拖影是一行 128 pt 宽的文件（`treeFileDragging`），原来那行降到 45%。

依据：Orca 客户端同一台服务器的分块读也是同时 2 个，`src/shared/remote-runtime/rpc/runtime-rpc-call-queue.ts:14`、`:144-145`；先写临时文件再改名、从不覆盖，`src/main/ipc/filesystem/downloads/filesystem-download-promotion.ts:11-14`、`:82-114`。

### 1.14 传输条和状态

传输条在抽屉底部，有传输时才出现。每次拖放或下载占一行，44 pt 高；最多同时露出 3 行，再多就滚动。

一行从左到右：方向图标、名字、百分比、`×`，名字下面是 2 pt 的进度条。一次传多个文件时，名字写 `3 files`；传文件夹时写文件夹名。

```mermaid
stateDiagram-v2
    [*] --> Queued
    Queued --> Preparing
    Preparing --> Running
    Running --> Finishing
    Finishing --> Done
    Preparing --> Failed
    Running --> Failed
    Finishing --> Failed
    Failed --> Queued: Retry
    Queued --> Cancelled
    Preparing --> Cancelled
    Running --> Cancelled
    Done --> [*]
    Cancelled --> [*]
```

| 状态 | 在做什么 | 传输条 | symbol |
|---|---|---|---|
| Queued | 等空位。每台服务器同时传 2 个 | 空进度条，没有百分比 | — |
| Preparing | 清点文件、查重名、建文件夹 | 同上 | — |
| Running | 传字节 | 百分比和进度条，`×` 取消 | `transferRow`、`transferUpload` |
| Finishing | 上传在提交，下载在改名 | 停在 99%，`×` 不可点 | — |
| Done，下载 | | 勾和 `Reveal in Finder`，点整行都有效。8 秒后收起，指针停在上面就不收 | `transferDone` |
| Done，上传 | | 勾和满格的进度条，2 秒后收起 | — |
| Failed | | 红色图标、原因、Retry、`×`。不会自己消失 | `transferFailed` |
| Cancelled | 停止请求，删掉临时文件 | 立刻收起 | — |

- **进度按字节算。** 只有下载文件夹例外：列表里没有大小，按完成的文件数算，正在传的文件按比例折算。
- **断线先等 30 秒。** 进度条停在原处，按 `ReconnectBackoff` 重连。连上后，下载从断点继续，前提是文件没变；上传从 0 重传当前文件。30 秒没连上就是 Failed。
- **Retry 只补没完成的部分。** 文件夹里已经传完的不再传。
- **关抽屉、换会话、换项目都不影响传输。** 传输条跟着服务器走，打开这台服务器上的任何目录都能看到。
- **退出 App 会取消全部传输。** 服务器随断线清掉暂存；本机的临时文件在系统临时目录里。
- **跳过的符号链接要说出来。** 上传完成时，第二行写 `2 links skipped`，停 8 秒；下载时放在 tooltip 里。
- **VoiceOver** 读成一句，例如 `Uploading release-notes.md, 36 percent`。每 10% 播报一次。

### 1.15 大小限制和错误处理

| 项 | 上限 | 来源 |
|---|---|---|
| 单个文件上传 | 2 GiB | Orca 桌面端给自己定的，照用。50 MiB 以上走直写上传 |
| 一次上传的总量 | 8 GiB | 同上 |
| 单个文件下载 | 只看本机剩余空间 | 服务端不限 |
| 同时传输 | 每台服务器 2 个 | 暂存上传每条连接最多 2 个 |
| 上传的一块 | 384 KiB，网慢时降到 64 KiB | 见下 |

依据：`src/main/ipc/runtime-transfers/runtime-import-limits.ts:1-3`、`src/shared/file-write/staged-file-save.ts:24-35`。

**传输要用自己的连接。** `WebSocketRpcClient` 一次写超过 8 秒就断开整条连接（`Sources/OrcaProtocol/Transport/WebSocketRpcClient.swift:301-319`）。384 KiB 的一块编码后约 699 KB，上行低于 0.7 Mbit/s 左右就可能触发，和会话共用连接会把会话一起断掉。端口转发已经是单独一条连接，照它写：`Sources/ForcasCore/Connection/HostConnection.swift:97-100`、`Sources/ForcasCore/Ports/PairedPortTunnel.swift:41-45`。

**块大小跟着网速走。** 从 64 KiB 开始，一块不到 1 秒传完就翻倍，超过 3 秒就减半，最大 384 KiB，和 Orca 的客户端一致。服务器一帧最多收 1 MiB，超过会关掉整条连接（`src/shared/remote-runtime/remote-runtime-memory-limits.ts:9-10`）。

| 情况 | 怎么知道 | 文案 | Retry |
|---|---|---|---|
| 30 秒没连上 | 连接状态 | `Connection lost` | 有 |
| 文件在传输中变了 | 1.12 和 1.13 的核对 | `File changed` | 有，从 0 开始 |
| 源文件没了 | 读取失败 | `File not found` | 无 |
| 目标文件夹没了 | `The folder to upload into no longer exists` | `Folder not found` | 无 |
| 没有权限 | `Permission denied` 或 `Access denied` | `No permission` | 无 |
| 本机空间不够 | 下载前检查，或写入失败 | `Not enough space` | 有 |
| 超过 2 GiB | 传之前比较 | `Over 2 GB` | 无 |
| 服务器的盘不能安全创建文件 | `this drive can't create files safely` | `Drive not supported` | 无 |
| 服务器忙 | `staged_save_limit` | 不提示，留在队列里 | — |
| 其他 | | `Upload failed`、`Download failed` | 有 |

文案都不超过一行：有 Retry 时能放 100 pt，没有时 128 pt。服务器的原话放在 tooltip 里。

原话的出处：`src/main/runtime/files/staged-file-save-commands.ts:33`、`src/main/filesystem/local-file-io/filesystem-create-path.ts:77-96`、`src/shared/file-access/local-file-access.ts:15-16`、`src/main/runtime/files/staged-file-saves.ts:80-87`。

### 1.16 安全边界

- **服务器给的名字不可信。** 下载时去掉 `/`、`\`、控制字符和 Unicode 方向控制符，拒绝 `.` 和 `..`，长度不超过 255 字节。清理后的路径必须还在目的地里面。
- **APFS 默认不分大小写。** 服务器上的 `README` 和 `readme` 下载到同一个文件夹时，第二个存成 `readme copy`。
- **从不跟随符号链接**，上传和下载都一样。
- **从不覆盖。** 只有 `Download to…` 的系统面板可以替换，由用户当场确认。
- **不删服务器上的文件**，自己的临时文件除外。取消文件夹上传时，已经传完的留在原处。
- **下载的文件打上隔离标记**（[`quarantineProperties`](https://developer.apple.com/documentation/foundation/urlresourcevalues/quarantineproperties)），第一次运行时由 macOS 检查。下载完只提供 `Reveal in Finder`，不自动打开。
- **敏感文件可以下载**，这是用户自己选的，但和预览一样不进缓存（`Sources/ForcasCore/Workspace/RemoteFileCache.swift:7-21`）。
- **日志和 signpost 里不写**文件名、路径、内容。
- **直写上传会短暂留下痕迹。** 临时文件就在用户的文件夹里，上传期间 `git status` 能看到。失败或取消时用 `files.delete` 删掉；断线就等重连后再删。

### 1.17 传输的 Swift 落点

| 位置 | 内容 |
|---|---|
| `Sources/OrcaProtocol/Clients/OrcaFileTransfer.swift`（新） | 分块下载、暂存上传、直写上传。只依赖 `OrcaUnaryRpcTransport`，用回调报进度。结构照 `Sources/OrcaProtocol/Wire/OrcaChatUpload.swift:40-89` |
| `Sources/ForcasCore/Workspace/FileTransferPlan.swift`（新） | 纯函数：落点、命名、清理名字、块大小、上限、错误文案 |
| `Sources/ForcasCore/Workspace/FileTransferStore.swift`（新） | 每台服务器一个队列和状态机，自己管连接。不能放进 `WorkspaceExplorer`：它一换目录就取消全部任务（`Sources/ForcasCore/Workspace/WorkspaceExplorer.swift:229-266`） |
| `Sources/ForcasCore/Connection/HostConnection.swift` | 照 `portTunnel` 加一个开传输连接的方法 |
| `Sources/Forcas/Files/FileMenu.swift`、`TransferStrip.swift`、`FilePromiseDrag.swift`（新） | 菜单、传输条、拖出。只负责画和转发 |
| `Sources/Forcas/Files/FileTree.swift` | 页头图标 `:93-126`；行的右键、拖入、拖出 `:182-249`；底部放传输条 |
| `Sources/Forcas/Window/IslandWindowController.swift:476-484`、`Sources/Forcas/Window/CompanionFrame.swift:156-157` | 右键现在只认侧栏的行，要加上文件行和菜单位置 |
| `Config/Info.plist.template:44-45` | 下载文件夹的用途说明现在只提到打开那里的项目，要补上保存下载的文件 |
| `Sources/Forcas/Resources/Assets/` | 复制 1.3 的四个传输图标。勾和感叹号用系统的 `checkmark`、`exclamationmark.circle`，和 App 其他地方一致 |

测试放在 `Tests/OrcaProtocolTests` 和 `Tests/ForcasCoreTests`，用假的 transport，不需要界面：

- 下载：两块乱序返回，中途文件变了，0 字节，超过 4 GiB 的偏移，断线后续传。
- 暂存上传：偏移连续，失败时调用 `files.saveAbort`，提交没有回音的三种结果。
- 直写上传：任何一块出错都换新的临时文件从 0 开始，临时文件会被删掉。
- 命名：`a copy.md`、`a copy 2.md`、没有扩展名、点开头的文件、只有大小写不同的名字。
- 恶意名字：`../x`、`a/b`、`.`、控制字符、300 字节。结果都不能跑出目的地。
- 队列：同时 2 个，每个状态下取消，Retry 不重传已完成的文件，换项目不取消。
- Finder：`localRoot` 为空时没有 Finder 动作；`.app` 只能 Reveal。

---

## 2. Bot Items

### 2.1 Orca 桌面端长什么样

| 部分 | 内容 | 依据 |
|---|---|---|
| 入口 | 右侧栏的 Home 标签，角标是没有 Snooze 的 Needs you 数量 | `src/renderer/src/components/right-sidebar/activity-bar/right-sidebar-default-activity-items.ts:54`、`src/shared/bots/bot-item-groups.ts:208` |
| 分组 | Needs you、In progress、Waiting、Planned、Snoozed、Stale、Closed。后四组默认收起，每组先显示 5 行 | `src/shared/bots/bot-item-groups.ts:16`、`:40-57`、`:139-182` |
| 行 | 状态图标、编号、一行标题、时间、未读点、多选框；悬停出现 Done、Snooze、Cancel | `src/renderer/src/components/bots/items/BotItemRow.tsx:190-362` |
| 详情页头 | 返回 Home、标题、状态菜单、创建时间、Snooze 提示、关联芯片 | `src/renderer/src/components/bots/items/BotItemPane.tsx:180-184`、`src/renderer/src/components/bots/items/BotItemHeader.tsx:60-177` |
| 详情正文 | 描述、关闭说明、负责人、所在会话、Done means、Activity（旧的在上）、评论框 | `src/renderer/src/components/bots/items/BotItemView.tsx:315-413` |
| 状态图标 | 虚线圈、半满黄圈、半满灰圈、橙点、绿勾、带斜线的圈，都是 10 px | `src/renderer/src/components/bots/items/BotItemStatusIcon.tsx:9-89` |

桌面端是一套完整的任务管理界面。抽屉只取其中“看一眼、点进关联、顺手回答”这三件事。

### 2.2 接口

| 接口 | 作用 | 抽屉 |
|---|---|---|
| `bots.items.owner.list` | 一个 Bot 的事项 | **用**，列表 |
| `bots.items.owner.show` | 一条事项和它的活动 | **用**，详情 |
| `bots.items.owner.comment` | 用户的评论或答案 | **用**，只用来作答 |
| `bots.items.owner.mark` | 标记单条已读 | 第二步再用 |
| `bots.items.owner.opened` | 把整个 Bot 标成已读 | 不用。只看了一条，不该清掉其余的未读 |
| `bots.items.owner.status`、`snooze`、`reassign` | 改状态、推迟、转派 | 不用 |
| `bots.items.list`、`show` | 给 Bot 和 CLI 读 | 不用 |
| `bots.items.add`、`set`、`comment`、`done`、`cancel`、`link`、`reassign` | 给 Bot 写 | 不用 |

依据：

- 参数：`src/shared/rpc-contract/bots-items-params.ts:163-187`（list）、`:190-199`（show）、`:203-229`（comment）、`:233`（status）、`:246`（snooze）、`:257`（reassign）、`:269`（opened）
- 处理函数：`src/main/runtime/rpc/methods/bots-items-owner-reads.ts:77-167`（list）、`src/main/runtime/rpc/methods/bots-items-owner-methods.ts:55-95`（show）、`:180`（opened）、`:201`（mark）、`src/main/runtime/rpc/methods/bots-items-owner-comment.ts:20-101`（comment）
- 给 Bot 用的列表：`src/main/runtime/rpc/methods/bots-items.ts:53-94`

**连接方式决定能不能用。** 配对后的 WebSocket 被当成用户本人，可以调用。本机 Unix socket 被当成 agent，会被拒绝，提示 “Only your owner changes items this way, in Orca.”。Forcas 平时会从 Unix socket 升级到 WebSocket；万一没升级成功，就隐藏 Items。

依据：`src/main/runtime/rpc/callers/rpc-caller-identity.ts:20-22`、`src/main/runtime/rpc/methods/bots-caller-gates.ts:9-13`、`src/main/runtime/rpc/methods/bots-items-owner-person.ts:40-58`；Forcas 侧 `Sources/ForcasCore/Connection/HostConnection.swift:48-51`、`Sources/ForcasCore/Store/ForcasStore.swift:656`。

### 2.3 列表数据

```jsonc
// 请求 bots.items.owner.list
{ "botId": "<botId>", "summary": true }

// 返回（值为示意，只列抽屉用到的字段；items 只写了一条）
{
  "items": [{
    "uid": "<uid>", "number": 12, "title": "Ship the scroll fix",
    "status": "needs_you",
    "question": {
      "eventId": "e41",
      "text": "…",                       // 有 decisions 时不要画它，见 2.10
      "decisions": [{
        "question": "Which changes go out today?",
        "replies": [
          { "label": "Scroll fix only", "detail": "48 tests pass", "recommended": true },
          { "label": "Wait until Friday", "recommended": false }
        ]                                 // 多选题另有 "multi": true
      }]
    },
    "wait": null,                         // Waiting 时是 { "text": "CI", "at": 1766380000000 }
    "links": [
      { "kind": "dispatch", "ref": "ctx_1", "latest": null, "title": "Scroll tests",
        "state": "completed", "agent": "codex",
        "startedAt": 1766380000000, "settledAt": 1766385000000, "pr": null },
      { "kind": "pr", "ref": "acme/app#42",
        "pr": { "shown": true, "ref": "acme/app#42", "number": 42, "state": "open",
                "url": "https://github.com/acme/app/pull/42" } }
    ],
    "snoozedUntil": null,
    "lastEventId": "e41", "othersLastEventId": "e41",
    "lastActivityAt": 1766390000000
  }],
  "counts": { "needs_you": 1, "working": 2, "waiting": 1, "planned": 2, "done": 2, "canceled": 1 },
  "seenEventId": "e38"
  // 还有更早的已关闭事项时才出现："nextClosedCursor": "1766000000000:7"
}
```

**分页**：未完成的事项一次给全，只有已关闭的分页。第一次返回最近 50 条已关闭的，50 也是单页上限。`Show More` 带上 `closedOnly: true` 和 `closedCursor` 再读一页，没有 `nextClosedCursor` 就不显示它。远程主机首次加载太慢时，可以用 `closedLimit` 调小。

**单独读几条**：`uids` 最多 100 个，只返回这些事项和计数。返回里缺的就是已经删除的。

**状态**：

| 线上值 | Orca 的名称 | Forcas 文案 | 图标 |
|---|---|---|---|
| `needs_you` | Needs you | Needs You | 6 pt 实心琥珀点 |
| `working` | In progress | In Progress | 8 pt 空心琥珀环，和 Working 一样呼吸 |
| `waiting` | Waiting | Waiting | 12 pt 灰色时钟 |
| `planned` | Planned | Planned | 8 pt 细灰环 |
| `done` | Done | Done | 12 pt 灰色勾 |
| `canceled` | Canceled | Cancelled | 12 pt 灰色带斜线的圈 |

**关联**（`links`）：

| `kind` | `ref` | 其他字段 |
|---|---|---|
| `dispatch` | Worker 的派发 id | `latest`（接力后最新的一个）、`title`、`state`、`agent`、`startedAt`、`settledAt`、`report`、`pr`、`neverStarted` |
| `pr` | `owner/repo#42` | `pr`：编号、网址、状态（`open`、`draft`、`merged`、`closed`）。工作在别的服务器上时可能只有 `shown: false` |
| `url` | 网址 | `issue`：GitHub issue 的标题和开关状态 |
| `file` | 路径，Bot 写的原文 | 无 |
| `automation` | 自动化 id | `name`、`active`、`wakesAt` |

Worker 的 `state` 有 `working`、`completed`、`failed`、`stopped`、`unknown`、`missing`。最后两个只表示读不到或记录没了，不能当成成功或失败。

**Snoozed 和 Stale 不是状态**，是客户端算出来的：`snoozedUntil` 晚于现在就是 Snoozed；Planned、In progress、Waiting 超过设定天数（默认 5 天）没动静，也没有进行中的工作，就是 Stale。

依据：

- 类型：`src/shared/bots/bot-items.ts:9-16`（状态）、`:64-77`（上限）、`:86-92`（Worker 状态）、`:123-141`（PR）、`:145-184`（关联）、`:282-317`（事项）
- 推导：`src/shared/bots/bot-items.ts:371`（Snoozed）、`:380`（活动时间）、`:396`（Stale）；名称 `src/shared/bots/bot-item-status-name.ts:6-35`
- `summary` 去掉的字段：`src/main/bots/bot-item-views.ts:54`、`:56`、`:70`；计数：`src/main/bots/bot-items-reads.ts:119-148`

### 2.4 详情数据

```jsonc
// 请求 bots.items.owner.show：最近 50 条活动
{ "item": "<uid>", "newest": true }

// 返回：item 和列表里的一样，另外多出 doneMeans、waitingAsk 等
{
  "item": { "uid": "<uid>", "number": 12, "doneMeans": "…", "waitingAsk": "e41" },
  "events": [
    { "id": "e41", "kind": "commented", "actor": { "kind": "bot", "botId": "…", "chatId": "…" },
      "data": { "text": "…" }, "at": 1766390000000 }
  ],
  "earlierCursor": "e12"                  // 还有更早的才出现，作为 before 传回去翻页
}
```

`events` 按时间从旧到新排列，抽屉倒过来画。`after` 参数用来只取某条之后的变化。

| 事件 | `data` 里有什么 | 抽屉怎么画 |
|---|---|---|
| `made` | `title`、`status`、`links?` | `Added by you · 2h` 或 Bot 的名字 |
| `status` | `from`、`to`、`note?`、`cause?` | 新状态和时间。`note` 是等待内容或关闭原因，写在下一行 |
| `commented` | `text`、`images?`、`answers?` | 谁、时间，下面是正文 |
| `linked` | `links`，如 `pr:acme/app#45` | `PR #45 linked · 40m`。只关联了 Worker 的不画，由下一行代替 |
| Worker 开始和结束 | 不是事件，来自关联里的 `startedAt`、`settledAt` | `Resume UI test started · 26m` |
| `wait_ended` | 等待的自动化结束了 | 声明能力后再画 |
| `edited`、`reassigned`、`snoozed`、`unsnoozed` | — | 不画 |

`status` 带 `cause: "answer"` 时，说明这次变化来自用户的回答。同一时刻已经有那条评论，不再单独画一行。

依据：`src/shared/bots/bot-items.ts:218-229`（种类）、`src/main/bots/bot-items-edits.ts:71`（made）、`src/main/bots/bot-items-writes.ts:95`（status）、`:127`（linked）；桌面端的合并规则 `src/shared/bots/bot-item-activity.ts:147-164`、`:190-219`。

### 2.5 实时刷新

Orca 用一条 `botsChanged` 通知变化。通知里不带事项内容，收到后要重新读。

| 字段 | 含义 | 抽屉怎么用 |
|---|---|---|
| `botIds` | 变了的 Bot。没有就是全部 | 不含当前 Bot 就忽略 |
| `kinds` | 变化种类。没有就是任何变化 | 只看 `items`、`workers`、`automations` |
| `kindBots` | 每种变化各自的 Bot | 有就优先于 `botIds` |
| `itemUids` | 按 Bot 列出变了的事项 | 用 `uids` 只读这几条 |
| `namesItems` | 主机支持按 `uids` 读 | `workers` 变化时，只重读关联了 Worker 的行 |
| `needsYou` | 每个 Bot 的 Needs You 数量，不含 Snoozed | 切换控件上的琥珀点 |

规则：

- **列表整个重读**：没有 `kinds`、出现不认识的种类、`items` 变化但没点名，或 `workers` 变化但没有 `namesItems`。
- **详情重读**：`items`、`workers`、`automations` 任何一种涉及当前 Bot。
- **抽屉关着，或停在 Files 时不读。** 只记下“已过期”，切回 Items 再读。
- 通知可能很密。先合并，再发请求。

依据：

- 类型：`src/shared/bots/bot-change-scope.ts:9-21`、`:38-55`；`src/shared/remote-runtime/session-graph/runtime-client-events.ts:83`
- 哪些要重读：`src/shared/bots/bot-items-notice-parts.ts:17-46`；桌面端详情 `src/renderer/src/components/bots/items/use-bot-item-view.ts:112-194`
- Forcas 的接入点：`Sources/ForcasCore/Store/ForcasStore.swift:857-860`，这里已经在处理 `botsChanged` 和 `needsYou`

### 2.6 能力声明

**Forcas 要向 Orca 声明的**（加在 `Sources/OrcaProtocol/Wire/OrcaClientCapabilities.swift:16-34`）：

| 能力 | 不声明会怎样 | 什么时候加 |
|---|---|---|
| `bots.item-waiting.v1` | Waiting 被改写成 In progress | 和 Waiting 的界面同一个改动 |
| `bots.persistent-needs-you.v1` | 超过设定天数（默认 5 天）的 Needs You 不计数，琥珀点会和列表对不上 | 同上 |
| `items.wait-ended.v1` | 收不到 `wait_ended` | 画出这个事件时 |
| `bots.item-reassign.v1` | 收不到 `reassigned` | 不加，抽屉不画它 |

Forcas 现在一个都没声明。原则是**先能画，再声明**，否则会收到自己不认识的内容。新增的能力要写进 `Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md`。

**Forcas 要检查 Orca 有没有的**：

| 能力 | 没有时 |
|---|---|
| `bots.items.v1` | 不显示 Items，只留 Files |
| `bots.item-comment-question-id.v1` | 能看问题，不能作答。显示 `Update Orca to answer` 和 `Open` |
| `bots.item-comment-request-id.v1` | 提交时不带 `requestId`，失败后不自动重试 |

旧主机遇到不认识的评论字段会直接报错，所以一定要先查再带。主机能力只在完整的 `status.get` 里返回，`probe: true` 不含。Forcas 连接时用的是 `probe`（`Sources/ForcasCore/Store/ForcasStore.swift:588`、`:737`），要像 `Sources/ForcasCore/Chat/Composer/ChatModelService.swift:128` 那样另读一次。

依据：

- 能力定义：`src/shared/bot-runtime-capabilities.ts:30`、`:43`、`:48`、`:92`、`:95`、`:99`、`:163`
- 改写逻辑：`src/main/runtime/rpc/methods/bots-items-waiting-compat.ts:14-31`、`:33-42`、`:49-71`；旧计数 `src/main/runtime/rpc/methods/bots-list-facts.ts:10-18`
- `probe`：`src/main/runtime/rpc/methods/host-management/status.ts:22-31`

### 2.7 裁剪清单

| 保留 | 刻意不搬 |
|---|---|
| 状态图标 | 分组标题、折叠分组、每组的 Show more |
| 标题，最多两行 | 行内编号（放进 tooltip 和详情） |
| 一行要点：进行中的 Worker 数、等什么、最新的 PR、时间 | 描述、负责人、所在会话、创建人 |
| `Open` 和 `All` 两档过滤 | 搜索，按会话、按人筛选 |
| Done means，最多四行 | 状态菜单，悬停按钮 Done、Snooze、Cancel |
| Needs You 的问题和选项，直接作答 | 普通评论框、附件、技能选择 |
| Links：Worker、PR、文件、网页 | PR 的检查与评审状态，Linear、GitHub issue 详情，自动化 |
| Activity：评论、状态、Worker、关联 | 修改记录、转派、Snooze 记录 |
| `Open in Orca` 图标 | 新建事项、多选、批量操作、转派 |

判断标准只有一条：不打开 Orca 也想马上知道，或马上要做的，才留下。其余都从 `Open in Orca` 进去。

### 2.8 列表规格

- **切换控件**：只在 Bot 会话里出现，占 44 pt 页头。轨道 120 × 28，滑块高 24。有 Needs You 时，`Items` 旁有一个 6 pt 琥珀点，不显示数字，tooltip 是 `1 needs you`。每个 Bot 记住上次停在哪一边。Project 和 Term 没有切换，只有文件树。
- **过滤**：`Open 6`、`All 9`，行高 32。选中的一档只靠字重和墨色区分，不加底色。
- **顺序**：Needs You、In Progress、Waiting、Planned，每种内部按最近活动排。`All` 在后面接已关闭的。不写分组标题，也不单列 Stale，久没动静的自然排在后面。
- **行**：内边距 8，图标槽 12，间隔 8。标题 12 pt，最多两行，只有 Needs You 和未读用 Medium。下面一行 10 pt 要点，高 16，数字等宽。
- **要点**：`2 workers · PR #45 · 12m`。
  - Worker 只数 `state` 为 `working` 的，同一条接力链算一个。
  - PR 来自 `pr` 关联、Worker 自带的 PR 和 PR 网址，去重后只留最新一个。
  - Waiting 时先写在等什么：`CI · PR #41 · 2h`。写不下就先截断它，PR 和时间不截。
- **编号**放在 tooltip：`#12 · Needs You · Updated 12:41`。
- **Snoozed**：不进 `Open`，也不亮琥珀点。`All` 的数字是 `counts` 之和，所以 `All` 里要列出它们：排在未完成之后、已关闭之前，用灰色图标。原型没有画这一种。
- **空状态**：只写 `No open items`。
- **数字口径**：`Open` 数本地过滤后的行数，不要用 `counts`。

### 2.9 详情规格

在抽屉里原地推进，不开新窗口。从上到下，各块间隔 16 pt，没有内容的块整块不显示。

| 区块 | 规格 |
|---|---|
| 页头 | `← Items`，Esc 也能返回；右边是状态胶囊 |
| 标题 | 13 pt Medium，最多三行。下面是 `#18 · 12m` 和 `Open in Orca` 图标 |
| Done means | 最多四行 |
| 问题 | 只在有问题等着时出现，见 2.10 |
| Links | 顺序：Worker、PR、文件、网页。先显示 5 个，其余收进 `+N` |
| Activity | 新的在上，最多先读 50 条。问题已经画在上面，这里不重复 |

**外形分工**：圆角 8 的方形芯片可以点，胶囊只表示状态。

**Links 点击**：

| 类型 | 点击 | 说明 |
|---|---|---|
| Worker | 在中间栏打开 | 用 `latest ?? ref` 拼成 `dispatch:<id>`，走 `orchestration.partyLocation`，需要恢复终端时走 `partyOpen`。`neverStarted` 的不能点 |
| PR、网页 | 默认浏览器 | 只允许 `http` 和 `https` |
| 文件，相对路径 | 中间栏预览，走远程缓存 | 从 Bot 文件夹算起。含 `..`、以 `/`、`~` 或盘符开头的不算相对路径。结尾可能带 `:行号`，先去掉再打开 |
| 文件，绝对路径 | 先问 Orca 它在哪 | `files.resolveTerminalPath`，带 `crossWorkspace: true`、`existenceOnly: true`。只有落在 Bot 文件夹里才打开，否则提示它在 Bot 文件夹之外，并给出 `Open in Orca` |

Worker 芯片右侧的状态：`working` 是琥珀环，`completed` 是灰色勾，`failed` 和 `stopped` 是灰色带斜线的圈，`unknown` 和 `missing` 不画图标。原型只画了前两种，也没有画 `+N`。

`Open in Orca` 用链接 `orca://bot/<botId>?botItem=<number>` 直达这一条。现有的 `openOrca()` 只能打开 App 和当前会话，到不了具体事项。

依据：

- Worker：`src/main/runtime/rpc/methods/orchestration/caller-show.ts:124`、`:134`；Forcas 已有 `Sources/ForcasCore/Chat/Workers/WorkerNavigation.swift:6-29` 和 `Sources/OrcaProtocol/Wire/WorkerLink.swift:17-20`，但本机 Worker 目前会跳去 Orca（`Sources/ForcasCore/Chat/Workers/WorkerNavigation.swift:46-52`），要改成留在中间栏
- 文件只限 Bot 文件夹：桌面端 `src/renderer/src/components/bots/items/bot-item-file-open.ts:1-2`、`:56-60`；移动端 `mobile/src/bots/items/bot-item-file-open.ts:47-49`、`mobile/src/bots/items/bot-item-file-resolve.ts:11-51`
- 链接顺序与命名：`src/shared/bots/bot-item-link-rows.ts:130-144`、`src/shared/bots/bot-item-link-order.ts:9`、`src/shared/bots/bot-item-link-names.ts:110-112`（同仓库写 `#45`，其他仓库写 `owner/repo#45`）
- 深链接：`src/shared/bot-deep-link.ts:53-97`；Forcas 现状 `Sources/Forcas/Window/CompanionUI.swift:302-313`

### 2.10 作答

**先确定在回答哪个问题：**

1. 问题编号取 `waitingAsk`；没有就取 `question.eventId`，且状态必须是 `needs_you`。
2. 两者不一致时，`question` 不是正在等的那一个。到 `events` 里找 `waitingAsk` 那条评论，读它的 `data.ask`；找不到就只给 `Open in Orca`。
3. 有 `decisions` 就画选项，**不要再画 `question.text`**，它已经把选项拼成了一段文字。
4. 没有 `decisions` 就是一段话的提问，只显示输入框。

同一个问题在两处的字段名不一样，解析时要统一：

| 内容 | 事项的 `question` | 事件的 `data.ask` |
|---|---|---|
| 问题 | `decisions[].question` | `questions[].prompt` |
| 选项 | `decisions[].replies[]` | `questions[].options[]` |
| 推荐项 | 选项上的 `recommended: true` | 问题上的 `recommended`，值是选项序号 |
| 多选 | `multi` | `multi` |
| 问题前的说明 | `gist`，只有第一行 | `context`，全文 |

**界面**：每个选项一行，最少 44 pt，带数字序号。推荐项在说明前写 `Recommended`，但不预先选中。最后是 `Something else…`。选了才能按 `Submit`。

**提交**：

1. 先重读一次 `show`，确认问题没变，事项没关。
2. 调用 `bots.items.owner.comment`：

```jsonc
{ "item": "<uid>", "text": "Scroll fix only", "questionId": "e41", "requestId": "<本次作答的固定 id>" }
// 返回 { "eventId": "e42" }
```

3. 成功后事项回到 In Progress，Bot 会自动收到答案并继续。Forcas 不用再发消息。

`text` 的写法：

| 情况 | 写法 |
|---|---|
| 单选 | 选项的 `label` 原文 |
| 自己输入 | 输入的文字 |
| 多选 | 选中的 `label`，按选项顺序，用英文逗号加一个空格连接 |
| 多个问题 | 每题一行：`问题的第一行 → 答案`，最后一次发出 |

一次最多 5 个问题，每题最多 8 个选项。

**出错时**：

| 情况 | 界面 |
|---|---|
| `item_changed`：Bot 换了问题 | 重读，显示 `Question changed`，不保留原来的选择 |
| `item_closed`：事项已关闭 | 重读，问题消失 |
| `not_found`：事项已删除 | 回到列表 |
| 发送失败或断线 | 保留选择，用**同一个** `requestId` 重试，不会答两次 |
| 主机太旧 | `Update Orca to answer` 和 `Open` |

和中间栏的问题卡片是同一张表单，SwiftUI 里应该共用。抽屉只有 208 pt 宽，文案用短版：

| 抽屉 | 中间栏 `blocks/decision-cards.elyx` | 抽屉文案 / 中间栏文案 |
|---|---|---|
| `itemQuestion` | `taskItemCard` | 相同 |
| `itemQuestionChosen` | `taskItemChosen` | 相同 |
| `itemQuestionSending` | `taskItemSubmitting` | `Submitting…`，相同 |
| `itemQuestionChanged` | `taskItemUpdated` | `Question changed` / `The question changed. Choose again.` |
| `itemQuestionOlderHost` | `taskItemOlderHost` | `Update Orca to answer`、`Open` / `Update Orca to answer here.`、`Open in Orca` |
| 没有单独画 | `taskItemMultiple`、`taskItemMultipleNext` | 照中间栏：`1 of 2`、`Back`、`Next` |

依据：

- 问题结构：`src/shared/bots/bot-item-question-view.ts:5-13`、`src/shared/bots/bot-item-ask.ts:11-17`（上限）、`:112-123`（`text` 含选项）、`:125-128`（选项类型）
- 该回答哪个：`src/shared/bots/bot-item-question-answers.ts:246-248`、`:313-316`
- `text` 写法：`src/shared/bots/bot-item-ask.ts:154-162`、`:241-252`、`src/shared/bots/bot-item-answer-lines.ts:91-99`
- 拒绝与去重：`src/main/bots/bot-item-slack-answer-sql.ts:28-46`、`src/main/bots/bot-items-owner.ts:75-78`；答完后的状态变化 `src/main/bots/bot-items-owner.ts:132-139`
- 移动端也先重读再发：`mobile/src/bots/items/MobileBotNeedsYouAnswers.tsx:161-177`

### 2.11 Swift 落点

| Target | 新增或改动 |
|---|---|
| `OrcaProtocol` | 事项、关联、事件、问题的类型。解析要宽容：坏掉的一行只丢自己，不认识的 Worker 状态当 `unknown`。`BotItemsClient` 封装 list、show、comment。能力常量 |
| `ForcasCore` | `BotItemsStore`：按主机和 Bot 保存列表、详情、过期标记，只放内存。每个 Bot 上次停在 Files 还是 Items。从 `Sources/ForcasCore/Store/ForcasStore.swift:857-860` 接通知 |
| `ForcasChatUI` | 问题表单，供会话卡片和抽屉共用。只通过回调提交，不依赖 `ForcasCore` |
| `Forcas` | `Sources/Forcas/Files/DrawerTabs.swift`、`Sources/Forcas/Items/ItemList.swift`、`Sources/Forcas/Items/ItemDetail.swift`。只负责画，不发 RPC |

图标：除 1.3 的两个事项图标外，再从设计稿复制 `git-pr`。铅笔用 App 已有的 `pencil`，勾用系统的 `checkmark`。

现在的缺口：

- 已经会读 `bots.items.owner.show`，但只留 4 个字段，选项被丢掉：`Sources/ForcasCore/Chat/Workers/BotItemQuestions.swift:28-34`、`Sources/OrcaProtocol/Wire/BotItemNote.swift:103-117`
- 会话里的问题卡片只有 `Open in Orca`：`Sources/ForcasChatUI/Transcript/BotQuestionCard.swift:73`
- Needs You 数量已经有了，琥珀点直接用：`Sources/ForcasCore/Bots/BotRoster.swift:22`、`:89`
- 已读信息（`itemsSeen`、`itemActivityMarks`）随 `bots.list` 下发，Forcas 没有解析：`src/main/runtime/rpc/methods/bots-list.ts:50-51`

**已读**分两步做。第一版只在内存里记住看过哪些。第二版在打开详情时调用 `owner.mark`，只标这一条。

### 2.12 测试

放在 `Tests/ForcasCoreTests` 和 `Tests/OrcaProtocolTests`，不需要界面：

- `FileKind`：1.3 的每一行，大小写，`Makefile`、`LICENSE`，多重扩展名，没有扩展名。
- 解析：缺字段、未知状态、未知 Worker 状态、`shown: false` 的 PR、坏掉的一行。
- 列表：排序、Snoozed 过滤、`Open` 和 `All` 的数字、Worker 去重、PR 去重。
- 刷新：2.5 的每条规则，以及抽屉关着时不发请求。
- 作答：`waitingAsk` 与 `question` 不一致，`text` 的四种写法，重试时 `requestId` 不变，三种错误码。
- 链接：`..`、`~`、绝对路径、非 `http` 网址都不会打开。

已有的 `Tests/ForcasCoreTests/BotItemQuestionTests.swift` 和 `Tests/ForcasChatUITests/BotQuestionTests.swift` 可以直接扩展。

---

## 3. 原型文件

全部是新文件，都在 `design/elyx/` 下。

| 文件 | 导出的 symbol |
|---|---|
| `tokens/file-icons.elyx` | `fileTint`、`gitMark`、`treeMetric` |
| `tokens/file-icons-dark.elyx` | `darkFileTint`、`darkGitMark` |
| `controls/file-icon.elyx` | 图标：`fileIcon`（文本）和 `fileIcon` 加后缀 `Folder`、`FolderOpen`、`Swift`、`TypeScript`、`React`、`JavaScript`、`Json`、`Markdown`、`Elyx`、`Shell`、`Code`、`Config`、`Image`、`Pdf`、`Video`、`Audio`、`Archive`、`Unknown`<br>图例：`fileIconLegend`、`fileIconLegendDark` |
| `controls/drawer-tabs.elyx` | `drawerTabs`、`drawerTabsQuiet`、`drawerTabsItems`、`drawerTabsItemsQuiet`（`Quiet` 是没有 Needs You 时） |
| `blocks/right-drawer-tree.elyx` | 行：`treeFile`、`treeFileHover`、`treeFileSelected`、`treeFolder`、`treeFolderOpen`、`treeFileDragging`<br>菜单：`fileMenu`、`fileMenuFolder`、`fileMenuRemote`、`fileMenuRemoteFolder`<br>传输：`transferRow`（下载）、`transferUpload`、`transferDone`、`transferFailed`<br>抽屉：`rightDrawerFiles` 和后缀 `Remote`、`Loading`、`Search`、`Error`、`Binary`、`Drop`、`DropRoot`、`Transfers`、`Downloaded`、`TransferFailed`、`DragOut`；`rightDrawerBotFiles` 和后缀 `Selected`、`Remote` |
| `blocks/bot-items-drawer.elyx` | 图标：`itemMark`（Needs You）和后缀 `Progress`、`Waiting`、`Planned`、`Done`、`Cancelled`<br>胶囊：`itemPill` 和同样五个后缀<br>行：`itemRow` 和后缀 `Hover`、`Progress`、`Waiting`、`Planned`、`Done`、`Cancelled`<br>其他：`itemFilter`、`itemFilterAll`、`itemShowMore`<br>抽屉：`rightDrawerItems`、`rightDrawerItemsAll`、`rightDrawerItemsEmpty` |
| `blocks/bot-item-detail.elyx` | 芯片：`itemLink`、`itemLinkHover`、`itemLinkDone`、`itemLinkPull`、`itemLinkFile`<br>活动：`itemEvent`、`itemEventComment`<br>选项：`itemChoice`、`itemChoiceHover`、`itemChoiceSelected`<br>问题：`itemQuestion`、`itemQuestionChosen`、`itemQuestionSending`、`itemQuestionChanged`、`itemQuestionOlderHost`<br>抽屉：`rightDrawerItemProgress`、`rightDrawerItemNeedsYou` |
| `screens/companion-right-drawer.elyx` | 完整窗口：`companionDrawerProject`、`companionDrawerBotFiles`、`companionDrawerBotItems`、`companionDrawerBotItem`、`companionDrawerBotNeedsYou`、`companionDrawerFinder`、`companionDrawerRemoteMenu`、`companionDrawerRemoteDrop`、`companionDrawerRemoteTransfers`，以及各自加后缀 `Dark` 的深色版 |
| `resources/assets/` | 19 个 `file-type-*.svg`、`item-waiting.svg`、`item-cancelled.svg`、`download.svg`、`upload.svg`、`folder-down.svg`、`folder-up.svg`、`MATERIAL-ICON-THEME-LICENSE.txt` |

- 完整窗口是 1080 × 632：侧栏 240，中间栏 632，抽屉 208。
- Bot 画板的中间栏是占位内容，只用来看比例，不代表中间栏的最终设计。
- 引用了三个会被中间栏改动的文件：`tokens/colors.elyx`（用到的 27 个颜色在两边数值相同）、`controls/badge.elyx`、`blocks/file-drawer.elyx` 的 `centerCodePreview` 和 `centerMediaPreview`。合并后都能正常解析。18 个完整窗口里，8 个 Bot 窗口与合并前逐字节一致；10 个项目窗口只有中间一栏换成了中间栏分支的新样式，侧栏和抽屉没有变化。

---

## 4. 三分支合并清单

### 4.1 现状

| 分支 | 状态 | 与本分支的关系 |
|---|---|---|
| 左侧栏 `ZinkLu/elyx-sidebar-shell-v3` | 停在 `708aca4`，已经包含在基线里 | 没有重叠 |
| 中间栏 `ZinkLu/elyx-middle-pane-v4` | 已提交，`e7156e0` | 没有同名文件 |
| Notch `ZinkLu/elyx-notch-v4` | 还没提交，目前只有两个新文件 | 没有同名文件 |
| 右边栏 `ZinkLu/elyx-right-drawer-v4` | 只有新文件 | — |

**合并顺序**：先中间栏，再本分支（0 冲突），然后按 4.2 到 4.7 接入。

下面的行号，“基线”指 `5c089de`，“中间栏”指 `e7156e0`。中间栏再有改动时，**以 symbol 为准**。

### 4.2 `screens/companion-files.elyx`

1. 在 `import "blocks/file-drawer.elyx" as fileBlock`（`:5`）下面加：

```
import "blocks/right-drawer-tree.elyx" as trees
```

2. 替换引用：

| 原来 | 换成 | 基线 | 中间栏 |
|---|---|---|---|
| `fileBlock.fileTreeSidebar` | `trees.rightDrawerFiles` | `:119` | `:99` |
| `fileBlock.fileTreeSidebarRemote` | `trees.rightDrawerFilesRemote` | `:174` | `:154` |
| `fileBlock.fileTreeSidebarLoading` | `trees.rightDrawerFilesLoading` | `:263` | `:244` |
| `fileBlock.fileTreeSidebarBinary` | `trees.rightDrawerFilesBinary` | `:354` | `:335` |
| `fileBlock.fileTreeSidebarSearch` | `trees.rightDrawerFilesSearch` | `:423` | `:404` |
| `botFiles.botDirectory` | `trees.rightDrawerBotFiles` | 无 | `:486` |
| `botFiles.botDirectorySelected` | `trees.rightDrawerBotFilesSelected` | 无 | `:509` |

3. 在 `companionFileVideoPreview` 里删掉两处 `ico { fill[0].color … }` 和一处 `font-style: "Medium"`。图标现在自带颜色，选中也不再加粗。选中行的底色和描边留着。

新旧抽屉的图层同名，包括 Bot 目录里的 `agents`、`config`、`claude`、`memory`、`soul`，所以其余覆盖和连线都不用动。

### 4.3 `blocks/bot-directory.elyx`（中间栏新增的文件）

必须在 4.2 之后、4.4 之前做。

- 删除 `botDirectorySelected`、`botDirectory`，以及随之没人用的 `botIcon` 引用。
- **保留 `botSoulEditor`**。

### 4.4 `blocks/file-drawer.elyx`

- 删除旧的树：`fileTreeSidebarBinary`、`fileTreeSidebarError`、`fileTreeSidebarSearch`、`fileTreeSidebarLoading`、`fileTreeSidebarRemote`、`fileTreeSidebar`、`fileRow`、`folderRow`。
- 删除随之没人用的 6 个 import：`closeIcon`、`searchIcon`、`down`、`folderIcon`、`folderOpen`、`refreshIcon`。`fileVideoIcon` 和 `fileAudioIcon` 要留着，中间栏的视频和音频预览在用。
- **保留 `fileLoadingBar`**，`blocks/new-task-panel.elyx` 还在用。**保留 `centerCodePreview`** 和其他中间栏预览。

### 4.5 `flows/overview.elyx`

1. 在 `import "screens/companion-files.elyx" as filesScreen` 下面加：

```
import "screens/companion-right-drawer.elyx" as drawerScreen
```

2. 在文件末尾加。这 11 个画板放在画布最下面的两个新行：现在两边的最低点都是 17304，新行从 17528 和 18384 开始。如果中间栏之后又往下加了行，把 `top` 整体下移即可。

```
// Right drawer in a Bot chat
drawerBotFilesLight = frame : drawerScreen.companionDrawerBotFiles {
  left: 320px,
  top: 17528px,
  connections[0].label: "Items",
  connections[0].target: drawerBotItemsLight
}

drawerBotItemsLight = frame : drawerScreen.companionDrawerBotItems {
  left: 1880px,
  top: 17528px,
  connections[0].label: "Open an item",
  connections[0].target: drawerBotItemLight
}

drawerBotItemLight = frame : drawerScreen.companionDrawerBotItem {
  left: 3440px,
  top: 17528px,
  connections[0].label: "Needs You",
  connections[0].target: drawerBotNeedsYouLight
}

drawerBotNeedsYouLight = frame : drawerScreen.companionDrawerBotNeedsYou {
  left: 5000px,
  top: 17528px
}

@with-context(appearance="dark")
drawerBotItemsDark = frame : drawerScreen.companionDrawerBotItems {
  left: 6560px,
  top: 17528px
}

@with-context(appearance="dark")
drawerBotNeedsYouDark = frame : drawerScreen.companionDrawerBotNeedsYou {
  left: 8120px,
  top: 17528px
}

// Files on this Mac and on a server
drawerFinderLight = frame : drawerScreen.companionDrawerFinder {
  left: 320px,
  top: 18384px
}

drawerRemoteMenuLight = frame : drawerScreen.companionDrawerRemoteMenu {
  left: 1880px,
  top: 18384px
}

drawerRemoteDropLight = frame : drawerScreen.companionDrawerRemoteDrop {
  left: 3440px,
  top: 18384px,
  connections[0].label: "Drop",
  connections[0].target: drawerRemoteTransfersLight
}

drawerRemoteTransfersLight = frame : drawerScreen.companionDrawerRemoteTransfers {
  left: 5000px,
  top: 18384px
}

@with-context(appearance="dark")
drawerRemoteTransfersDark = frame : drawerScreen.companionDrawerRemoteTransfers {
  left: 6560px,
  top: 18384px
}
```

不接 `companionDrawerProject`。做完 4.2，它和已有的 `fileCodePreviewLight` 是同一个画面。

### 4.6 `design/elyx/AGENTS.md`

中间栏分支也在改这个文件，所以合并之后再加。以下英文可以直接粘贴。

1. 图标来源那句（`:24`），在 `Simple Icons for command brands` 后面加：

```
, the Material Icon Theme for file types
```

2. “Icon, avatar and label sizes” 表里加一行：

```
| File type icons in the right drawer | 14 × 14 with a 6 gap, in a 24 row | `treeMetric` |
```

3. “Status indicators” 里加一条：

```
- **Item marks** follow `itemMark`. Needs You and In Progress reuse the amber dot and ring. Waiting is a clock, Planned a thin ring, Done a check and Cancelled a slashed circle. Those four use `ink.tertiary` on the drawer and `ink.secondary` on a chip or pill.
```

4. 抽屉那一条（基线 `:99`，中间栏 `:119`）保留，它已经写明哪三个文件只读。在它后面加：

```
- **File tree**. Folders have no arrows. The closed or open folder icon and a 12 pt indent per level show the structure, and a click anywhere on the row toggles it. File type icons use the muted tints in `tokens/file-icons.elyx`. Color the icon and the Git letter, never the name.
- **Files and Items**. A Bot chat adds a Files and Items switch to the drawer header. Items covers the whole Bot, whichever chat is open. An amber dot on Items means one of them Needs You. Projects and Term show only files.
- **Finder and transfers**. Finder actions appear only for folders on this Mac. A server shows Upload Files…, Download and Download to… instead. Drop files on a folder to upload them and drag a row out to download it. The folder under the pointer lights up and a floating capsule names it. Transfers sit in a strip at the bottom of the drawer, one 44 pt row each with direction, name, a 2 pt bar, percentage and Cancel. A finished download offers Reveal in Finder. A taken name becomes `name copy.ext`, and nothing is replaced without the save panel.
- **Item preview** opens in place with Done means, the open question, Links and Activity. Everything else opens in Orca.
```

5. `Open in Orca` 那一条（中间栏 `:81`）列出了这个动作可以出现的全部地方。在 `too old to answer here` 后面加：

```
, on the item preview in the right drawer
```

6. 末尾的组件表（中间栏 `:126`）：表头的 `Middle pane part` 改成 `Part`，最后一行（`:134`）换成这两行：

```
| Editor and file previews | `blocks/file-drawer`, `blocks/bot-directory` | `companion-files` |
| Right drawer | `blocks/right-drawer-tree`, `blocks/bot-items-drawer`, `blocks/bot-item-detail`, `controls/drawer-tabs`, `controls/file-icon` | `companion-right-drawer`, `companion-files` |
```

7. 表下面介绍 `docs/middle-pane-design-and-impl-spec.md` 的那句（`:136`）后面加：

```
 `docs/right-drawer-design-and-impl-spec.md` covers the right drawer: file transfers, the item protocol, the icon sources and the build order.
```

### 4.7 示例主机名

远程画板按要求写了 `rzbox`，但 `design/elyx/AGENTS.md` 规定示例用虚构的主机名，其他画板用的是 `lab-1`。合并时换回来，共四处：

- `blocks/right-drawer-tree.elyx`：`rightDrawerFilesRemote` 的 `rootDetail`，改成 `lab-1`。
- `screens/companion-right-drawer.elyx`：`companionDrawerProject` 里侧栏的两处 `hostName` 覆盖，直接删掉，侧栏本来就是 `lab-1`。
- `screens/companion-right-drawer.elyx`：`companionDrawerRemoteMenu` 示例 PDF 里的 `t1`，改成 `lab-1`。

### 4.8 可选，之后再做

- 中间栏的文件页头改用 `fileIcon*`，和抽屉一致。对应的 Swift 在 `Sources/Forcas/Workspace/SheetHeader.swift:76-78`。
- `gitMark` 不要换成中间栏的 `c.syntax.modified`、`c.syntax.added`。深色数值相同，浅色的 `gitMark` 更深：换成 `syntax` 的颜色，悬停行上的字母只有 4.16 和 4.34，不到 4.5:1。
- 把 Bot 画板的占位中间栏换成真的：`sheetHeaderBotFilesOpen` 等。

### 4.9 合并后检查

1. 在 `design/elyx/` 跑全量 `elyx diagnostics`，应为 0 errors / 0 warnings / 0 total。
2. 目视 `companionFileCodePreview`、`companionFileVideoPreview`、`companionFileMinimalSearch`、`companionBotDirectory`、`companionBotDirectoryFile`，确认没有箭头，图标有颜色。
3. 目视 `flows/overview.elyx`，确认新加的 11 个画板没有压到别的。

---

## 5. 验证记录

| 检查 | 结果 |
|---|---|
| 全量 `elyx diagnostics` | 0 errors / 0 warnings / 0 total。改动前同样是 0 |
| `elyx normalize -w` | 全部 `.elyx` 文件已执行 |
| 图层与标注重叠 | 用布局坐标逐个检查全部画板，深浅两种外观。除了故意浮在列表上的右键菜单、落点胶囊和拖影，没有重叠和裁切 |
| 目视 | 21 组画板，每组 3 种底色（浅色、`#EEF2F7`、深色），共 63 张 2× 图，逐张看过 |
| 文字对比度 | 都不低于 4.5:1。最低是浅色的错误提示，4.50 |
| 图标对比度 | 文件图标 3.06–7.66，按五种行底色分别量过；灰色状态图标 3.12（浅）和 3.73（深）。进度条对轨道 3.67（浅）和 5.30（深） |
| 合并演练 | 在中间栏 `e7156e0` 的副本上，直接用本文的代码块做完 4.2 到 4.7：0 errors / 0 warnings / 0 total，新加的 11 个画板没有压到别的。合并后的文件窗口、Bot 窗口和两个传输窗口都目视过 |
| 图标来源 | 三个 npm 包的 sha512 校验通过；25 个 SVG 的路径数据和上游一致 |

有一处低于 3:1：浅色下的琥珀色状态图标，对抽屉 2.80，对芯片 2.51。这是全 App 共用的 token，本次没有改。状态另有形状和文字表达，不只靠颜色。

共用的 PDF 预览（`centerMediaPreview`）里，翻页胶囊的箭头和页码的文字框重叠 2 pt，看不出来。中间栏自己的画板也一样，本次没有改。

---

## 6. 未验证与待确认

**没有验证的：**

- 没有编译或运行 Swift。这台机器没有 Swift 工具链，第 1.8、1.17、2.11 节是读代码得出的。
- 没有连真实的 Orca 调用这些接口，JSON 样例按类型定义手写。
- `.ts` 在 macOS 上是否真的被识别成 `public.mpeg-2-transport-stream`，需要在 Mac 上试。
- 系统图标在玻璃抽屉里的观感是设计判断，没有在 Mac 上截图对比。
- `orca://bot/<botId>?botItem=<number>` 没有实际点过。
- 没有真的上传或下载过文件。速度、慢网下的 8 秒断线、断线重连都是按代码推算的。
- 拖出到 Finder 时：遇到重名 Finder 怎么处理、报错后显示什么、拖进只认文件 URL 的 App 会怎样，都要在 Mac 上试。
- 拖到桌面、写入“下载”文件夹会不会弹授权。文档说新建文件不用授权，没有实测。

**需要用户确认的：**

1. 图标用淡彩（主推）还是全灰？改 token 就能切换。
2. 状态文案用 `Cancelled`，Orca 写的是 `Canceled`。是否接受两边不同？
3. 改动过的文件名不再变琥珀色，只留右侧的 `M`。是否接受？
4. 绝对路径的文件链接，只要在 Bot 文件夹之外就不在 Forcas 里打开。是否够用？
5. 重名时自动存成 `name copy.ext`，不提供覆盖。是否够用？
6. 超过 50 MiB 的文件，第一版就用直写上传（主推），还是等 Orca 提高上限？直写的代价是断线时会在服务器的文件夹里留下隐藏的临时文件，重连后才能删。
7. 下载的文件打上隔离标记（主推）。第一次运行下载来的程序时，macOS 会多问一句。是否接受？
8. 没装 Orca、只靠 SSH 连的主机，以后要不要也支持传输？

---

## 7. 建议的实施顺序

| 步骤 | 内容 | 为什么这样排 |
|---|---|---|
| 1 | 图标、无箭头文件树、许可文件 | 不碰协议，马上见效 |
| 2 | Bot 会话里可以开抽屉，显示 Files | 只放开限制，接口都是现成的 |
| 3 | Items 只读列表，声明 `bots.item-waiting.v1` 和 `bots.persistent-needs-you.v1` | 先把数据和刷新做对 |
| 4 | Items 只读详情，Links 可点 | Worker 在中间栏打开，依赖中间栏那边的改动 |
| 5 | 直接作答，和会话里的问题卡片共用表单 | 唯一的写操作，放最后 |
| 6 | 用 `owner.mark` 同步已读 | 锦上添花 |
| 7 | 本机的 Finder 动作和右键菜单 | 不碰协议，可以和第 1 步一起做 |
| 8 | 右键下载，传输条和队列 | 只读接口，先把进度、取消、重试做对 |
| 9 | 拖出下载 | 复用第 8 步的队列 |
| 10 | 上传单个文件：`Upload Files…` 和拖入 | 第一个往服务器写文件的功能，先只用暂存上传 |
| 11 | 文件夹，以及超过 50 MiB 的文件 | 规则最多，放最后 |
