import OrcaProtocol
import SwiftUI

struct SubagentHead: Equatable, Sendable {
  let id: String
  let entry: SubagentEntry?
  var title: String { entry?.label ?? "Agent" }
}

/// Journal scope, not a title or relative position, assigns child output to a sheet.
struct SubagentThreads {
  let conversation: [ChatRow]
  let children: [String: [ChatRow]]
  let heads: [String: SubagentHead]

  init(_ rows: [ChatRow], roster: [SubagentRosterEntry]) {
    var newest: [String: SubagentEntry] = [:]
    var positions: [String: (Int, Int, Int)] = [:]
    var anchors: [String: String] = [:]
    func register(_ entry: SubagentEntry, _ position: (Int, Int, Int)) {
      if let current = positions[entry.id], current > position { return }
      newest[entry.id] = entry
      positions[entry.id] = position
    }
    for row in roster { register(row.entry, (row.sequence, row.sequenceIndex ?? 0, row.revision)) }
    for row in rows {
      if let card = row.item.card, card.name == "subagent", let entry = SubagentEntry(card.body) {
        register(entry, (row.item.sequence, row.item.sequenceIndex, row.item.revision))
        if anchors[entry.id] == nil { anchors[entry.id] = row.id }
      }
    }
    var summaries = newest.mapValues { SubagentHead(id: $0.id, entry: $0) }
    var main: [ChatRow] = []
    var grouped: [String: [ChatRow]] = [:]
    for var row in rows {
      if let card = row.item.card, card.name == "subagent", let id = card.body["id"]?.stringValue,
        let head = summaries[id]
      {
        if anchors[id] != row.id, row.images.isEmpty { continue }
        row.subagentHead = head
      }
      // An unanswered tool gate remains reachable without opening the child detail.
      guard let agent = row.item.scope.transcriptAgent, !agent.isEmpty, !row.item.isPendingPrompt,
        !row.actionable, row.subagentHead?.id != agent
      else {
        main.append(row)
        continue
      }
      if grouped[agent] == nil && anchors[agent] == nil {
        let head = summaries[agent] ?? SubagentHead(id: agent, entry: nil)
        summaries[agent] = head
        var placeholder = ChatRow(
          item: .init(
            itemId: "\u{1f}agent:" + agent, sequence: row.item.sequence, observedAt: row.item.observedAt,
            kind: .systemNote(text: head.title)))
        placeholder.subagentHead = head
        main.append(placeholder)
      }
      grouped[agent, default: []].append(row)
    }
    conversation = main
    children = grouped
    heads = summaries
  }
}

/// Renders a subagent's own transcript through the shared WebView `ChatCanvas` pool.
struct SubagentSheet: View {
  let head: SubagentHead
  let rows: [ChatRow]
  let parentKey: String
  let isCompact: Bool
  let slotActive: Bool
  let callbacks: ChatCallbacks
  let close: () -> Void
  @Environment(\.canvasPagePool) private var injectedPool
  @Environment(\.glassPalette) private var glass
  @State private var nestedPresenter = WorkerPanelPresenter()

  static func hasCanvasContent(head: SubagentHead, rows: [ChatRow]) -> Bool {
    if !rows.isEmpty { return true }
    return head.entry?.lastMessage?.isEmpty == false
  }

  private var canvasSource: CanvasProjection.Source? {
    let working = head.entry?.state == .working
    var turn = ChatTurnIndicator(working: working, agent: head.entry?.agentType)
    turn.suppressBotMarkers = false
    if !rows.isEmpty {
      let items = rows.flatMap { $0.actions.isEmpty ? [$0.item] : $0.actions }
      let segments = ActivitySegment.segments(items, working: working)
      return CanvasProjection.Source(
        segments: segments, rows: rows, turn: turn, heads: [:],
        queue: QueuePresentation([], transcript: true), queueActions: .init(),
        callbacks: callbacks, scopedAgent: head.id)
    }
    if let last = head.entry?.lastMessage, !last.isEmpty {
      let item = OrcaChatItem(
        itemId: "\u{1f}subagent-last:" + head.id, sequence: 0,
        observedAt: head.entry?.settledAt ?? head.entry?.startedAt ?? 0,
        kind: .assistantMessage(text: last, isStreaming: false))
      return CanvasProjection.Source(
        segments: [.item(item)], rows: [ChatRow(item: item)], turn: turn, heads: [:],
        queue: QueuePresentation([], transcript: true), queueActions: .init(),
        callbacks: callbacks)
    }
    return nil
  }

  var body: some View {
    WorkerPanel(title: head.title, isCompact: isCompact, close: close) {
      if let entry = head.entry {
        HStack(spacing: 8) {
          WorkerStatus(badge: .subagent(entry.state))
          Text(
            verbatim: [entry.agentType, entry.model, entry.effort].compactMap { $0 }.joined(separator: " · ")
          )
          .foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 0)
          WorkerTokens(count: entry.tokens)
          WorkerDuration(start: entry.startedAt, end: entry.settledAt, live: entry.state == .working)
            .font(.chat(10)).foregroundStyle(glass.secondary)
        }
      }
      if let entry = head.entry, entry.state == .working, let operation = entry.operation {
        Text(verbatim: [operation.toolName, operation.input].compactMap { $0 }.joined(separator: " · "))
          .font(.chatMono(11)).foregroundStyle(glass.secondary).lineLimit(2).textSelection(.enabled)
      }
      if let source = canvasSource {
        let pool = injectedPool ?? .shared
        let key = parentKey + "\u{1f}subagent:" + head.id
        let entry = pool.entry(forKey: key)
        ChatCanvas(
          source: source, session: key, isLoaded: true,
          insets: CanvasBridge.Insets(top: 8, bottom: 8), isCompact: true, isActive: slotActive,
          entry: entry, details: nestedPresenter
        )
        .frame(height: isCompact ? 200 : 320)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .glassBox(glass.sheetSubtle, radius: 10, stroke: glass.subtle)
      } else {
        WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
      }
    }
  }
}
