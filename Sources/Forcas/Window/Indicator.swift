import ForcasChatUI
import ForcasCore
import SwiftUI

/// What the notch takes from the place it is in.
struct NotchLook: Equatable {
  /// The width of the camera housing.
  var housing: CGFloat = 0
  /// The wallpaper decides about the ink in a menu bar, not the appearance of the app.
  var bar: ColorScheme?
  var isHovered = false
}

/// Avatars, and beside them the slot. No name is ever drawn here. Only VoiceOver speaks them.
struct NotchView: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var subscriptions: SubscriptionCenter
  /// Nil while it is off the edges.
  let host: DockHost?
  let look: NotchLook
  let outline: DynamicIslandShape
  /// The small panel hangs below this part of the menu bar.
  let isOpen: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  init(
    ui: CompanionUI, host: DockHost?, look: NotchLook = .init(),
    outline: DynamicIslandShape = .init(corners: .all(0)), isOpen: Bool = false
  ) {
    self.ui = ui
    self.host = host
    self.look = look
    self.outline = outline
    self.isOpen = isOpen
    store = ui.store
    subscriptions = ui.store.subscriptions
  }

  private var ink: ColorScheme {
    switch host {
    case .hardware: .dark
    case .menuBar, .glass, nil: scheme
    }
  }

  /// A tight halo around the ink keeps the marks distinct on detailed wallpaper.
  private var inkShadow: Color {
    if host == .hardware { return .clear }
    return ink == .dark ? .black.opacity(0.48) : .white.opacity(0.54)
  }

  var body: some View {
    let content = store.notch
    let isVertical = host?.edge.isVertical == true
    ZStack {
      NotchItems(content: content, host: host, look: look, isOpen: isOpen)
        .compositingGroup()
        .shadow(color: inkShadow, radius: 0.85, y: 0.25)
        .id(isVertical)
        .transition(.opacity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(outline.edge?.isVertical == true ? .vertical : .horizontal, outline.shoulder)
    .animation(reduce ? nil : .easeOut(duration: 0.11), value: isVertical)
    .environment(\.colorScheme, ink)
    .contentShape(outline)
    .onTapGesture { ui.onSticky() }
    .windowDrag(ui, from: 4)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: NotchSpeech.label(content, inChats: store.fleet.inChats)))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { ui.onSticky() }
    .accessibilityActions {
      Button("Open Chat") { ui.onSticky() }
      Button("Open Window") { ui.onExpand() }
      if content.canTurn, let page = content.page {
        Button(page == .workers ? "Show Usage" : "Show Workers") { store.turnSlot() }
      }
      ForEach(DockEdge.allCases, id: \.self) { edge in
        Button("Move to " + edge.title) { ui.onMove(edge) }
      }
    }
  }
}

/// What VoiceOver says about the notch.
enum NotchSpeech {
  static func label(_ content: NotchContent, inChats: Int) -> String {
    let bots = content.avatars.filter { $0.id.mode == .bots }.count
    var parts = bots > 0 ? [bots == 1 ? "1 Bot" : "\(bots) Bots"] : []
    parts += content.avatars.filter { $0.activity == .needsYou }.map { $0.title + " needs you" }
    if content.workers > 0 { parts.append(workers(content.workers, inChats: inChats)) }
    if content.page == .usage { parts += content.rings.map { "\($0.title) \($0.percent)%" } }
    return parts.isEmpty ? "Forcas" : parts.joined(separator: ", ")
  }

  static func workers(_ count: Int, inChats: Int) -> String {
    let total = count == 1 ? "1 Worker running" : "\(count) Workers running"
    let chats = min(count, inChats)
    guard chats > 0, chats < count else { return total }
    return total + ", \(count - chats) terminal and \(chats) chat"
  }
}

private struct NotchItems: View {
  let content: NotchContent
  let host: DockHost?
  let look: NotchLook
  let isOpen: Bool

  /// The capsule is 112 pt wide. A longer slot stays away until the notch is on an edge again.
  private var showsSlot: Bool {
    content.page != nil && (host != nil || NotchExtent(content).length(isVertical: false) <= 88)
  }

  var body: some View {
    let isHovered = look.isHovered && content.canTurn
    switch host {
    case .hardware:
      // Both wings are equally wide, so the camera stays in the middle.
      HStack(spacing: 0) {
        NotchAvatars(rows: content.avatars, isVertical: false).padding(.leading, 12)
        Spacer(minLength: look.housing)
        if showsSlot { NotchSlot(content: content, isVertical: false, onBlack: true) }
      }.padding(.trailing, 12)
        .overlay(alignment: .trailing) { dots(isHovered).padding(.trailing, 4.5) }
    case .glass(let edge) where edge.isVertical:
      VStack(spacing: 8) {
        NotchAvatars(rows: content.avatars, isVertical: true)
        if showsSlot {
          NotchRule(isVertical: true)
          NotchSlot(content: content, isVertical: true, onBlack: false)
            .frame(width: DockMetrics.thickness)
            .overlay(alignment: edge.alignment) { dots(isHovered).padding(edge.side, 1.5) }
        }
      }.padding(.vertical, 12).frame(maxHeight: .infinity, alignment: .top)
    case .menuBar, .glass, nil:
      HStack(spacing: 8) {
        NotchAvatars(rows: content.avatars, isVertical: false)
        if showsSlot {
          NotchRule(isVertical: false)
          NotchSlot(content: content, isVertical: false, onBlack: false)
        }
      }.padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: host == nil ? .center : .leading)
        .overlay(alignment: .trailing) { dots(isHovered).padding(.trailing, 4.5) }
    }
  }

  @ViewBuilder private func dots(_ isShown: Bool) -> some View {
    if isShown, let page = content.page { PageDots(page: page) }
  }
}

private struct NotchRule: View {
  let isVertical: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Rectangle().fill(glass.increased ? glass.secondary : glass.strong)
      .frame(width: isVertical ? 12 : 1, height: isVertical ? 1 : 12)
  }
}

/// Each one lies 4 pt under the one before it.
// elyx: blocks/notch-dock.elyx#botStack
struct NotchAvatars: View {
  let rows: [CompanionRow]
  let isVertical: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let layout = isVertical ? AnyLayout(VStackLayout(spacing: -4)) : AnyLayout(HStackLayout(spacing: -4))
    layout {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        NotchAvatar(row: row, front: index > 0 ? rows[index - 1] : nil, isVertical: isVertical)
          .zIndex(Double(-index))
      }
    }.animation(reduce ? nil : .sidebar, value: rows.map(\.id))
  }
}

/// The avatar in front and both marks are cut out, so the material behind the notch shows around them.
private struct NotchAvatar: View {
  let row: CompanionRow
  let front: CompanionRow?
  let isVertical: Bool

  /// The middle of a mark lies 2 pt inside the corner.
  private static let corner = CGPoint(x: 14, y: 14)

  var body: some View {
    let mark = row.activity.mark
    let step = isVertical ? CGSize(width: 0, height: -12) : CGSize(width: -12, height: 0)
    Avatar(row: row, size: 16, prominent: true)
      .overlay {
        ZStack {
          if let front {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black)
              .frame(width: 20, height: 20).offset(step)
            hole(front.activity.mark).offset(step)
          }
          hole(mark)
        }.frame(width: 16, height: 16).blendMode(.destinationOut)
      }
      .compositingGroup()
      .overlay {
        if mark != .idle { ActivityDot(mark).position(Self.corner) }
      }
  }

  @ViewBuilder private func hole(_ mark: ActivityMark) -> some View {
    let size = SidebarAvatar.cutout(mark)
    if size > 0 { Circle().fill(.black).frame(width: size, height: size).position(Self.corner) }
  }
}

/// One place with two pages. A turn rolls it by the thickness of the notch.
private struct NotchSlot: View {
  let content: NotchContent
  let isVertical: Bool
  let onBlack: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var roll: AnyTransition {
    guard !reduce else { return .opacity }
    let way = DockMetrics.thickness
    func shift(_ sign: CGFloat) -> AnyTransition {
      .offset(x: isVertical ? sign * way : 0, y: isVertical ? 0 : sign * way).combined(with: .opacity)
    }
    return .asymmetric(insertion: shift(1), removal: shift(-1))
  }

  var body: some View {
    ZStack(alignment: onBlack ? .trailing : isVertical ? .top : .leading) {
      switch content.page {
      case .workers: WorkerSlot(count: content.workers, isVertical: isVertical).transition(roll)
      case .usage: rings.transition(roll)
      case nil: EmptyView()
      }
    }
    // The notch grows first, or its end would cut the last ring.
    .animation(
      reduce ? .linear(duration: 0.16) : .spring(response: 0.28, dampingFraction: 0.86).delay(0.06),
      value: content.page)
  }

  private var rings: some View {
    let layout = isVertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    return layout {
      ForEach(content.rings) { entry in
        QuotaRing(entry: entry, onBlack: onBlack).help(Text(verbatim: "\(entry.title) · \(entry.percent)%"))
      }
    }
  }
}

// elyx: blocks/notch-dock.elyx#workerSlot
private struct WorkerSlot: View {
  let count: Int
  let isVertical: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let layout = isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
    layout {
      Glyph("layers-summary").foregroundStyle(glass.primary)
      Text(verbatim: NotchExtent.workerLabel(count)).font(CompanionType.micro.medium).fixedSize()
        .foregroundStyle(glass.primary).frame(height: isVertical ? 11 : 16)
    }
  }
}

// elyx: blocks/notch-dock.elyx#pageDots
private struct PageDots: View {
  let page: SlotPage
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 3) {
      dot(page == .workers)
      dot(page == .usage)
    }.allowsHitTesting(false)
  }

  private func dot(_ isOn: Bool) -> some View {
    Circle().fill(glass.primary).opacity(isOn ? 1 : 0.36).frame(width: 3, height: 3)
  }
}
