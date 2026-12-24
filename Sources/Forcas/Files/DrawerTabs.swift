import ForcasChatUI
import ForcasCore
import SwiftUI

extension EnvironmentValues {
  @Entry var drawerWidth: CGFloat = CompanionLayout.drawer
}

/// The right column: the files of the selection, or what its Bot works on.
struct RightDrawer: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let explorer: WorkspaceExplorer
  var width: CGFloat = CompanionLayout.drawer

  var body: some View {
    Group {
      if store.drawerPane == .items, let drawer = store.drawerBot {
        ItemsDrawer(ui: ui, store: store, source: drawer.source, bot: drawer.bot)
          .id(drawer.source.id + "/" + drawer.bot.id)
      } else {
        FileTree(ui: ui, store: store, explorer: explorer)
      }
    }
    .environment(\.drawerWidth, width)
  }
}

/// Only where the host lets this Mac read items. Elsewhere the header names the folder.
struct BotDrawerTabs: View {
  @ObservedObject var store: CompanionStore

  static func isShown(in store: CompanionStore) -> Bool {
    store.drawerBot.map { $0.source.session.botItems.access != .hidden } ?? false
  }

  var body: some View {
    if let drawer = store.drawerBot {
      DrawerTabs(
        pane: store.drawerPane, needsYou: drawer.source.session.needsYouCounts[drawer.bot.id] ?? 0
      ) { pane in
        Task { await store.showDrawer(pane) }
      }
    }
  }
}

// elyx: controls/drawer-tabs.elyx#drawerTabs
struct DrawerTabs: View {
  let pane: BotItemsStore.Pane
  let needsYou: Int
  let choose: (BotItemsStore.Pane) -> Void
  @Namespace private var track
  @State private var hovered: BotItemsStore.Pane?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static func hint(needsYou count: Int) -> String {
    count == 0 ? "Items" : count == 1 ? "1 needs you" : "\(count) need you"
  }

  var body: some View {
    HStack(spacing: 0) {
      tab(.files, "Files").frame(width: 52)
      tab(.items, "Items").help(Self.hint(needsYou: needsYou))
        .accessibilityValue(needsYou > 0 ? Self.hint(needsYou: needsYou) : "")
    }.padding(2).frame(width: 120, height: 28)
      .liquidGlass(in: Capsule(), interactive: true)
      .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: pane)
  }

  private func tab(_ value: BotItemsStore.Pane, _ title: String) -> some View {
    let isActive = value == pane
    let isHovered = hovered == value
    return Button {
      if !isActive { choose(value) }
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: title)
          .font(isActive ? CompanionType.caption.medium : CompanionType.caption.regular)
          .foregroundStyle(isActive || isHovered ? glass.primary : glass.secondary)
        if value == .items, needsYou > 0 { Circle().fill(glass.amber).frame(width: 6, height: 6) }
      }.frame(maxWidth: .infinity).frame(height: 24)
        .background {
          if isActive {
            Capsule().fill(glass.glassSegmentSelected)
              .matchedGeometryEffect(id: "thumb", in: track)
          } else if isHovered {
            Capsule().fill(glass.glassSegmentHover)
          }
        }.contentShape(Capsule())
    }.glassControl().onHover { inside in
      if inside { hovered = value } else if hovered == value { hovered = nil }
    }.accessibilityAddTraits(isActive ? .isSelected : [])
  }
}

extension View {
  /// Both sides of the drawer keep their final width and slide with the trailing window edge, because the
  /// parent interpolates the viewport and the window on the same display link.
  func drawerSurface(_ ui: CompanionUI) -> some View { modifier(DrawerSurface(ui: ui)) }

  func drawerHeader() -> some View { modifier(DrawerHeader()) }
}

private struct DrawerSurface: ViewModifier {
  let ui: CompanionUI
  @Environment(\.glassPalette) private var glass
  @Environment(\.drawerWidth) private var width

  func body(content: Content) -> some View {
    content.frame(width: width).background(glass.sheetSubtle)
      .saveAnchor("drawer", in: ui)
      .overlay(alignment: .leading) {
        Rectangle().fill(glass.subtle).frame(width: CompanionLayout.hairline).allowsHitTesting(false)
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing).clipped()
  }
}

private struct DrawerHeader: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(.horizontal, 12).frame(height: CompanionLayout.header)
  }
}
