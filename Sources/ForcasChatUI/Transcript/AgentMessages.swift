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
  let ownerSourced: Bool?
  let isItemMail: Bool

  /// Use only a linked Bot item number. Dispatch and message identifiers are opaque.
  func sourceLabel(items: [BotItemNote.Entry]) -> String {
    guard label == "Report", let report,
      let item = items.first(where: { $0.refs.contains("dispatch:" + report) })
    else { return label }
    return "Report · #\(item.number)"
  }

  static func parts(_ item: OrcaChatItem, workers: [SessionWorker]) -> [Self] {
    parts(item, workers: workers, dispatchAgents: [:], addressAgents: [:])
  }

  static func parts(_ item: OrcaChatItem, workerState: ChatWorkerState) -> [Self] {
    let lookup = agentLookup(workerState)
    return parts(
      item, workers: workerState.sessions, dispatchAgents: lookup.dispatches,
      addressAgents: lookup.addresses)
  }

  /// Resolves merged adjacent dispatch actions together and shares a known harness across parts of the
  /// same dispatch when a later mail record omits the sender's `agent`.
  static func mergedParts(_ actions: [OrcaChatItem], workerState: ChatWorkerState) -> [Self] {
    let lookup = agentLookup(workerState)
    var resolved = actions.flatMap {
      parts(
        $0, workers: workerState.sessions, dispatchAgents: lookup.dispatches,
        addressAgents: lookup.addresses)
    }
    let known = Set(resolved.compactMap(\.agent))
    if known.count == 1, let shared = known.first {
      resolved = resolved.map { part in
        guard part.agent == nil else { return part }
        return Self(
          id: part.id, name: part.name, agent: shared, label: part.label, start: part.start,
          subject: part.subject, body: part.body, payload: part.payload, badge: part.badge,
          link: part.link, report: part.report, reportName: part.reportName, shortened: part.shortened,
          ownerSourced: part.ownerSourced, isItemMail: part.isItemMail)
      }
    }
    return resolved
  }

  private static func agentLookup(_ state: ChatWorkerState) -> (
    dispatches: [String: String], addresses: [String: String]
  ) {
    var dispatches: [String: String] = [:]
    var addresses: [String: String] = [:]
    for worker in state.sessions {
      guard let agent = worker.agent else { continue }
      dispatches[worker.dispatchId] = agent
      addresses["dispatch:" + worker.dispatchId] = agent
      if let address = worker.address { addresses[address] = agent }
      if let session = worker.chatSessionId { addresses["orca_session_id:" + session] = agent }
    }
    for entry in state.dock {
      guard let agent = entry.agent else { continue }
      if dispatches[entry.dispatchId] == nil { dispatches[entry.dispatchId] = agent }
      if addresses["dispatch:" + entry.dispatchId] == nil {
        addresses["dispatch:" + entry.dispatchId] = agent
      }
    }
    for approval in state.approvals {
      guard let agent = approval.worker.agentKind else { continue }
      if dispatches[approval.id.dispatchId] == nil { dispatches[approval.id.dispatchId] = agent }
      if addresses["dispatch:" + approval.id.dispatchId] == nil {
        addresses["dispatch:" + approval.id.dispatchId] = agent
      }
    }
    return (dispatches, addresses)
  }

  private static func dispatchId(from address: String?) -> String? {
    guard let address, address.hasPrefix("dispatch:"), address.count > 9 else { return nil }
    return String(address.dropFirst(9))
  }

  private static func parts(
    _ item: OrcaChatItem, workers: [SessionWorker], dispatchAgents: [String: String],
    addressAgents: [String: String]
  ) -> [Self] {
    if let start = item.card.flatMap(AgentStart.init) {
      let worker = start.dispatchId.flatMap { dispatch in workers.first { $0.id == dispatch } }
      let sender = start.sender
      let resolvedAgent =
        sender.agent ?? worker?.agent ?? start.dispatchId.flatMap { dispatchAgents[$0] }
        ?? dispatchAddress(sender).flatMap { dispatchAgents[$0] }
        ?? sender.party.flatMap { addressAgents[$0.address] }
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
          agent: resolvedAgent, label: label, start: true, subject: nil,
          body: start.task, payload: nil, badge: worker.map(WorkerBadge.session),
          link: start.dispatchId.flatMap { WorkerLink(dispatch: $0) }
            ?? sender.party.flatMap { WorkerLink(address: $0.address) },
          report: nil, reportName: nil, shortened: item.detail.shortened, ownerSourced: nil,
          isItemMail: false)
      ]
    }
    guard let source = item.detail.agentSource else { return [] }
    let containsItemMail = source.mail?.messages.contains(where: { $0.from == "orca:items" }) == true
    let text: String
    if case .userMessage(let value) = item.kind {
      // Display fragments can lose [Image #n] markers. Item mail offsets always refer to
      // the original text block, including the markers in attachment instructions.
      if containsItemMail, item.detail.textBlocks.count == 1 {
        text = item.detail.textBlocks.first?["text"]?.stringValue ?? value
      } else {
        text = value
      }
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
          if shortened && !parts.isEmpty && !containsItemMail { return parts }
          parts = []
          break
        }
        end = (range.payload ?? range.body ?? range.subject).upperBound
        let sender =
          source.senders.first {
            $0.party?.address == member.from
              || $0.party?.orcaSessionId.map { "orca_session_id:" + $0 } == member.from
          } ?? (source.senders.count == 1 && source.senders[0].party == nil ? source.senders[0] : nil)
        let owner = member.ownerSourced ? mail.itemOwner : nil
        let memberDispatch = dispatchId(from: member.from)
        let worker =
          sender.flatMap { SessionWorker.matching([$0], at: item.observedAt, in: workers) }
          ?? fields.dispatchId.flatMap { id in workers.first { $0.dispatchId == id } }
          ?? memberDispatch.flatMap { id in workers.first { $0.dispatchId == id } }
        let done = fields.messageType == "worker_done"
        let dispatch = worker?.dispatchId ?? dispatchAddress(sender) ?? memberDispatch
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
        let resolvedAgent =
          sender?.agent ?? worker?.agent ?? fields.dispatchId.flatMap { dispatchAgents[$0] }
          ?? memberDispatch.flatMap { dispatchAgents[$0] }
          ?? dispatchAddress(sender).flatMap { dispatchAgents[$0] }
          ?? addressAgents[member.from]
        let name = owner?.name ?? sender?.name ?? sender?.agent ?? worker?.agent ?? "Agent"
        parts.append(
          Self(
            id: "\(item.id):\(index)", name: name, agent: resolvedAgent,
            label: done ? "Report" : "Agent mail", start: false,
            subject: fields.subject, body: fields.body ?? "", payload: fields.payload, badge: badge,
            link: sender?.party.flatMap { WorkerLink(address: $0.address, messageIds: [member.messageId]) },
            report: validResult ? dispatch : nil, reportName: reportName, shortened: shortened,
            ownerSourced: member.explicitOwnerSourced, isItemMail: member.from == "orca:items"))
      }
      if !parts.isEmpty { return parts }
    }

    let worker = SessionWorker.matching(source.senders, at: item.observedAt, in: workers)
    let sender = source.senders.count == 1 ? source.senders.first : nil
    let names = source.senders.compactMap { $0.name ?? $0.agent }.joined(separator: ", ")
    let taskDispatch: String?
    if case .task(_, _, let dispatch) = source.orchestration {
      taskDispatch = dispatch
    } else {
      taskDispatch = nil
    }
    let task = taskDispatch != nil
    let singleItemMail =
      (source.isBotItemMail && source.mail?.messages.count == 1)
      || (source.orchestration == nil && sender?.party?.address == "orca:items")
    let resolvedAgent =
      sender?.agent ?? source.senders.compactMap(\.agent).first ?? worker?.agent
      ?? taskDispatch.flatMap { dispatchAgents[$0] }
      ?? dispatchAddress(sender).flatMap { dispatchAgents[$0] }
      ?? sender?.party.flatMap { addressAgents[$0.address] }
    return [
      Self(
        id: item.id, name: names.isEmpty ? "Agent" : names, agent: resolvedAgent,
        label: task ? "Task" : "Agent mail", start: false, subject: nil,
        body: task ? taskText(text) : text, payload: nil, badge: worker.map(WorkerBadge.session),
        link: sender?.party.flatMap {
          WorkerLink(address: $0.address, messageIds: source.mail?.messages.map(\.messageId) ?? [])
        },
        report: nil, reportName: nil, shortened: shortened,
        ownerSourced: singleItemMail ? source.mail?.messages.first?.explicitOwnerSourced : nil,
        isItemMail: singleItemMail)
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

  /// Non-conversational rows that may sit between an `agent-start` and its async worker-link note
  /// (which Orca records with `thread` vs `turn` scopes respectively).
  private static func isTransparentBetween(_ row: ChatRow) -> Bool {
    let item = row.item
    if item.id.hasPrefix("stack:") { return true }
    if let card = item.card, let note = BotItemNote(card), note.questions.isEmpty {
      return true
    }
    if case .turn(_, let state, _) = item.annotation, state == "running" {
      return true
    }
    switch ChatBlockRegistry.resolve(item) {
    case .tool, .thinking, .diff, .tasks: return true
    default: return false
    }
  }

  /// Attach worker-link item chips to matching `agent-start` rows across intervening activity rows
  /// (`stack`, tool/thinking steps, or non-ask `bot-item-note` rows). Only pure-link notes where
  /// every referenced dispatch matches are hidden here; mixed `[linked, status]` notes keep their
  /// status row while still attaching their item chip.
  private static func joinLinks(_ rows: [ChatRow]) -> [ChatRow] {
    var starts: [String: [Int]] = [:]
    var notes: [(Int, BotItemNote)] = []
    for (index, row) in rows.enumerated() {
      guard let card = row.item.card, row.images.isEmpty else { continue }
      if let id = AgentStart(card)?.dispatchId {
        starts[id, default: []].append(index)
      } else if let note = BotItemNote(card), !note.dispatchLinks.isEmpty {
        notes.append((index, note))
      }
    }
    guard !starts.isEmpty, !notes.isEmpty else { return rows }
    var result = rows
    var hidden = Set<Int>()
    for (index, note) in notes {
      let pureIds = note.linkedDispatches
      let ids = pureIds ?? note.dispatchLinks
      let scope = rows[index].item.scope
      let matches = ids.compactMap { id -> (String, Int)? in
        guard
          let position = starts[id]?.first(where: { candidateIndex in
            let candidate = rows[candidateIndex].item.scope
            guard scope.agent == candidate.agent && scope.attempt == candidate.attempt else {
              return false
            }
            if scope.turn != nil && scope.turn == candidate.turn { return true }
            let low = min(index, candidateIndex)
            let high = max(index, candidateIndex)
            return ((low + 1)..<high).allSatisfy { isTransparentBetween(rows[$0]) }
          })
        else { return nil }
        return (id, position)
      }
      if pureIds != nil {
        guard matches.count == ids.count else { continue }
      } else if matches.isEmpty {
        continue
      }
      for (id, position) in matches {
        for entry in note.entries where entry.event == .linked && entry.refs.contains("dispatch:" + id) {
          result[position].agentItems.removeAll { $0.uid == entry.uid }
          result[position].agentItems.append(entry)
        }
      }
      if pureIds != nil { hidden.insert(index) }
    }
    return result.indices.compactMap { hidden.contains($0) ? nil : result[$0] }
  }
}
