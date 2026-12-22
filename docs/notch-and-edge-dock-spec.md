# Forcas Notch：四边停靠、监控槽位与单击小窗

给实现 Notch 的工程师和 Agent 使用。它说明 Notch 在摄像头外壳、菜单栏和四条屏幕边上的样子，Workers 和 Usage 的数据从哪来，单击和拖动怎么反应，现有 Swift 代码改哪里，以及四个设计分支怎么合并。

## 审计基线

| 项 | 值 |
|---|---|
| Forcas 基线 commit | `5c089de`，分支 `ZinkLu/elyx-middle-pane-base`。本文的 Swift 行号以它为准 |
| Orca 审计 commit | `ec2431473fdc8596b9e143bd796dbc544b4db686`，2026-12-22T01:13:44-08:00，版本 1.4.214 |
| 中间栏对照 | `ZinkLu/elyx-middle-pane-v4`，`e7156e0` |
| 右边栏对照 | `ZinkLu/elyx-right-drawer-v4`，`d12cec2` |
| 侧栏对照 | `ZinkLu/elyx-sidebar-shell-v3`，`708aca4`，已经包含在基线里 |
| macOS 资料 | Apple 文档、Apple 开发者论坛和开源项目，2026-12-22 查阅。当前系统是 macOS 27，Forcas 最低支持 macOS 14 |
| 改动范围 | 只新增三个文件：本文、`design/elyx/blocks/notch-dock.elyx`、`design/elyx/screens/companion-notch-dock.elyx` |

阅读说明：

- `src/` 开头的路径属于 `orca-repo`；`Sources/`、`Tests/`、`Scripts/`、`design/` 开头的属于本仓库。行号以上面的 commit 为准。
- 本次新增的 `.elyx` 文件只写 symbol，不写行号。长度单位都是 pt。
- 外观以 `design/elyx/` 为准。本文负责讲清楚尺寸怎么算、系统行为和代码落点。
- 接口结论来自源码，macOS 结论来自文档和别人的实测，**都没有在 Mac 上跑过**。没验证的内容集中在第 10 节。

| 用词 | 含义 |
|---|---|
| Notch | 静止时停在屏幕边上的小条，不论停在哪里 |
| 外壳 | 屏幕顶部的摄像头外壳，也就是物理刘海 |
| 灵动岛 | 停在外壳上的 Notch |
| 宿主 | Notch 停靠的地方：外壳、菜单栏或屏幕边 |
| 槽位 | Bot 头像旁边的那一格，显示 Workers 或 Usage |
| 小窗 | 单击 Notch 展开的 420 × 400 面板 |
| 主窗口 | 864 × 632 的完整窗口 |
| lift | 拖动时 Notch 离停靠位置有多远，算法见 5.1 |

---

## 0. 结论速览

| 主题 | 结论 | 现在的代码 |
|---|---|---|
| 名称 | Notch 上不画任何 Bot 名称，工具提示里也没有 | `Indicator.swift`、拖动预览和小窗都画名称 |
| 形态 | 一份内容，三种材质：外壳上纯黑，菜单栏里借用菜单栏的材质，其余位置自带玻璃 | 只有顶边一种玻璃，遇到外壳就躲到旁边 |
| Workers | 所有已连接主机上正在运行的 Worker 总数，终端型和会话型都算 | 只有单个会话的 Worker，要接 `orchestration.workerList` |
| Usage | 最多 4 个 16 pt 圆环，没有数字 | 1 个圆环加百分比，每 3.8 秒换一个账号 |
| 翻页 | 在 Notch 上滚动，一次手势翻一页，Bot 头像不动 | 没有 |
| 单击 | 原地展开 420 × 400 小窗，顶部只有 `Expand` | 384 × 336，标题里有名称，没有窄栏 |
| 拖动 | 四条边都能停。离开 32 脱手，靠近 24 吸附，超过 84 松手打开主窗口 | 只认顶边，只看向下的位移 |
| 合并 | 本分支全是新文件。真实 `git merge` 三个分支 0 冲突，接入步骤完整演练过，全量诊断 0 / 0 / 0 | 按第 12 节做 |

最容易踩的坑：

1. **外壳高度要向上取整。** macOS 27 会报出 33.5 这样的值，直接用会在屏幕顶边露出半个点的缝。
2. **菜单栏高度不能写死，也不能用 `NSStatusBar.thickness`。** 用每块屏幕的 `frame.maxY - visibleFrame.maxY`。
3. **macOS 26 起菜单栏默认没有背景。** 这时没有材质可借，Notch 要自带玻璃。系统没有公开接口能读这个开关。
4. **菜单栏里的文字颜色跟壁纸走，不跟系统的浅色或深色走。**
5. **macOS 27 的菜单栏会把放不下的图标展开到外壳左侧。** 灵动岛一直压在最上面会挡住它们。
6. **`terminalState: "active"` 会漏掉正在运行的 Worker。** 不能只靠它计数。
7. **`⌘W` 现在会把 Notch 一起藏掉。** 小窗打开时它只应该收起小窗。
8. **`⌘↩` 在运行时是 Queue，不能给 Expand 用。** Expand 用 `⌘O`。
9. **画布里半透明的阴影也会挡住点击。** 静止时不要在画布里画一圈阴影。

---

## 1. 内容规则

### 1.1 不显示名称

Notch 上能出现的文字只有 Worker 数量：`1` 到 `99`，再多写 `99+`。任何宿主、任何状态都一样。

| 位置 | 现在画什么 | 改成 |
|---|---|---|
| `Sources/Forcas/Window/Indicator.swift:82-84`、`:92-93` | Bot 或 Agent 的名称 | 删除 |
| `Sources/Forcas/Window/IslandPanel.swift:246` | 拖动预览的标题用 `store.selected?.title` | 会话标题。Bot 的主会话写 `Main Chat` |
| `Sources/Forcas/Window/StickyChat.swift:93-125` | 小窗标题栏里的 Bot 和 Agent 名称 | Agent 图标加会话标题，或 `Main Chat` |

- 工具提示只给 Usage 圆环用，例如 `Claude Max · 68%`。头像没有工具提示。
- VoiceOver 可以念 Bot 名称。例如一整句 `3 Bots, Reed needs you, 3 Workers running`。名称只放进 `accessibilityLabel`。

### 1.2 Bot 头像

只放 Bot，最多 3 个。项目里的会话不出现（见第 10 节问题 1）。

**选哪几个**

1. 候选是有状态的 Bot：Working、Needs You 或 Unread。
2. 先按最近更新取 Needs You 的，再用其余候选补到 3 个。这样需要用户处理的 Bot 不会被挤掉。
3. 选好之后整体按最近更新排，最新的在最前。横条里最前是最左，竖条里是最上。
4. 没有候选时只放最近的那个 Bot，不带状态点。这就是 Idle。

```swift
/// 输入是每个 Bot 一行。返回值最新在前，最多 3 个。
public static func front(_ bots: [CompanionRow], limit: Int = 3) -> [CompanionRow] {
  let recent = bots.sorted { $0.updated > $1.updated }
  let active = recent.filter { $0.activity != .idle }
  guard !active.isEmpty else { return Array(recent.prefix(1)) }
  let waiting = active.filter { $0.activity == .needsYou }.prefix(limit)
  let others = active.filter { $0.activity != .needsYou }.prefix(limit - waiting.count)
  return (waiting + others).sorted { $0.updated > $1.updated }
}
```

`IndicatorSnapshot`（`Sources/ForcasCore/Companion/CompanionModels.swift:168-214`）已经算出了每个 Bot 的这一行（`botEntries`），但只留下最近的一个。把整个数组留下来就够用。

**怎么画**

| 项 | 值 |
|---|---|
| 头像 | 16 × 16，每个前进 12，所以相邻两个重叠 4 |
| 前后 | 最前的在最上层。后面的头像挖掉前一个头像外扩 2 pt 的轮廓，也挖掉它的状态点，所以每个右下角都完整 |
| Working | 8 pt 空心琥珀环，2 pt 内描边，1.5 s 呼吸。挖孔 12 |
| Needs You | 6 pt 实心琥珀点。挖孔 10 |
| Unread | 4.5 pt 墨灰点。挖孔 8 |
| 换位 | 新状态把 Bot 移到最前，用 0.24 s、回弹 0.08 的排序弹簧，和侧栏拖动排序相同 |

挖孔必须透出后面的玻璃，不能盖一个实色圆。做法和侧栏一致：`Circle().blendMode(.destinationOut)`，外面包 `.compositingGroup()`，状态点画在这一组上面。叠放用 `HStack(spacing: -4)`，每个头像 `.zIndex(Double(-index))`；竖条换成 `VStack`。

---

## 2. 四种形态

### 2.1 选哪种宿主

| 停在哪里 | 条件 | 宿主 | 材质 |
|---|---|---|---|
| 顶边正中 | 这块屏幕有外壳，Notch 停在外壳上 | `hardware` | 纯黑，深浅外观一样 |
| 顶边其他位置 | 菜单栏在，而且有自己的背景 | `menuBar` | 借用菜单栏，只在下沿露出 4 pt |
| 顶边其他位置 | 菜单栏没有背景（macOS 26 起的默认），或者不在（自动隐藏、全屏） | `glass(.top)` | 自带玻璃 |
| 左、右、底边 | | `glass(.left)` 等 | 自带玻璃 |

```swift
public enum DockEdge: String, Codable, CaseIterable, Sendable { case top, bottom, left, right }

public enum DockHost: Equatable, Sendable {
  case hardware
  case menuBar
  case glass(DockEdge)
}

public enum MenuBarState: Sendable { case opaque, clear, hidden }

/// 用户上次停在哪里。存进 PreferencesStoring。
public struct DockPlacement: Codable, Equatable, Sendable {
  public var edge: DockEdge
  public var position: Double   // Notch 中心在这条边上的位置，0 到 1
  public var display: String    // 显示器的 UUID
  public var onHousing: Bool

  public func host(on screen: DisplayGeometry, bar: MenuBarState) -> DockHost {
    guard edge == .top else { return .glass(edge) }
    if onHousing, screen.notch != nil { return .hardware }
    return bar == .opaque ? .menuBar : .glass(.top)
  }
}
```

首次启动：有外壳的屏幕停在外壳上，没有外壳的停在顶边正中。

### 2.2 尺寸

先量内容，再算外形。

| 内容 | 长度 |
|---|---|
| n 个 Bot | 16 + 12 × (n − 1)，即 16、28、40 |
| Workers | 图标 12 + 间距 4 + 数字。一位数约 23，`99+` 约 36。竖条里图标在上、数字在下，任何数量都是 23 高 |
| n 个圆环 | 16n + 4 × (n − 1)，即 3 个 56、4 个 76 |
| 分隔 | 8 + 1 + 8。没有槽位时一起省掉。灵动岛不用分隔线，外壳本身就把两翼分开了 |

| 宿主 | 厚度 | 长度 |
|---|---|---|
| 自带玻璃 | 28 | 内容 + 两端各 12，向上取整到 8 的倍数 |
| 菜单栏 | 菜单栏高 + 4 | 同上，再加两侧各 12 的过渡肩 |
| 灵动岛 | 外壳高，向上取整到整点 | 外壳宽 + 2 × 翼宽。翼宽取 36、44、64、96 里第一个不小于「较宽一侧的内容 + 20」的 |

| 画板里的状态 | 自带玻璃，横或竖 | 菜单栏 | 灵动岛（外壳 184 宽） |
|---|---|---|---|
| Idle，1 个 Bot | 40 | 64 | 256 |
| Needs You，1 个 Bot 加 Workers | 80 | 104 | 272 |
| 3 个 Bot 加 Workers | 104 | 128 | 312 |
| 3 个 Bot 加 `99+` | 横 120，竖 104 | 144 | 312 |
| 3 个 Bot 加 3 个圆环 | 144 | 168 | 376 |
| 3 个 Bot 加 4 个圆环 | 160 | 184 | 376 |

取整和分档是为了少跳动：数字从 9 变 10 时长度大多不变。**Bot 那一端固定，只有槽位那一端伸缩**，所以头像不会因为数字变化而移动。灵动岛例外，两翼必须相等，否则摄像头不在正中。如果伸长后会越过停靠范围（见 5.4），整体往回移。

### 2.3 灵动岛

画板：`housingWorkers`、`housingUsage`。组件：`blocks/notch-dock.elyx#hardwareIsland`。

外壳从 [`safeAreaInsets`](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets) 和 [`auxiliaryTopLeftArea`](https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc)、`auxiliaryTopRightArea` 得到，macOS 12 起可用。两个区域在没有外壳的屏幕上是 `nil`。现有代码已经这样判断（`Sources/ForcasCore/Companion/DisplayGeometry.swift:17-22`），只差取整：

```swift
let height = safeTop.rounded(.up)
notch = CGRect(
  x: leftArea.maxX, y: frame.maxY - height, width: rightArea.minX - leftArea.maxX, height: height)
```

- **不要写死尺寸。** 画板用的 184 × 32 只是样例。[论坛](https://developer.apple.com/forums/thread/779268)里 14 英寸 M2 Pro 报的是 34，[FocusIsland](https://github.com/zeapsu/FocusIsland/pull/14) 在 macOS 27.0.1 上量到 185 × 33.5，而菜单栏是 34。外壳宽度也会随显示缩放改变。
- **颜色固定。** 底色 `#000000`，不跟外观变，也不加毛玻璃、描边、高光和阴影（`panel.hasShadow = false`），这样才能和外壳连成一片。上面的内容固定用深色数值，见 `hardware` 这组 token。
- **形状。** 下方两角 12 pt 连续圆角。上方两角外侧各有一个 4 pt 的反向圆角，让黑色顺着屏幕边散开。反向圆角在点击区之外。
- **排布。** 左翼放 Bot，靠外侧；右翼放槽位，靠外侧。外侧留 12，靠外壳一侧留 8。外壳那一段什么都不画，但仍然算点击区。

### 2.4 菜单栏里的 Notch

画板：`menuBarAnywhere`。组件：`menuBarNotch`。

- **高度。** 菜单栏高是 `frame.maxY - visibleFrame.maxY`。[`visibleFrame`](https://developer.apple.com/documentation/appkit/nsscreen/visibleframe) 不包含菜单栏和 Dock，文档要求不要缓存。[`NSStatusBar.thickness`](https://developer.apple.com/documentation/appkit/nsstatusbar/thickness) 在文档里固定是 22，不能用。画板里的 24 是外接屏的样例。MacBook 上菜单栏和外壳差不多高。
- **材质。** 菜单栏范围内什么背景都不画，直接露出系统菜单栏，也不画描边。只有伸出下沿的 4 pt 有自己的材质：窗口后模糊，叠 52% 的 `surface.menubar`。它在浅色外观下是浅色半透明，深色外观下是深色半透明。
- **内容。** 在菜单栏高度内垂直居中，和系统菜单文字在同一条线上。
- **颜色。** macOS 11 起菜单栏文字的深浅由壁纸决定（论坛 [652540](https://developer.apple.com/forums/thread/652540)、[662322](https://developer.apple.com/forums/thread/662322)），所以 Notch 在菜单栏里的墨色要跟菜单栏，不能跟 `colorScheme`。常见做法是放一个不显示内容的 `NSStatusItem`，观察它按钮的 `effectiveAppearance`。
- **打开小窗时**，内容后面出现一块 20 高的圆角高亮，和系统菜单打开时一样（`menuBarNotchOpen`）。下沿长成了小窗，所以不再单独画。小窗的阴影不能落在菜单栏里的内容上，否则状态点会变暗。

下沿的过渡肩由两段半径 10 的圆弧接成，每侧宽 12、深 4：

```swift
/// 原点在菜单栏下沿，y 向下。
func chin(width w: CGFloat) -> Path {
  var p = Path()
  p.move(to: .zero)
  p.addArc(
    center: .init(x: 0, y: 10), radius: 10,
    startAngle: .degrees(-90), endAngle: .degrees(-53.13), clockwise: false)
  p.addArc(
    center: .init(x: 12, y: -6), radius: 10,
    startAngle: .degrees(126.87), endAngle: .degrees(90), clockwise: true)
  p.addLine(to: .init(x: w - 12, y: 4))
  p.addArc(
    center: .init(x: w - 12, y: -6), radius: 10,
    startAngle: .degrees(90), endAngle: .degrees(53.13), clockwise: true)
  p.addArc(
    center: .init(x: w, y: 10), radius: 10,
    startAngle: .degrees(-126.87), endAngle: .degrees(-90), clockwise: false)
  p.closeSubpath()
  return p
}
```

用户可以把它停在菜单栏的任意水平位置，包括应用菜单或状态图标上面。那是用户自己选的位置，Forcas 不自动躲开。只保留两条限制：离屏幕角 48，让出左上角的 Apple 菜单和屏幕热角；在有外壳的屏幕上，离灵动岛的范围 16。

### 2.5 没有菜单栏材质的顶边

画板：`menuBarClear`、`menuBarHidden`。组件：`topEdgeNotch`、`topEdgeNotchClear`。

三种情况都用自带玻璃，贴着屏幕最顶边，上平下圆，下方两角 16 pt 连续圆角：

| 情况 | 说明 |
|---|---|
| 自动隐藏菜单栏 | Notch 直接贴顶。菜单栏滑下来时 Notch 仍在它上面，大小和文字线都不变，所以不会跳 |
| 全屏空间 | 样子相同。能不能显示取决于窗口层级，见 6.3 |
| macOS 26 起的透明菜单栏 | 菜单栏还在，只是没有背景。内容往上移 2，和菜单栏文字对齐 |

macOS 26 默认不画菜单栏背景，用户可以在 System Settings > Menu Bar 里打开 [Show menu bar background](https://support.apple.com/guide/mac-help/change-menu-bar-settings-mchlad96d366/mac)。没找到能读取这个开关的公开接口，所以规则是：

| 系统 | 菜单栏在的时候 |
|---|---|
| macOS 14、15 | 借用菜单栏 |
| macOS 26 起 | 自带玻璃。打开了 Reduce Transparency 时菜单栏有实色背景，改为借用 |

猜错的后果很小：两种形态大小相同、文字线相同，只是多一层或少一层玻璃。宿主在两者之间切换时只淡入淡出背景，0.16 s，内容不动。

### 2.6 左、右、底边

画板：`edgeRight`、`edgeLeft`、`edgeBottom`。组件：`rightEdgeNotch`、`leftEdgeNotch`、`bottomEdgeNotch`。

- 28 厚。贴屏幕的一侧平直、没有圆角，伸进屏幕的两角是 16 pt 连续圆角。
- 平直的一侧没有描边、高光和阴影。做法是让玻璃比可见范围多伸出屏幕 8，由窗口边界裁掉。
- 底边横排，左边是 Bot，右边是槽位。
- 左右两边竖排，上面是 Bot，下面是槽位。左边和右边的顺序一样，不镜像。
- 分隔线横排时是 1 × 12，竖排时是 12 × 1。

### 2.7 材质与辅助功能

| 部件 | macOS 26 起 | macOS 14、15 | Reduce Transparency |
|---|---|---|---|
| 灵动岛 | `#000000` | `#000000` | `#000000` |
| 菜单栏 Notch 的下沿 | 模糊加 52% 的 `surface.menubar` | 同左 | 100% 的 `surface.menubar`，不模糊 |
| 自带玻璃 | `NSGlassEffectView` 或 `.glassEffect` | `NSVisualEffectView` | 100% 的 `surface.notch-glass`，描边用 `border.strong` |
| 小窗 | 侧栏玻璃，内容面用 `surface.sheet` | `NSVisualEffectView`，86% 的 `surface.sidebar` | 100% 的 `surface.sidebar` |

- 三档材质沿用 `GlassTier`（`Sources/ForcasChatUI/Theme/GlassSurface.swift:5-19`）。拖动和展开的过程中降到 frost，和现在一样（`IslandPanel.swift:198`）。
- **Increase Contrast**：菜单栏 Notch 的下沿换成 1 pt 的 `ink.secondary` 线，分隔线也用它。底色不变，否则会比菜单栏更亮。
- **Reduce Motion**：不拉伸、不倾斜、不翻滚。形状切换一律 0.16 s 淡入淡出。Working 环保持不动。
- **对比度**：圆环的弧线在菜单栏、玻璃和纯黑上都不低于 3.13:1，图标不低于 4.03:1，深浅外观都量过。

---

## 3. 监控槽位

槽位只有一格，两页内容：Workers 和 Usage。它在 Bot 头像旁边，横条里在右，竖条里在下。

### 3.1 Workers

数字是**所有已连接主机上正在干活的 Worker 总数**。跑在终端里的（TUI）和跑在会话里的（Chat UI）一样算。规则和中间栏 Header 一致：等人决定的不算，为 0 时隐藏，超过 99 写 `99+`。区别是 Header 只数当前会话，Notch 数全部。

**接口**

| 项 | 值 |
|---|---|
| 方法 | `orchestration.workerList`，`src/main/runtime/rpc/methods/orchestration/worker/worker-list-method.ts:35-51` |
| 范围 | 整台主机，不需要会话 ID |
| 权限 | `permission: 'workspace'`、`share: 'not-shared'`，和 Forcas 已经在用的 `orchestration.sessionWorkers` 同一类 |
| 参数 | `paginate`、`limit`（1–100）、`cursor`、`terminalState`、`run`、`includeRemote`、`on`，`src/shared/rpc-contract/orchestration/orchestration-worker-release-schemas-params.ts:21-32` |
| 顺序 | 最新派发的在前 |

```jsonc
// 请求
{ "paginate": true, "limit": 100 }

// 返回，只列用到的字段
{
  "workers": [
    {
      "dispatchId": "ctx_…",
      "workerState": "…",                       // succeeded、failed、stopped、abandoned 表示已结束
      "dispatchStatus": "dispatched",
      "agentTerminalHandle": "structworker_…",  // 见下文“两种 Worker”
      "projection": {
        "stage": { "activity": "working" },     // working、blocked、waiting、done、unknown
        "liveness": { "verdict": "live" },      // live、unverifiable、exited
        "attention": { "categories": [] }
      }
    }
  ],
  "page": { "limit": 100, "total": 3, "hasMore": false, "nextCursor": null }
}
```

**哪些行算“正在运行”**

```swift
public static func isRunning(_ row: FleetWorkerRow) -> Bool {
  // 没有 projection 的是别的主机上的行，由那台主机自己数。
  guard let projection = row.projection else { return false }
  guard !["succeeded", "failed", "stopped", "abandoned"].contains(row.workerState) else { return false }
  guard ["pending", "dispatched"].contains(row.dispatchStatus) else { return false }
  guard projection.liveness == "live", !projection.hasBackgroundWait else { return false }
  guard projection.attention.isDisjoint(with: ["input", "approval"]) else { return false }
  return ["working", "unknown"].contains(projection.activity)
}
```

这和 Orca 自己判断 “正在一轮里” 的函数等价：`sessionWorkerIsWorking`（`src/shared/orchestration-session-workers.ts:123-130`）。已结束的状态集合在 `src/shared/orchestration/fleet/orchestration-fleet-next-action.ts:9`；`input` 和 `approval` 都表示在等人，见 `src/main/runtime/rpc/methods/orchestration/worker/session-worker-projection.ts:37-41`。

**两种 Worker 都覆盖到了。** 会话型 Worker 的 `liveness` 来自会话宿主，终端型来自 Agent 的状态上报（`src/shared/orchestration/fleet/orchestration-fleet-worker-projection.ts:55-119`）。界面上不区分，只有 VoiceOver 念出来：`3 Workers running, 2 terminal and 1 chat`。区分靠 `agentTerminalHandle` 的前缀：`structworker_` 是会话型，`orca_session_id:` 是派给已有会话的，也算会话型，其余是终端型。

**怎么读**

1. 每台主机先读一页：`{ paginate: true, limit: 100 }`。
2. 只有 `page.hasMore` 为真时再读一页：`{ terminalState: "active", paginate: true, limit: 100 }`，补上更早派发、现在还在跑的终端。
3. 两页按 `dispatchId` 去重，再按上面的规则数。
4. 多台主机的结果再按 `dispatchId` 去重，有 `projection` 的那一行优先。

**不要只用 `terminalState: "active"`。** 它按终端过滤，会漏掉派给已有会话的 Worker。剩下的漏洞很小：派给已有会话、又排在最近 100 次派发之外的 Worker 数不到。

**什么时候读**

| 触发 | 说明 |
|---|---|
| 主机连上或重连 | 立刻读 |
| `agentOrchestrationChanged` | Orca 把同一轮写入合并成一次通知。收到后等 250 ms 再读。配对身份是 mobile 的客户端收不到（`src/main/runtime/rpc/methods/client-events/client-events.ts:88-98`） |
| `orchestrationSessionWorkersChanged` | 同上 |
| 兜底轮询 | 数字大于 0 时每 5 秒，等于 0 时每 45 秒 |

轮询不能省：Worker 停下来等权限时，派发记录不一定会变，也就不一定有事件。Notch 收起时主窗口的轮询是停的（`Sources/ForcasCore/Companion/CompanionScheduler.swift:53`、`:70`），所以这条循环要单独跑，不看窗口是否可见。

| 情况 | 数字 |
|---|---|
| 主机断开 | 立刻去掉这台主机的部分 |
| 请求超时或出错 | 保留这台主机上次的数字，下次再试 |
| 主机拒绝这个方法 | 这台主机按 0 算，重连前不再问。判断用现有的 `WorkerSubscription.refused` |
| 状态超过 30 分钟没更新 | Orca 会把它标成 `unverifiable`，不计入 |
| 刚启动，还没有第一次上报 | 也是 `unverifiable`，几秒后才计入 |

### 3.2 Usage 圆环

组件：`usageRing`、`usageRow`、`usageColumn`。

| 项 | 值 |
|---|---|
| 圆环 | 16 × 16，1.5 pt 描边，圆头，从 12 点钟顺时针。相邻间距 4 |
| 图标 | 居中 9 × 9，Provider 官方单色图标，`ink.agent-icon` |
| 文字 | 没有数字，没有 `%`。准确值只在工具提示和 VoiceOver 里 |
| 取值 | 这个账号用得最满的时间窗，和侧栏一致 |

| 已用 | 浅色 | 深色 | 灵动岛 |
|---|---|---|---|
| 底环 | `accent.quota-track` | 同名 token | 白色 18% |
| 低于 80% | `accent.quota-fill`，整段 72% | 同左 | `hardware.quota-fill`，整段 80% |
| 80% 到 89% | `rgb(173, 94, 8)` | `rgb(247, 170, 59)` | `hardware.quota-warn` |
| 90% 起 | `accent.quota-critical` | 同名 token | `hardware.quota-critical` |

- 琥珀色是 `accent.quota-warn` 上面叠一层 50% 的 `accent.quota-warn-ink`。单用 `quota-warn` 在带颜色的壁纸上只有 2:1，看不清。
- 透明度加在整段弧上，不加在颜色上，否则圆头和弧身重叠的地方会更深。
- 0% 只画底环，不画弧，避免圆头留下一个点。

现有的 `QuotaRing`（`Sources/Forcas/Workspace/Subscriptions.swift:6-26`）已经是 16 pt、1.5 描边。要改四处：

1. 图标从 `size * 0.5` 改成 9。
2. 加 90% 的红色档。
3. 琥珀色换成上表的数值。
4. 百分比取最满的时间窗。`Subscription.percent`（`Sources/ForcasCore/Subscriptions/SubscriptionCenter.swift:21`）现在取第一个，通常是 5 小时窗，周额度快用完时看不出来。

**显示哪几个账号**

- 总开关是 Subscriptions 里的 `Show in Notch`（`SubscriptionCenter.swift:63`）。关掉后没有 Usage 这一页。
- 顺序跟 Subscriptions 卡片，和侧栏的眼睛开关无关。侧栏隐藏的账号在这里照样显示。
- 取前 4 个。第 4 个之后如果有账号到了 80%，用得最满的那个占第 4 格，不让快用完的账号被藏起来。

```swift
public static func rings(_ ordered: [Subscription], limit: Int = 4) -> [Subscription] {
  let shown = Array(ordered.prefix(limit))
  let hidden = ordered.dropFirst(limit).filter { $0.percent >= 80 }
  guard let urgent = hidden.max(by: { $0.percent < $1.percent }) else { return shown }
  return shown.dropLast() + [urgent]
}
```

代码里现在按用量排序（`SubscriptionCenter.swift:50-53`），另有 `Pinned`（`:62`）。左侧栏的定稿是拖动卡片排序，要先把这个顺序存下来，Notch 再读它。

侧栏底部的 Usage 不变，仍是 12 pt 图标加数字。

### 3.3 显示哪一页

- 数字大于 0 才有 Workers 页。`Show in Notch` 打开且至少有一个账号才有 Usage 页。
- 默认是 Workers。没有 Workers 时自动显示 Usage，Workers 回来后自动切回。
- 用户手动翻到 Usage 后会记住，直到他自己翻回来。记住的那一页没有内容时，临时显示另一页。
- 两页都没有内容时去掉槽位和分隔线。

```swift
public enum SlotPage: String, Codable, Sendable { case workers, usage }

public static func page(preferred: SlotPage, workers: Int, rings: Int) -> SlotPage? {
  switch (workers > 0, rings > 0) {
  case (true, true): preferred
  case (true, false): .workers
  case (false, true): .usage
  case (false, false): nil
  }
}
```

### 3.4 滚动翻页

画板：`slotPaging`。

- 指针在 Notch 上时，双指滑动或滚轮翻页。Bot 头像不动，所以翻到 Usage 也不会错过 Needs You。
- 只有两页，所以往哪个方向滑都翻到另一页。方向只决定动画往哪边走，内容跟着手指。
- 只有一页时滚动没有反应，也不显示页点。
- 两个 3 pt 页点只在悬停或键盘聚焦时出现，放在末端 12 pt 的留白里，不占宽度。

| 输入 | 规则 |
|---|---|
| 触控板、妙控鼠标 | 一次手势累计 24 pt 翻一页，之后要抬手才能再翻 |
| 惯性滚动 | 忽略（[`momentumPhase`](https://developer.apple.com/documentation/appkit/nsevent/momentumphase) 不为空） |
| 普通滚轮 | 一格翻一页，180 ms 内不再响应 |
| 没有手势阶段的平滑滚轮 | 累计 24 pt 翻一页，停 150 ms 算新的一次 |

横向和纵向取位移大的那个轴。

```swift
/// 一次手势翻一页。纯逻辑，放在 ForcasCore。
public struct SlotPager: Equatable, Sendable {
  public enum Phase: Sendable { case began, changed, ended, momentum, unphased }

  private var travel: CGFloat = 0
  private var turned = false
  private var lastEvent: TimeInterval = -.infinity
  private var lastTurn: TimeInterval = -.infinity

  public init() {}

  /// 返回 true 表示现在翻页。`precise` 取自 NSEvent.hasPreciseScrollingDeltas，`time` 取自 NSEvent.timestamp。
  public mutating func turns(dx: CGFloat, dy: CGFloat, phase: Phase, precise: Bool, time: TimeInterval) -> Bool {
    let step = abs(dy) >= abs(dx) ? dy : dx
    let pause = time - lastEvent
    lastEvent = time
    switch phase {
    case .momentum:
      return false
    case .ended:
      (travel, turned) = (0, false)
      return false
    case .unphased where !precise:
      guard step != 0, time - lastTurn >= 0.18 else { return false }
      lastTurn = time
      return true
    case .began:
      (travel, turned) = (0, false)
    case .unphased where pause > 0.15:
      (travel, turned) = (0, false)
    case .changed, .unphased:
      break
    }
    guard !turned else { return false }
    travel += step
    guard abs(travel) >= 24 else { return false }
    turned = true
    return true
  }
}
```

**翻页动画**：先伸长，再翻内容，这样圆环不会在边上被切掉一半。长度用 0.28 / 0.86 的弹簧；内容整页滚动一个 Notch 的厚度，经过裁切边时淡出淡入。翻到更短的一页时，悬停期间不缩短，移开 300 ms 后再收，避免 Notch 从指针下面跑开。

---

## 4. 单击小窗

画板：`stickyFromHousing`、`stickyFromMenuBar`、`stickyFromRightEdge`、`stickyFromBottomEdge`、`unfold`。组件：`stickyPanel` 和它的变体。

### 4.1 位置和大小

420 × 400：左边 36 是窄栏，右边 384 是内容。

| 宿主 | 平直的一侧 | 展开方向 |
|---|---|---|
| 灵动岛 | 屏幕顶边。上面是和外壳等高的黑带，下面是玻璃面板，合起来 400 高 | 向下 |
| 菜单栏 | 菜单栏下沿。菜单栏保持可见 | 向下 |
| 顶边玻璃 | 菜单栏在时贴菜单栏下沿，不在时贴屏幕顶边 | 向下 |
| 右边 | 屏幕右边 | 向左 |
| 左边 | 屏幕左边 | 向右 |
| 底边 | 屏幕底边 | 向上 |

- 平直的一侧没有圆角和描边。其余圆角 24，和主窗口一样。
- 沿着边的方向以 Notch 中心对齐，再收进屏幕内 8。左右两边还要避开菜单栏。
- 灵动岛形态的宽度是 `max(420, 外壳宽 + 2 × 96)`，保证黑带右翼放得下 `Expand`。
- 屏幕太矮时高度取 `min(400, 可用高度 − 16)`，先压缩消息区。

### 4.2 顶部

40 高，只有两样东西：

| 位置 | 内容 |
|---|---|
| 左 | 12 pt 的 Agent 图标，加会话标题。12 pt Medium，一行，尾部截断。Bot 的主会话写 `Main Chat` |
| 右 | `Expand` 按钮，74 × 24，快捷键 `⌘O` |

灵动岛形态没有这条标题栏。标题放在黑带左翼，`Expand` 放在右翼，高 20。外壳后面不放任何东西。

不出现：红黄绿按钮、Ports、Workers、右边栏开关、More。

### 4.3 窄栏

36 宽，始终在左边，四条边都一样，这样头像不会换边。

| 位置 | 内容 |
|---|---|
| 从 y = 8 起，84 高 | `Bots`、`Projects`、`Term` 三段切换，每段 28 |
| 接着 8 高 | 分隔线 |
| 从 y = 100 起 | 头像列表。28 的格子，18 的头像，间隔 4，带挖孔状态点 |

400 高放得下 9 个头像，灵动岛形态 368 高放得下 8 个。更多时在列表里滚动，边缘 18 pt 渐隐，不显示滚动条。

不出现：红黄绿按钮、`+`、搜索、Usage、打开左边栏的按钮，以及窄栏原有的悬停弹层。

| 段 | 列什么 | 点一下 |
|---|---|---|
| `Bots` | 全部 Bot，顺序和侧栏一致 | 有会话在等用户时打开最新的那个，否则打开 Main Chat |
| `Projects` | 有会话的项目，顺序和侧栏一致 | 有会话在等用户时打开最新的那个，否则打开最近的会话 |
| `Term` | 有终端的主机 | 打开这台主机最近的终端，见 4.4 |

### 4.4 内容

**聊天**用原生的 `ChatTranscript`（`Sources/ForcasChatUI/Transcript/ChatTranscript.swift:215`），输入框用它的 `composerDock`（`:234`）接在下面。紧凑排版：

- 用户气泡最宽 296，靠右。回答是普通文字。连续步骤收成一条 28 高的轨迹条。
- 打开时停在最新一条，新内容到来时跟随。
- 中间栏改用 `WKWebView` 之后，这里仍然用原生渲染。一个 `WKWebView` 不能同时出现在两处，中间栏文档 1.1 节也是这样定的。

**需要用户处理的**：

| 内容 | 处理 |
|---|---|
| 权限、提问 | 就地回答。`ChatTranscript` 已经会画（`ChatPromptView`，`Sources/ForcasChatUI/Transcript/ChatPrompt.swift:76`），要给它加一个紧凑样式，见 `quickReply` |
| Worker 的审批 | 只放一行入口，点开主窗口处理，见 `companion-workers.elyx#stickyWorkerSummary` |

打开小窗时**不要**把键盘焦点放到 `Allow Once` 上，否则用户顺手按回车就批准了。

**终端**：默认只看不控。`TerminalCanvas` 现在一就绪就会接管（`Sources/Forcas/Terminal/TerminalCanvas.swift:359`），接管后会把小窗的尺寸发给终端，正在别处用它的人会看到画面被挤窄。小窗里要加一个“只看”开关：用户点进终端才调用 `setControl(true)`（`Sources/ForcasCore/Terminal/TerminalSession.swift:421`），收起时调用 `setControl(false)`。这一条需要确认，见第 10 节问题 2。

### 4.5 输入框

360 × 40，一行，只有文字和发送按钮。没有麦克风、模型、模式和附件按钮，这些在主窗口里。

- 占位文字 `Message`。
- 最多长到 4 行，再多就在框内滚动。
- 草稿和主窗口是同一份，来自 `session.activeDraft`。
- 草稿里已有附件时，输入框换成一个 `Expand` 按钮，和现在的做法一样（`StickyChat.swift:139-141`）。
- 发送走现有的 `session.submit(_:delivery:)`（`Sources/ForcasCore/Chat/Delivery/ChatDelivery.swift:10`）。中间栏文档的 D1（发消息没有写明 Agent）修好后，这里一起生效。

| 按键 | 空闲 | 正在运行 |
|---|---|---|
| `↩` | 发送 | Steer。这个 Agent 不支持时是 Queue |
| `⌘↩` | 发送 | Queue |
| `⇧↩` | 换行 | 换行 |
| `⎋` | 收起小窗 | 收起小窗，不会停止运行 |

现在用的是 `TextField` 加 `onSubmit`（`StickyChat.swift:131-132`），没有 Steer 和 Queue 之分。主窗口的 `ComposerEditor` 已经处理好了这些键和输入法组字（`Sources/ForcasChatUI/Composer/ComposerEditor.swift:320-337`），但它是 `ForcasChatUI` 的内部类型，壳层用不了。所以在 `ForcasChatUI` 里加一个公开的一行输入框 `QuickComposer`，里面用 `ComposerEditor`（`maxLines: 4`）加发送按钮，通过回调把文字和 `OrcaChatDelivery` 交给壳层。

### 4.6 打开和收起

**打开哪个会话**，按顺序取第一个成立的：

1. 有 Bot 在等用户：打开其中最新的那个会话。
2. 当前会话有没发出去的草稿：留在这个会话。
3. Notch 上最前面那个 Bot：打开它的 Main Chat。
4. 都没有：`recentChat`（`CompanionModels.swift:234-237`）。

**怎么收起**：点小窗外面、按 `⎋`、按 `⌘W`、小窗失去键盘焦点，或者再点一次 Notch（菜单栏里点高亮的那块，灵动岛点黑带空白处）。收起后草稿、阅读位置和窄栏选择都保留。

现有代码已经有外部点击监听（`IslandWindowController.swift:164-171`）、失焦收起（`:417-420`）和 `⎋`（`:461-466`，输入法组字时不收）。要补的是 `⌘W`：现在 `closeWindow()`（`Sources/Forcas/ForcasApp.swift:91-99`）最后会走到 `hide()`，连 Notch 一起消失。小窗打开时它应该调用 `collapse()`。

**Expand**：以小窗顶边中点为锚打开主窗口，停在同一个会话，带上草稿、第一条可见消息的 ID 和偏移。中间栏的画布接口还没有“滚动到某条消息”的指令，加上之前先停在最新一条。

`⌥Space` 不变，始终开关主窗口。小窗打开时按它等于 Expand。

### 4.7 动画

小窗不是另一个窗口，是 Notch 自己的外形长大。

| 项 | 值 |
|---|---|
| 弹簧 | response 0.34，damping 0.86 |
| 外形 | 只有一条轮廓在动，平直的一侧从头到尾贴着宿主 |
| 旧内容 | 进度 40% 前淡出 |
| 新内容 | 从 40% 开始淡入，同时从 96% 放大到 100% |
| 收起 | 同一条路径反着走 |
| Reduce Motion | 直接用最终外形，0.16 s 淡入 |

现在 `IslandTransition` 只在主窗口展开时用 0.34，其余用 0.28（`IslandPanel.swift:99`），要让小窗也用 0.34。画布先放大再开始弹簧，收起结束后再缩回，这条规则不变。

---

## 5. 拖动与停靠

画板：`dragOut`、`edgeDocking`、`magnetMap`。

### 5.1 距离怎么量

所有阈值都是 **lift**：Notch 的中心离开停靠位置多远，只量垂直于那条边的方向。

```swift
/// 按下时记住指针相对 Notch 中心的偏移，之后都用推算出来的中心，不用指针本身。
let center = CGPoint(x: pointer.x - grab.dx, y: pointer.y - grab.dy)

/// `half` 是停靠时厚度的一半。玻璃条是 14。
func lift(_ edge: DockEdge, _ center: CGPoint, in frame: CGRect, half: CGFloat) -> CGFloat {
  switch edge {
  case .top: frame.maxY - half - center.y
  case .bottom: center.y - frame.minY - half
  case .left: center.x - frame.minX - half
  case .right: frame.maxX - half - center.x
  }
}
```

现在的代码只量向下的位移（`Sources/Forcas/Window/IslandDrag.swift:19-22`），横着拖没有反应，也不能停到别的边。指针位置继续用 `NSEvent.mouseLocation`。

### 5.2 阶段

| lift | 样子 | 松手 |
|---|---|---|
| 任何方向都不到 4 | 不动 | 算单击，打开小窗 |
| 0 到 32 | 还贴着边，被拉厚。厚度 +20 × (lift ÷ 32)²，长度 +8 × (lift ÷ 32)²。沿着边 1:1 滑动 | 弹回停靠厚度，留在滑到的位置 |
| 32 | 脱手。一次触感反馈，变成 112 × 36 的胶囊，1:1 跟手。最近的边上出现虚线落点 | 停到虚线落点 |
| 64 到 80 | 胶囊长到 144 × 48，提示再拉就是窗口 | 停到虚线落点 |
| 超过 84 | 弹开成 336 × 156 的预览，虚线落点消失 | 在预览的位置打开主窗口 |
| 从预览退回 76 以内 | 变回胶囊 | 停到虚线落点 |

- 原则是**松手的结果就是屏幕上画着的那个**。速度只用来给弹簧一个初速度，不改变结果。
- 菜单栏里的 Notch 一旦越过 4 pt 就换成自带玻璃，因为离开菜单栏就没有材质可借了。灵动岛在脱手时从黑色过渡到玻璃，占前 40%。
- 想取消就拖回边上再松手。不做 `⎋` 取消：Notch 静止时不是键盘焦点，而[监听别的应用的按键](https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:))要辅助功能授权，不值得为此申请。
- 进出用不同的数：吸附 24，脱手 32；打开 84，退回 76。各差 8，形状不会在临界点来回跳。

```swift
public enum DragStage: Equatable, Sendable {
  case attached(DockEdge)
  case capsule(landing: DockEdge)
  case preview

  var edge: DockEdge? {
    switch self {
    case .attached(let edge), .capsule(let edge): edge
    case .preview: nil
    }
  }
}

/// `lifts` 只放此刻能停靠的边，见 5.4。
public static func advance(_ stage: DragStage, lifts: [DockEdge: CGFloat]) -> DragStage {
  if case .attached(let edge) = stage, let lift = lifts[edge], lift < 32 { return stage }
  guard let (edge, lift) = nearest(lifts, keeping: stage.edge) else { return .preview }
  if lift <= 24 { return .attached(edge) }
  if stage == .preview { return lift < 76 ? .capsule(landing: edge) : .preview }
  return lift > 84 ? .preview : .capsule(landing: edge)
}

/// 靠近屏幕角时，另一条边要近 16 pt 才换过去。
static func nearest(_ lifts: [DockEdge: CGFloat], keeping current: DockEdge?) -> (DockEdge, CGFloat)? {
  let ordered = DockEdge.allCases.compactMap { edge in lifts[edge].map { (edge, $0) } }
  guard let best = ordered.min(by: { $0.1 < $1.1 }) else { return nil }
  if let current, let own = lifts[current], own - best.1 < 16 { return (current, own) }
  return best
}
```

### 5.3 靠近一条边

| lift | 发生什么 |
|---|---|
| 84 以内 | 边上出现虚线落点，位置就是松手后的位置 |
| 64 到 24 | 胶囊被吸过去一点，最多超前指针约 8：`lift × 0.35 × ((64 − lift) ÷ 40)²` |
| 24 | 边接管。一次触感反馈，胶囊变成贴边的形状。停到左右两边时横排变竖排，两种排布在前 40% 里交叉淡化 |
| 松手 | 落到停靠厚度，0.28 / 0.86 |

- 胶囊始终在屏幕内 8。它宽 112，所以靠近左右两边时，lift 到 50 就会先停住，等指针继续靠近。
- 刚离开的那条边在 lift 超过 64 之前不吸，免得一脱手就被拽回去。

### 5.4 能停在哪里

| 限制 | 值 |
|---|---|
| 离屏幕角 | Notch 两端都至少留 48，让出热角、Apple 菜单和窗口圆角 |
| 有外壳的顶边 | 指针离外壳中心不超过「外壳半宽 + 64」时停到外壳上，变成灵动岛，在这个范围里不随指针左右移动。画板里是 156 |
| 灵动岛两侧 | 顶边的其他位置离这个范围至少 16 |
| Dock 所在的边 | Dock 可见时，只有两头各四分之一能停，而且离分界线 16。中间一半不吸附 |
| 两块屏幕相接的边 | 不吸附，指针要能穿过去 |

- **Dock 没有公开的位置接口**，从 `visibleFrame` 推断：哪一侧比 `frame` 缩进超过 8 就是哪一侧有 Dock。文档说明 Dock 自动隐藏时那一侧仍可能缩进一点点，所以不能用大于 0 判断。`visibleFrame` 只给厚度不给长度，所以按四分之一划分，不按 Dock 的实际宽度算。
- 判断相接：把边上对应的点往外推 1 pt，落进另一块屏幕就是相接。
- Dock 之后才出现，正好盖住 Notch 时，把 Notch 移到最近的可停位置。

### 5.5 记住位置

松手后存 `DockPlacement`：哪条边、沿边的比例、哪块屏幕、是不是在外壳上。

- 用比例不用坐标，换分辨率后位置仍然合理。
- 屏幕用 UUID 识别。`NSScreenNumber` 重启后会变。
- 那块屏幕拔掉后，临时停到主屏幕的同一条边、同一比例，**不改存下来的值**。插回来就回到原处。
- 原来在外壳上，而新屏幕没有外壳时，停在顶边正中。

### 5.6 从主窗口拖回来

保留现有规则：只有顶边吸附，40 以内，外壳附近 64 以内（`Sources/ForcasCore/Companion/MagneticSnapEngine.swift:36-53`）。左、右和底边不吸，因为 macOS 自己的窗口平铺也在用这些边。

松手后停在顶边的指针位置，靠近外壳就停到外壳上。用黄色按钮最小化时，回到记住的位置。

### 5.7 不用拖动的办法

- VoiceOver 自定义操作：`Open Chat`、`Open Window`、`Show Usage` 或 `Show Workers`、`Move to Top`、`Move to Left`、`Move to Right`、`Move to Bottom`。
- 菜单 View > Notch Position：`Top`、`Left`、`Right`、`Bottom`，勾选当前的一项。
- Reduce Motion：跟手移动保留，因为那是用户自己在动。拉伸、倾斜、弹簧都换成 0.16 s 淡入淡出。

---

## 6. macOS 实现要点

### 6.1 读取屏幕

```swift
extension NSScreen {
  /// 菜单栏占用的高度。每次用之前重读，不要缓存。
  var barHeight: CGFloat { max(0, frame.maxY - visibleFrame.maxY) }

  /// 重启和重新插拔之后不变。NSScreenNumber 会变，不能存。
  var stableID: String? {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let number = deviceDescription[key] as? CGDirectDisplayID,
      let id = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
    else { return nil }
    return CFUUIDCreateString(nil, id) as String
  }
}
```

`DisplayGeometry` 已经带着 `frame`、`visible`、`scale` 和外壳（`Sources/ForcasCore/Companion/DisplayGeometry.swift:5-26`），再加 `id` 和 `barHeight` 就够了。它在 `Sources/Forcas/Window/IslandWindowController.swift:8-14` 从 `NSScreen` 生成，`ForcasCore` 不碰 AppKit。

### 6.2 菜单栏在不在，有没有背景

| 问题 | 怎么判断 | 可靠程度 |
|---|---|---|
| 没有外壳的屏幕，菜单栏在不在 | `barHeight` 是否为 0 | 文档写明不含菜单栏 |
| 有外壳的屏幕，菜单栏在不在 | 先看 [`NSMenu.menuBarVisible()`](https://developer.apple.com/documentation/appkit/nsmenu/menubarvisible())，再用全局偏好 `_HIHideMenuBar` 补充 | 要实测。`barHeight` 在这里没用：文档说明有外壳时 `visibleFrame` 始终不含外壳两侧的区域，菜单栏隐藏后它也不会变成 0 |
| 全屏 | [`currentSystemPresentationOptions`](https://developer.apple.com/documentation/appkit/nsapplication/currentsystempresentationoptions) 含 `.fullScreen`，可以用 KVO 观察 | 反映的是当前活跃应用，多屏时要结合每块屏幕自己的 `barHeight` |
| 有没有背景 | 按系统版本和 Reduce Transparency 推断，见 2.5 | 没有公开接口 |

`menuBarVisible()` 的文档只说“菜单栏可见且可选”，论坛 [688934](https://developer.apple.com/forums/thread/688934) 里有人问它跟不跟自动隐藏，没有结论。`_HIHideMenuBar` 和 `AppleMenuBarVisibleInFullscreen` 只有[社区资料](https://discussions.apple.com/thread/255637558)，读不到时按“不隐藏”处理。两者都不行时，还可以用 `CGWindowListCopyWindowInfo` 看菜单栏层级上有没有贴着这块屏幕顶边的窗口。它开销较大，只在状态变化时查一次。

什么时候重读：屏幕参数变化、切换空间、`currentSystemPresentationOptions` 变化、外观或 Reduce Transparency 变化、指针进入 Notch、开始拖动。`didChangeScreenParametersNotification` 的文档只保证显示器配置变化时通知，不保证 Dock 变化，所以不能只靠它。

### 6.3 窗口层级

| 状态 | 层级 |
|---|---|
| 菜单栏 Notch、顶边玻璃 | `statusBar + 1` |
| 灵动岛，macOS 14 到 26 | `statusBar + 1` |
| 灵动岛，macOS 27 起，菜单栏没有背景 | 静止 `mainMenu - 1`，悬停时升到 `statusBar + 1` |
| 左、右、底边 | `.floating`，让 Dock 和通知中心盖住它 |
| 拖动中、小窗打开 | `statusBar + 1` |
| 主窗口 | `.floating`，和现在一样 |

**macOS 27 为什么特殊。** 新系统把放不下的状态图标收进外壳旁边的 `<<`，点开后图标会铺到外壳左侧。灵动岛如果一直在最上面，左翼会盖住它们，也抢走点击。[FocusIsland PR 14](https://github.com/zeapsu/FocusIsland/pull/14) 的做法在 27.0.1 上测过，这里照用：

- 静止时降到菜单栏下面一层。菜单栏是透明的，灵动岛看起来不变，但展开的图标会画在左翼上面并且能点。
- 指针进入外壳或右翼时升层。左翼不触发升层，这样去点展开的图标时灵动岛不会挡上来。
- Reduce Transparency 打开时菜单栏是实色，降层后就看不见了，所以这时不降。
- 图标展开后没有办法知道：窗口列表不变，辅助功能接口要授权（[issue 13](https://github.com/zeapsu/FocusIsland/issues/13)）。

代价是左翼上的单击可能被菜单栏接走。上 Mac 后先试这一条，不行就让指针在左翼停 300 ms 后也升层。

**全屏空间。** 面板已经是 `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`（`Sources/Forcas/Window/IslandPanel.swift:313`）。论坛 [826308](https://developer.apple.com/forums/thread/826308) 说 `.statusBar` 仍在别的应用的全屏内容下面，要 `.screenSaver` 才行，而且 `.regular` 应用可能根本进不去。Forcas 正是 `.regular`（`Sources/Forcas/ForcasApp.swift:10`）。第一版全屏时不强求显示。

**不用 `NSStatusItem` 做菜单栏形态。** 状态图标的位置由系统排，放不到任意 x；macOS 27 还把所有图标画进同一个窗口（[Ice PR 995](https://github.com/jordanbaird/Ice/pull/995)）。用自己的面板盖在菜单栏上更可控。

### 6.4 画布、阴影和点击穿透

- 只有看得见的外形能点。`IslandHost.hitTest`（`IslandPanel.swift:273-277`）已经这样做，改成按宿主的外形判断。灵动岛的外形包括中间的外壳，但不含 4 pt 反向圆角；菜单栏 Notch 包括菜单栏内的内容区和下沿。
- 画布在弹簧开始前放大，结束后收到外形大小，这条不变。
- **静止时画布里不要画阴影。** 透明窗口只有完全透明的像素才会把点击让给后面的应用，半透明的阴影会吃掉一圈点击。自带玻璃沿用系统窗口阴影（`hasShadow = true`）。灵动岛没有阴影。菜单栏 Notch 设 `hasShadow = false`，否则系统会给每个头像描一圈影子；下沿那点阴影放进一个 `ignoresMouseEvents = true` 的子窗口。
- 拖动时画布要同时装下胶囊和虚线落点，并且始终裁在指针所在的那块屏幕里。打开了 Displays have separate Spaces 时，一个窗口跨两块屏幕只会在其中一块上显示。

### 6.5 悬停和滚动

- **悬停**：Notch 静止时 Forcas 通常不是活跃应用。用 `NSTrackingArea` 加 [`.activeAlways`](https://developer.apple.com/documentation/appkit/nstrackingarea/options-swift.struct/activealways)，它不看窗口和应用的状态。现在用的 SwiftUI `.onHover`（`Indicator.swift:117`）在应用不活跃时是否触发没有验证。
- **滚动**：在 `IslandHost` 里重写 `scrollWheel(with:)`，把事件交给 `SlotPager`（3.4 节）。只在静止的 Notch 上拦截，小窗和主窗口照常交给 `super`。
- 阶段对应：`momentumPhase` 不为空是 `.momentum`；`phase` 含 `.began` 是 `.began`，含 `.ended` 或 `.cancelled` 是 `.ended`，其他非空是 `.changed`，两者都为空是 `.unphased`。
- **单击和拖动**：现在的手势从 3 pt 开始算拖动（`Sources/Forcas/Window/CompanionUI.swift:319`），给 Notch 用时改成 4。

### 6.6 键盘和焦点

- 静止的 Notch 永远不拿键盘焦点，沿用 `acceptsKeyboard = false` 和 `releaseKeyboard()`（`IslandWindowController.swift:197-201`）。
- 打开小窗时 `makeKeyAndOrderFront` 加 `NSApp.activate()`，和现在一样（`:162-163`）。收起时把激活还给原来的应用。
- 只在会话可以输入时把焦点放进输入框。等待权限的会话也放在输入框里，不放在按钮上。
- 换成 `.nonactivatingPanel` 可以不打断原来的应用，但要先验证中文输入法能不能正常组字，第一版不做。

### 6.7 屏幕变化

`topologyChanged`（`IslandWindowController.swift:251-263`）改成按 `DockPlacement` 重新求位置，而不是按当前中心找最近的屏幕。拖动中屏幕变化就取消拖动，和现在一样。

---

## 7. Swift 落点

类型名都是建议。四个 target 的边界不变：几何、状态机、计数放 `ForcasCore`，只做纯计算，不引入 AppKit；`OrcaProtocol` 只加解码；`ForcasChatUI` 只加一个输入框，不认识 `ForcasCore` 的类型；`Forcas` 只管窗口和视图。

### 7.1 新增

| 文件 | 内容 |
|---|---|
| `Sources/OrcaProtocol/Wire/FleetWorker.swift` | `FleetWorkerRow` 和分页信息的解码，全部走 `JSONValue`。写法参考同目录的 `SessionWorker.swift` |
| `Sources/ForcasCore/Companion/DockPlacement.swift` | `DockEdge`、`DockHost`、`DockPlacement`、`MenuBarState` |
| `Sources/ForcasCore/Companion/DockMetrics.swift` | 长度、翼宽、厚度、停靠位置、小窗位置 |
| `Sources/ForcasCore/Companion/DockEngine.swift` | lift、`DragStage`、哪些边能停、吸附位移 |
| `Sources/ForcasCore/Companion/SlotPager.swift` | 滚动手势和选页 |
| `Sources/ForcasCore/Companion/NotchContent.swift` | 前 3 个 Bot、Worker 数、前 4 个圆环、当前页 |
| `Sources/ForcasCore/Chat/Workers/FleetWorkerCenter.swift` | 每台主机一份读取和轮询，合并计数。连接换代的处理参考 `Sources/ForcasCore/Subscriptions/SubscriptionCenter.swift:103-122`，重读合并参考 `Sources/ForcasCore/Chat/Workers/SessionWorkersFeed.swift:25` |
| `Sources/ForcasChatUI/Composer/QuickComposer.swift` | 小窗的一行输入框，见 4.5 |

### 7.2 改动

| 文件 | 改什么 |
|---|---|
| `Sources/ForcasCore/Companion/DisplayGeometry.swift` | 加 `id`、`barHeight`；外壳高度取整（`:20-22`）；删掉 `indicator(...)`（`:43-58`）和 `stickyChat(below:)`（`:60-65`） |
| `Sources/ForcasCore/Companion/MagneticSnapEngine.swift` | `drag` 去掉 `docked` 分支（`:29-34`、`:44-48`），只留从主窗口拖回来的部分。`progress`、`interpolate`、`screen(at:on:)` 保留 |
| `Sources/ForcasCore/Companion/CompanionModels.swift` | `IndicatorSnapshot`（`:168-214`）留下每个 Bot 的那一行，不再只留最近一个 |
| `Sources/ForcasCore/Companion/CompanionStore.swift` | `start()`（`:113-144`）里启动 `FleetWorkerCenter`，`stop()`（`:146-165`）里停掉。存取 `DockPlacement` 和选中的页 |
| `Sources/ForcasCore/Store/ForcasStore.swift` | `handleClientEventFrame`（`:837-870`）把 `agentOrchestrationChanged` 和 `orchestrationSessionWorkersChanged` 转给 `FleetWorkerCenter` |
| `Sources/ForcasCore/Subscriptions/SubscriptionCenter.swift` | `percent` 取最满的时间窗（`:21`）；保存卡片顺序，替换按用量排序（`:50-53`） |
| `Sources/Forcas/Window/Indicator.swift` | 重写。删除名称（`:82-84`、`:92-93`）、`IndicatorProfile`、`SubscriptionTicker`（`:122-178`）。`DynamicIslandShape`（`:5-26`）改成四个角各自的圆角 |
| `Sources/Forcas/Window/IslandDrag.swift` | 改成 `DockEngine` 的一层薄封装 |
| `Sources/Forcas/Window/IslandPanel.swift` | `IslandPose`（`:6-76`）用四个圆角代替 `top`、`bottom`；去掉 `sticky` 和 `reveal`，小窗就是同一条外形。`PanelCanvas` 按宿主选材质。`IslandPreview`（`:234-252`）换成 36 pt 窄栏和会话标题。`IslandHost` 加悬停和滚动 |
| `Sources/Forcas/Window/IslandWindowController.swift` | 停靠位置、层级、`toggleSticky`（`:146-172`）、`trackDrag`（`:342-376`）、`endDrag`（`:378-415`）、`topologyChanged` |
| `Sources/Forcas/Window/StickyChat.swift` | 重写成窄栏、标题栏、`ChatTranscript`、`QuickComposer`。删除 `StickyHistory`（`:150-178`），它只认三种记录 |
| `Sources/Forcas/Window/CompanionUI.swift` | `windowDrag`（`:317-322`）的起始距离变成参数 |
| `Sources/Forcas/ForcasApp.swift` | `closeWindow()`（`:91-99`）在小窗打开时只收起；加 `Expand`（`⌘O`）和 View > Notch Position |
| `Sources/Forcas/Workspace/Subscriptions.swift` | `QuotaRing`（`:6-26`），见 3.2 |
| `Sources/ForcasChatUI/Theme/GlassSurface.swift` | `.notch` 的圆角从 12 改成 16（`:39`，它和 `.compactPanel` 写在同一行，后者仍是 12），形状由宿主决定，不再固定为上平下圆（`:88-96`） |

`OSSignposter` 的消息只写固定文字，例如 `notch.unfold`、`notch.drag`。不能带 Bot 名称、会话标题、主机名或路径。

`make audit-chat` 只核对它自己清单里的方法。接入 `orchestration.workerList` 时，把 `workerList` 加进 `Scripts/audit-chat-protocol.py:52` 的 `worker_methods`，并写进 `Sources/ForcasChatUI/ORCA_PROTOCOL_MANIFEST.md`，之后 Orca 改名才会被发现。

### 7.3 测试

要改的现有测试：

| 文件 | 测试 | 为什么 |
|---|---|---|
| `Tests/ForcasCoreTests/CompanionStateTests.swift` | `testTopEdgeCameraClearanceAndStickyFootprint`（`:17`）、`testDampedDetachmentMovesFreelyAfterThreshold`（`:79`） | 旧宽度、躲开外壳、384 × 336 都不再成立 |
| 同上 | `testCaptureRespondsToVelocityAndMenuBarOffset`（`:63`） | 从主窗口拖回来的规则保留，目标尺寸变了 |
| 同上 | `testIndicatorUsesLatestPerWingAndCyclesNeedsAheadOfDone`（`:208`） | 改成最多 3 个 Bot |
| `Tests/ForcasTests/IndicatorsAndShellPolishTests.swift` | `testDockingPreviewAndContinuousBreakawayAcrossDisplays`（`:66`）、`testTickerHonorsPauseAndChangesInPinOrder`（`:107`）、`testRetinaIndicatorAndShellSurfaces`（`:239`）、`testTransparentAnimatedCanvasMatchesVisibleShape`（`:285`） | 拖动方向、轮播和外形都变了 |
| `Tests/ForcasTests/WindowContractTests.swift` | `testClickTogglesStickyChatAndOnlyVisibleShapesInterceptMouseEvents`（`:32`）、`testNativeNotchClickAndQuotaShortcut`（`:65`）、`testDragGeometryAndHandoffUseIndependentProgress`（`:104`） | 小窗不再在 Notch 下方 4 pt；点圆环不再单独打开 Subscriptions |
| `Tests/ForcasTests/WindowInteractionTests.swift` | `testExpansionAndCollapseReserveEveryDisplayLinkFrame`（`:41`）、`testTransparentPaddingAndClippedCornersOutsideContentShape`（`:75`） | 圆角改成四个 |

`testStickyAndFullWindowKeepTheSameDraftAndRestoreChatFromTerminal`（`WindowContractTests.swift:130`）要原样通过，它保证草稿不丢。

要新增的测试：

| 测什么 | 用例 |
|---|---|
| 名称 | 渲染每一种宿主和状态，遍历可访问性以外的文字，只能有 Worker 数量 |
| 选 Bot | 4 个 Working 加 1 个较早的 Needs You，Needs You 必须在 3 个里；全部空闲时只有 1 个且没有状态点 |
| 选宿主 | 有无外壳、菜单栏三种状态、四条边的全部组合 |
| 尺寸 | 2.2 节整张表；外壳 33.5 高要得到 34 |
| 阶段 | 4、24、32、76、84 各取前后 0.5；一帧跳过多个阶段；在临界点来回移动不闪 |
| 停靠范围 | Dock 在三条边；Dock 自动隐藏时缩进 4；相接的屏幕；外壳附近；四个角 |
| 翻页 | 一次手势、惯性、滚轮连续两格、没有阶段的平滑滚轮、只有一页 |
| Worker 计数 | 终端型、会话型、派给已有会话、等权限、等回答、后台等待、状态过期、已结束、别的主机的行、两台主机返回同一个 `dispatchId`、断线、被拒绝 |
| 圆环 | 0、79、80、89、90、100；第 5 个账号到 80% |
| `⌘W` | 小窗打开时只收起，Notch 还在 |

---

## 8. 原型文件

都在 `design/elyx/` 下，两个新文件。没有新增 SVG，图标全部用仓库里已有的官方图标。

### 8.1 画板：`screens/companion-notch-dock.elyx`

18 个画板，各有一个加后缀 `Dark` 的深色版。

| symbol | 大小 | 内容 |
|---|---|---|
| `housingWorkers`、`housingUsage` | 864 × 120 | 灵动岛：Workers，4 个圆环 |
| `menuBarAnywhere` | 1120 × 232 | 菜单栏里的三个水平位置，中间那个是 Usage |
| `menuBarClear` | 864 × 120 | 菜单栏在，但没有背景 |
| `menuBarHidden` | 864 × 120 | 菜单栏自动隐藏，直接贴屏幕顶边 |
| `edgeRight`、`edgeLeft`、`edgeBottom` | 640 × 400 | 右边、左边、底边。底边那张有 Dock |
| `stickyFromHousing`、`stickyFromMenuBar` | 864 × 464 | 从顶边向下展开的小窗 |
| `stickyFromRightEdge`、`stickyFromBottomEdge` | 864 × 464 | 从右边向左、从底边向上展开的小窗 |
| `unfold` | 1360 × 288 | 展开的三个时刻：单击、40%、完成 |
| `dockStates` | 1120 × 336 | 每种状态在四种形态上的样子 |
| `slotPaging` | 864 × 256 | 翻页的四个时刻：静止、悬停、滚动、Usage |
| `dragOut` | 1548 × 328 | 从顶边拖出，按 lift 分段 |
| `edgeDocking` | 1136 × 256 | 胶囊靠近右边，横排变竖排 |
| `magnetMap` | 640 × 400 | 一块 1280 × 800 屏幕上的吸附范围，按一半画 |

### 8.2 组件：`blocks/notch-dock.elyx`

| 部分 | symbol |
|---|---|
| token | `dock`（尺寸）、`hardware`（灵动岛的固定颜色） |
| 圆环 | `usageRing`、`usageRow`、`usageColumn` |
| Workers | `workerSlot`、`workerColumn` |
| 页点 | `pageDots` |
| Bot 头像 | `botStack`、`botStackBlack`、`botColumn` |
| 灵动岛 | `hardwareIsland`、`bezelFillet` |
| 菜单栏 | `menuBarNotch` |
| 自带玻璃 | `topEdgeNotch`、`bottomEdgeNotch`、`rightEdgeNotch`、`leftEdgeNotch` |
| 拖动 | `dockCapsule`、`landingSlot`、`windowPreview`，以及后缀 `Pull` 的变体 |
| 小窗 | `stickyPanel`、`stickyHardware`、`stickyRail`、`railSlot`、`stickyHeader`、`stickyConversation`、`quickReply`、`stickyComposer`、`expandButton` |

后缀的意思固定：`Black` 是灵动岛上用的，`Hover`、`Paging`、`Usage`、`Critical`、`Idle`、`NeedsYou`、`Unread`、`Max`、`Open` 是状态，`Right`、`Left`、`Bottom`、`BelowHousing` 是小窗的展开方向。

---

## 9. 验证记录

| 检查 | 结果 |
|---|---|
| 全量 `elyx diagnostics` | 0 errors / 0 warnings / 0 total。改动前同样是 0 |
| `elyx normalize -w` | 两个 `.elyx` 都已执行。逐个比较执行前后的 242 个场景，深浅两种外观，没有差异 |
| 目视 | 18 个画板加 3 张组件总表，深浅两种外观，共 42 张 2× 图，逐张看过 |
| 名称 | 遍历 39 个 Notch 组件的全部文字，只有 `3` 和 `99+` |
| 小窗 | 遍历所有小窗组件，没有红黄绿按钮、`+`、搜索、Usage、侧栏开关和麦克风 |
| 状态点 | 在最终渲染图上逐个取样 522 处状态点（深浅合计），颜色全部正确，没有一个被遮住或变暗 |
| 对比度 | 在最终渲染图上量了 240 个圆环：弧线对背景最低 3.13:1，图标最低 4.03:1 |
| 尺寸 | 用 2.2 节的公式重新算了一遍，和画板里每个外形的宽高一致 |
| 合并演练 | 在临时副本里真实 `git merge` 中间栏 `e7156e0`、右边栏 `d12cec2` 和本分支，0 冲突，全量诊断 0 / 0 / 0 |
| 接入演练 | 用脚本读取第 12 节的文字和代码块，照字面执行，得到的四个文件和另外手工改的一份逐字节相同。全量诊断 0 / 0 / 0，没有剩下旧 Notch 的引用。再加上右边栏自己的清单，两种先后都是 0 / 0 / 0 |
| 现有脚本 | `Scripts/audit-chat-protocol.py` 和 `Scripts/check-architecture.sh` 都通过 |

---

## 10. 未验证与待确认

**没有验证的：**

- 没有编译或运行 Swift，这台机器没有 Swift 工具链。本文的 Swift 片段都没有编译过。
- 没有连真实的 Orca 调用 `orchestration.workerList`。一页 100 行有多大没有量过，远端主机太慢就调小 `limit`。
- macOS 27 上的层级切换，以及灵动岛左翼的单击会不会被菜单栏接走（6.3）。
- 有外壳的 Mac 上怎样可靠判断菜单栏自动隐藏（6.2）。
- 别的应用全屏时 Notch 能不能显示（6.3）。
- 菜单栏有没有背景只能按系统版本推断（2.5）。用状态图标的 `effectiveAppearance` 判断菜单栏深浅，要在不同壁纸上试（2.4）。
- 菜单栏下沿的模糊和系统菜单栏能不能完全接上，看不出缝。
- 台前调度打开时，左边的 Notch 和窗口缩略图条会不会互相挡住。
- 应用不活跃时 SwiftUI `.onHover` 是否触发（6.5），触感反馈是否有效。
- 换成 `.nonactivatingPanel` 后输入法能不能正常组字（6.6）。

**需要确认的：**

1. **项目会话在等用户时，要不要上 Notch？** 按已定的规格只放 Bot 头像。但现在的 Notch 会显示它们（`Sources/ForcasCore/Companion/CompanionModels.swift:196`、`Sources/Forcas/Window/Indicator.swift:68-75`），而 Forcas 没有系统通知。所以按新规格做，主窗口隐藏时项目会话在等用户，屏幕上没有任何提示。建议放宽一点：项目会话只有在 Needs You 时才占一个位置，用项目头像加琥珀点，其他状态仍然不显示。
2. **小窗里的终端默认只看，点进去才接管。** 这样不会改动别处正在用的终端的尺寸。
3. **macOS 26 起，菜单栏里默认用自带玻璃。** 只有打开了 Reduce Transparency 才借用菜单栏的材质，因为系统默认不画菜单栏背景。
4. **第 5 个以后的账号到了 80%，会顶掉第 4 格。** 这样快用完的账号不会被藏起来，代价是顺序和卡片不完全一致。
5. **`⌥Space` 仍然开关主窗口**，不改成打开小窗。
6. **小窗窄栏里的头像悬停时也不显示名称。** 选中后标题栏显示的是会话标题，不是 Bot 名称，所以小窗里只能靠头像认 Bot。VoiceOver 会念名称。

---

## 11. 建议的实施顺序

每一步都能单独合入，前一步不依赖后一步。

| 步骤 | 内容 | 验收 |
|---|---|---|
| 1 | `ForcasCore` 里的纯计算：`NotchContent`、`SlotPager`、`DockMetrics`、`DockEngine`、`DockPlacement` 和它们的测试 | 7.3 节的新增测试通过 |
| 2 | Notch 的新内容，先留在现在的顶边位置：去掉名称、3 个 Bot、Worker 总数、圆环、滚动翻页 | 名称测试通过；两台主机的 Worker 数和 Orca 桌面端一致 |
| 3 | 顶边的三种宿主：灵动岛、菜单栏、自带玻璃 | 在有外壳的 MacBook、外接屏、自动隐藏菜单栏三种环境下看一遍 |
| 4 | 小窗：420 × 400、窄栏、标题栏、`ChatTranscript`、`QuickComposer`、`⌘W`、`⌘O` | `testStickyAndFullWindowKeepTheSameDraftAndRestoreChatFromTerminal` 原样通过；中文输入法能正常组字 |
| 5 | 拖动和四条边 | 每条边、每个阈值都手动试一次；多屏和 Dock 三个位置都试 |
| 6 | macOS 27 的层级切换、VoiceOver 操作、View > Notch Position | 系统菜单栏的 `<<` 展开后，每个图标都能点到 |

第 2 步做完，用户每天看到的部分就已经是新的了。第 3 步风险最大，因为第 10 节里大多数未验证的内容都在这一步，适合先在真机上做个小样。

---

## 12. 四分支合并接入清单

### 12.1 现状

| 分支 | 位置 | 相对基线 `5c089de` | 和本分支的关系 |
|---|---|---|---|
| 左侧栏 `ZinkLu/elyx-sidebar-shell-v3` | `708aca4` | 已经包含在基线里 | 不用再合 |
| 中间栏 `ZinkLu/elyx-middle-pane-v4` | `e7156e0` | 48 个文件：新增 15，删除 4，修改 29 | 没有同名文件 |
| 右边栏 `ZinkLu/elyx-right-drawer-v4` | `d12cec2` | 35 个文件，全部新增 | 没有同名文件 |
| Notch `ZinkLu/elyx-notch-v4` | 本分支 | 3 个文件，全部新增 | — |

本分支没有接进任何已有文件，所以 `git merge` 不会冲突，合完也不会坏。下面的步骤把旧的 Notch 换成新的。

行号会变，**以 symbol 为准**。每一处“原来”在指定的位置都只出现一次。代码块按文件里的缩进写，可以直接粘贴。

### 12.2 合并顺序

```sh
git switch -c <集成分支> ZinkLu/elyx-middle-pane-v4
git merge --no-ff ZinkLu/elyx-right-drawer-v4
git merge --no-ff ZinkLu/elyx-notch-v4
(cd design/elyx && elyx diagnostics)   # 这时就应该是 0 / 0 / 0
```

然后做右边栏文档 `docs/right-drawer-design-and-impl-spec.md` 的第 4 节，再做本节 12.3 到 12.9。两份清单改的地方不重叠，先后可以换。

旧名字对应到哪里：

| 旧 symbol | 新 symbol |
|---|---|
| `blocks/ambient-pill.elyx` 的 `notchIsland*` | 按宿主选 `menuBarNotch*`、`topEdgeNotch*`、`hardwareIsland*` |
| `blocks/ambient-pill.elyx` 的 `stickyMinimumChat` | `stickyPanel*` |
| `screens/ambient-pills.elyx` 的 `macosDynamicIsland` | `housingWorkers` |
| 同上，`notchStickyChat` | `stickyFromHousing`、`stickyFromMenuBar` |
| 同上，`ambientPillStates` | `dockStates` |
| 同上，`morphSequence` | `dragOut` |
| 同上，`notchClickSequence` | `unfold` |
| 同上，`notchDragSequence` | `edgeDocking` |
| 同上，`notchReducedMotion` | 不再单独画。规则在 2.7 和 5.7，终点画面是 `notchPendingRelease` |

### 12.3 `screens/ambient-pills.elyx`

这个文件只留下桌面底图和两个主窗口画板。

1. 删除 7 个 symbol，连同各自上方的 `@variants` 和注释：`macosDynamicIsland`、`notchStickyChat`、`ambientPillStates`、`morphSequence`、`notchClickSequence`、`notchDragSequence`、`notchReducedMotion`。
2. 保留 `menuPreview`、`notchPoppedOut`、`notchPendingRelease`。`companion-window.elyx`、`preview-window.elyx` 和 `glass-states.elyx` 还在用它们，前两个文件不用改。
3. 替换：

| 位置 | 原来 | 换成 |
|---|---|---|
| import | `import "blocks/ambient-pill.elyx" as pills` | `import "blocks/notch-dock.elyx" as notch` |
| `menuPreview` 上方 | `@variants(macosDynamicIsland, notchStickyChat, notchPoppedOut)` | `@variants(notchPoppedOut)` |
| `menuPreview` 的 `menuStrip` | `height: 28px,` | `height: 24px,` |
| `menuPreview` 的 `menuStrip` | `border: {color: c.border.subtle, width: l.size.hairline, sides: .bottom},` | 删除这一行 |
| `menuPreview` 的 `notchAnchor` | `pills.notchIslandWorkers` | `notch.menuBarNotch` |
| `notchPoppedOut` 上方 | `@variants(notchDragSequence.finish.released)` | 删除这一行 |
| `notchPendingRelease` 上方 | `@variants(notchReducedMotion.dragFade)` | 删除这一行 |
| `notchPendingRelease` 的 `notchAnchor` | `pills.notchIslandNeedsYou` | `notch.menuBarNotchNeedsYou` |

4. `notchPendingRelease` 的 `doc` 那一行换成下面三行。它原来的位置来自 `notchReducedMotion`，那个画板删掉后要自己写：

```elyx
  doc: "Reduce Motion. The window fades in at its final place and size, with no moving panel and no spring.",
  left: 320px,
  top: 840px,
```

5. 删除没人用的 9 个 import：`dots`、`glass`、`badges`、`terminalIcon`、`chrome`、`messages`、`activity`、`editor`、`harness`。

### 12.4 `screens/glass-states.elyx`

1. `import "blocks/ambient-pill.elyx" as pills` 换成 `import "blocks/notch-dock.elyx" as notch`。
2. `liquid`、`frost`、`solid` 里各有一个 `attached`，整块替换。

`liquid` 的 `attached`：

```elyx
  attached = frame {
    doc: "The notch brings its own glass where the bar has none. In a menu bar it borrows the bar. The chat unfolds from it as one panel with a single backdrop.",
    width: 100%,
    layout: {stack: {direction: .column, item-gap: 8px}},
    children: [idle, sticky],

    idle = frame : desktop.menuPreview {
      width: 100%,
      height: 52px,
      overrides: [insert(edge, after = desktop.menuPreview.notchAnchor)],

      menuStrip {
        display: .none
      }

      notchAnchor {
        display: .none
      }

      edge = frame : notch.topEdgeNotch {
        left: 268px,
        top: 0px
      }
    }

    sticky = frame : desktop.menuPreview {
      width: 100%,
      height: 448px,
      overrides: [insert(chat, after = desktop.menuPreview.menuStrip)],

      notchAnchor {
        @with-variant(notch.menuBarNotchOpen)
        island {}
      }

      menuStrip {
        menus {
          menuItems {
            display: .none
          }
        }
      }

      chat = frame : notch.stickyPanel {
        left: 110px,
        top: 24px
      }
    }
  }
```

`frost` 的 `attached`：

```elyx
  attached {
    idle {
      edge {
        lens {
          room {
            pane {
              filter[0]: .nil,
              filter[0].type: .background-blur,
              filter[0].radius: l.frost.notch,
              fill[0].opacity: 0.68,
              filter[0].saturation: 1.15
            }
          }
        }
      }
    }

    sticky {
      chat {
        material {
          filter[0]: .nil,
          filter[0].type: .background-blur,
          fill[0].color: opacity(c.surface.sidebar, 86%),
          filter[0].radius: l.frost.sidebar,
          filter[0].saturation: 1.15
        }
      }
    }
  }
```

`solid` 的 `attached`：

```elyx
  attached {
    idle {
      edge {
        lens {
          room {
            pane {
              fill[0].color: opacity(c.surface.notch-glass, 100%),
              border[0].color: c.border.strong,
              filter[0].visible: .false,
              fill[0].opacity: 1
            }
          }
        }
      }
    }

    sticky {
      menuStrip {
        fill[0].color: opacity(c.surface.menubar, 100%),
        fill[0].opacity: 1
      }

      chat {
        material {
          fill[0].color: opacity(c.surface.sidebar, 100%),
          filter[0].visible: .false
        }
      }
    }
  }
```

3. `normal` 的 `doc` 里，`The notch names the Bot that needs you.` 换成 `The notch keeps its amber dot.`。
4. 四个 symbol 里的 `notchAnchor` 覆盖：

| symbol | 处理 |
|---|---|
| `increaseContrast` | 换成下面第一段 |
| `reduceTransparency`、`glassHighContrastSolid` | 都换成下面第二段 |
| `glassUnfocused` | 删除整块 |

```elyx
  notchAnchor {
    island {
      chin {
        bump {
          shadow[1].inner-shadow.color: c.ink.secondary,
          shadow[1].inner-shadow.offset: [0px, -1px],
          shadow[1].inner-shadow.blur-radius: 0px
        }
      }

      content {
        rule {
          fill[0].color: c.ink.secondary
        }
      }
    }
  }
```

```elyx
  menuStrip {
    fill[0].color: opacity(c.surface.menubar, 100%),
    fill[0].opacity: 1
  }

  notchAnchor {
    island {
      chin {
        bump {
          fill[0].color: opacity(c.surface.menubar, 100%),
          filter[0].visible: .false,
          fill[0].opacity: 1
        }
      }
    }
  }
```

### 12.5 `screens/companion-workers.elyx`

1. `import "blocks/ambient-pill.elyx" as ambient` 换成 `import "blocks/notch-dock.elyx" as notch`。
2. `stickyWorkerSummary` 从开头到 `approvals = frame {` 之前，换成下面这段。`approvals` 和它后面的内容不动：

```elyx
export stickyWorkerSummary = frame : notch.stickyPanel {
  doc: "Worker approvals stay in the full window. Opening it keeps the chat, the draft and the scroll position.",
  left: 5120px,
  top: 880px,

  sheet {
    composerDock {
      composer {
        draft {
          contents: "Compare the slowest run with main."
        }
      }
    }

    conversation {
      overrides: [insert(approvals, after = notch.stickyConversation.answer)],

      steps {
        display: .none
      }

      followUp {
        display: .none
      }

      live {
        display: .none
      }

      question {
        bubble {
          words {
            contents: "Check scroll restoration and load times."
          }
        }
      }

      answer {
        contents: "Mira needs to run the UI tests. Atlas needs to save a trace."
      }
    }

    header {
      identity {
        title {
          contents: "Story Table"
        }
      }
    }
  }
```

### 12.6 `blocks/ambient-pill.elyx`

删除整个文件。做完 12.3 到 12.5 之后没有任何地方引用它。

颜色 `surface.notch-glass`、模糊半径 `frost.notch`、`controls/glass.elyx` 的 `notchLens` 和 `controls/badge.elyx` 的 `avatarNotch*` 都要留着，新组件在用。

### 12.7 `flows/overview.elyx`

画板名（`stickyChatLight`、`dynamicIslandLight` 等）沿用旧的，所以别处指向它们的连线不用改。

1. 在 `import "screens/ambient-pills.elyx" as pillsScreen` 下面加：

```elyx
import "screens/companion-notch-dock.elyx" as dockScreen
```

2. 替换：

| 位置 | 原来 | 换成 |
|---|---|---|
| `floatingPillLight` | `pillsScreen.ambientPillStates` | `dockScreen.dockStates` |
| `floatingPillLight` 的第一条连线 | `route: [{x: -1560px}, {y: 64px}, {x: 1560px}]` | `route: [{x: -1496px}, {y: 64px}, {x: 1496px}]` |
| `notchStatesDark` | `pillsScreen.ambientPillStates` | `dockScreen.dockStates` |

3. `stickyChatLight`、`dynamicIslandLight`、`morphKeyframesLight` 是连着的三个画板，整段换成下面这段。它们上方的两行注释留着：

```elyx
stickyChatLight = frame : dockScreen.stickyFromHousing {
  left: 428px,
  top: 3752px,
  connections[0].label: "Click outside",
  connections[0].route: [{x: -780px}, {y: -388px}, {x: 780px}],
  connections[0].target: dynamicIslandLight,
  connections[1].label: "Compare notch states",
  connections[1].target: floatingPillLight
}

dynamicIslandLight = frame : dockScreen.housingWorkers {
  left: 1988px,
  top: 3924px,
  connections[0].label: "Click",
  connections[0].target: stickyChatLight,
  connections[1].label: "Press & Drag",
  connections[1].target: morphKeyframesLight,
  connections[2].label: "Click and dismiss",
  connections[2].route: [{x: -320px}],
  connections[2].target: notchClickSequenceLight,
  connections[3].label: "Drag to an edge",
  connections[3].route: [{x: 320px}],
  connections[3].target: notchDragSequenceLight
}

morphKeyframesLight = frame : dockScreen.dragOut {
  left: 3260px,
  top: 3820px,
  connections[0].label: "Release",
  connections[0].target: notchPoppedOutLight
}
```

4. `notchClickSequenceLight` 和 `notchDragSequenceLight` 是连着的两个画板，连同上方的注释换成下面六个：

```elyx
// Click and drag details, then the other three edges and the menu bar
notchClickSequenceLight = frame : dockScreen.unfold {
  left: 380px,
  top: 2928px
}

notchDragSequenceLight = frame : dockScreen.edgeDocking {
  left: 2604px,
  top: 2960px,
  connections[0].label: "Right edge",
  connections[0].target: edgeRightLight,
  connections[1].label: "Menu bar",
  connections[1].route: [{x: -12px}],
  connections[1].target: menuBarAnywhereLight
}

edgeRightLight = frame : dockScreen.edgeRight {
  left: 2180px,
  top: 2240px,
  connections[0].label: "Click",
  connections[0].target: stickyRightEdgeLight
}

stickyRightEdgeLight = frame : dockScreen.stickyFromRightEdge {
  left: 3036px,
  top: 2208px
}

menuBarAnywhereLight = frame : dockScreen.menuBarAnywhere {
  left: 380px,
  top: 2160px,
  connections[0].label: "Scroll",
  connections[0].target: slotPagingLight
}

slotPagingLight = frame : dockScreen.slotPaging {
  left: 508px,
  top: 2528px
}
```

5. `stickyWorkerSummaryLight` 里的连线多了一层 `sheet`。`top` 之后的部分换成：

```elyx
  sheet {
    conversation {
      approvals {
        connections[0].target: companionWorkerApprovalsLight
      }
    }
  }
```

6. 在文件末尾加两个深色画板。它们接在 `notchStatesDark` 那一行的右边，不会碰到右边栏加在 17528 和 18384 的两行：

```elyx
@with-context(appearance="dark")
stickyHousingDark = frame : dockScreen.stickyFromHousing {
  left: 12908px,
  top: 16628px
}

@with-context(appearance="dark")
stickyRightEdgeDark = frame : dockScreen.stickyFromRightEdge {
  left: 14468px,
  top: 16628px
}
```

`notchPoppedOutLight` 不用改。

### 12.8 `design/elyx/AGENTS.md`

以下英文可以直接粘贴。

1. “Icon, avatar and label sizes” 表里，在 `Bot, project and host avatars` 那一行下面加：

```markdown
| Usage rings in the notch | 16 × 16 ring, 1.5 arc, 9 × 9 glyph | `dock.ring`, `dock.ring-stroke`, `dock.ring-glyph` in `blocks/notch-dock` |
```

2. 同一节里，`Provider glyphs in Usage match the 12 × 12 search and sidebar icons.` 后面加：

```markdown
 Inside the notch rings they are 9 × 9.
```

3. `## Top-edge notch and window transitions` 整节（到下一个 `##` 之前）换成：

```markdown
## Notch and edge docking

- **No names**. The notch never draws a Bot's name, on any host, in any state or in a tooltip. VoiceOver may speak it. The only text is the Worker count. The panel and the drag preview show the chat title or `Main Chat`.
- **Hosts**. The notch takes its material from the place it rests on. On the camera housing it is a black island in both appearances, exactly as tall as the housing, with two equal wings and nothing drawn behind the camera. In a menu bar it borrows the bar's material and shows only a 4 pt chin below it. Where the bar has no background, because it hides automatically, a window is full screen or macOS 26 and later leave it clear, the notch brings its own glass at the same size. On the left, right and bottom edges it is a 28 pt glass strip. The bezel side stays flat with no rim, highlight or shadow, and the inner corners are 16 pt continuous. Read the housing and the menu bar height from each screen, never from a constant.
- **Bots** appear as up to three 16 pt avatars that advance 12 pt, the latest status first and in front. One that Needs You always keeps a place. Cut the 2 pt outline and the mark of the avatar in front from the one behind it, so every bottom-right mark stays whole. A new status moves its Bot to the front on the reorder spring. With no status to show, keep the latest Bot without a mark. On the left and right edges the stack runs from top to bottom.
- **Slot**. One place beside the Bots shows Workers or Usage. Workers is the number running on every connected host, terminal and chat alike. It leaves out a Worker that waits for a person, hides at zero and stops at `99+`. Usage shows up to four 16 pt rings in card order while Show in Notch is on: a 1.5 pt arc around a 9 pt glyph, no number, neutral below 80, amber from 80 and red from 90. One scroll gesture turns one page and the Bots never move. Two 3 pt dots appear on hover only.
- **Length** is the content plus 12 pt at each end, rounded up to 8. The Bots' end stays fixed. The island uses equal wings of 36, 44, 64 or 96 pt.
- **Click** unfolds a 420 × 400 panel from the notch, centered on it and 8 pt inside the screen. It holds a 36 pt rail on the left with the three modes and the avatars, the chat, a one-line composer and one top button, Expand. It has no window buttons, New, Search, Usage, sidebar toggle or microphone. Put the keyboard in the composer, never on an approval button. Permissions and questions are answered in place, and Worker approvals are one row that opens the full window. A click outside, Escape, `⌘W` or a second click on the notch folds the panel, keeps the draft and never stops a run. Expand opens the full window on the same chat.
- **Press and drag** uses global `NSEvent.mouseLocation`. Measure lift from the docked position straight off the edge. Under 4 pt it is a click. Under 32 the notch stretches and springs back. From 32 it is a 112 × 36 capsule and a dashed slot marks where release will put it. Past 84 it opens into a 336 × 156 preview, and release opens the 864 × 632 window, which an outside click only defocuses. An edge takes the notch at 24 and turns a row into a column. Keep it 48 pt from the corners and out of the middle half of an edge that shows the Dock.
- Enlarge the transparent panel canvas before the expansion spring and trim it after collapse settles. Paint and hit-test only the visible contour. Transparent margins pass clicks through. Unfolding uses response 0.34, docking 0.28, both with damping 0.86. Reduce Motion fades in 0.16 s at the destination geometry.
- `screens/companion-notch-dock.elyx` has every host, state and transition. `docs/notch-and-edge-dock-spec.md` holds the measurements, the macOS behavior and the build order.
```

4. 末尾的组件表里，在 `Terminal` 那一行下面加。不要加在最后，右边栏的清单会替换最后一行：

```markdown
| Notch, edge docking and the sticky panel | `blocks/notch-dock` | `companion-notch-dock`, `ambient-pills` |
```

5. 表下面介绍 `docs/middle-pane-design-and-impl-spec.md` 的那句后面加：

```markdown
 `docs/notch-and-edge-dock-spec.md` covers the notch: the hosts, the Worker count, docking and the sticky panel.
```

状态点、挖孔、红黄绿按钮、Subscriptions 和侧栏 Usage 的规则都不变。

### 12.9 `docs/middle-pane-design-and-impl-spec.md`

6.3 节的画板表里，`screens/ambient-pills.elyx` 那两行换成：

```markdown
| `screens/ambient-pills.elyx` | `menuPreview`、`notchPoppedOut`、`notchPendingRelease` | 桌面底图，以及从 Notch 打开的主窗口 |
| `screens/companion-notch-dock.elyx` | 全部 | Notch 和小窗，见 `docs/notch-and-edge-dock-spec.md` |
```

### 12.10 可选，之后再做

- 琥珀色弧线现在由两层颜色叠出来（见 3.2）。可以在 `tokens/colors.elyx` 和 `tokens/colors-dark.elyx` 里加 `accent.quota-warn-ring`，浅色 `rgb(173, 94, 8)`，深色 `rgb(247, 170, 59)`，换掉叠层。
- `dock` 和 `hardware` 两组 token 现在放在 `blocks/notch-dock.elyx` 开头，因为本分支不能改 `tokens/`。合并后可以挪过去。

### 12.11 合并后检查

```sh
cd design/elyx
for f in screens/ambient-pills.elyx screens/glass-states.elyx screens/companion-workers.elyx flows/overview.elyx; do
  elyx normalize -w "$f"
done
elyx diagnostics          # 0 errors / 0 warnings / 0 total
grep -rnE 'ambient-pill\.elyx|notchIsland|stickyMinimumChat|macosDynamicIsland|notchStickyChat|ambientPillStates|morphSequence|notch(Click|Drag)Sequence\b|notchReducedMotion' .
```

- 最后的 `grep` 应该没有任何输出。
- `normalize` 会顺手调整几处覆盖的先后，例如 `glassUnfocused` 里的 `menuStrip` 和 `companion-workers.elyx` 里一串 `remove(...)`。画面不变。
- 目视（深浅各一遍）：`glass-states.elyx` 的 `glassTierMatrix`、`glassAccessibility`、`glassWindowFocus`；`companion-workers.elyx` 的 `stickyWorkerSummary`；`ambient-pills.elyx` 的 `notchPoppedOut`；`overview.elyx` 左上角 Notch 一带，确认连线没有穿过画板。
