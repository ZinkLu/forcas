import Foundation
import OrcaProtocol

/// The rows of a chat whose steps are folded into strips for the chat canvas.
@MainActor
struct ActivityRows {
  private(set) var rows: [ChatRow] = []
  /// The strip each neutral row stands for, by the row's id.
  private(set) var stacks: [String: ActivityStack] = [:]
  /// The subagent each neutral row opens, by the row's id.
  private(set) var children: [String: SubagentHead] = [:]

  init(
    _ segments: [ActivitySegment], rows source: [ChatRow], turn: ChatTurnIndicator,
    heads: [String: SubagentHead], callbacks: ChatCallbacks, scopedAgent: String? = nil
  ) {
    let chat = conversation(segments, source, heads, callbacks, scopedAgent: scopedAgent)
    rows = WorkerApprovalTimeline.applying(
      turn.workerState.receipts, to: ChatRow.sections(chat, workers: turn.workerState.sessions))
  }

  /// Strips stand in as neutral rows while the rows around them are joined.
  private mutating func conversation(
    _ segments: [ActivitySegment], _ source: [ChatRow], _ heads: [String: SubagentHead],
    _ callbacks: ChatCallbacks, scopedAgent: String?
  ) -> [ChatRow] {
    let known = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var anchored = Set<String>()
    for case .stack(let stack) in segments {
      anchored.formUnion(stack.steps.compactMap { Self.agent($0) })
    }
    var result: [ChatRow] = []
    for segment in segments {
      switch segment {
      case .stack(let stack):
        let first = stack.steps.first?.item
        if let first, let agent = first.scope.transcriptAgent, !agent.isEmpty, agent != scopedAgent,
          !stack.steps.contains(where: { Self.agent($0) == agent })
        {
          if !anchored.contains(agent) { child(agent, first, heads, &result) }
          continue
        }
        stacks[segment.id] = stack
        result.append(
          ChatRow(
            item: .init(
              itemId: segment.id, sequence: first?.sequence ?? 0,
              observedAt: first?.observedAt ?? .greatestFiniteMagnitude, kind: .systemNote(text: "Activity"),
              scope: first?.scope ?? .init())))
      case .item(let item):
        let row = known[item.id]
        // The row can be older than the answer that is on its way.
        let actionable = item.isPendingPrompt && (callbacks.canAnswer?(item) ?? row?.actionable ?? false)
        if let agent = item.scope.transcriptAgent, !agent.isEmpty, agent != scopedAgent,
          !item.isPendingPrompt
        {
          if !anchored.contains(agent) { child(agent, item, heads, &result) }
          continue
        }
        result.append(
          ChatRow(
            item: item, approvalTool: row?.approvalTool, images: row?.images ?? [], actionable: actionable))
      }
    }
    return result
  }

  /// A subagent's own records open from its line, which stands where the first of them would.
  private mutating func child(
    _ agent: String, _ item: OrcaChatItem, _ heads: [String: SubagentHead], _ result: inout [ChatRow]
  ) {
    let id = "\u{1f}agent:" + agent
    guard children[id] == nil else { return }
    children[id] = heads[agent] ?? SubagentHead(id: agent, entry: nil)
    result.append(
      ChatRow(
        item: .init(
          itemId: id, sequence: item.sequence, observedAt: item.observedAt,
          kind: .systemNote(text: "Agent"))))
  }

  private nonisolated static func agent(_ step: ActivityStep) -> String? {
    guard let card = step.item.card, card.name == "subagent" else { return nil }
    return card.body["id"]?.stringValue
  }
}
