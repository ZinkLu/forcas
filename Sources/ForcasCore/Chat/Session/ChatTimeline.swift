import Foundation
import OrcaProtocol

/// The wire publishes revised *whole* items. Only a strict extension of a visible
/// message gets a reveal; catch-up reads and replacements always render at full opacity.
public struct ChatAppend: Sendable, Equatable {
  public let item: String
  public let revision: Int
  public let count: Int
  public let arrived: ContinuousClock.Instant

  public init?(before: OrcaChatItem?, after: OrcaChatItem, now: ContinuousClock.Instant = .now) {
    guard case .assistantMessage(let text, _) = after.kind, !text.isEmpty else { return nil }
    if let before {
      // A live Orca projection may extend the text several times between
      // durable journal revisions. A strict byte prefix proves the append.
      guard before.id == after.id, after.revision >= before.revision,
        case .assistantMessage(let old, _) = before.kind,
        text.utf8.count > old.utf8.count, text.utf8.starts(with: old.utf8)
      else { return nil }
      // Only count complete Characters at the end. A combining mark or ZWJ may
      // extend the last old grapheme; that grapheme stays put.
      let boundary = text.utf8.index(text.startIndex, offsetBy: old.utf8.count)
      var suffix = 0
      var index = text.endIndex
      while index > boundary, suffix < 96 {
        index = text.index(before: index)
        if index >= boundary { suffix += 1 }
      }
      guard suffix > 0 else { return nil }
      count = suffix
    } else {
      count = text.suffix(96).count
    }
    item = after.id
    revision = after.revision
    arrived = now
  }
}

public struct ChatLiveTurn: Sendable, Equatable {
  public internal(set) var working = false
  public internal(set) var outcome: OrcaTurnOutcome?
  public internal(set) var prompts: Set<String>?
  public internal(set) var append: ChatAppend?
  var latestUser: String?
  var turnID: String?
  public internal(set) var activity: String?
  private var activityTurn: String?

  mutating func observe(_ payload: JSONValue, snapshot: Bool) {
    if snapshot { self = ChatLiveTurn() }
    if let ids = payload["actionablePromptIds"]?.stringArrayValue { prompts = Set(ids) }
    if let running = payload["working"]?.boolValue { working = running }
    let turn = payload["latestTurn"]?["turn"]
    if let id = turn?["turnId"]?.stringValue, id != turnID {
      turnID = id
      latestUser = nil
      outcome = nil
    } else if payload["latestTurn"] == .null {
      turnID = nil
      latestUser = nil
      outcome = nil
    }
    if let reported = payload["activity"] {
      activity = reported["text"]?.stringValue
      activityTurn = reported["turnId"]?.stringValue
    }
    if let id = turn?["userItemId"]?.stringValue { latestUser = id }
    if let outcome = turn?["outcome"]?.stringValue, turn?["state"]?.stringValue == "completed" {
      self.outcome = OrcaTurnOutcome(wireValue: outcome)
      if payload["working"] == nil { working = false }
    } else if working {
      outcome = nil
    }
    if !working { append = nil }
    if !working || (activityTurn != nil && turnID != nil && activityTurn != turnID) {
      activity = nil
      activityTurn = nil
    }
  }
}

/// Fingerprint of the last installed chat page so unchanged polling ticks skip
/// history integration, echo merging, and full presentation projection.
struct ChatPageFingerprint: Equatable {
  let sessionID: String?
  let fence: Int
  let epoch: String?
  let hasOlder: Bool
  let hasNewer: Bool
  let liveCursor: JSONValue?
  let working: Bool?
  let actionablePromptIds: JSONValue?
  let latestTurn: JSONValue?
  let backgroundTasks: JSONValue?
  let subagentRoster: JSONValue?
  let activity: JSONValue?
  let currentRequests: JSONValue?
  let queuedMessages: JSONValue?
  let queuePause: JSONValue?
  let nextQueuedMessageId: JSONValue?
  let submissions: JSONValue?
  let removedItemIds: JSONValue?
  let oldestWindow: JSONValue?
  let pausedReading: Bool
  let hasLastOperation: Bool
  let hasEchoes: Bool
  let itemCount: Int
  let lastItemID: String?
  let lastItemRevision: Int?
  let items: [OrcaChatItem]

  init(
    sessionID: String?, fence: Int, raw: JSONValue, items: [OrcaChatItem],
    pausedReading: Bool, hasLastOperation: Bool, hasEchoes: Bool
  ) {
    self.sessionID = sessionID
    self.fence = fence
    epoch = raw["epoch"]?.stringValue
    hasOlder = raw["hasOlder"]?.boolValue == true
    hasNewer = raw["hasNewer"]?.boolValue == true
    liveCursor = raw["liveCursor"]
    working = raw["working"]?.boolValue
    actionablePromptIds = raw["actionablePromptIds"]
    latestTurn = raw["latestTurn"]
    backgroundTasks = raw["backgroundTasks"]
    subagentRoster = raw["subagentRoster"]
    activity = raw["activity"]
    currentRequests = raw["currentRequests"]
    queuedMessages = raw["queuedMessages"]
    queuePause = raw["queuePause"]
    nextQueuedMessageId = raw["nextQueuedMessageId"]
    submissions = raw["submissions"]
    removedItemIds = raw["removedItemIds"]
    oldestWindow = raw["window"]?["oldest"]
    self.pausedReading = pausedReading
    self.hasLastOperation = hasLastOperation
    self.hasEchoes = hasEchoes
    itemCount = items.count
    lastItemID = items.last?.id
    lastItemRevision = items.last?.revision
    self.items = items
  }
}

/// Coalesce only revisions and consecutive tools. The first visible row of a
/// response, an approval and a completion always flush immediately.
struct ChatBatchWindow {
  private(set) var rows: [String: OrcaChatItem] = [:]
  private(set) var removed = Set<String>()
  var lastPresentation: ContinuousClock.Instant?
  var cursor: (epoch: String, sequence: Int)?
  var catchingUp = false
  var ready = false
  var task: Task<Void, Never>?

  mutating func reset() {
    task?.cancel()
    self = ChatBatchWindow()
  }

  mutating func stage(items: [OrcaChatItem], removed ids: [String]) {
    for id in ids {
      rows[id] = nil
      removed.insert(id)
    }
    for item in items {
      if let staged = rows[item.id], staged.revision > item.revision { continue }
      rows[item.id] = item
    }
  }

  mutating func drain(into items: [OrcaChatItem]) -> [OrcaChatItem] {
    task?.cancel()
    task = nil
    let result = BotStatusReducer.mergeChatBatch(
      existing: items, addedOrUpdated: Array(rows.values), removedItemIds: Array(removed))
    rows.removeAll(keepingCapacity: true)
    removed.removeAll(keepingCapacity: true)
    lastPresentation = .now
    return result
  }
}

extension ForcasStore {
  public var compacting: Bool {
    guard liveTurn.working, readOnlyReason == nil, connectionStatus.isConnected else { return false }
    if liveTurn.activity == "Compacting the conversation" { return true }
    guard let key = liveTurn.latestUser,
      let command = chatItems.lastIndex(where: { $0.id == key && $0.annotation == .compactCommand })
    else { return false }
    return !chatItems[command...].contains {
      guard $0.scope.agent == nil else { return false }
      switch $0.annotation {
      case .notice(.compacted), .notice(.skipped), .notice(.failure), .notice(.stopped): return true
      case .turn(let user, let state, _): return user == key && state != "running"
      default: return false
      }
    }
  }

  /// The Agent works, or Orca is about to give it a message.
  var expectsReply: Bool {
    isActiveSessionWorking || activeDraft.pendingResponse || activeDraft.awaitingDispatch
  }

  public var waitingForReply: Bool {
    guard readOnlyReason == nil, connectionStatus.isConnected, isSendingMessage || expectsReply,
      activeSessionStatus?.status != .attention
    else { return false }
    guard let row = presentedRows.last else { return true }
    if row.executing { return false }
    let last = row.actions.last ?? row.item
    switch last.kind {
    case .userMessage, .systemNote, .diff: return true
    case .toolCall(_, let state, _, _): return state != "running" && state != "pending"
    default: return false
    }
  }

  public var interruptedText: String? {
    guard !expectsReply, !isSendingMessage,
      let outcome = liveTurn.outcome ?? activeSessionStatus?.turnOutcome,
      [.failure, .cancellation, .interruption].contains(outcome)
    else { return nil }
    for row in chatItems.reversed() {
      if case .userMessage(let text) = row.kind {
        if let key = liveTurn.latestUser, key != row.id { return nil }
        guard row.annotation == .plain, row.blocks.count <= 1 else { return nil }
        return text
      }
    }
    return nil
  }

  func observeSubmissions(_ payload: JSONValue, items: [OrcaChatItem]) {
    let draft = activeDraft
    let floor = draft.history.floor?.sequence
    draft.submissions.observe(payload, items: items, floor: draft.history.floor?.sequence)
    if submissionProblems != draft.submissions.problems { submissionProblems = draft.submissions.problems }
    guard let records = payload["submissions"]?.arrayValue else { return }
    func latest(_ operation: String) -> JSONValue? {
      records.last { row in
        if let floor, (row["acceptedSequence"]?.intValue ?? 0) <= floor { return false }
        return row["clientMessageId"]?.stringValue == operation
          || row["queuedMessageId"]?.stringValue == operation
      }
    }
    let problem = draft.settleOpenSends { latest($0) }
    if let problem { lastErrorMessage = problem }
    guard let operation = draft.lastOperation, let record = latest(operation) else { return }
    if ["accepted", "rejected", "failed", "cancelled", "refused"].contains(
      record["dispatchState"]?.stringValue), !ChatSubmissions.ambiguous(record)
    {
      draft.observedOperation = operation
    } else if draft.observedOperation == operation {
      return
    }
    do {
      try draft.recordAdmission(record)
      if record["dispatchState"]?.stringValue == "accepted", !ChatSubmissions.ambiguous(record) {
        draft.confirmed()
        draft.lastOperation = nil
      }
    } catch {
      if let refusal = error as? ChatDispatchRefusal {
        if !refusal.keptInQueue {
          draft.recoverDraft()
          lastErrorMessage = refusal.localizedDescription
        }
      } else {
        draft.uncertain()
      }
    }
  }

  func installChatPage(_ raw: JSONValue, items: [OrcaChatItem], polling: Bool) {
    ForcasSignposts.measure("chat.install") {
      let fingerprint = ChatPageFingerprint(
        sessionID: activeSessionId, fence: currentFence, raw: raw, items: items,
        pausedReading: activeDraft.readingOffset != nil,
        hasLastOperation: activeDraft.lastOperation != nil,
        hasEchoes: !activeDraft.submissions.echoes.isEmpty
      )
      if polling, batchWindow.ready, batchWindow.rows.isEmpty, batchWindow.removed.isEmpty,
        historyProblem == nil, chatReady, !requests.unavailable,
        lastInstalledPage == fingerprint
      {
        return
      }
      let livePoll = polling && batchWindow.ready && raw["working"]?.boolValue == true
      batchWindow.reset()
      batchWindow.ready = true
      if historyProblem != nil { historyProblem = nil }
      if !chatReady { chatReady = true }
      batchWindow.catchingUp = raw["hasNewer"]?.boolValue == true
      if let cursor = raw["liveCursor"], let epoch = cursor["epoch"]?.stringValue,
        let number = cursor["sequence"]?.intValue
      {
        batchWindow.cursor = (epoch, number)
      }
      chat.journalEpoch = raw["epoch"]?.stringValue ?? batchWindow.cursor?.epoch
      activeDraft.contextLedger.observe(raw, rows: items, epoch: chat.journalEpoch)
      chat.observeWorkers(
        backgroundTasks: raw["backgroundTasks"], roster: raw["subagentRoster"],
        newRow: items.last?.id != chatItems.last?.id)
      if !polling || items.last?.id != chatItems.last?.id {
        chat.workerFeeds?.questions.invalidate()
      }
      let priorSubmissionHidden = activeDraft.submissions.hidden
      let priorSubmissionAliases = activeDraft.submissions.aliases
      let priorTurn = liveTurn.turnID
      var next = ChatLiveTurn()
      next.observe(raw, snapshot: true)
      installingChatPage = true
      defer { installingChatPage = false }
      withBatchedPresentation {
        observeRequests(raw, opening: true)
        updateQueue(raw, submissions: raw)
        if raw["working"]?.boolValue == false || items.last?.isResponse == true {
          activeDraft.pendingResponse = false
        }
        let rows = activeDraft.history.integrate(
          raw, rows: items, existing: chatItems,
          paused: activeDraft.readingOffset != nil)
        observeSubmissions(raw, items: rows)
        if activeDraft.submissions.hidden != priorSubmissionHidden
          || activeDraft.submissions.aliases != priorSubmissionAliases
        {
          schedulePresentedRowsUpdate()
        }
        presentChat(activeDraft.submissions.includingEchoes(rows), turn: next, reveal: livePoll)
      }
      lastInstalledPage = ChatPageFingerprint(
        sessionID: activeSessionId, fence: currentFence, raw: raw, items: items,
        pausedReading: activeDraft.readingOffset != nil,
        hasLastOperation: activeDraft.lastOperation != nil,
        hasEchoes: !activeDraft.submissions.echoes.isEmpty
      )
      if polling, let priorTurn, let turn = next.turnID, turn != priorTurn { recountContext() }
    }
  }

  func stageBatch(_ frame: JSONValue, batch: JSONValue) {
    lastInstalledPage = nil
    if let cursor = batch["cursor"], let epoch = cursor["epoch"]?.stringValue,
      let sequence = cursor["sequence"]?.intValue
    {
      if let previous = batchWindow.cursor, previous.epoch != epoch || sequence < previous.sequence { return }
      batchWindow.cursor = (epoch, sequence)
    }
    let removed = batch["removedItemIds"]?.stringArrayValue ?? []
    let rows = (batch["items"]?.arrayValue ?? []).compactMap(OrcaChatItem.parse)
    activeDraft.contextLedger.observe(frame, rows: rows)
    chat.observeWorkers(
      backgroundTasks: frame["backgroundTasks"], roster: frame["subagentRoster"],
      newRow: rows.last.map { $0.id != chatItems.last?.id } ?? false)
    if rows.contains(where: { $0.card?.name == "bot-item-note" || $0.card?.name == "botItemNote" }) {
      chat.workerFeeds?.questions.invalidate()
    }
    observeRequests(frame, opening: false)
    let prior = activeDraft.history.floor?.sequence
    let trimmed = activeDraft.history.trim(rows, epoch: batch["cursor"]?["epoch"]?.stringValue)
    if activeDraft.history.floor?.sequence != prior {
      batchWindow.task?.cancel()
      activeDraft.pendingResponse = false
      if frame["currentRequests"] == nil { resetRequests() }
    }
    observeSubmissions(batch, items: trimmed)
    if batch["submissions"] != nil {
      let withEchoes = activeDraft.submissions.includingEchoes(chatItems)
      if chatItems != withEchoes { chatItems = withEchoes } else { updatePresentedRows() }
    }
    updateQueue(frame, submissions: batch)
    let replay = frame["hasNewer"]?.boolValue == true || batchWindow.catchingUp
    batchWindow.catchingUp = frame["hasNewer"]?.boolValue == true
    var next = liveTurn
    next.observe(frame, snapshot: false)
    if frame["working"]?.boolValue == false || rows.contains(where: \.isResponse) {
      activeDraft.pendingResponse = false
    }
    let changedActivity = next != liveTurn
    if changedActivity { liveTurn = next }
    if rows.isEmpty, removed.isEmpty, batchWindow.rows.isEmpty { return }
    batchWindow.stage(items: trimmed, removed: removed)
    let tail = chatItems.last?.id
    let toolRun = chatItems.last?.isTool == true
    let quick = rows.allSatisfy { ($0.id == tail && $0.isResponse) || (toolRun && $0.isTool) }
    if !replay, quick, removed.isEmpty, next.working, !changedActivity,
      let previous = batchWindow.lastPresentation, previous.duration(to: .now) < .milliseconds(22)
    {
      guard batchWindow.task == nil else { return }
      let generation = selectionID
      batchWindow.task = Task { [weak self] in
        do { try await Task.sleep(until: previous.advanced(by: .milliseconds(22)), clock: .continuous) } catch
        { return }
        guard let self, !Task.isCancelled, self.selectionID == generation else { return }
        self.flushBatch(reveal: true)
      }
    } else {
      flushBatch(reveal: !replay)
    }
  }

  func flushBatch(reveal: Bool) {
    lastInstalledPage = nil
    let merged = batchWindow.drain(into: chatItems)
    presentChat(
      activeDraft.submissions.includingEchoes(activeDraft.history.trim(merged)), turn: liveTurn,
      reveal: reveal)
  }

  private func presentChat(_ items: [OrcaChatItem], turn: ChatLiveTurn, reveal: Bool) {
    var next = turn
    if reveal, next.working, let row = items.last, chatItems.last != row {
      let last = row.fragments.last ?? row
      let prior = chatItems.last(where: { $0.id == row.id })?.fragments.last(where: { $0.id == last.id })
      next.append = ChatAppend(before: prior, after: last)
    } else if !reveal || !next.working {
      next.append = nil
    }
    if next != liveTurn { liveTurn = next }
    if chatItems != items { chatItems = items }
  }
}

private extension OrcaChatItem {
  var isTool: Bool {
    if case .toolCall = kind { return true }
    return false
  }
  var isResponse: Bool {
    switch kind {
    case .assistantMessage, .reasoning, .toolCall, .question, .approval: true
    default: false
    }
  }
}
