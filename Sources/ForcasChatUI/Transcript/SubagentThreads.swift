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

struct SubagentHeadRow: View {
  let head: SubagentHead
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass
  @Environment(\.showWorkerDetail) private var show

  var body: some View {
    Button {
      if let show { show(.subagent(head.id)) } else { callbacks.openOrca() }
    } label: {
      HStack(spacing: 8) {
        WorkerAvatar(agent: head.entry?.agentType, callbacks: callbacks)
        Text(verbatim: head.title).font(.chat(11, medium: true)).lineLimit(1).truncationMode(.tail)
        if let entry = head.entry {
          if entry.state == .working, let operation = entry.operation {
            Text(verbatim: operation.toolName).foregroundStyle(glass.secondary).lineLimit(1).truncationMode(
              .tail)
          }
          Spacer(minLength: 0)
          WorkerTokens(count: entry.tokens)
          WorkerStatus(badge: .subagent(entry.state), compact: true)
        } else {
          Spacer(minLength: 0)
        }
        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(glass.tertiary)
      }
      .font(.chat(11)).foregroundStyle(glass.primary)
      .padding(.horizontal, 12).frame(minHeight: 32)
      .glassBox(glass.sheetSubtle, radius: 8, stroke: glass.subtle)
    }.glassControl()
  }
}

struct SubagentSheet: View {
  let head: SubagentHead
  let rows: [ChatRow]
  let callbacks: ChatCallbacks
  let close: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    WorkerPanel(title: head.title, close: close) {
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
      WorkerScroll(limit: 360) {
        VStack(alignment: .leading, spacing: 8) {
          if let entry = head.entry, entry.state == .working, let operation = entry.operation {
            Text(verbatim: [operation.toolName, operation.input].compactMap { $0 }.joined(separator: " · "))
              .font(.chatMono(11)).foregroundStyle(glass.secondary).textSelection(.enabled)
          }
          if rows.isEmpty, let last = head.entry?.lastMessage {
            ChatMarkdownView(text: last, assistant: false, streaming: false, callbacks: callbacks)
          }
          ForEach(rows) { row in
            ChatMessage(row: row, turn: .init(working: head.entry?.state == .working), callbacks: callbacks)
          }
          if rows.isEmpty && head.entry?.lastMessage == nil {
            WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
          }
        }
      }
    }
  }
}
