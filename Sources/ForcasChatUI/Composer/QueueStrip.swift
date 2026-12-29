import CoreTransferable
import OrcaProtocol
import SwiftUI
import UniformTypeIdentifiers

/// A drag belongs to one queue publication. A refresh or a different chat invalidates its handle.
struct QueueDrag: Codable, Transferable {
  let scope: UUID
  let message: String

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .json).visibility(.ownProcess)
  }

  func source(in cards: [OrcaQueueCard], scope: UUID, target: OrcaQueueCard) -> OrcaQueueCard? {
    guard self.scope == scope, target.isPersonal, message != target.id, cards.contains(target),
      let row = cards.first(where: { $0.id == message }), row.isPersonal
    else { return nil }
    return row
  }
}

public struct QueueStrip: View {
  let cards: [OrcaQueueCard]
  let actions: QueueActions
  let working: Bool
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var expanded = false
  @State private var scope = UUID()
  @State private var destination: String?
  @State private var moving = false
  /// Messages on their way out. A second click must not send one twice.
  @State private var sending: Set<String> = []
  private var spring: Animation? { reduce ? nil : .spring(duration: 0.24, bounce: 0.1) }

  public init(_ cards: [OrcaQueueCard], working: Bool, actions: QueueActions = .init()) {
    self.cards = cards
    self.working = working
    self.actions = actions
  }

  public var body: some View {
    if let first = cards.first {
      Group {
        if expanded && cards.count > 1 {
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(cards) { row in
                card(row)
                  .overlay(alignment: .bottom) {
                    if row.id != cards.last?.id { Rectangle().fill(glass.subtle).frame(height: 0.5) }
                  }
              }
            }
          }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: CGFloat(min(cards.count, 4) * 40))
        } else {
          card(first)
        }
      }.glassBox(glass.card, radius: 8)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .onChange(of: cards) {
          scope = UUID()
          destination = nil
          if cards.count < 2 { expanded = false }
        }
        .animation(spring, value: cards.map(\.id))
        .animation(spring, value: expanded)
        .transition(.opacity.combined(with: .offset(y: reduce ? 0 : 8)).animation(spring))
    }
  }

  @ViewBuilder
  private func card(_ row: OrcaQueueCard) -> some View {
    let first = row.id == cards.first?.id
    let isSending = sending.contains(row.id)
    let movable =
      expanded && cards.count > 1 && actions.move != nil && row.isPersonal && !moving && !isSending
    let content = HStack(spacing: 8) {
      if movable {
        DesignIcon("grip-vertical").foregroundStyle(glass.tertiary)
          .frame(width: 16, height: 24).contentShape(Rectangle())
          .draggable(QueueDrag(scope: scope, message: row.id)) {
            preview(row).padding(8).glassBox(glass.overlay)
          }
          .accessibilityLabel("Reorder queued message")
          .accessibilityAction(named: "Move up") { shift(row, by: -1) }
          .accessibilityAction(named: "Move down") { shift(row, by: 1) }
          .help("Drag to reorder")
      }
      badge(row, first: first, isSending: isSending)
      preview(row)
      HStack(spacing: 4) {
        if actions.recoverable(row) {
          icon("copy", "Copy to Draft") { Task { await actions.recover(row) } }
        }
        if row.isPersonal || row.waitingAgentMail, actions.editable(row) {
          icon("edit", "Edit") { actions.edit(row) }
        }
        switch QueueDelivery(row, working: working, actions: actions) {
        case .sendNow: icon("send-up", "Send now") { send(row) }
        case let delivery?: word(delivery.title) { send(row) }
        case nil: EmptyView()
        }
        if first, let resume = actions.resume {
          word("Resume") { Task { await resume() } }
        }
        if row.isPersonal || row.waitingAgentMail, actions.removable(row) {
          icon("x-close", "Remove") { Task { await actions.remove(row) } }
        }
      }.fixedSize()
    }.padding(.horizontal, 12).frame(height: 40)
      .background(destination == row.id ? glass.groupInset : .clear)
      .opacity(isSending ? 0.45 : 1).disabled(isSending)
    if movable {
      content.dropDestination(for: QueueDrag.self) { items, point in
        guard items.count == 1, let source = items.first?.source(in: cards, scope: scope, target: row)
        else { return false }
        move(source, relativeTo: row, after: point.y >= 20)
        return true
      } isTargeted: { over in
        if over { destination = row.id } else if destination == row.id { destination = nil }
      }
    } else {
      content
    }
  }

  private func preview(_ row: OrcaQueueCard) -> some View {
    Text(verbatim: row.text.replacingOccurrences(of: "\n", with: " "))
      .lineLimit(1).truncationMode(.tail).font(.chat(12))
      .foregroundStyle(glass.secondary).frame(maxWidth: .infinity, alignment: .leading).help(row.text)
  }

  static func state(of row: OrcaQueueCard) -> String {
    if row.failed { return "Failed" }
    if row.state == .returned { return "Returned" }
    if row.limitHeld { return "Usage limit" }
    if row.fromAgent { return "Agent mail" }
    return row.steering ? "Steer" : "Queued"
  }

  @ViewBuilder
  private func badge(_ row: OrcaQueueCard, first: Bool, isSending: Bool) -> some View {
    let title = isSending ? "Sending" : Self.state(of: row)
    let expandable = first && cards.count > 1
    let mark = HStack(spacing: 4) {
      Text(verbatim: first ? "\(title) · \(cards.count)" : title)
      if expandable {
        DesignIcon(expanded ? "chevron-down" : "chevron-right").foregroundStyle(glass.secondary)
      }
    }.font(.chat(10)).foregroundStyle(row.failed ? glass.error : glass.primary)
      .padding(.horizontal, 8).frame(height: 20).glassBox(glass.accentPrimarySoft, radius: 8)
      .fixedSize()
    if expandable {
      Button {
        expanded.toggle()
      } label: {
        mark
      }.composerControl().help(expanded ? "Collapse queue" : "Expand queue")
    } else {
      mark
    }
  }

  private func shift(_ row: OrcaQueueCard, by delta: Int) {
    guard let index = cards.firstIndex(of: row), cards.indices.contains(index + delta) else { return }
    move(row, relativeTo: cards[index + delta], after: delta > 0)
  }

  private func move(_ row: OrcaQueueCard, relativeTo target: OrcaQueueCard, after: Bool) {
    guard !moving, row.isPersonal, target.isPersonal, let action = actions.move else { return }
    moving = true
    destination = nil
    Task {
      await action(row, target, after)
      moving = false
    }
  }

  private func send(_ row: OrcaQueueCard) {
    guard sending.insert(row.id).inserted else { return }
    Task {
      await actions.send(row)
      sending.remove(row.id)
    }
  }

  private func icon(_ glyph: String, _ name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      DesignIcon(glyph).foregroundStyle(glass.secondary).frame(width: 24, height: 24)
    }.composerControl().accessibilityLabel(name).help(name)
  }

  private func word(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(verbatim: title).font(.chat(11, medium: true)).foregroundStyle(glass.primary)
        .padding(.horizontal, 8).frame(height: 24).glassBox(glass.accentPrimarySoft, radius: 8)
    }.composerControl()
  }
}

/// The host acquires and renews the edit lease while this inline view is mounted.
public struct QueueEditor: View {
  @Binding private var text: String
  let held: Bool
  let canSave: Bool
  let issue: String?
  let save: () async -> Void
  let cancel: () -> Void
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var editor = ComposerEditorHandle()
  @State private var saving = false

  public init(
    text: Binding<String>, held: Bool, canSave: Bool, issue: String?, save: @escaping () async -> Void,
    cancel: @escaping () -> Void
  ) {
    _text = text
    self.held = held
    self.canSave = canSave
    self.issue = issue
    self.save = save
    self.cancel = cancel
  }

  public var body: some View {
    let spring: Animation? = reduce ? nil : .spring(duration: 0.22)
    VStack(alignment: .leading, spacing: 8) {
      if let issue { Text(verbatim: issue).font(.system(size: 11)).foregroundStyle(glass.error) }
      HStack(spacing: 8) {
        DesignIcon("edit").foregroundStyle(glass.secondary)
        ComposerEditor(
          text: $text, handle: editor, editable: held && !saving, placeholder: "Queued message",
          maxLines: 5,
          onKey: { key in
            if key == .escape {
              cancel()
              return true
            }
            if key == .submit(command: true) {
              commit()
              return true
            }
            return false
          }
        ).frame(maxWidth: .infinity, minHeight: 20, alignment: .topLeading)
          .accessibilityLabel("Queued message")
        Button(action: cancel) {
          Text("Cancel").padding(.horizontal, 12).frame(height: 24).glassBox(
            glass.card, radius: 6, stroke: glass.strong)
        }.composerControl().disabled(saving).keyboardShortcut(.cancelAction)
        Button(action: commit) {
          Text("Save").padding(.horizontal, 12).frame(height: 24).foregroundStyle(glass.inverted)
            .glassBox(glass.accent, radius: 6)
        }.composerControl().disabled(!held || !canSave || saving).keyboardShortcut(
          .return, modifiers: .command)
      }.font(.chat(11, medium: true)).foregroundStyle(glass.primary)
    }.padding(.horizontal, 12).padding(.vertical, 8)
      .glassBox(glass.sheet, radius: 8, stroke: held ? glass.focus : glass.strong, width: 0.75)
      .task(id: held) {
        guard held else { return }
        await Task.yield()
        if !Task.isCancelled { editor.focus() }
      }
      .transition(.opacity.combined(with: .offset(y: reduce ? 0 : 6)).animation(spring))
  }

  private func commit() {
    guard held, canSave, !saving, editor.view?.hasMarkedText() != true else { return }
    saving = true
    Task {
      await save()
      saving = false
    }
  }
}
