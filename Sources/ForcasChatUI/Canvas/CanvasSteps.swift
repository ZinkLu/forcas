import Foundation
import OrcaProtocol

/// Strips, mail and quiet lines of the chat page.
extension CanvasProjection {
  // MARK: - Strips

  mutating func add(_ stack: ActivityStack, id: String) {
    for step in stack.steps {
      places[step.id] = id
      places[step.item.id] = id
    }
    let failed = Set(stack.failures.map(\.id))
    var steps = stack.steps.map { step($0, failed: failed.contains($0.id)) }
    var since: Double?
    if let last = stack.steps.last, last.state == .running { since = last.item.observedAt }
    switch stack.transient {
    case .writing(let item):
      steps.append(["id": .string(item.id), "kind": "text", "verb": "Writing", "state": "running"])
      since = item.observedAt
    case .compacting:
      steps.append(["id": "compacting", "kind": "compaction", "verb": "Compacting", "state": "running"])
    case nil: break
    }
    append(
      CanvasRow(
        id, "stack", since: since,
        [
          "steps": .array(steps), "summary": .string(Self.summary(stack)), "totals": .string(stack.totals)
        ]))
  }

  /// The page writes how many steps failed in front of this by itself, in red.
  static func summary(_ stack: ActivityStack) -> String {
    guard !stack.isRunning, !stack.stopped, !stack.failures.isEmpty else { return stack.summary }
    let count = "\(stack.steps.count) step" + (stack.steps.count == 1 ? "" : "s")
    return [count, ActivityStack.time(stack.elapsed)].compactMap { $0 }.joined(separator: " · ")
  }

  static func verb(_ kind: ActivityStep.Kind, running: Bool) -> String {
    switch kind {
    case .thought: running ? "Thinking" : "Thought"
    case .read: running ? "Reading" : "Read"
    case .search: running ? "Searching" : "Searched"
    case .edit: running ? "Editing" : "Edited"
    case .run: running ? "Running" : "Ran"
    case .web: running ? "Browsing" : "Browsed"
    case .mcp: running ? "Using" : "Used"
    case .subagent: "Subagent"
    case .tasks: "Tasks"
    case .text: running ? "Writing" : "Note"
    case .compaction: running ? "Compacting" : "Compacted"
    }
  }

  private mutating func step(_ step: ActivityStep, failed: Bool) -> JSONValue {
    let item = step.item
    let isRunning = step.state == .running
    var target = step.subject
    var results: [String] = []
    let content: StepContent
    var agent: String?
    var subagentHarness: String?
    var subagentFallback: String?
    switch step.kind {
    case .thought:
      if case .reasoning(let text, _) = item.kind {
        target = Self.line(text)
        content = text.isEmpty ? .init() : .init(["type": "thought", "text": .string(text)])
      } else {
        content = .init()
      }
    case .text:
      target = nil
      content = .init(["type": "text", "text": .string(Self.words(item))], always: true)
    case .tasks:
      let tasks = item.acceptedTasks
      if let tasks, !tasks.entries.isEmpty { results.append("\(tasks.completed)/\(tasks.entries.count)") }
      content = .init(tasks.map { Self.tasks($0) })
    case .edit: content = patches(step)
    case .compaction:
      target = nil
      content = .init()
    case .subagent:
      if let card = item.card {
        let id = card.body["id"]?.stringValue
        agent = id.flatMap { source.heads[$0] == nil ? nil : $0 }
        let entry = SubagentEntry(card.body) ?? id.flatMap { source.heads[$0]?.entry }
        target = entry?.label ?? card.title
        subagentHarness = entry?.agentType ?? Self.nonEmpty(card.body["agent"])
        subagentFallback = source.turn.agent
        content = .init()
      } else {
        subagentFallback = source.turn.agent
        content = output(of: item)
      }
    case .read, .search, .run, .web, .mcp: content = output(of: item)
    }
    if let agent { agents.insert(agent) }
    recordAgent(subagentHarness)
    recordAgent(subagentFallback)

    if case .tool(let tool) = item.annotation, let exit = tool.exitCode, exit != 0 {
      results.append("Exit \(exit)")
    }
    if let short = Self.shortResult(item) { results.append(short) }
    if step.state == .stopped { results.append("Stopped") }
    if let time = ActivityStack.time(step.duration) { results.append(time) }

    let isOpen =
      failed || memory.asked.contains(step.id)
      || source.callbacks.disclosures?.wrappedValue["step:" + step.id] == true
    if isOpen, !failed || memory.asked.contains(step.id) { wanted += content.missing }
    let images = step.details.compactMap { detail -> OrcaChatImage? in
      guard case .image(let image) = detail.annotation else { return nil }
      return image
    }
    let changes = step.changes
    return .record([
      "id": .string(step.id), "kind": .string(step.kind.rawValue),
      "verb": .string(Self.verb(step.kind, running: isRunning)),
      "target": .words(target.map { String($0.prefix(400)) }),
      "detail": .words(results.joined(separator: " · ")),
      "add": .number(changes?.added), "del": .number(changes?.removed),
      "state": .words(isRunning ? "running" : failed ? "failed" : nil),
      "body": isOpen || content.always ? content.body : nil,
      "more": .flag(!content.missing.isEmpty || content.body != nil && !isOpen && !content.always),
      "images": .list(gallery(images, of: step.id)),
      "path": file(step), "agentId": .words(agent),
      "agent": .words(subagentHarness), "fallbackAgent": .words(subagentFallback)
    ])
  }

  /// What a step shows when it is opened. Closed steps only say that there is more, which keeps the first
  /// message to the page small.
  struct StepContent {
    var body: JSONValue?
    /// Shown without a click.
    var always = false
    /// The host sent only the beginning of these.
    var missing: [OrcaChatItem] = []

    init(_ body: JSONValue? = nil, always: Bool = false, missing: [OrcaChatItem] = []) {
      self.body = body
      self.always = always
      self.missing = missing
    }
  }

  private static func words(_ item: OrcaChatItem) -> String {
    switch item.kind {
    case .assistantMessage(let text, _), .systemNote(let text): text
    default: ""
    }
  }

  private static func tasks(_ list: OrcaTaskList) -> JSONValue {
    let entries = list.entries.map { entry -> JSONValue in
      let state = entry.state == .completed ? "done" : entry.state == .active ? "now" : "next"
      return ["title": .string(entry.title), "state": .string(state)]
    }
    return ["type": "tasks", "tasks": .array(entries)]
  }

  /// `312 lines` or `48 passed`, when that is all a tool said.
  private static func shortResult(_ item: OrcaChatItem) -> String? {
    guard case .toolCall(_, _, _, let preview?) = item.kind, preview.count <= 24,
      preview.first?.isNumber == true, !preview.contains(where: \.isNewline),
      [" lines", " passed", " failed", " matches"].contains(where: preview.hasSuffix)
    else { return nil }
    return preview
  }

  /// The text of a tool call as far as it is known, and whether the host has more.
  private func text(of item: OrcaChatItem) -> (text: String?, isWhole: Bool) {
    guard case .toolCall(_, _, _, let preview) = item.kind else { return (nil, true) }
    switch memory.outputs[item.id] {
    case .loaded(let detail) where detail.item == item: return (detail.output ?? preview, true)
    case .failed(let asked) where asked == item: return (preview ?? "Couldn’t load the output.", true)
    default: break
    }
    guard case .tool(let tool) = item.annotation else { return (preview, true) }
    return (preview, tool.detailID == nil)
  }

  private func output(of item: OrcaChatItem) -> StepContent {
    let (text, isWhole) = self.text(of: item)
    var body: JSONValue?
    if let text, !text.isEmpty, Self.shortResult(item) == nil || !isWhole {
      body = ["type": "output", "text": .string(String(text.suffix(Self.longestOutput)))]
    }
    return StepContent(body, missing: isWhole ? [] : [item])
  }

  private func patches(_ step: ActivityStep) -> StepContent {
    var files: [JSONValue] = []
    var missing: [OrcaChatItem] = []
    for item in [step.item] + step.details {
      guard case .toolCall(name: "Diff", _, let paths, _) = item.kind else { continue }
      let (patch, isWhole) = self.text(of: item)
      if !isWhole { missing.append(item) }
      guard let text = patch, !text.isEmpty else { continue }
      files.append([
        "path": .string(Self.names(paths)), "patch": .string(String(text.prefix(Self.longestOutput)))
      ])
    }
    if files.isEmpty, missing.isEmpty, step.state == .failed { return output(of: step.item) }
    guard !files.isEmpty else { return StepContent(missing: missing) }
    return StepContent(["type": "diff", "files": .array(files)], missing: missing)
  }

  private static func names(_ paths: String?) -> String {
    (paths ?? "").split(whereSeparator: \.isNewline).map { name(String($0)) }.joined(separator: ", ")
  }

  static func name(_ path: String) -> String {
    path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
  }

  /// The page gets a key. The path stays here.
  private mutating func file(_ step: ActivityStep) -> JSONValue? {
    guard source.callbacks.openFile != nil, step.kind == .read || step.kind == .edit,
      let path = Edits.path(step)
    else { return nil }
    let key = "file:" + step.id
    files[key] = path
    return .string(key)
  }

  // MARK: - Files a turn changed

  struct Edits {
    struct File {
      let path: String
      var added: Int
      var removed: Int
    }
    private(set) var id: String?
    private(set) var files: [File] = []

    static func path(_ step: ActivityStep) -> String? {
      for item in [step.item] + step.details {
        let known: String?
        switch item.kind {
        case .toolCall(_, _, let input, _): known = input
        case .diff(let file): known = file
        default: known = nil
        }
        guard let path = known, !path.isEmpty, path.utf8.count <= 4096,
          !path.contains(where: \.isNewline)
        else { continue }
        return path
      }
      return nil
    }

    mutating func add(_ stack: ActivityStack) {
      for step in stack.steps where step.kind == .edit && step.state == .completed {
        guard let changes = step.changes, let path = Self.path(step) else { continue }
        if id == nil { id = step.id }
        // One path can be absolute and the other start at the workspace.
        let index = files.firstIndex {
          $0.path == path || path.hasSuffix("/" + $0.path) || $0.path.hasSuffix("/" + path)
        }
        if let index {
          files[index].added += changes.added
          files[index].removed += changes.removed
        } else {
          files.append(File(path: path, added: changes.added, removed: changes.removed))
        }
      }
    }

    mutating func take() -> Self {
      defer { self = Self() }
      return self
    }
  }

  mutating func add(_ edits: Edits) {
    guard let id = edits.id, !edits.files.isEmpty else { return }
    let canOpen = source.callbacks.openFile != nil
    let list = edits.files.enumerated().map { index, file -> JSONValue in
      let key = "changed:\(index):\(id)"
      if canOpen { files[key] = file.path }
      return .record([
        "path": .string(canOpen ? key : ""), "name": .string(Self.name(file.path)),
        "add": .number(file.added), "del": .number(file.removed)
      ])
    }
    let count = edits.files.count
    let added = edits.files.reduce(0) { $0 + $1.added }
    let removed = edits.files.reduce(0) { $0 + $1.removed }
    append(
      CanvasRow(
        "changes:" + id, "changes",
        [
          "summary": .string("\(count) file" + (count == 1 ? "" : "s") + " changed"),
          "add": .number(added), "del": .number(removed), "files": .array(list)
        ]))
  }

  // MARK: - Agents and mail

  static func badge(_ badge: WorkerBadge?) -> JSONValue? {
    guard let badge else { return nil }
    let mark: String
    if badge.failure {
      mark = "failed"
    } else if badge.completed {
      mark = "done"
    } else {
      mark = badge.mark == .working ? "working" : badge.mark == .needsYou ? "needsYou" : "idle"
    }
    return ["label": .string(badge.label), "mark": .string(mark)]
  }

  static func tokens(_ count: Int?) -> String? {
    guard let count, count > 0 else { return nil }
    return count > 999 ? String(format: "%.1fk tok", Double(count) / 1000) : "\(count) tok"
  }

  mutating func add(_ head: SubagentHead, id: String) {
    agents.insert(head.id)
    let entry = head.entry
    let primary = entry?.agentType
    let fallback = source.turn.agent
    recordAgent(primary)
    recordAgent(fallback)
    append(
      CanvasRow(
        id, "subagent",
        [
          "agentId": .string(head.id), "title": .string(head.title),
          "agent": .words(primary), "fallbackAgent": .words(fallback),
          "detail": .words(entry?.state == .working ? entry?.operation?.toolName : nil),
          "badge": Self.badge(entry.map { .subagent($0.state) }),
          "tokens": .words(Self.tokens(entry?.tokens))
        ]))
  }

  private mutating func fields(
    _ part: AgentMessagePart, items: [BotItemNote.Entry], time: JSONValue?, badge: WorkerBadge?
  ) -> KeyValuePairs<String, JSONValue?> {
    recordAgent(part.agent)
    let link = part.link.map { link -> JSONValue in
      JSONValue.record([
        "address": .string(link.address), "messageIds": .list(link.messageIds.map(JSONValue.string))
      ])
    }
    var report: JSONValue?
    if part.report != nil || part.reportName != nil {
      report = .record(["dispatchId": .words(part.report), "name": .words(part.reportName)])
    }
    return [
      "label": .string(part.sourceLabel(items: items)), "name": .string(part.name),
      "agent": .words(part.agent), "badge": Self.badge(badge), "subject": .words(part.subject),
      "text": .words(part.body), "payload": .words(part.payload), "time": time,
      "link": source.callbacks.openWorker == nil ? nil : link, "report": report,
      "shortened": .flag(part.shortened)
    ]
  }

  mutating func message(
    _ parts: [AgentMessagePart], row: ChatRow, waiting: (images: [OrcaChatImage], buttons: [JSONValue])? = nil
  ) -> [CanvasRow] {
    guard let latest = parts.last else { return [] }
    let items = row.agentItems
    let queued = WorkerBadge(label: "Awaiting delivery", mark: .needsYou)

    if !latest.start {
      let parsedReplies = parts.map { part in
        OwnerItemReply.parse(
          text: part.body,
          subject: part.subject,
          payload: part.payload,
          fromAddress: part.link?.address ?? (part.isItemMail ? "orca:items" : nil),
          ownerSourced: part.ownerSourced
        )
      }
      let suppressNonReplyItemMail = waiting == nil
      let hasReplies = parsedReplies.contains { !$0.isEmpty }
      let hasSuppressedItemMail =
        suppressNonReplyItemMail
        && zip(parts, parsedReplies).contains { $0.isItemMail && $1.isEmpty }

      if hasReplies || hasSuppressedItemMail {
        var kept: [(part: AgentMessagePart, replies: [OwnerItemReply])] = []
        for (part, replies) in zip(parts, parsedReplies) {
          if replies.isEmpty, suppressNonReplyItemMail, part.isItemMail { continue }
          kept.append((part, replies))
        }
        guard !kept.isEmpty else { return [] }
        if !hasReplies {
          return reportRow(kept.map(\.part), row: row, items: items, waiting: waiting, queued: queued)
        }
        var rows: [CanvasRow] = []
        let rowTime = time(row.item)
        let rowImages = gallery(waiting?.images ?? row.images, of: row.id)
        for (index, entry) in kept.enumerated() {
          let isLast = index == kept.count - 1
          let partId = isLast ? row.id : "\(row.id)#mail\(index)"
          if !entry.replies.isEmpty {
            rows.append(
              contentsOf: ownerReplyRows(
                entry.replies,
                id: partId,
                time: isLast ? rowTime : nil,
                images: isLast ? rowImages : [],
                queue: isLast ? waiting?.buttons : nil
              ))
          } else {
            let badge = isLast && waiting != nil ? queued : (entry.part.start ? nil : entry.part.badge)
            var values = JSONValue.fields(
              fields(entry.part, items: items, time: isLast ? rowTime : nil, badge: badge))
            values["chips"] = .array([])
            values["older"] = .array([])
            if isLast {
              values["queue"] = waiting.map { .array($0.buttons) }
              values["images"] = .list(rowImages)
            }
            rows.append(CanvasRow(partId, "report", values: values))
          }
        }
        return rows
      }
    }

    return reportRow(parts, row: row, items: items, waiting: waiting, queued: queued)
  }

  private mutating func reportRow(
    _ parts: [AgentMessagePart], row: ChatRow, items: [BotItemNote.Entry],
    waiting: (images: [OrcaChatImage], buttons: [JSONValue])?, queued: WorkerBadge
  ) -> [CanvasRow] {
    guard let latest = parts.last else { return [] }
    let older = parts.dropLast().reversed().map { part in
      JSONValue.record(fields(part, items: items, time: nil, badge: part.start ? nil : part.badge))
    }
    var values = JSONValue.fields(
      fields(latest, items: items, time: time(row.item), badge: waiting == nil ? latest.badge : queued))
    values["chips"] = .array(
      items.map { ["number": .int(Int64($0.number)), "title": .string($0.title)] })
    values["older"] = .array(older)
    if !latest.start {
      values["queue"] = waiting.map { .array($0.buttons) }
      values["images"] = .list(gallery(waiting?.images ?? row.images, of: row.id))
    }
    return [CanvasRow(row.id, latest.start ? "dispatch" : "report", values: values)]
  }

  /// A message to the Agent that waits until the turn is over.
  mutating func add(_ card: OrcaQueueCard) {
    guard let preview = WaitingAgentMail.preview(card) else { return }
    let actions = source.queueActions
    var buttons: [JSONValue] = []
    func button(_ id: String, _ label: String, primary: Bool = false) {
      buttons.append(.record(["id": .string(id), "label": .string(label), "primary": .flag(primary)]))
    }
    if let delivery = QueueDelivery(card, working: source.turn.working, actions: actions) {
      button("send", delivery.title, primary: true)
    }
    let isHead = source.queue.composer.isEmpty && source.queue.mail.first?.id == card.id
    if isHead, actions.resume != nil { button("resume", "Resume") }
    if actions.editable(card) { button("edit", "Edit") }
    if actions.removable(card) { button("delete", "Delete") }
    let row = ChatRow(item: preview.item, images: preview.images)
    let parts = AgentMessagePart.parts(preview.item, workerState: source.turn.workerState)
    let emitted = self.message(parts, row: row, waiting: (preview.images, buttons))
    guard !emitted.isEmpty else { return }
    mail[row.id] = card
    for entry in emitted { append(entry) }
  }

  // MARK: - Quiet lines

  /// Below everything, unless a strip or an answer already shows that work goes on.
  mutating func addWorking() {
    if let last = rows.last {
      if last.kind == "stack", last.since != nil { return }
      if last.kind == "answer", last.fields["streaming"] != nil { return }
    }
    let label = ["Working", source.turn.activity].compactMap { $0 }.joined(separator: " · ")
    append(
      CanvasRow(
        "\u{1f}working", "working", since: source.turn.start.map { $0.timeIntervalSince1970 * 1000 },
        ["label": .string(label), "ms": 0, "tokens": .words(Self.tokens(source.turn.tokens))]))
  }

  mutating func notice(_ item: OrcaChatItem, id: String) -> CanvasRow? {
    guard case .systemNote(let text) = item.kind else { return nil }
    if let change = item.detail.chatSwitch {
      let agent = change.changesAgent ? change.toAgent : nil
      recordAgent(agent)
      return CanvasRow(
        id, "divider",
        ["text": .string(change.title), "agent": .words(agent)])
    }
    var kind = OrcaChatNotice.information
    if case .notice(let value) = item.annotation { kind = value }
    func line(_ icon: JSONValue?, _ fallback: String, failed: Bool = false) -> CanvasRow {
      CanvasRow(
        id, "notice",
        ["icon": icon, "text": .string(text.isEmpty ? fallback : text), "failed": .flag(failed)])
    }
    func divider(_ icon: JSONValue, _ fallback: String) -> CanvasRow {
      CanvasRow(id, "divider", ["icon": icon, "text": .string(text.isEmpty ? fallback : text)])
    }
    switch kind {
    case .cleared: return divider("refresh", "Context cleared")
    case .compacted: return divider("fold-vertical", "Context compacted")
    case .skipped: return divider("skip-forward", "Compaction skipped")
    case .stopped:
      let time = item.detail.workedSeconds.flatMap { ActivityStack.time(.seconds($0)) }
      return line("minus", ["Stopped", time].compactMap { $0 }.joined(separator: " after "))
    case .failure: return line("alert-circle", "Turn failed", failed: true)
    case .warning: return line("alert-circle", "")
    case .progress, .information: return text.isEmpty ? nil : line(nil, "")
    }
  }

  mutating func card(
    _ card: ChatCardContent, id: String, raw: OrcaChatCard? = nil, item: OrcaChatItem? = nil
  ) -> [CanvasRow] {
    let name = card.descriptor.name
    if name == "forkedFrom" {
      return [CanvasRow(id, "divider", ["icon": "branch", "text": .string(card.forkLabel)])]
    }
    if name == "usageLimit" || name == "auth" {
      return [
        CanvasRow(
          id, "attention",
          [
            "name": .string(name), "tone": "needs", "title": .string(card.title),
            "detail": .words(card.lines.joined(separator: " · ")),
            "buttons": [["id": "openOrca", "label": "Open in Orca", "primary": true]]
          ])
      ]
    }
    if name == "mail" {
      let replies = OwnerItemReply.parse(text: card.lines.joined(separator: "\n"))
      if !replies.isEmpty {
        return ownerReplyRows(replies, id: id, time: nil, images: [], queue: nil)
      }
    }
    let state = card.state.map { state -> JSONValue in
      let hasFailed = state == "failed" || state.hasPrefix("exit ") && state != "exit 0"
      let isWorking = ["running", "in_progress", "working"].contains(state)
      let label = state.replacingOccurrences(of: "_", with: " ").capitalized
      let mark = hasFailed ? "failed" : isWorking ? "working" : "idle"
      return ["label": .string(label), "mark": .string(mark)]
    }
    let body = raw?.body
    let structuredEntries: [JSONValue]
    let singleItemNumber: Int?
    if name == "bot-item-note" {
      let entries: [(number: Int, json: JSONValue)]
      if let note = raw.flatMap(BotItemNote.init) {
        let list = note.isAgentOwnStatusNote ? note.statusItems : note.coalescedEntries
        entries = list.map { entry in
          let record: JSONValue = .record([
            "number": .int(Int64(entry.number)),
            "title": .string(entry.title),
            "status": .string(Self.itemStatusLabel(entry.status)),
            "comment": .words(entry.text)
          ])
          return (entry.number, record)
        }
      } else {
        var seen = Set<String>()
        var parsed: [(number: Int, json: JSONValue)] = []
        for entry in (body?["entries"]?.arrayValue?.prefix(100) ?? []).reversed() {
          guard let number = entry["number"]?.intValue, let title = entry["title"]?.stringValue,
            let rawStatus = entry["status"]?.stringValue, !rawStatus.isEmpty
          else { continue }
          let key = Self.nonEmpty(entry["uid"]) ?? "#\(number)"
          guard seen.insert(key).inserted else { continue }
          let comment = entry["note"]?.stringValue ?? entry["text"]?.stringValue
          let record: JSONValue = .record([
            "number": .int(Int64(number)),
            "title": .string(title),
            "status": .string(Self.itemStatusLabel(rawStatus)),
            "comment": .words(comment)
          ])
          parsed.append((number, record))
        }
        entries = parsed.reversed()
      }
      structuredEntries = entries.map(\.json)
      singleItemNumber = entries.count == 1 ? entries[0].number : nil
    } else {
      structuredEntries = []
      singleItemNumber = nil
    }
    let cardAgent: String?
    let cardFallback: String?
    switch name {
    case "mail":
      cardAgent =
        item?.detail.agentSource?.senders.compactMap(\.agent).first
        ?? Self.nonEmpty(body?["agent"]) ?? Self.nonEmpty(body?["sender"]?["agent"])
      cardFallback = nil
    case "agent-start", "agent-handoff":
      cardAgent =
        Self.nonEmpty(body?["worker"]?["agent"]) ?? Self.nonEmpty(body?["agent"]?["agent"])
        ?? Self.nonEmpty(body?["agent"])
      cardFallback = nil
    case "createOffer":
      cardAgent = Self.nonEmpty(body?["proposal"]?["agent"])
      cardFallback = nil
    case "subagent", "subagent-group":
      cardAgent = Self.nonEmpty(body?["agentType"]) ?? Self.nonEmpty(body?["agent"])
      cardFallback = source.turn.agent
    default:
      cardAgent = nil
      cardFallback = nil
    }
    recordAgent(cardAgent)
    recordAgent(cardFallback)
    let opensHost = card.descriptor.opensHost || name == "background-task"
    return [
      CanvasRow(
        id, "card",
        [
          "name": .string(name),
          "title": .string(card.title), "state": state,
          "number": .number(singleItemNumber),
          "entries": .list(structuredEntries),
          "lines": .array(card.lines.map(JSONValue.string)), "host": .flag(opensHost),
          "agent": .words(cardAgent), "fallbackAgent": .words(cardFallback)
        ])
    ]
  }

  private nonisolated static func nonEmpty(_ value: JSONValue?) -> String? {
    guard let text = value?.stringValue, !text.isEmpty else { return nil }
    return text
  }
}
