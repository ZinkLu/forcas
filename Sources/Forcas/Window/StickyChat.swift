import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Full-footprint surface backdrop for `StickyChat` matching Main Window Minimal Mode: frosted native
/// `.sidebar` behind the icon rail (including any leading shoulder ear) and crisp `glass.sheet` paper
/// behind the chat pane (including any trailing shoulder ear).
struct StickyPanelBackdrop: View {
  let railWidth: CGFloat
  @Environment(\.glassPalette) private var glass
  @Environment(\.effectiveGlassTier) private var tier

  var body: some View {
    HStack(spacing: 0) {
      Color.clear
        .frame(width: railWidth)
        .frame(maxHeight: .infinity)
        .glassSurface(.sidebar, in: Rectangle(), showRim: false)
      Rectangle()
        .fill(tier == .solid ? glass.ink(0xFFFFFF, 0x13151A) : glass.sheet)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

/// The small panel that unfolds from the notch. Directly reuses the main window's Minimal Mode
/// components (`MinimalSidebar`, `SheetHeader`, `SessionSurface`, `RailPopovers`, `OverlayHost`)
/// with compact chrome toggles so every dock host shares one unified UI & WebView Canvas stack.
// elyx: blocks/notch-dock.elyx#stickyPanel
struct StickyChat: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  /// The panel stands still. Until then nothing here takes the keyboard.
  var ready = true
  @Environment(\.glassPalette) private var glass
  @Environment(\.colorScheme) private var scheme
  @State private var headerHeight: CGFloat = CompanionLayout.header

  private var overlaysHeader: Bool {
    showsChatSurface(store, session)
  }

  var body: some View {
    GeometryReader { proxy in
      let size = proxy.size
      HStack(spacing: 0) {
        MinimalSidebar(store: store, ui: ui, isSticky: true)
        ZStack(alignment: .top) {
          SessionSurface(ui: ui, store: store, session: session, isCompact: true, isReady: ready)
            .padding(.top, overlaysHeader ? 0 : headerHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.paneFind, ui.find)
            .environment(\.canvasTopChromeInset, overlaysHeader ? headerHeight : 0)
            .overlay(alignment: .bottomTrailing) {
              ClosedChatNotice(
                ui: ui, closed: store.closedChat,
                hasComposer: !store.showsTerminal && store.shownSession != nil)
            }
            .overlay(alignment: .top) {
              problem.padding(.top, overlaysHeader ? headerHeight : 0)
            }

          SheetHeader(ui: ui, store: store, files: store.files, isSticky: true)
            .modifier(
              TerminalHeader(
                terminal: session.terminal, isOn: store.showsTerminal,
                surfaceID: SurfaceID(store), connectionID: session.connectionID,
                hasNavigationError: store.error != nil, cache: .shared)
            )
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              headerHeight = $0
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) {
          Rectangle().fill(glass.sheetEdge)
            .frame(width: glass.increased ? 1 : CompanionLayout.hairline)
            .allowsHitTesting(false)
        }
      }
      .overlay {
        if ui.overlay == nil {
          RailPopovers(ui: ui, store: store, hover: ui.hover, isMinimal: true, containerSize: size)
        }
      }
      .overlay { OverlayHost(ui: ui, store: store, containerSize: size) }
      .overlay { ChoiceList(choices: ui.choices, store: store, window: size) }
    }
    .environment(\.inlineChoices, ui.choices)
    .coordinateSpace(name: "Companion")
    .onPreferenceChange(SidebarFrameKey.self) { ui.sidebarTargets = $0 }
    .onContinuousHover(coordinateSpace: .named("Companion")) { phase in
      switch phase {
      case .active(let point):
        if ui.hover.group != nil || ui.hover.launch != nil { ui.hover.track(point) }
      case .ended:
        ui.hover.track(.init(x: -100, y: -100))
      }
    }
    .onChange(of: store.mode) { ui.hover.clear() }
    .font(CompanionType.body.regular).focusEffectDisabled().tint(glass.accent)
    .onChange(of: scheme, initial: true) { store.terminalMode = scheme == .dark ? .dark : .light }
  }

  @ViewBuilder private var problem: some View {
    if let issue = store.error, ui.overlay == nil {
      HStack(spacing: 8) {
        Text(verbatim: issue).font(CompanionType.caption.regular).foregroundStyle(glass.primary).lineLimit(2)
        if let url = store.failedLink {
          PillButton("Copy Link", height: 24) { ExternalLink.copy(url.absoluteString) }.fixedSize()
        }
        IconAction("Dismiss", "x-close", side: 20, size: 12, svg: true) { store.error = nil }
      }.padding(.horizontal, 12).frame(minHeight: 32).panelSurface().padding(8)
    }
  }
}

/// The chat's title, used in the drag preview.
struct PanelTitle: View {
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      if let agent = store.panelAgent {
        IdentityGlyph(icon: AgentLabel.icon(agent)).foregroundStyle(glass.agent)
      }
      Text(verbatim: store.panelTitle).font(CompanionType.label.medium).foregroundStyle(glass.secondary)
        .lineLimit(1).truncationMode(.tail)
    }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }
}

/// Opens the window on the same chat.
// elyx: blocks/notch-dock.elyx#expandButton
struct ExpandButton: View {
  let ui: CompanionUI
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button {
      ui.onExpand()
    } label: {
      HStack(spacing: 4) {
        Glyph("move-diagonal")
        Text("Expand").font(CompanionType.caption.medium).fixedSize()
      }
      .foregroundStyle(glass.primary)
      .padding(.leading, 8).padding(.trailing, 10)
      .frame(height: 28).contentShape(Capsule())
    }
    .liquidGlassControl().liquidGlass(in: Capsule(), interactive: true)
    .fixedSize().help("Open Window ⌘O").accessibilityLabel("Expand")
  }
}
