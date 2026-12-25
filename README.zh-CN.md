<div align="center">

<img src="docs/assets/forcas-icon.png" width="112" height="112" alt="Forcas 应用图标" />

# Forcas

**Use Orca with more focus.** — 更专注地使用 Orca。

[English](README.md) · 简体中文

<br />

<img src="docs/assets/hero-companion.png" width="840" alt="Forcas 主窗口：Bots 列表、流式对话、折叠工具条、Worker 回报与多账号用量" />

</div>

Forcas **不是** Orca 的 fork 或发行版，而是 **100% 基于 Orca Server RPC 接口构建的轻量级原生 macOS 客户端**。它刻意做减法，拿掉重型配置与界面噪音，让你把注意力留在真正重要的 Agent、Bot 与正在运行的任务上。

---

## 下载安装（`.dmg`）

从 [GitHub Releases 下载最新版 DMG](https://github.com/ZinkLu/forcas/releases/latest)（Apple 芯片，macOS 14 及以上）。打开镜像，将 **Forcas** 拖入「应用程序」。

**首次打开**时，如果 macOS 拦截了 ad-hoc 签名版本，请先对照 `SHA256SUMS.txt` 校验镜像。确认来源可信后，在终端运行 `xattr -cr /Applications/Forcas.app` 解除隔离，再打开 Forcas。

## 为什么做 Forcas

在多台开发机上重度使用 Orca 的过程中，有四个每天都会撞上的痛点。Forcas 围绕它们做了四件克制而具体的事：

### 1. 以 Agent 与会话为中心，弱化 Worktree 噪音

当你同时在多台远端开发机上跑同一个仓库时，worktree 列表很快就会变得冗长，想直达某个正在干活的 Agent 反而要翻半天。

在 Forcas 里，worktree 不再是抢占视线的一等公民，而是退回到轻量分组条，用来承接其下的 Agent 与 Terminal；空 worktree 会自动收起，所有本机与远端主机上的活跃会话都一目了然，权限确认与 `Needs You` 提问也能原地完成。

<div align="center">
<img src="docs/assets/projects-agents.png" width="820" alt="Projects 视图：以轻量 worktree 分组条聚合本机与远端主机上的 Agent 与终端会话，并原地处理决策卡片" />
</div>

### 2. 可折叠左边栏 + 刘海 / 菜单栏浮动小窗

盯着 Bot 和 Worker 的状态，不应该以让出半块屏幕为代价。左边栏支持自由拖拽调宽，也可以一键（`⌃⌘S`）或拖窄直接折叠成 36pt 图标栏，悬停即浮出轻量列表与启动面板，不挤压对话区。

想更安静时，可以把整个窗口收起到 Mac 物理刘海、菜单栏或屏幕任意边缘（`⌥Space` / `⌘M`）。随手点一下就展开浮动小窗，看完进度、顺手回复或放行审批都不打断当前阅读与工作流；在刘海或胶囊上滚动滚轮，即可在运行中的 Worker 数与账号用量环之间切换。

<div align="center">
<img src="docs/assets/minimal-rail.png" width="760" alt="浅色模式下的 36pt 极简折叠边栏，悬停弹出项目列表与 Agent 启动面板" />
</div>

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/notch-dock.png" alt="深色模式下从 MacBook 物理刘海展开的浮动伴侣小窗" /><br />
      <sub><b>物理刘海停靠（深色）</b>——贴合摄像头外壳，单击展开轻量对话小窗，随时一键 <code>Expand</code></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/menubar-dock.png" alt="浅色模式下停靠在菜单栏的胶囊与下拉浮动小窗" /><br />
      <sub><b>菜单栏停靠（浅色）</b>——借用系统菜单栏材质，直观呈现 Bot 状态与运行中的 Worker 数量</sub>
    </td>
  </tr>
</table>

### 3. 统一端口转发（Unified Port Forward）

告别先找主机、再进 worktree、最后层层点开菜单才能管端口的割裂体验。

Forcas 把所有端口转发集中到顶栏同一个浮窗里：你可以直接为本机、已配对的 Orca 主机或 `~/.ssh/config` 里的任意主机一键创建本地回环转发，并顺手在浏览器中打开、复制地址或停止转发。

<div align="center">
<img src="docs/assets/port-forward.png" width="820" alt="顶栏统一端口转发浮窗：集中查看活跃转发、一键打开或关闭，并内联选择任意主机新建转发" />
</div>

### 4. 野生 Terminal（独立悬浮终端）

很多时候你只是想顺手连上远端机器看一眼 `nvidia-smi`、翻几行服务日志，或者跑条临时命令——完全没必要为此新建或挂靠任何 Bot 或 Project。

切到 **Term**（`⌘T`），随时随地起一个原生 Ghostty（`libghostty-vt`）驱动的独立终端，直连本机、任意已配对 Orca 主机或 `~/.ssh/config`（支持 `Include`）中的远端机器，不再来回切到其他终端软件。

<div align="center">
<img src="docs/assets/standalone-terminal.png" width="820" alt="独立的 Ghostty 原生终端：无需挂靠任何 Bot 或 Project，直接连接远端主机查看服务与 GPU 状态" />
</div>

---

## 日常细节与快捷键

- **全局快速跳转（`⌘K`）**：跨主机秒搜 Bot、项目、worktree、会话、SSH 主机与活跃端口。
- **跨主机用量聚合**：自动合并本机与远端 Orca 上同一账号的额度状态，安静显示在侧栏左下角，也可按需放到刘海用量环里。
- **右侧文件抽屉与离线编辑器**：随时浏览本机或远端文件，内置离线 CodeMirror 6 编辑器、原生图片/PDF/音视频预览、拖拽上传下载与 Bot Items。
- **零侵入连接**：自动通过 Unix Socket 发现本机 Orca；远端配对凭据以仅当前用户可读（`0600`）的方式保存在 `~/Library/Application Support/Forcas/credentials.json`。

| 快捷键 | 作用 |
| --- | --- |
| `⌥Space` | 在主窗口与刘海 / 边缘停靠态之间切换 |
| `⌘M` / `⌘O` | 收起到刘海 / 从刘海或浮动小窗展开为主窗口 |
| `⌘K` | 快速搜索 Bot、项目、会话、主机与端口 |
| `⌃⌘S` | 在完整侧栏与 36pt 图标栏之间切换 |
| `⌘T` | 打开独立终端主机选择器 |
| `⌘S` | 保存当前打开的文本文件 |
| `⌘W` | 逐层关闭浮窗、文件、Worker 视图或标签页（最后隐藏窗口） |
| `⌘,` / `⌘Q` | 打开设置 / 退出 Forcas（不影响后台运行的 Orca） |

---

## 环境要求

- **macOS 14（Sonoma）及以上**
- 本机或远端已运行 **Orca Desktop** 或 **`orca serve`**（本机自动通过 Unix Socket 发现，远端可在设置 `⌘,` 中配对）
- **从源码构建**：需要完整版 **Xcode**（含 **Swift 6**）；首次构建时 SwiftPM 会自动拉取固定版本的 `libghostty-vt` 1.1.0 静态库，对话画布、编辑器与图标资源均已随仓库提供

## 快速开始（从源码构建）

直接打包并打开独立的 macOS 应用：

```sh
make app
open dist/Forcas.app
```

- `make app` 默认使用 ad-hoc 签名并校验应用包；如需使用本地证书可设置 `CODESIGN_IDENTITY`，版本号统一读取自 [VERSION](VERSION)（可用 `FORCAS_BUILD_NUMBER` 覆盖构建号）。
- 运行 `make dmg` 可在 `dist/` 下生成 `.dmg` 安装镜像。
- 参与本地开发时，可运行 `make dev` 启动 `Web/canvas/` Vite HMR、`Web/editor/` 自动重建与 Swift 增量编译热重启；前端产物与 Elyx 设计 Token 校验可使用 `make check-canvas`、`make check-editor`、`make check-tokens`（以及 `Web/` 下的 Biome / TypeScript / Knip 检查）。

## 架构一览

Forcas 采用轻薄的原生 **SwiftUI / AppKit** 壳体与系统玻璃控件，配合轻量透明 **WebView** 对话画布、原生 **`libghostty-vt`** 终端引擎，以及 100% 面向 **Orca Server RPC** 的纯 Swift 协议层（本机 Unix Socket + 端到端加密 WebSocket）。

完整的模块边界、开发调试命令、工程约束与设计规格，请参阅 **[AGENTS.md](AGENTS.md)**。

## 开源协议与致谢

本项目基于 **[MIT License](LICENSE)** 开源，内嵌第三方组件的许可声明详见 **[Resources/ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt)**。

致谢以下优秀项目与生态：
- **[Orca](Resources/ThirdPartyNotices.txt)**（MIT）——Forcas 所依托的底层服务端、RPC 协议与 Bot 生态。
- **[Ghostty（`libghostty-vt`）](https://lib.ghostty.org/vt/installing.html)**（MIT）——为 Forcas 提供高性能原生终端仿真核心。
- **[CodeMirror 6](https://codemirror.net/)**、**[Lucide](https://lucide.dev/)**、**[Material Icon Theme](https://github.com/material-extensions/vscode-material-icon-theme)**、**[Simple Icons](https://simpleicons.org/)** 与 **[Agent Client Protocol Registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json)**。
