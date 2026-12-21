import Foundation
import OrcaProtocol

/// A delivery can contain several independently attributed mail records. Offsets only belong to
/// its one canonical text block. Keep the original text once if an older or damaged notice can't split.
struct AgentMessagePart: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let agent: String?
  let label: String
  let start: Bool
  let subject: String?
  let body: String
  let payload: String?
  let badge: WorkerBadge?
  let link: WorkerLink?
  let report: String?
  let reportName: String?
  let shortened: Bool

  /// Use only a linked Bot item number. Dispatch and message identifiers are opaque.
  func sourceLabel(items: [BotItemNote.Entry]) -> String {
    guard label == "Report", let report,
      let item = items.first(where: { $0.refs.contains("dispatch:" + report) })
    else { return label }
    return "Report · #\(item.number)"
  }

  static func parts(_ item: OrcaChatItem, workers: [SessionWorker]) -> [Self] {
    if let start = item.card.flatMap(AgentStart.init) {
      let worker = start.dispatchId.flatMap { dispatch in workers.first { $0.id == dispatch } }
      let sender = start.sender
      let label =
        switch start.action {
        case .started: "Started"
        case .reopened: "Reopened"
        case .followUp: "Follow-up"
        case .handedOff: start.task.isEmpty ? "Started" : "Handed off"
        }
      return [
        Self(
          id: item.id, name: sender.name ?? sender.agent ?? worker?.agent ?? "Agent",
          agent: sender.agent ?? worker?.agent, label: label, start: true, subject: nil,
          body: start.task, payload: nil, badge: worker.map(WorkerBadge.session),
          link: start.dispatchId.flatMap { WorkerLink(dispatch: $0) }
            ?? sender.party.flatMap { WorkerLink(address: $0.address) },
          report: nil, reportName: nil, shortened: item.detail.shortened)
      ]
    }
    guard let source = item.detail.agentSource else { return [] }
    let text: String
    if case .userMessage(let value) = item.kind {
      text = value
    } else if let card = item.card, card.name == "mail", let detail = card.detail {
      text = detail
    } else {
      return []
    }
    let shortened = item.detail.shortened
    if let mail = source.mail, item.detail.textBlocks.count == 1,
      item.detail.textBlocks.first?["text"]?.stringValue == text
    {
      var parts: [Self] = []
      var end = 0
      for (index, member) in mail.messages.enumerated() {
        guard let range = member.content, range.subject.lowerBound >= end,
          let fields = range.fields(in: text, shortened: shortened)
        else {
          if shortened && !parts.isEmpty { return parts }
          parts = []
          break
        }
        end = (range.payload ?? range.body ?? range.subject).upperBound
        let sender = source.senders.first { $0.party?.address == member.from }
        let owner = member.ownerSourced ? mail.itemOwner : nil
        let worker = sender.flatMap { SessionWorker.matching([$0], at: item.observedAt, in: workers) }
        let done = fields.messageType == "worker_done"
        let dispatch = worker?.dispatchId ?? dispatchAddress(sender)
        let validResult = done && (fields.dispatchId == nil || fields.dispatchId == dispatch)
        let badge: WorkerBadge?
        if validResult, let outcome = fields.outcome {
          badge = .outcome(outcome)
        } else if fields.messageType == "escalation" {
          badge = .blocked
        } else if let worker {
          badge = .session(worker)
        } else if fields.messageType == "question" || fields.messageType == "decision_gate" {
          badge = .needsYou

        } else {
          badge = nil
        }
        let reportName = validResult ? fields.reportPath.map { ($0 as NSString).lastPathComponent } : nil
        let name = owner?.name ?? sender?.name ?? sender?.agent ?? worker?.agent ?? "Agent"
        parts.append(
          Self(
            id: "\(item.id):\(index)", name: name, agent: sender?.agent ?? worker?.agent,
            label: done ? "Report" : "Agent mail", start: false,
            subject: fields.subject, body: fields.body ?? "", payload: fields.payload, badge: badge,
            link: sender?.party.flatMap { WorkerLink(address: $0.address, messageIds: [member.messageId]) },
            report: validResult ? dispatch : nil, reportName: reportName, shortened: shortened))
      }
      if !parts.isEmpty { return parts }
    }

    let worker = SessionWorker.matching(source.senders, at: item.observedAt, in: workers)
    let sender = source.senders.count == 1 ? source.senders.first : nil
    let names = source.senders.compactMap { $0.name ?? $0.agent }.joined(separator: ", ")
    let task: Bool
    if case .task = source.orchestration { task = true } else { task = false }
    return [
      Self(
        id: item.id, name: names.isEmpty ? "Agent" : names, agent: sender?.agent ?? worker?.agent,
        label: task ? "Task" : "Agent mail", start: false, subject: nil,
        body: task ? taskText(text) : text, payload: nil, badge: worker.map(WorkerBadge.session),
        link: sender?.party.flatMap {
          WorkerLink(address: $0.address, messageIds: source.mail?.messages.map(\.messageId) ?? [])
        },
        report: nil, reportName: nil, shortened: shortened)
    ]
  }

  private static func taskText(_ text: String) -> String {
    let scan = text.prefix(24_576)
    guard scan.hasPrefix("You are working inside Orca, a multi-agent IDE."),
      let marker = scan.range(of: "\n=== TASK ===\n")
    else { return text }
    return String(text[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func dispatchAddress(_ sender: AgentMessageSender?) -> String? {
    guard let address = sender?.party?.address, address.hasPrefix("dispatch:"), address.count > 9
    else { return nil }
    return String(address.dropFirst(9))
  }
}

/// Keep the newest journal identity for a run. Only actually adjacent events about the same
/// dispatch can merge. A recipient's mailbox dispatch never identifies the sender.
enum AgentTranscript {
  private enum Key: Equatable {
    case dispatch(String)
    case legacy([AgentMessageSender])
  }

  private static func key(_ row: ChatRow, workers: [SessionWorker]) -> Key? {
    guard row.images.isEmpty, !row.actionable, !row.item.detail.shortened else { return nil }
    if let dispatch = row.item.card.flatMap(AgentStart.init)?.dispatchId { return .dispatch(dispatch) }
    guard ChatBlockRegistry.resolve(row.item) == .mail, let source = row.item.detail.agentSource,
      !source.senders.isEmpty
    else { return nil }
    if case .task = source.orchestration { return nil }
    if let mail = source.mail,
      !mail.messages.allSatisfy({ member in
        source.senders.contains { $0.party?.address == member.from }
      })
    {
      return nil
    }
    if let worker = SessionWorker.matching(source.senders, at: row.item.observedAt, in: workers) {
      return .dispatch(worker.dispatchId)
    }
    if source.senders.count == 1, let dispatch = AgentMessagePart.dispatchAddress(source.senders.first) {
      return .dispatch(dispatch)
    }
    // Older render-only records have no party. Folding identical headers grants no actions.
    if source.orchestration == nil, source.senders.allSatisfy({ $0.party == nil }) {
      return .legacy(source.senders)
    }
    return nil
  }

  static func apply(_ rows: [ChatRow], workers: [SessionWorker]) -> [ChatRow] {
    guard rows.contains(where: { $0.item.detail.agentSource != nil || $0.item.card?.name == "agent-start" })
    else { return rows }
    let linked = joinLinks(rows)
    var result: [ChatRow] = []
    var group: [OrcaChatItem] = []
    var items: [BotItemNote.Entry] = []
    var lastKey: Key?
    func flush() {
      if let last = group.last {
        var row = ChatRow(item: last, actions: group)
        row.agentItems = items
        result.append(row)
      }
      group = []
      items = []
    }
    for row in linked {
      let key = key(row, workers: workers)
      if key != lastKey || group.last?.scope != row.item.scope { flush() }
      lastKey = key
      guard key != nil else {
        result.append(row)
        continue
      }
      group.append(row.item)
      for item in row.agentItems {
        items.removeAll { $0.uid == item.uid }
        items.append(item)
      }
    }
    flush()
    return result
  }

  /// Only remove a link-only note if every reference has a matching start in the same turn
  /// or directly beside it. Mixed notes and notes from other chats always retain their own row.
  private static func joinLinks(_ rows: [ChatRow]) -> [ChatRow] {
    var starts: [String: [Int]] = [:]
    var notes: [(Int, BotItemNote)] = []
    for (index, row) in rows.enumerated() {
      guard let card = row.item.card, row.images.isEmpty else { continue }
      if let id = AgentStart(card)?.dispatchId {
        starts[id, default: []].append(index)
      } else if let note = BotItemNote(card), note.linkedDispatches != nil {
        notes.append((index, note))
      }
    }
    guard !starts.isEmpty, !notes.isEmpty else { return rows }
    var result = rows
    var hidden = Set<Int>()
    for (index, note) in notes {
      guard let ids = note.linkedDispatches else { continue }
      let scope = rows[index].item.scope
      let matches = ids.compactMap { id -> (String, Int)? in
        guard
          let position = starts[id]?.first(where: {
            let candidate = rows[$0].item.scope
            return scope.agent == candidate.agent && scope.attempt == candidate.attempt
              && (abs(index - $0) == 1 || scope.turn != nil && scope.turn == candidate.turn)
          })
        else { return nil }
        return (id, position)
      }
      guard matches.count == ids.count else { continue }
      for (id, position) in matches {
        for entry in note.entries where entry.refs.contains("dispatch:" + id) {
          result[position].agentItems.removeAll { $0.uid == entry.uid }
          result[position].agentItems.append(entry)
        }
      }
      hidden.insert(index)
    }
    return result.indices.compactMap { hidden.contains($0) ? nil : result[$0] }
  }
}
