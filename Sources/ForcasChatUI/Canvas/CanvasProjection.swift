import Foundation
import OrcaProtocol

/// What the chat page shows for one state of the chat. It names pictures and files by keys of its own, so
/// no path on the host reaches the page.
@MainActor
struct CanvasProjection {
  struct Source {
    var segments: [ActivitySegment]
    /// The same records as single rows. They know which prompts can be answered here.
    var rows: [ChatRow]
    var turn: ChatTurnIndicator
    var heads: [String: SubagentHead]
    var queue: QueuePresentation
    var queueActions: QueueActions
    var callbacks: ChatCallbacks
    /// Non-nil when rendering a subagent's own detail transcript so items scoped to that agent
    /// stay inline instead of collapsing into a child row.
    var scopedAgent: String? = nil
  }

  /// A prompt that was answered here. The journal settles it some time later.
  struct Attempt {
    enum State { case sending, sent, overdue }
    let item: OrcaChatItem
    /// Nil for the answer to a question.
    var option: OrcaPromptOption?
    var state = State.sending
  }

  enum Output {
    case loaded(ToolDetail)
    case failed(OrcaChatItem)
  }

  enum Question {
    case known(BotItemQuestionState)
    case unavailable
  }

  /// What the host view found out for this chat, besides the journal.
  struct Memory {
    /// Steps the page asked the whole content of.
    var asked: Set<String> = []
    var outputs: [String: Output] = [:]
    var questions: [String: Question] = [:]
    var attempts: [String: Attempt] = [:]
  }

  static let longestOutput = 262_144

  var rows: [CanvasRow] = []
  /// Where a click in the page leads.
  var prompts: [String: ChatRow] = [:]
  var messages: [String: ChatRow] = [:]
  var mail: [String: OrcaQueueCard] = [:]
  var questions: [String: BotItemQuestion] = [:]
  var pictures: [String: (images: [OrcaChatImage], index: Int)] = [:]
  var files: [String: String] = [:]
  var agents: Set<String> = []
  /// Harness / agent identifiers referenced by rows, for proactive icon loading.
  var iconAgents: Set<String> = []
  /// Tool calls whose whole output an open step waits for.
  var wanted: [OrcaChatItem] = []
  /// Items of a Bot with a question. Each is read again when something about them changes.
  var items: [String] = []
  /// The row that holds a record, for a jump to it.
  var places: [String: String] = [:]
  /// A question that can be answered now and wants the keyboard.
  var keyboard: String?

  let source: Source
  let memory: Memory
  private var used: Set<String> = []

  init(_ source: Source, _ memory: Memory = .init()) {
    self.source = source
    self.memory = memory
    let list = ActivityRows(
      source.segments, rows: source.rows, turn: source.turn, heads: source.heads, callbacks: source.callbacks,
      scopedAgent: source.scopedAgent)
    var edits = Edits()
    for row in list.rows {
      if let stack = list.stacks[row.id] {
        edits.add(stack)
        add(stack, id: row.id)
      } else if let head = list.children[row.id] {
        add(head, id: row.id)
      } else {
        let kind = ChatBlockRegistry.resolve(row.item)
        if kind == .user || kind == .mail { add(edits.take()) }
        add(row, kind)
      }
    }
    if source.turn.working { addWorking() } else { add(edits.take()) }
    for card in source.queue.mail { add(card) }
  }

  // MARK: - Rows

  mutating func append(_ row: CanvasRow?) {
    // The page finds a row by its id, so there is never a second one.
    guard let row, used.insert(row.id).inserted else { return }
    rows.append(row)
  }

  mutating func recordAgent(_ value: String?) {
    guard let value, !value.isEmpty else { return }
    iconAgents.insert(value)
  }

  // MARK: - One row of the chat

  private mutating func add(_ row: ChatRow, _ kind: ChatBlockRegistry.Renderer) {
    let item = row.item
    for action in row.actions + [item] { places[action.id] = row.id }
    if let entry = row.workerReceipt {
      append(receipt(entry, id: row.id))
      return
    }
    switch kind {
    case .user:
      for entry in user(row) { append(entry) }
    case .assistant:
      if case .assistantMessage(let text, let live) = item.kind { addAnswer(row, text, live: live) }
    case .question: append(question(row))
    case .approval: append(approval(row))
    case .image: append(CanvasRow(row.id, "images", ["images": .array(gallery(row.images, of: row.id))]))
    case .mail, .card:
      let actions = row.actions.isEmpty ? [item] : row.actions
      let parts = AgentMessagePart.mergedParts(actions, workerState: source.turn.workerState)
      if !parts.isEmpty {
        for entry in message(parts, row: row) { append(entry) }
      } else if let note = item.card.flatMap(BotItemNote.init) {
        if !note.questions.isEmpty {
          add(note, row: row)
        } else if note.isAgentOwnStatusNote, let card = item.card {
          for entry in self.card(
            ChatCardContent(card, fallback: Self.note(item)), id: row.id, raw: card, item: item)
          {
            append(entry)
          }
        }
      } else if let card = item.card {
        for entry in self.card(
          ChatCardContent(card, fallback: Self.note(item)), id: row.id, raw: card, item: item)
        {
          append(entry)
        }
      }
      if parts.isEmpty { addImages(row) }
    case .notice: append(notice(item, id: row.id))
    case .turn:
      if case .turn(_, let state, let outcome) = item.annotation, state != "running" {
        let rawOutcome = (outcome ?? state).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = rawOutcome.lowercased()
        let isFailed = lower == "failed"
        let isStopped = ["cancelled", "canceled", "cancellation", "stopped", "interrupted"].contains(lower)
        append(
          CanvasRow(
            row.id, "notice",
            [
              "icon": isStopped ? "minus" : nil,
              "text": .string(rawOutcome.capitalized),
              "failed": .flag(isFailed)
            ]))
      }
    case .thinking, .tool, .tasks, .diff: break  // Always inside a strip.
    }
  }

  private static func note(_ item: OrcaChatItem) -> String {
    guard case .systemNote(let text) = item.kind else { return "" }
    return text
  }

  func time(_ item: OrcaChatItem) -> JSONValue? {
    guard item.observedAt > 0, item.observedAt < 4_102_444_800_000 else { return nil }
    let date = Date(timeIntervalSince1970: item.observedAt / 1000)
    return .string(date.formatted(date: .omitted, time: .shortened))
  }

  mutating func gallery(_ images: [OrcaChatImage], of id: String) -> [JSONValue] {
    images.enumerated().map { index, image in
      let alt: JSONValue? = .words(image.alt)
      guard image.source != .unavailable else { return .record(["alt": alt]) }
      let key = "image:\(index):\(id)"
      pictures[key] = (images, index)
      return .record(["key": .string(key), "alt": alt])
    }
  }

  private mutating func addImages(_ row: ChatRow) {
    guard !row.images.isEmpty else { return }
    let id = row.id + "#images"
    append(CanvasRow(id, "images", ["images": .array(gallery(row.images, of: row.id))]))
  }

  private mutating func user(_ row: ChatRow) -> [CanvasRow] {
    guard case .userMessage(let text) = row.item.kind else { return [] }
    if OwnerItemReply.hasItemsEnvelope(text) {
      let parsed = OwnerItemReply.parse(text: text)
      if !parsed.isEmpty {
        return ownerReplyRows(
          parsed, id: row.id, time: time(row.item), images: gallery(row.images, of: row.id), queue: nil)
      }
    }
    messages[row.id] = row
    let references = ChatReferences(text)
    let refs = references.parts.map { part in
      JSONValue.record(["label": .string(part.title), "skill": .flag(part.skill)])
    }
    let canRewind = ChatRewind.canRewind(row, source.callbacks)
    return [
      CanvasRow(
        row.id, "user",
        [
          "text": .string(references.body),
          "refs": .list(refs),
          "images": .list(gallery(row.images, of: row.id)),
          "time": time(row.item),
          "rewind": .words(canRewind ? ChatRewind.rewindTitle(source.callbacks, for: row) : nil),
          "problem": .words(source.callbacks.submissionProblems[row.item.origin])
        ])
    ]
  }

  func ownerReplyRows(
    _ replies: [OwnerItemReply], id: String, time: JSONValue?, images: [JSONValue], queue: [JSONValue]?
  ) -> [CanvasRow] {
    // Older deliveries lack per-event counts. Keep their gallery together on the last bubble.
    var remaining = images[...]
    return replies.enumerated().map { index, reply in
      let isLast = index == replies.count - 1
      let attached = isLast ? remaining : remaining.prefix(reply.attachmentCount)
      remaining.removeFirst(attached.count)
      return CanvasRow(
        isLast ? id : "\(id)#reply\(index)",
        "user",
        [
          "itemReply": ["number": .int(Int64(reply.number)), "title": .string(reply.title)],
          "text": .string(reply.text),
          "time": time,
          "images": .list(Array(attached)),
          "queue": isLast ? queue.map(JSONValue.array) : nil
        ])
    }
  }

  private mutating func addAnswer(_ row: ChatRow, _ text: String, live: Bool) {
    if let title = Self.browserTitle(text) {
      append(CanvasRow(row.id, "notice", ["icon": "check", "text": .string(title)]))
      return
    }
    let isStreaming = source.turn.working && (live || source.turn.streamingItem == row.item.id)
    let parts = CanvasAnswer.parts(text, streaming: isStreaming, limit: row.directiveLimit)
    for (index, part) in parts.enumerated() {
      // The first part keeps the id of the record, whatever follows it.
      let id = index == 0 ? row.id : "\(row.id)#\(index)"
      switch part {
      case .words(let words):
        let isLast = index == parts.count - 1
        if words.isEmpty { continue }
        append(
          CanvasRow(
            id, "answer", ["markdown": .string(words), "streaming": .flag(isStreaming && isLast)]))
      case .visual(let file, let title):
        append(
          CanvasRow(
            id, "visual", ["file": .string(file), "title": .string(title ?? file), "format": "HTML"]))
      case .webhook:
        for entry in card(ChatCardContent(OrcaChatCard("webhook", .object([:]))), id: id) {
          append(entry)
        }
      }
    }
    addImages(row)
  }

  // MARK: - Decisions

  /// How the page shows a prompt that waits, and what stands below it.
  private func phase(_ row: ChatRow) -> (phase: String, note: String?, failed: Bool) {
    if let attempt = memory.attempts[row.id], attempt.item == row.item {
      switch attempt.state {
      case .sending: return ("submitting", nil, false)
      case .sent where !row.actionable: return ("submitting", nil, false)
      case .overdue where !row.actionable: return ("host", "Couldn’t confirm the answer", false)
      case .sent, .overdue: return ("open", nil, true)
      }
    }
    return (row.actionable && row.item.annotation != .needsOrca ? "open" : "host", nil, false)
  }

  private mutating func question(_ row: ChatRow) -> CanvasRow? {
    let item = row.item
    guard case .question(let text, _, _, _) = item.kind else { return nil }
    prompts[row.id] = row
    if ChatPrompt.receipt(item) != nil { return questionReceipt(row) }
    let asks = item.detail.questions
    let shown = self.phase(row)
    let phase = asks.isEmpty ? "host" : shown.phase
    let fallback =
      phase == "host" && (asks.isEmpty || asks.count > OrcaQuestion.legacyCount)
      ? "Answer in Orca." : nil
    let note = shown.failed ? "Couldn’t send your answer" : shown.note ?? fallback
    if phase == "open" { keyboard = row.id }
    let pages = asks.map { ask in
      JSONValue.record([
        "id": .string(ask.id), "prompt": .string(ask.title), "header": .words(ask.header),
        "options": .array(ask.options.map(Self.reply)), "multiple": .flag(ask.multiple),
        "text": .flag(ask.acceptsText), "skippable": .flag(ask.skippable),
        "allowEmpty": .flag(ask.allowEmpty), "multiline": .flag(ask.multiline),
        "initial": .words(ask.initialText), "placeholder": .words(ask.placeholder)
      ])
    }
    let plain: JSONValue = ["id": "question", "prompt": .string(text), "options": []]
    let canCancel = source.callbacks.cancelPrompt != nil && source.callbacks.canCancelPrompt(item)
    return CanvasRow(
      row.id, "question",
      [
        "asks": .array(pages.isEmpty ? [plain] : pages), "phase": .string(phase), "note": .words(note),
        "cancel": .flag(canCancel)
      ])
  }

  private nonisolated static func reply(_ option: OrcaPromptOption) -> JSONValue {
    .record([
      "label": .string(option.label), "detail": .words(option.description), "preview": .words(option.preview)
    ])
  }

  private func questionReceipt(_ row: ChatRow) -> CanvasRow? {
    guard let receipt = ChatPrompt.receipt(row.item) else { return nil }
    if receipt == "Cancelled" {
      return CanvasRow(row.id, "receipt", ["icon": "minus", "lead": "Cancelled", "time": time(row.item)])
    }
    let detail = row.item.detail
    let lines = detail.questions.compactMap { question -> JSONValue? in
      guard let answer = detail.answers.first(where: { $0.questionID == question.id }) else { return nil }
      var words = question.options.filter { answer.optionIDs.contains($0.id) }.map(\.label)
      if let other = answer.other, !other.isEmpty { words.append(other) }
      let reply = words.isEmpty ? "Skipped" : words.joined(separator: ", ")
      return .record(["ask": .string(question.title), "reply": .string(reply)])
    }
    let said = receipt.hasPrefix("Selected · ") ? String(receipt.dropFirst("Selected · ".count)) : nil
    let strong = lines.count > 1 ? "\(lines.count) questions" : said
    return CanvasRow(
      row.id, "receipt",
      [
        "icon": "check", "lead": "Answered", "strong": .words(strong), "time": time(row.item),
        "outcome": "answered", "lines": .list(lines)
      ])
  }

  private mutating func approval(_ row: ChatRow) -> CanvasRow? {
    let item = row.item
    guard case .approval(let title, let details, let options, _, _) = item.kind else { return nil }
    prompts[row.id] = row
    if ChatPrompt.receipt(item) != nil { return approvalReceipt(row) }
    let (phase, note, failed) = self.phase(row)
    if failed {
      return CanvasRow(
        row.id, "attention",
        [
          "name": "approvalFailed", "tone": "error", "title": "Approval failed",
          "detail": "The decision was not saved.",
          "buttons": [["id": "retry", "label": "Retry", "primary": true]]
        ])
    }
    let isPlan = item.detail.approvalSubject == "plan"
    let isURL = item.detail.approvalSubject == "url"
    let ordered = ChatPrompt.orderedApprovalOptions(options)
    var code: [JSONValue] = []
    func show(_ text: String?) {
      guard let text, !text.isEmpty else { return }
      code.append(["text": .string(text), "mono": .bool(!isPlan)])
    }
    show(details)
    if case .toolCall(_, _, let input, _)? = row.approvalTool?.kind, input != details { show(input) }
    var notes: [JSONValue] = []
    if phase != "host" {
      for option in ordered {
        show(option.preview)
        if let description = option.description, !description.isEmpty {
          notes.append(.string("\(ChatPrompt.approvalLabel(option, plan: isPlan)) · \(description)"))
        }
      }
    }
    let choices = ordered.map { option in
      let label =
        isURL ? (option.id == "open" ? "Open" : "Decline") : ChatPrompt.approvalLabel(option, plan: isPlan)
      return JSONValue.record([
        "id": .string(option.id), "label": .string(label),
        "primary": .flag(option.intent == "allow_once" || isURL && option.id == "open"),
        "disabled": .flag(!item.detail.subject.allows(option.id))
      ])
    }
    var prompt: String?
    if case .url(let url, _) = item.detail.subject { prompt = url?.host ?? "Invalid URL" }
    let canCancel = source.callbacks.cancelPrompt != nil && source.callbacks.canCancelPrompt(item)
    let heading = !title.isEmpty ? title : isPlan ? "Plan" : isURL ? "URL" : "Permission"
    return CanvasRow(
      row.id, "approval",
      [
        "icon": .string(isPlan ? "list-checks" : isURL ? "external-open" : "shield"),
        "title": .string(heading), "prompt": .words(prompt), "code": .array(code), "notes": .array(notes),
        "choices": .array(choices), "phase": .string(phase), "note": .words(note),
        "cancel": .flag(canCancel)
      ])
  }

  private func approvalReceipt(_ row: ChatRow) -> CanvasRow? {
    guard let receipt = ChatPrompt.receipt(row.item),
      case .approval(let title, let details, let options, _, let selected) = row.item.kind
    else { return nil }
    let option = options.first { $0.id == selected }
    let isPlan = row.item.detail.approvalSubject == "plan"
    var icon = "check"
    var lead = receipt
    var strong: String?
    var outcome: String?
    if receipt == "Cancelled" {
      icon = "minus"
    } else if let option, receipt.hasPrefix("Selected · ") {
      let isRefusal = ["reject_once", "reject_always"].contains(option.intent)
      if isRefusal { icon = "x-close" }
      if isPlan {
        lead = isRefusal ? "Declined" : "Approved"
        strong = option.label
        if !isRefusal { outcome = "approved" }
      } else {
        lead = Self.verdict(option)
      }
    }
    var subject = details
    if case .toolCall(_, _, let input?, _)? = row.approvalTool?.kind { subject = input }
    if isPlan { subject = nil }
    return CanvasRow(
      row.id, "receipt",
      [
        "icon": .string(icon), "lead": .string(lead), "strong": .words(strong),
        "code": .words(Self.line(subject) ?? Self.line(title)), "time": time(row.item),
        "outcome": .words(outcome)
      ])
  }

  private static func verdict(_ option: OrcaPromptOption) -> String {
    switch ChatPrompt.approvalLabel(option) {
    case "Allow Once": "Allowed once"
    case "Allow for Session": "Allowed for session"
    case "Always Allow": "Always allowed"
    case "Deny": "Denied"
    case "Always Deny": "Always denied"
    case let label: label
    }
  }

  private func receipt(_ entry: WorkerApprovalEntry, id: String) -> CanvasRow {
    let outcome = entry.approval.outcome
    let icon = outcome?.decision == .deny ? "x-close" : outcome?.decision == nil ? "minus" : "check"
    let summary = entry.approval.summary
    return CanvasRow(
      id, "receipt",
      [
        "icon": .string(icon), "lead": .string(entry.receiptText), "strong": .string(entry.worker.label),
        "code": .words(Self.line(summary.tool ?? summary.title))
      ])
  }

  /// The first line that says something, short enough for one row.
  nonisolated static func line(_ text: String?, most: Int = 200) -> String? {
    guard let text else { return nil }
    let lines = text.prefix(2000).split(whereSeparator: \.isNewline)
    guard let line = lines.first(where: { $0.contains { !$0.isWhitespace } }) else { return nil }
    return String(line.prefix(most))
  }

  // MARK: - Items of a Bot

  private mutating func add(_ note: BotItemNote, row: ChatRow) {
    let asked = note.questions
    for (index, question) in asked.enumerated() {
      guard let entry = note.entries.last(where: { $0.uid == question.uid }) else { continue }
      append(taskItem(question, entry, id: "\(row.id)#q\(index)", item: row.item))
    }
    // Only emit deduplicated status transitions for other items in a bot-authored mixed note;
    // plain comments, edits, links, and duplicate entries for asked items are suppressed.
    guard note.isAgentOwnStatusNote else { return }
    let askedUids = Set(asked.map(\.uid))
    for (index, entry) in note.statusItems.enumerated() where !askedUids.contains(entry.uid) {
      append(quiet(entry, text: entry.text, id: "\(row.id)#e\(index)"))
    }
  }

  static func itemStatusLabel(_ raw: String) -> String {
    switch raw {
    case "needs_you": "Needs You"
    case "working": "In Progress"
    default: raw.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }

  private func quiet(_ entry: BotItemNote.Entry, text: String?, id: String) -> CanvasRow {
    let status = Self.itemStatusLabel(entry.status)
    let structured: JSONValue = .record([
      "number": .int(Int64(entry.number)),
      "title": .string(entry.title),
      "status": .string(status),
      "comment": .words(text)
    ])
    return CanvasRow(
      id, "card",
      [
        "name": "bot-item-note",
        "title": .string("#\(entry.number) · \(entry.title)"),
        "number": .int(Int64(entry.number)),
        "entries": .array([structured]),
        "state": ["label": .string(status), "mark": "idle"],
        "lines": .array(text.map { [JSONValue.string($0)] } ?? [])
      ])
  }

  private mutating func taskItem(
    _ asked: BotItemNote.Question, _ entry: BotItemNote.Entry, id: String, item: OrcaChatItem
  ) -> CanvasRow {
    let state: BotItemQuestionState
    if source.callbacks.botQuestion == nil {
      return host(asked, entry, id: id, note: "Update Orca to answer here.")
    }
    switch memory.questions[entry.uid] {
    case .known(let value): state = value
    case .unavailable:
      return host(asked, entry, id: id, note: "Couldn’t load this question")
    case nil:
      // One quiet line until the item is read. Most questions in an old chat are long answered.
      items.append(entry.uid)
      return quiet(entry, text: asked.text, id: id)
    }
    items.append(entry.uid)
    func settled(_ icon: String, _ word: String, outcome: String, _ lines: [JSONValue] = []) -> CanvasRow {
      CanvasRow(
        id, "receipt",
        [
          "icon": .string(icon), "lead": .string(entry.title), "strong": .string(word), "time": time(item),
          "number": .int(Int64(entry.number)), "outcome": .string(outcome), "lines": .list(lines)
        ])
    }
    switch state.outcome(of: asked) {
    case .answeredElsewhere(let name, let reply):
      return settled(
        "check", name.map { "Answered by " + $0 } ?? "Answered", outcome: "answered",
        reply.map { [.record(["ask": .string(asked.text), "reply": .string($0)])] } ?? [])
    case .answered(let reply):
      let line = Self.line(reply, most: 120)
      let isWhole = reply == nil || line == reply
      return settled(
        "check", line ?? "Answered", outcome: "answered",
        isWhole ? [] : [.record(["ask": .string(asked.text), "reply": .string(reply ?? "")])])
    case .replaced: return settled("minus", "Replaced by a newer question", outcome: "replaced")
    case .closed: return settled("minus", "Closed", outcome: "closed")
    case .waiting: break
    }
    guard let question = state.question, source.callbacks.answerItem != nil else {
      return host(asked, entry, id: id, note: "Update Orca to answer here.")
    }
    let status = source.callbacks.itemAnswer(entry.uid, question)
    if status?.problem == .needsUpdate {
      return host(asked, entry, id: id, note: status?.problem?.text())
    }
    questions[entry.uid] = question
    return CanvasRow(
      id, "taskItem",
      [
        "uid": .string(entry.uid), "number": .int(Int64(entry.number)), "title": .string(entry.title),
        "questionId": .string(question.eventId), "asks": .array(Self.asks(question)),
        "phase": .string(status?.isLocked == true ? "submitting" : "open"),
        "note": .words(status?.problem?.text())
      ])
  }

  private nonisolated static func asks(_ question: BotItemQuestion) -> [JSONValue] {
    // `text` repeats every option, so it stands alone only when there are none.
    guard !question.decisions.isEmpty else {
      return [["id": "0", "prompt": .string(question.text), "options": [], "text": true]]
    }
    let isGroup = question.decisions.count > 1
    return question.decisions.enumerated().map { index, decision in
      let replies = decision.replies.map { reply in
        JSONValue.record([
          "label": .string(reply.label), "detail": .words(reply.detail),
          "recommended": .flag(reply.recommended)
        ])
      }
      return .record([
        "id": .string(String(index)), "prompt": .string(decision.question), "options": .array(replies),
        "multiple": .flag(decision.multi), "text": true, "skippable": .flag(isGroup)
      ])
    }
  }

  private func host(
    _ asked: BotItemNote.Question, _ entry: BotItemNote.Entry, id: String, note: String?
  ) -> CanvasRow {
    CanvasRow(
      id, "taskItem",
      [
        "uid": .string(entry.uid), "number": .int(Int64(entry.number)), "title": .string(entry.title),
        "questionId": .string(asked.eventId ?? ""), "phase": "host",
        "asks": [["id": "0", "prompt": .string(asked.text), "options": []]], "note": .words(note)
      ])
  }
}

/// An answer in the order it is read: text, and pages the Agent drew.
enum CanvasAnswer {
  enum Part: Equatable {
    case words(String)
    case visual(file: String, title: String?)
    case webhook
  }

  /// Text has an even place and a page an odd one, also when a text is empty. So a part keeps its place
  /// while the answer grows.
  static func parts(_ text: String, streaming: Bool, limit: Int) -> [Part] {
    let marker = "::orca-"
    guard text.contains("::") || streaming && text.hasSuffix(":") else { return [.words(text)] }
    var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    if streaming, let last = lines.last?.trimmingCharacters(in: .whitespaces), !last.isEmpty,
      marker.hasPrefix(last) || last.hasPrefix(marker)
    {
      lines.removeLast()  // A directive that is still being written.
    }
    var parts: [Part] = []
    var words: [String] = []
    var fence: Substring?
    var count = 0
    func close() -> Part {
      defer { words = [] }
      let text = words.joined(separator: "\n")
      return .words(text.contains { !$0.isWhitespace } ? text : "")
    }
    for line in lines {
      let bare = line.drop { $0 == " " }
      if line.count - bare.count <= 3, let first = bare.first, first == "`" || first == "~" {
        let mark = bare.prefix { $0 == first }
        let rest = bare.dropFirst(mark.count)
        if let open = fence {
          if mark.hasPrefix(open), rest.allSatisfy(\.isWhitespace) { fence = nil }
        } else if mark.count >= 3, first == "~" || !rest.contains(first) {
          fence = mark
        }
      }
      guard fence == nil, line.contains(marker) else {
        words.append(line)
        continue
      }
      if let idea = ChatMarkdown.idea(line) {
        words.append("- " + idea)
      } else if count < min(8, limit), let node = ChatMarkdown.directive(line) {
        count += 1
        parts.append(close())
        if case .visual(let file, let title) = node {
          parts.append(.visual(file: file, title: title))
        } else {
          parts.append(.webhook)
        }
      } else {
        words.append(line)
      }
    }
    parts.append(close())
    return parts
  }
}

extension CanvasProjection {
  static func browserTitle(_ text: String) -> String? {
    let prefix = "::browser-complete{title=\""
    guard text.utf8.count < 512, text.hasPrefix(prefix), text.hasSuffix("\"}"), !text.contains("\n") else {
      return nil
    }
    let title = text.dropFirst(prefix.count).dropLast(2)
    guard !title.isEmpty, !title.contains(where: { "\"{}".contains($0) }) else { return nil }
    return String(title)
  }
}

/// Rewind eligibility and action routing for user messages rendered on the canvas.
@MainActor
enum ChatRewind {
  static func canRewind(_ row: ChatRow, _ callbacks: ChatCallbacks) -> Bool {
    let item = row.item
    return callbacks.submissionProblems[item.origin] == nil && item.scope.agent == nil
      && item.detail.sender == nil && item.detail.userOrigin == nil
      && item.annotation == .plain && !item.detail.restricted
      && row.images.allSatisfy {
        if case .path = $0.source { return true }
        return false
      }
  }

  private static func hasRewind(_ row: ChatRow, _ callbacks: ChatCallbacks) -> Bool {
    callbacks.rewind != nil && callbacks.rewindableItems?.contains(row.item.origin) != false
  }

  static func rewindTitle(_ callbacks: ChatCallbacks, for row: ChatRow) -> String {
    hasRewind(row, callbacks) ? "Rewind…" : "Rewind in Orca ↗"
  }

  static func rewind(_ row: ChatRow, _ callbacks: ChatCallbacks) {
    if hasRewind(row, callbacks), let action = callbacks.rewind {
      action(row.item)
    } else {
      callbacks.openOrca()
    }
  }
}
