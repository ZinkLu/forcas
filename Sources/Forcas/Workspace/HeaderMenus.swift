import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// The line of a dropdown that the arrow keys or the pointer are on.
struct ListCursor<ID: Hashable>: Equatable {
  var id: ID?

  mutating func move(_ step: Int, in rows: [ID]) {
    guard !rows.isEmpty else {
      id = nil
      return
    }
    guard let index = id.flatMap({ rows.firstIndex(of: $0) }) else {
      id = step > 0 ? rows.first : rows.last
      return
    }
    id = rows[((index + step) % rows.count + rows.count) % rows.count]
  }
}

extension View {
  /// ↑, ↓ and Return belong to a dropdown for as long as it is open.
  func dropdownKeys(
    _ overlay: CompanionOverlay, in ui: CompanionUI, move: @escaping (Int) -> Void,
    confirm: @escaping () -> Void
  ) -> some View {
    onAppear {
      ui.onNavigate = move
      ui.onConfirm = confirm
    }.onDisappear {
      guard ui.overlay == overlay else { return }
      ui.onNavigate = nil
      ui.onConfirm = nil
    }
  }

  func dropdownRow(isCurrent: Bool = false, isActive: Bool) -> some View {
    frame(height: 28).contentShape(Rectangle())
      .rowSurface(selected: isCurrent, hovered: isActive, inPanel: true)
  }
}

/// One Worker in the menu. A finished one only says when it ended.
struct WorkerMenuItem: Identifiable, Equatable {
  enum State: Equatable { case running, current, opening, unavailable, finished }

  let id: String
  let title: String
  let agent: String?
  var note: String?
  let state: State
  /// It has the ring, also while it is on screen.
  let isAtWork: Bool
  var link: WorkerLink?

  var isEnabled: Bool { link != nil && state != .unavailable && state != .opening }

  /// - Parameter host: The server it runs on. Nil on the chat's own.
  init(_ worker: OrcaChatWorker, host: String?, home: String?, current: WorkerLink?, opening: WorkerLink?) {
    id = worker.dispatchId
    title = worker.title.isEmpty ? worker.name : worker.title
    agent = worker.agent
    link = worker.link
    isAtWork = worker.isRunning
    if worker.state == .unavailable {
      state = .unavailable
      note = (host ?? home).map { $0 + " offline" } ?? "Offline"
    } else if opening?.dispatchId == worker.dispatchId {
      state = .opening
      note = "Opening…"
    } else {
      state = current?.dispatchId == worker.dispatchId ? .current : .running
      note = host
    }
  }

  init(_ worker: BotChatTreeWorker, current: WorkerLink?, opening: WorkerLink?, now: Date = .now) {
    // The same Worker can be in both lists for a moment.
    id = "done:" + worker.key
    title = worker.title.isEmpty ? "Worker" : worker.title
    agent = worker.agent
    link = worker.link
    isAtWork = false
    let isOpening = opening != nil && opening?.dispatchId == worker.dispatchId
    let isCurrent = current != nil && current?.dispatchId == worker.dispatchId
    state = isOpening ? .opening : isCurrent ? .current : .finished
    let age = BotItemRow.age(Date(timeIntervalSince1970: worker.cursorTime / 1000), at: now)
    note = isOpening ? "Opening…" : worker.state == .failed ? "Failed" : worker.settledUndated ? nil : age
  }
}

/// The Workers of the shown chat. A click opens one in the middle column, and Orca's window stays as it is.
/// The rows keep the order they started in.
// elyx: blocks/workers-popover.elyx#workersPopover
struct WorkersMenu: View {
  static let width: CGFloat = 240
  static let limit = 7

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @State private var cursor = ListCursor<String>()
  @State private var history: WorkerHistory?
  @Environment(\.glassPalette) private var glass

  private static let earlier = "earlier"

  static func height(rows: Int) -> CGFloat { CGFloat(min(rows, limit)) * 32 - 4 }

  private var running: [WorkerMenuItem] {
    store.workers.workers.map {
      WorkerMenuItem(
        $0, host: store.hostName(of: $0), home: store.parentSource?.label, current: store.workerView?.link,
        opening: store.openingWorker)
    }
  }

  private var finished: [WorkerMenuItem] {
    (history?.rows ?? []).map {
      WorkerMenuItem($0, current: store.workerView?.link, opening: store.openingWorker)
    }
  }

  private var items: [WorkerMenuItem] { running + finished }

  var body: some View {
    let running = running
    let finished = finished
    VStack(spacing: 4) {
      if !running.isEmpty { list(running) }
      if let history, history.hasMore || !finished.isEmpty {
        if !running.isEmpty { PanelRule() }
        if !finished.isEmpty { list(finished) }
        if history.hasMore { more(history) }
      }
      if running.isEmpty, finished.isEmpty, history?.hasMore != true {
        Text("No Workers").font(CompanionType.label.regular).foregroundStyle(glass.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 28)
      }
    }.padding(8).frame(width: Self.width).panelSurface(radius: 16)
      .onAppear { history = store.workerHistory() }
      .dropdownKeys(.workers, in: ui) { step in
        let rows = items.filter(\.isEnabled).map(\.id) + (history?.hasMore == true ? [Self.earlier] : [])
        cursor.move(step, in: rows)
      } confirm: {
        if cursor.id == Self.earlier {
          loadEarlier()
        } else if let item = items.first(where: { $0.id == cursor.id }) {
          open(item)
        }
      }
  }

  private func list(_ items: [WorkerMenuItem]) -> some View {
    ScrollViewReader { reader in
      FadingScroll(axis: .vertical, leading: 0, trailing: 24) {
        VStack(spacing: 4) {
          ForEach(items) { item in row(item).id(item.id) }
        }
      }.frame(height: Self.height(rows: items.count))
        .onChange(of: cursor) { _, next in
          if items.count > Self.limit, let id = next.id { reader.scrollTo(id) }
        }
    }
  }

  private func row(_ item: WorkerMenuItem) -> some View {
    Button {
      open(item)
    } label: {
      WorkerMenuRow(item: item, isActive: cursor.id == item.id)
    }.glassControl(disabled: 1).disabled(!item.isEnabled).help(item.title)
      .accessibilityAddTraits(item.state == .current ? .isSelected : [])
      .onHover { inside in
        if inside, item.isEnabled { cursor.id = item.id } else if cursor.id == item.id { cursor.id = nil }
      }
  }

  private func more(_ history: WorkerHistory) -> some View {
    Button(action: loadEarlier) {
      HStack(spacing: 8) {
        Glyph("history").foregroundStyle(glass.secondary)
        Text(verbatim: history.failed ? "Couldn’t load Workers" : "Earlier Workers")
          .font(CompanionType.label.regular).foregroundStyle(glass.primary).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if history.isLoading {
          ProgressView().controlSize(.mini).frame(width: 12, height: 12)
        } else if history.failed {
          Text("Retry").font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        }
      }.padding(.horizontal, 8).dropdownRow(isActive: cursor.id == Self.earlier)
    }.glassControl(disabled: 1).disabled(history.isLoading)
      .onHover { inside in
        if inside {
          cursor.id = Self.earlier
        } else if cursor.id == Self.earlier {
          cursor.id = nil
        }
      }
  }

  private func loadEarlier() {
    guard let history else { return }
    Task { await history.load() }
  }

  private func open(_ item: WorkerMenuItem) {
    guard item.isEnabled, item.state != .current, let link = item.link, let source = store.parentSource
    else { return }
    ui.openWorker(link, source: source.id)
  }
}

// elyx: blocks/workers-popover.elyx#workerItem
private struct WorkerMenuRow: View {
  let item: WorkerMenuItem
  let isActive: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isOff = !item.isEnabled && item.state != .opening
    HStack(spacing: 8) {
      IdentityGlyph(icon: item.agent.map { AgentLabel.icon($0) } ?? .asset("chat-bubble"))
        .foregroundStyle(isOff ? glass.disabled : glass.agent)
      Text(verbatim: item.title).font(CompanionType.label.regular)
        .foregroundStyle(isOff ? glass.secondary : glass.primary).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let note = item.note {
        Text(verbatim: note).font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
          .lineLimit(1).truncationMode(.tail).layoutPriority(1)
      }
      if item.isAtWork { ActivityDot(.working) }
      if item.state != .opening, item.isEnabled {
        Glyph("chevron-right").foregroundStyle(isActive ? glass.primary : glass.tertiary)
          .opacity(item.state == .current ? 0 : 1)
      }
    }.padding(.horizontal, 8)
      .dropdownRow(isCurrent: item.state == .current, isActive: isActive || item.state == .opening)
  }
}

/// More, for the shown chat or terminal. Close takes the tab away and never stops an Agent.
// elyx: blocks/sheet-header.elyx#chatMenu
struct ChatMenu: View {
  enum Item: Hashable {
    /// The open file, when a preview window can show it.
    case openInWindow
    case reveal, openInOrca
    case close(CompanionTarget)
  }

  static let width: CGFloat = 208

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @State private var cursor = ListCursor<Item>()

  /// A Main Chat stays for as long as its Bot does, and Close in a Worker would stop it.
  static func items(in store: CompanionStore) -> [Item] {
    var items: [Item] = [.reveal, .openInOrca]
    if let document = store.files.document, PreviewItem.Phase(document) != nil {
      items.insert(.openInWindow, at: 0)
    }
    if store.workerView == nil, let target = store.selection, store.canClose(target) {
      items.append(.close(target))
    }
    return items
  }

  static func title(of item: Item) -> String {
    switch item {
    case .openInWindow: "Open in Window"
    case .reveal: "Reveal in Sidebar"
    case .openInOrca: "Open in Orca"
    case .close(let target): target.isTerminal ? "Close Terminal" : "Close Chat"
    }
  }

  private func keys(of item: Item) -> String? {
    switch item {
    case .reveal: "⇧⌘L"
    case .openInWindow, .openInOrca: nil
    // With a file open, the same keys close that first.
    case .close: store.closeStep == .file ? nil : "⌘W"
    }
  }

  var body: some View {
    VStack(spacing: 4) {
      ForEach(Self.items(in: store), id: \.self) { item in
        if case .close = item { PanelRule() }
        row(item)
      }
    }.padding(8).frame(width: Self.width).panelSurface(radius: 16)
      .dropdownKeys(.chatMenu, in: ui) { step in
        cursor.move(step, in: Self.items(in: store))
      } confirm: {
        if let item = cursor.id { pick(item) }
      }
  }

  private func row(_ item: Item) -> some View {
    Button {
      pick(item)
    } label: {
      ChatMenuRow(title: Self.title(of: item), keys: keys(of: item), isActive: cursor.id == item)
    }.glassControl().onHover { inside in
      if inside { cursor.id = item } else if cursor.id == item { cursor.id = nil }
    }
  }

  private func pick(_ item: Item) {
    ui.show(nil)
    switch item {
    case .openInWindow: if let item = ui.filePreview { ui.previews.open(item) }
    case .reveal: ui.locateInSidebar()
    case .openInOrca: ui.openOrca()
    case .close(let target): ui.close(target)
    }
  }
}

// elyx: blocks/sheet-header.elyx#menuRow
private struct ChatMenuRow: View {
  let title: String
  let keys: String?
  let isActive: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: title).font(CompanionType.label.regular).foregroundStyle(glass.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let keys {
        Text(verbatim: keys).font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
      }
    }.lineLimit(1).padding(.horizontal, 8).dropdownRow(isActive: isActive)
  }
}
