import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// The production panel and offscreen verifier share this exact hierarchy. Content is injected
/// at the session boundary, so the chrome can also be exercised without pairing a runtime.
struct CompanionFrame<Content: View>: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var ui: CompanionUI
  @ObservedObject var files: WorkspaceExplorer
  @Environment(\.effectiveGlassTier) private var tier
  let content: Content
  let viewport: CompanionViewport?
  @Environment(\.glassPalette) private var glass

  init(ui: CompanionUI, viewport: CompanionViewport? = nil, @ViewBuilder content: () -> Content) {
    self.ui = ui
    store = ui.store
    files = ui.store.files
    self.content = content()
    self.viewport = viewport
  }

  var body: some View {
    let layout = ui.companion
    let columns = viewport ?? CompanionViewport(layout)
    let window = RoundedRectangle(cornerRadius: CompanionLayout.windowRadius, style: .continuous)
    HStack(spacing: 0) {
      ZStack(alignment: .leading) {
        if columns.railOpacity < 1 {
          StandardSidebar(store: store, ui: ui).opacity(1 - columns.railOpacity)
        }
        if columns.railOpacity > 0 {
          MinimalSidebar(store: store, ui: ui).opacity(columns.railOpacity)
        }
      }.frame(width: columns.leading, alignment: .leading).clipped()
        .glassSurface(.sidebar)
      sheet(drawerWidth: columns.drawer)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tier == .solid ? glass.ink(0xFFFFFF, 0x13151A) : glass.sheet)
        .overlay(alignment: .leading) {
          Rectangle().fill(glass.sheetEdge).frame(width: glass.increased ? 1 : CompanionLayout.hairline)
            .allowsHitTesting(false)
        }
    }.frame(width: columns.size.width, height: columns.size.height)
      .font(CompanionType.body.regular).focusEffectDisabled().tint(glass.accent)
      .overlay {
        if ui.overlay == nil {
          RailPopovers(ui: ui, store: store, hover: ui.hover)
          UsageHint(ui: ui, center: store.subscriptions, hover: ui.hover)
        }
      }
      .overlay { OverlayHost(ui: ui, store: store) }
      .overlay(alignment: .bottom) { errors }
      .clipShape(window)
      .overlay {
        window.strokeBorder(glass.glassEdge, lineWidth: glass.increased ? 1 : CompanionLayout.hairline)
          .mask { Rectangle().padding(.leading, columns.leading) }
          .allowsHitTesting(false)
      }
      .environment(\.inlineChoices, ui.choices)
      .coordinateSpace(name: "Companion")
      .onPreferenceChange(SidebarFrameKey.self) { ui.sidebarTargets = $0 }
      .onContinuousHover(coordinateSpace: .named("Companion")) { phase in
        switch phase {
        case .active(let point): if ui.hover.group != nil || ui.hover.branch != nil { ui.hover.track(point) }
        case .ended: ui.hover.track(.init(x: -100, y: -100))
        }
      }
      .onChange(of: store.mode) { ui.hover.clear() }
      .onChange(of: layout) { ui.onResize() }
  }

  @ViewBuilder private func sheet(drawerWidth: CGFloat) -> some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        SheetHeader(ui: ui, store: store, files: files)
          .environment(
            \.colorScheme,
            store.showsTerminal && files.document == nil
              ? .dark : (glass.dark ? .dark : .light))
        Group {
          if let document = files.document {
            DocumentSurface(document: document, explorer: files, wrapLines: ui.wrapLines)
          } else {
            content
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if drawerWidth > 0 {
        FileTree(ui: ui, store: store, explorer: files)
          .frame(width: drawerWidth, alignment: .leading).clipped()
      }
    }
  }

  @ViewBuilder private var errors: some View {
    if let issue = store.error, ui.overlay == nil {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.circle").foregroundStyle(glass.error)
        Text(verbatim: issue).font(CompanionType.caption.regular).foregroundStyle(glass.primary).lineLimit(3)
        IconAction("Dismiss", "x-close", side: 20, size: 12, svg: true) { store.error = nil }
      }.padding(.horizontal, 12).frame(minHeight: 32).frame(maxWidth: 400)
        .panelSurface().padding(.bottom, 12).padding(.leading, ui.companion.leading)
    }
  }
}

private struct OverlayHost: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass
  @State private var pickerHeight: CGFloat = 0

  var body: some View {
    if let overlay = ui.overlay {
      let size = ui.companion.size
      let base = base(of: overlay, size: size)
      ZStack(alignment: .topLeading) {
        if overlay.dim {
          Rectangle().fill(glass.scrim).contentShape(Rectangle())
            .onTapGesture { ui.show(nil) }
        }
        panel(overlay, size: size)
          .frameInCompanion { frame in
            guard ui.overlay == overlay else { return }
            ui.overlayFrame = frame
            if overlay == .hosts { pickerHeight = frame.height }
            if case .newSession = overlay { pickerHeight = frame.height }
          }
          .frame(height: base, alignment: .bottom)
          .offset(offset(for: overlay, size: size))
          .transition(
            .asymmetric(
              insertion: .scale(scale: 0.98, anchor: base == nil ? .top : .bottomLeading)
                .combined(with: .opacity),
              removal: .identity))
      }.frame(width: size.width, height: size.height, alignment: .topLeading)
        .tint(glass.accent).focusEffectDisabled()
    }
  }

  /// Subscriptions grow upwards from Usage. They hang from the header only when its button opened them.
  private var risesFromUsage: Bool { (ui.opener?.minX ?? 0) < ui.companion.leading }

  /// The lower edge of a panel that grows upwards.
  private func base(of value: CompanionOverlay, size: CGSize) -> CGFloat? {
    guard value == .subscriptions, risesFromUsage else { return nil }
    return size.height - (store.minimal ? 12 : CompanionLayout.footer)
  }

  private func offset(for value: CompanionOverlay, size: CGSize) -> CGSize {
    let right = size.width - (store.showingFiles ? CompanionLayout.drawer : 0) - 24
    switch value {
    case .newSession(let target, _):
      let row = ui.sidebarTargets[target]
      return .init(
        width: store.minimal ? CompanionLayout.rail + 4 : CompanionLayout.sidebar - 8,
        height: ui.companion.popoverTop(row?.minY ?? 88, height: max(164, pickerHeight)))
    case .subscriptions:
      guard risesFromUsage else { return .init(width: right - 376, height: 52) }
      return .init(width: store.minimal ? CompanionLayout.rail + 4 : 12, height: 0)
    case .ports: return .init(width: right - 344, height: 52)
    case .quickJump: return .init(width: (size.width - 528) / 2, height: 96)
    case .hosts:
      guard store.minimal else { return .init(width: 228, height: 12) }
      // Clamp with the unfiltered list so the field stays put while a search shortens the list.
      let rows = store.quickJump("", hostsOnly: true).count
      let height = max(pickerHeight, SSHHostPicker.height(rows: rows))
      return SSHHostPicker.railOffset(
        beside: ui.anchors["sidebarAdd"], height: height, in: ui.companion)
    case .context(_, let point):
      return .init(width: min(point.x, size.width - 184), height: min(point.y, size.height - 168))
    case .sessionList:
      return .init(
        width: ui.companion.leading + (store.mode == .bots ? 88 : 16), height: CompanionLayout.header)
    default: return .zero
    }
  }

  @ViewBuilder private func panel(_ value: CompanionOverlay, size: CGSize) -> some View {
    switch value {
    case .subscriptions: SubscriptionsPanel(ui: ui, center: store.subscriptions)
    case .ports: PortPopover(store: store, center: store.forwards)
    case .quickJump: QuickJump(ui: ui, store: store, ports: store.forwards)
    case .hosts: SSHHostPicker(ui: ui, store: store).onDisappear { pickerHeight = 0 }
    case .context(let target, _): ContextActions(ui: ui, target: target)
    case .sessionList:
      if let group = store.group { SessionList(ui: ui, group: group) }
    case .newSession(let target, let new):
      SessionPopup(ui: ui, store: store, target: target, creatingWorktree: new).id(target)
    case .settings, .addBot, .addProject, .discard, .discardAndQuit:
      Group {
        switch value {
        case .settings: PreferencesSheet(ui: ui, store: store, primary: store.primary)
        case .addBot, .addProject: AddResource(ui: ui, store: store, bot: value == .addBot)
        default: DiscardChanges(ui: ui)
        }
      }.frame(width: size.width, height: size.height)
    }
  }
}

struct CompanionScene: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let viewport: CompanionViewport?
  init(ui: CompanionUI, viewport: CompanionViewport? = nil) {
    self.ui = ui
    self.viewport = viewport
    store = ui.store
  }

  var body: some View {
    CompanionFrame(ui: ui, viewport: viewport) {
      SessionSurface(ui: ui, store: store, session: store.session)
    }
  }
}

private struct SessionSurface: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  @State private var retry = UUID()
  @Environment(\.glassPalette) private var glass

  private struct SurfaceID: Hashable {
    let target: CompanionTarget?
    let worker: WorkerLink?
  }
  private var surface: SurfaceID { .init(target: store.selection, worker: store.workerView?.link) }

  private struct TerminalID: Hashable {
    let identity: String?
    let visible: Bool
    let attempt: UUID
  }
  var body: some View {
    if store.showsTerminal {
      LiveTerminal(terminal: session.terminal) {
        retry = UUID()
        Task { await store.reopenShown() }
      }.id(surface)
        .task(id: TerminalID(identity: store.terminalIdentity, visible: store.visible, attempt: retry)) {
          await store.observeSelection()
        }
    } else if let id = store.shownSession, id == session.activeSessionId {
      SessionChat(ui: ui, session: session, draft: session.activeDraft)
        .id(surface)
    } else if let group = store.group, let target = store.selection, !target.isLeaf {
      GroupContext(ui: ui, group: group, target: target)
    } else if !session.connectionStatus.isConnected {
      HStack(spacing: 8) {
        Text(verbatim: session.connectionStatus.badgeText).font(.system(size: 12)).foregroundStyle(
          glass.secondary)
        PillButton("Settings", symbol: "gearshape") { ui.show(.settings) }
        if case .offline = session.connectionStatus {
          PillButton("Reconnect", symbol: "arrow.clockwise") { Task { await session.connectBestAvailable() } }
        }
      }
    } else if !store.busy, store.selection == nil {
      PillButton(store.mode.creationLabel, symbol: "plus", primary: true, height: 32, action: ui.add)
    } else if let problem = session.lastErrorMessage {
      Text(verbatim: problem).foregroundStyle(glass.error).font(.system(size: 11)).padding(16)
    }
  }
}
