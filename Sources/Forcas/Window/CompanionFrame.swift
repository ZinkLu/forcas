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
  @ObservedObject private var session: ForcasStore
  @Environment(\.effectiveGlassTier) private var tier
  let content: Content
  let viewport: CompanionViewport?
  @Environment(\.glassPalette) private var glass
  @State private var headerHeight: CGFloat = CompanionLayout.header

  init(ui: CompanionUI, viewport: CompanionViewport? = nil, @ViewBuilder content: () -> Content) {
    self.ui = ui
    store = ui.store
    session = ui.store.session
    files = ui.store.files
    self.content = content()
    self.viewport = viewport
  }

  /// Only the chat canvas runs underneath the floating header; terminals, files and empty states
  /// keep their top edge right below it.
  private var overlaysHeader: Bool {
    files.document == nil && showsChatSurface(store, session)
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
      .overlay { ChoiceList(choices: ui.choices, store: store, window: columns.size) }
      .overlay(alignment: .bottom) { errors }
      .clipShape(window)
      .overlay {
        window.strokeBorder(glass.glassEdge, lineWidth: glass.increased ? 1 : CompanionLayout.hairline)
          .mask { Rectangle().fill(.black).padding(.leading, columns.leading) }
          .allowsHitTesting(false)
      }
      .environment(\.inlineChoices, ui.choices)
      .coordinateSpace(name: "Companion")
      .onPreferenceChange(SidebarFrameKey.self) { ui.sidebarTargets = $0 }
      .onContinuousHover(coordinateSpace: .named("Companion")) { phase in
        switch phase {
        case .active(let point): if ui.hover.group != nil || ui.hover.launch != nil { ui.hover.track(point) }
        case .ended: ui.hover.track(.init(x: -100, y: -100))
        }
      }
      .onChange(of: store.mode) { ui.hover.clear() }
      .onChange(of: layout) { ui.onResize() }
  }

  @ViewBuilder private func sheet(drawerWidth: CGFloat) -> some View {
    HStack(spacing: 0) {
      ZStack(alignment: .top) {
        Group {
          if let document = files.document {
            DocumentSurface(document: document, explorer: files, wrapLines: ui.wrapLines)
          } else {
            content
          }
        }
        .padding(.top, overlaysHeader ? 0 : headerHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.canvasTopChromeInset, overlaysHeader ? headerHeight : 0)
        .overlay(alignment: .bottomTrailing) {
          ClosedChatNotice(
            ui: ui, closed: store.closedChat,
            hasComposer: files.document == nil && !store.showsTerminal && store.shownSession != nil)
        }

        // Floating header above the full-bleed chat canvas.
        SheetHeader(ui: ui, store: store, files: files)
          .modifier(
            TerminalHeader(
              terminal: store.session.terminal, isOn: store.showsTerminal && files.document == nil,
              surfaceID: SurfaceID(store), connectionID: store.session.connectionID,
              hasNavigationError: store.error != nil, cache: .shared)
          )
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            headerHeight = $0
          }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if drawerWidth > 0 {
        RightDrawer(ui: ui, store: store, explorer: files)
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

  /// The lower edge of a panel that grows upwards. Subscriptions do, from Usage.
  private func base(of value: CompanionOverlay, size: CGSize) -> CGFloat? {
    guard value == .subscriptions else { return nil }
    return size.height - (store.minimal ? 12 : CompanionLayout.footer)
  }

  /// A dropdown of the header hangs 4 pt below its capsule.
  private func offset(for value: CompanionOverlay, size: CGSize) -> CGSize {
    let top: CGFloat = 40
    let right = size.width - (store.showingFiles ? CompanionLayout.drawer : 0) - 16
    switch value {
    case .subscriptions: return .init(width: store.minimal ? CompanionLayout.rail + 4 : 12, height: 0)
    case .workers: return .init(width: right - WorkersMenu.width, height: top)
    case .ports: return .init(width: right - PortPanel.width, height: top)
    case .chatMenu: return .init(width: right - ChatMenu.width, height: top)
    case .quickJump: return .init(width: (size.width - 528) / 2, height: 96)
    case .context(let target, let point):
      let height = ContextActions.height(for: target)
      return .init(
        width: min(point.x, size.width - 8 - ContextActions.width),
        height: min(point.y, size.height - 8 - height))
    case .fileMenu(let place):
      let origin = FileMenu.origin(place, in: size)
      return .init(width: origin.x, height: origin.y)
    case .sessionList:
      let left = ui.anchors["sessions"]?.minX ?? ui.companion.leading + 16
      return .init(width: min(left, size.width - 8 - SessionList.width), height: top)
    default: return .zero
    }
  }

  @ViewBuilder private func panel(_ value: CompanionOverlay, size: CGSize) -> some View {
    switch value {
    case .subscriptions: SubscriptionsPanel(ui: ui, center: store.subscriptions)
    case .workers: WorkersMenu(ui: ui, store: store)
    case .ports: PortPopover(ui: ui, store: store, center: store.forwards)
    case .chatMenu: ChatMenu(ui: ui, store: store)
    case .quickJump: QuickJump(ui: ui, store: store, ports: store.forwards)
    case .context(let target, _): ContextActions(ui: ui, target: target)
    case .fileMenu(let place): FileMenu(ui: ui, place: place)
    case .sessionList:
      if let group = store.group { SessionList(ui: ui, group: group) }
    case .settings, .addBot, .addProject, .discard, .discardAndQuit:
      Group {
        switch value {
        case .settings: PreferencesSheet(ui: ui, store: store, primary: store.primary)
        case .addBot:
          if case .bot(let form)? = ui.drafts[.add(.bots)] {
            CreateBotDialog(ui: ui, store: store, form: form)
          }
        case .addProject:
          if let form = ui.newProject { AddProjectDialog(ui: ui, store: store, form: form) }
        default: DiscardChanges(ui: ui)
        }
      }.frame(width: size.width, height: size.height).id(ui.opening)
    }
  }
}

struct CompanionScene: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let viewport: CompanionViewport?
  @Environment(\.colorScheme) private var scheme
  init(ui: CompanionUI, viewport: CompanionViewport? = nil) {
    self.ui = ui
    self.viewport = viewport
    store = ui.store
  }

  var body: some View {
    CompanionFrame(ui: ui, viewport: viewport) {
      SessionSurface(ui: ui, store: store, session: store.session)
    }.onChange(of: scheme, initial: true) { store.terminalMode = scheme == .dark ? .dark : .light }
  }
}

private struct SessionSurface: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    if store.showsTerminal {
      ShownTerminal(ui: ui, store: store, session: session)
    } else if showsChatSurface(store, session) {
      // SessionChat keys its own composer by draft and observes session changes itself; keeping it
      // mounted through async selection handoffs preserves the live WebView stack across switches.
      SessionChat(ui: ui, session: session, draft: session.activeDraft)
    } else if store.group != nil, let target = store.selection, !target.isLeaf {
      GroupContext(ui: ui, target: target)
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

/// Selection changes first, then `activeSessionId` once the target chat opens. Keeping the chat surface
/// (and its header overlap) mounted across that handoff avoids an intermediate empty pane and a pane
/// resize that would reflow the WebView mid-switch.
@MainActor private func showsChatSurface(_ store: CompanionStore, _ session: ForcasStore) -> Bool {
  guard !store.showsTerminal else { return false }
  if store.shownSession != nil { return true }
  guard session.activeSessionId != nil, let target = store.selection, !target.isTerminal else {
    return false
  }
  switch target {
  case .bot, .worktree(_, _, .chat): return true
  default: return false
  }
}

/// What is on screen: a chat or a terminal, or a Worker in its place.
struct SurfaceID: Hashable {
  let target: CompanionTarget?
  let worker: WorkerLink?

  @MainActor init(_ store: CompanionStore) {
    target = store.selection
    worker = store.workerView?.link
  }
}

/// The selected terminal, connected for as long as it is on screen.
struct ShownTerminal: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  var watches = false
  @State private var retry = UUID()

  private struct TerminalID: Hashable {
    let identity: String?
    let visible: Bool
    let attempt: UUID
  }

  var body: some View {
    // Keep LiveTerminal mounted across terminal switches (like CodeEditor for files) so switching
    // terminals never destroys its responder or flashes an empty backdrop during attach.
    LiveTerminal(
      terminal: session.terminal, menuChanged: { [ui] in ui.closeMenu = $0 }, watches: watches,
      surfaceID: SurfaceID(store), connectionID: session.connectionID,
      hasTerminalIdentity: store.terminalIdentity != nil, hasNavigationError: store.error != nil,
      cache: .shared,
      retry: {
        retry = UUID()
        Task { await store.reopenShown() }
      }
    )
    .task(id: TerminalID(identity: store.terminalIdentity, visible: store.visible, attempt: retry)) {
      await store.observeSelection()
    }
  }
}
