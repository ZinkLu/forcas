import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// What the right capsule of the header holds, from left to right. A part that leaves shortens the capsule
/// from the left, so the drawer and More always stay where they are.
struct HeaderControls: Equatable {
  enum Part: Hashable { case wrap, keepOpen, find, workers, ports, files, more }

  var parts: [Part] = [.files, .more]
  /// Workers at work. One that waits for a person is not counted.
  var workers: String?
  /// Nil without a forward. The button is there all the same.
  var ports: String?
  var canOpenFiles = false
  var canOpenMenu = false

  init(
    workers: Int, ports: Int, hasSelection: Bool, isTerminal: Bool = false, isWorker: Bool = false,
    closes: Bool = false, hasFile: Bool = false, canWrap: Bool = false, showsChat: Bool = true
  ) {
    canOpenFiles = hasSelection
    canOpenMenu = hasSelection
    if hasFile {
      if canWrap { parts.insert(contentsOf: [.wrap, .find], at: 0) }
      return
    }
    if hasSelection, !isWorker {
      self.ports = ChatWorkerRoster.badge(ports)
      parts.insert(.ports, at: 0)
    }
    // A terminal has no Workers of its own. One that is a Worker still lists those of its chat.
    if !isTerminal || isWorker, let count = ChatWorkerRoster.badge(workers) {
      self.workers = count
      parts.insert(.workers, at: 0)
    }
    if hasSelection, !isTerminal, showsChat { parts.insert(.find, at: 0) }
    if isWorker, closes { parts.insert(.keepOpen, at: 0) }
  }

  @MainActor init(_ store: CompanionStore) {
    let document = store.files.document
    let closes = store.workerClosing.map { if case .at = $0.closing { true } else { false } } ?? false
    self.init(
      workers: store.workers.running, ports: store.forwards.active.count,
      hasSelection: store.selection != nil, isTerminal: store.showsTerminal,
      isWorker: store.workerView != nil, closes: closes, hasFile: document != nil,
      canWrap: document?.text != nil, showsChat: showsChatSurface(store, store.session))
  }
}

/// One glass capsule on each side. Only the part under the pointer reacts.
// elyx: blocks/sheet-header.elyx#sheetHeaderBot
struct SheetHeader: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var files: WorkspaceExplorer
  @ObservedObject private var forwards: PortForwardCenter
  let isSticky: Bool
  @Environment(\.isCanvasSlotActive) private var active
  @Environment(\.glassPalette) private var glass

  init(ui: CompanionUI, store: CompanionStore, files: WorkspaceExplorer, isSticky: Bool = false) {
    self.ui = ui
    self.store = store
    self.files = files
    self.isSticky = isSticky
    forwards = store.forwards
  }

  var controls: HeaderControls { HeaderControls(store) }

  var body: some View {
    let previewing = !isSticky && files.document != nil
    HStack(spacing: isSticky ? 8 : 12) {
      if active, ui.find.isOpen {
        // Use the header's own height so the search field never covers the first match.
        ViewThatFits(in: .horizontal) {
          title.fixedSize()
          Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading)
        PaneFindBar(find: ui.find)
      } else {
        title.frame(maxWidth: .infinity, alignment: .leading)
        if isSticky {
          if showsChatSurface(store, store.session) {
            GlassIconButton("Find ⌘F", "search", side: 28, action: ui.openFind)
          }
          ExpandButton(ui: ui)
        } else {
          actions(controls).fixedSize()
        }
      }
    }
    .glassGroup(spacing: 8)
    .padding(.horizontal, isSticky ? 12 : 16)
    .frame(height: CompanionLayout.header)
    .contentShape(Rectangle())
    .modifier(HeaderWindowDrag(ui: ui, enabled: !isSticky && !ui.find.isOpen))
    .overlay(alignment: .bottom) {
      if store.showsTerminal && !previewing {
        Rectangle().fill(glass.increased ? glass.subtle : glass.terminalHeaderLine)
          .frame(height: CompanionLayout.hairline).allowsHitTesting(false)
      }
    }
    .saveAnchor("sheetHeader", in: ui)
    .onChange(of: SurfaceID(store)) { if active { ui.find.close(restoreFocus: false) } }
    .onChange(of: files.document?.id) { if active, !isSticky { ui.find.close(restoreFocus: false) } }
    .onChange(of: active) { if !active { ui.find.close(restoreFocus: false) } }
  }

  private var title: some View {
    HStack(spacing: isSticky ? 6 : 8) {
      if !isSticky, let document = files.document {
        HeaderBack(help: "Back to Session", action: ui.dismissFile)
        fileTitle(document)
      } else {
        if store.workerView != nil {
          HeaderBack(help: "Back to Chat") { Task { await store.closeWorker() } }
            .saveAnchor("headerBack", in: ui)
        }
        HeaderTitle(ui: ui, store: store, isSticky: isSticky)
      }
    }
  }

  private func fileTitle(_ document: WorkspaceDocument) -> some View {
    HStack(spacing: 6) {
      FileIcon(kind: FileKind(name: document.name))
      Text(verbatim: document.name).font(CompanionType.label.medium).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.middle)
    }
    .padding(.horizontal, 10)
    .headerCapsule(interactive: false)
    .help(document.path.joined(separator: "/"))
  }

  // elyx: controls/header-group.elyx#headerActions
  private func actions(_ controls: HeaderControls) -> some View {
    HStack(spacing: 0) {
      ForEach(controls.parts, id: \.self) { part in segment(part, controls) }
    }.headerCapsule(interactive: true).saveAnchor("headerActions", in: ui)
  }

  @ViewBuilder private func segment(_ part: HeaderControls.Part, _ controls: HeaderControls) -> some View {
    switch part {
    case .find:
      HeaderAction(label: "Find ⌘F", icon: "search", action: ui.openFind)
        .saveAnchor("paneFind", in: ui)
    case .wrap:
      HeaderAction(label: "Wrap Lines", icon: "text-wrap", isOpen: ui.wrapLines) { ui.wrapLines.toggle() }
        .accessibilityValue(ui.wrapLines ? "On" : "Off")
    case .keepOpen:
      if let closing = store.workerClosing { KeepOpenButton(closing: closing) }
    case .workers:
      HeaderCount(
        label: "Workers", icon: "layers-summary", count: controls.workers, isOpen: ui.overlay == .workers
      ) { ui.toggle(.workers) }
      .saveAnchor("workers", in: ui)
    case .ports:
      HeaderCount(
        label: "Ports", icon: "port-globe", count: controls.ports, isOpen: ui.overlay == .ports
      ) { ui.toggle(.ports) }
      .saveAnchor("ports", in: ui)
    case .files:
      HeaderAction(
        label: "Files", icon: "panel-right", isOpen: store.showingFiles && controls.canOpenFiles,
        action: ui.toggleFiles
      ).disabled(!controls.canOpenFiles).accessibilityValue(store.showingFiles ? "Open" : "Closed")
    case .more:
      HeaderAction(label: "More", icon: "more-dots", isOpen: ui.overlay == .chatMenu) {
        ui.toggle(.chatMenu)
      }.disabled(!controls.canOpenMenu).saveAnchor("more", in: ui)
    }
  }
}

/// Where the shown chat, terminal or Worker belongs, and its title. The first part finds it in the sidebar,
/// the second one switches to another.
// elyx: blocks/sheet-header.elyx#sheetHeaderBot.titleCluster
struct HeaderTitle: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  var isSticky = false
  @Environment(\.glassPalette) private var glass

  /// The Main Chat belongs to its Bot, so the Bot is named once.
  private var isMain: Bool {
    guard let group = store.group, group.id.mode == .bots else { return false }
    return group.carries(store.selection)
  }

  private var branch: CompanionBranch? {
    guard let selected = store.selection, case .worktree = selected else { return nil }
    return store.group?.branches.first { $0.id.groupKey == selected.groupKey }
  }

  var body: some View {
    HStack(spacing: 0) {
      if let worker = store.workerView {
        reveal { workerBadge(worker) }
        rule
        workerTitle(worker)
      } else if let group = store.group {
        reveal { badge(group) }
        if !isMain, leaf != nil { rule }
        sessions(group)
      } else {
        Text(verbatim: store.mode.rawValue).font(CompanionType.label.medium)
          .foregroundStyle(glass.primary).padding(.horizontal, 10)
      }
    }.lineLimit(1).truncationMode(.tail)
      .headerCapsule(interactive: store.group != nil || store.workerView != nil)
  }

  private var leaf: CompanionRow? {
    store.selected.flatMap { $0.id.isLeaf && !isMain ? $0 : nil }
  }

  private var rule: some View {
    Rectangle().fill(glass.borderDropSlot).frame(width: CompanionLayout.hairline, height: 12)
      .opacity(ui.overlay == .sessionList ? 0 : 1)
  }

  private func reveal<Label: View>(@ViewBuilder _ content: () -> Label) -> some View {
    let label = content()
    return Button {
      if isSticky { ui.toggle(.sessionList) } else { ui.locateInSidebar() }
    } label: {
      TagWidth(limit: isSticky ? 140 : 240) { label }.headerSegment()
    }.glassControl().help(isSticky ? "Switch Chat" : "Reveal in Sidebar").layoutPriority(1)
      .saveAnchor("headerContext", in: ui)
  }

  @ViewBuilder private func badge(_ group: CompanionGroup) -> some View {
    if let branch {
      HStack(spacing: 8) {
        Circle().fill(glass.rail(branch.rail, line: true)).frame(width: 6, height: 6)
        name(group.header.title + " / " + branch.title)
        Text(verbatim: branch.host).font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
          .fixedSize()
      }.padding(.horizontal, 8)
    } else if group.id.mode == .term {
      HStack(spacing: 4) {
        IdentityGlyph(icon: group.header.icon).foregroundStyle(glass.secondary)
        name(group.header.title)
      }.padding(.horizontal, 8)
    } else {
      HStack(spacing: 8) {
        Avatar(row: group.header, size: 16)
        name(group.header.title, isMain: isMain)
      }.padding(.leading, 4).padding(.trailing, 8)
    }
  }

  private func name(_ text: String, isMain: Bool = false) -> some View {
    Text(verbatim: text).font(CompanionType.label.medium)
      .foregroundStyle(isMain ? glass.primary : glass.secondary)
  }

  private func sessions(_ group: CompanionGroup) -> some View {
    let isOpen = ui.overlay == .sessionList
    let title = leaf?.title
    let help =
      switch group.id.mode {
      case .bots: "Switch Chat"
      case .projects: "Switch Session"
      case .term: "Switch Terminal"
      }
    return Button {
      ui.toggle(.sessionList)
    } label: {
      HStack(spacing: 4) {
        if let leaf, group.id.mode != .bots {
          IdentityGlyph(icon: leaf.icon).foregroundStyle(glass.agent)
        }
        if let title {
          Text(verbatim: title).font(CompanionType.label.medium).foregroundStyle(glass.primary)
        }
        Glyph("chevron-down").foregroundStyle(isOpen ? glass.primary : glass.secondary)
          .rotationEffect(.degrees(isOpen ? 180 : 0))
      }.padding(.leading, title == nil ? 4 : 8).padding(.trailing, 8).headerSegment(isOpen: isOpen)
    }.glassControl().help(help).accessibilityLabel(help).accessibilityValue(title ?? group.header.title)
      .saveAnchor("sessions", in: ui)
  }

  private func workerBadge(_ worker: WorkerView) -> some View {
    HStack(spacing: 4) {
      IdentityGlyph(icon: worker.worker?.agent.map { AgentLabel.icon($0) } ?? .asset("chat-bubble"))
        .foregroundStyle(glass.agent)
      name(Self.identity(of: worker))
    }.padding(.horizontal, 8)
  }

  private func workerTitle(_ worker: WorkerView) -> some View {
    HStack(spacing: 4) {
      Text(verbatim: worker.title).font(CompanionType.label.medium).foregroundStyle(glass.primary)
      if worker.isReadOnly {
        Text(verbatim: "Read-only · " + worker.host).font(CompanionType.micro.regular)
          .foregroundStyle(glass.secondary).fixedSize()
      }
    }.padding(.horizontal, 8).help(worker.title).accessibilityElement(children: .combine)
  }

  /// `Atlas · Codex`
  static func identity(of view: WorkerView) -> String {
    [view.worker?.name ?? "Worker", view.worker?.agent.map { AgentLabel.name($0, short: true) }]
      .compactMap { $0 }.joined(separator: " · ")
  }
}

/// A capsule of its own that goes back to the chat of a Worker, or from a file to its session.
// elyx: controls/header-group.elyx#headerBack
struct HeaderBack: View {
  let help: String
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Glyph("arrow-left").foregroundStyle(hovered ? glass.primary : glass.secondary)
        Text("Back").font(CompanionType.label.medium).foregroundStyle(glass.primary).fixedSize()
      }.padding(.leading, 8).padding(.trailing, 12).frame(height: 28)
        .contentShape(Capsule())
    }.liquidGlassControl()
      .liquidGlass(in: Capsule(), interactive: true)
      .onHover { hovered = $0 }.help(help).fixedSize()
  }
}

/// A glyph and a number.
// elyx: controls/header-group.elyx#headerCount
struct HeaderCount: View {
  let label: String
  let icon: String
  let count: String?
  let isOpen: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Glyph(icon).foregroundStyle(isOpen || hovered ? glass.primary : glass.secondary)
        if let count {
          Text(verbatim: count).font(CompanionType.label.medium).foregroundStyle(glass.primary)
            .contentTransition(.numericText())
        }
      }.padding(.horizontal, 8).frame(minWidth: count == nil ? 28 : 40).headerSegment(isOpen: isOpen)
    }.glassControl().onHover { hovered = $0 }
      .help(label).accessibilityLabel(label).accessibilityValue(count ?? "None")
  }
}

// elyx: controls/header-group.elyx#headerAction
struct HeaderAction: View {
  let label: String
  let icon: String
  var isOpen = false
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      Glyph(icon)
        .foregroundStyle(!isEnabled ? glass.disabled : isOpen || hovered ? glass.primary : glass.secondary)
        .frame(width: 28).headerSegment(isOpen: isOpen)
    }.glassControl(disabled: 1).onHover { hovered = $0 }.help(label).accessibilityLabel(label)
  }
}

/// Orca closes a finished Worker after two minutes. The time runs here, and a click stops it.
// elyx: blocks/sheet-header.elyx#sheetHeaderWorkerDone.keepOpen
struct KeepOpenButton: View {
  let closing: WorkerClosingFeed
  @Environment(\.glassPalette) private var glass

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { time in
      if let left = closing.closing.countdown(at: time.date) {
        Button {
          Task { await closing.keepOpen() }
        } label: {
          HStack(spacing: 4) {
            Text(verbatim: closing.failed ? "Retry" : "Keep Open").font(CompanionType.label.medium)
              .foregroundStyle(glass.primary)
            Text(verbatim: left).font(CompanionType.label.regular).foregroundStyle(glass.secondary)
          }.fixedSize().padding(.horizontal, 8).headerSegment()
        }.glassControl().disabled(closing.sending).help("This chat closes when the countdown ends")
      }
    }
  }
}

/// The fill of one part of a capsule. The capsule itself stays pure native Liquid Glass.
private struct HeaderSegment: ViewModifier {
  let isOpen: Bool
  @State private var hovered = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.glassPalette) private var glass

  func body(content: Content) -> some View {
    content.frame(height: 24).contentShape(Capsule())
      .background(
        isOpen ? glass.glassSegmentSelected : hovered && isEnabled ? glass.glassSegmentHover : .clear,
        in: Capsule()
      )
      .onHover { hovered = $0 }
  }
}

private struct HeaderWindowDrag: ViewModifier {
  let ui: CompanionUI
  let enabled: Bool

  func body(content: Content) -> some View {
    if enabled { content.windowDrag(ui) } else { content }
  }
}

private extension View {
  func headerSegment(isOpen: Bool = false) -> some View { modifier(HeaderSegment(isOpen: isOpen)) }
}

extension View {
  /// Floating Liquid Glass capsule of the header, shared with the preview window bar.
  func headerCapsule(interactive: Bool = true) -> some View {
    padding(.horizontal, 2).frame(height: 28)
      .liquidGlass(in: Capsule(), interactive: interactive)
  }
}
