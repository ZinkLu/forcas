import Foundation
import OrcaProtocol

public struct BotIslandRow: Identifiable, Equatable, Sendable {
  public var id: String { bot.id }
  public let bot: OrcaBot
  public let status: OrcaSessionActivityState
  public let subtitle: String
  public let activeSessionId: String?
  public let toolName: String?
  public let needsYouCount: Int
  public let updatedAt: Double
  public let statusStartedAt: Double?
  public let awaitsApproval: Bool

  public init(
    bot: OrcaBot,
    status: OrcaSessionActivityState,
    subtitle: String,
    activeSessionId: String?,
    toolName: String?,
    needsYouCount: Int,
    updatedAt: Double,
    statusStartedAt: Double?,
    awaitsApproval: Bool
  ) {
    self.bot = bot
    self.status = status
    self.subtitle = subtitle
    self.activeSessionId = activeSessionId
    self.toolName = toolName
    self.needsYouCount = needsYouCount
    self.updatedAt = updatedAt
    self.statusStartedAt = statusStartedAt
    self.awaitsApproval = awaitsApproval
  }

  public var isActive: Bool {
    status == .working || status == .attention
  }
}

/// Pure, deterministic state derivation functions for bot ranking, transcript merging,
/// and status inference from chat history pages.
public enum BotStatusReducer {
  public static func rankBotRows(
    bots: [OrcaBot],
    sessionStatuses: [String: OrcaSessionStatus],
    needsYouCounts: [String: Int]
  ) -> [BotIslandRow] {
    let owners = BotStatusOwners(bots)
    var leads: [String: OrcaSessionStatus] = [:]
    for status in sessionStatuses.values {
      guard let owner = owners.id(for: status) else { continue }
      if let current = leads[owner], !statusPriorityOrder(status, current) { continue }
      leads[owner] = status
    }
    return bots.map { bot in
      let lead = leads[bot.id]
      let state = lead?.status ?? .idle
      let needsCount = needsYouCounts[bot.id] ?? 0
      let effectiveState: OrcaSessionActivityState =
        (state == .attention || needsCount > 0) ? .attention : state
      let subtitle = ChatPresentation.summary(
        lead: lead, waiting: needsCount, paused: bot.paused, agent: bot.agent)

      return BotIslandRow(
        bot: bot,
        status: effectiveState,
        subtitle: subtitle,
        activeSessionId: lead?.sessionId ?? bot.chatSessionId,
        toolName: lead?.toolName,
        needsYouCount: needsCount,
        updatedAt: lead?.updatedAt ?? 0,
        statusStartedAt: lead?.statusStartedAt,
        awaitsApproval: lead?.awaitsApprovalTool != nil
      )
    }
    .sorted { a, b in
      let rankA = stateRank(a.status)
      let rankB = stateRank(b.status)
      if rankA != rankB { return rankA < rankB }
      if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
      return (a.bot.sidebarOrder ?? Int.max, a.id) < (b.bot.sidebarOrder ?? Int.max, b.id)
    }
  }

  private static func earlier(_ a: OrcaChatItem, _ b: OrcaChatItem) -> Bool {
    if a.sequence != b.sequence { return a.sequence < b.sequence }
    if a.sequenceIndex != b.sequenceIndex { return a.sequenceIndex < b.sequenceIndex }
    if a.observedAt != b.observedAt { return a.observedAt < b.observedAt }
    return a.itemId < b.itemId
  }

  public static func sortChatItems(_ items: [OrcaChatItem]) -> [OrcaChatItem] {
    let unique = Dictionary(
      items.map { ($0.itemId, $0) },
      uniquingKeysWith: {
        $0.revision > $1.revision ? $0 : $1
      })
    return unique.values.sorted(by: earlier)
  }

  public static func mergeChatBatch(
    existing: [OrcaChatItem], addedOrUpdated: [OrcaChatItem], removedItemIds: [String]
  ) -> [OrcaChatItem] {
    // Most frames revise the most recent item. No hash table or re-sort on this path.
    if addedOrUpdated.count == 1, removedItemIds.isEmpty, let row = addedOrUpdated.first {
      if let index = existing.lastIndex(where: { $0.id == row.id }) {
        let previous = existing[index]
        if previous.revision > row.revision || previous == row { return existing }
        if previous.sequence == row.sequence, previous.sequenceIndex == row.sequenceIndex,
          previous.observedAt == row.observedAt || index == existing.count - 1
        {
          var next = existing
          next[index] = row
          return next
        }
      } else if existing.last.map({ earlier($0, row) }) ?? true {
        return existing + [row]
      }
    }
    let removed = Set(removedItemIds)
    return sortChatItems(existing.filter { !removed.contains($0.id) } + addedOrUpdated)
  }

  public static func deriveStatusFromPage(
    sessionId: String, workspaceId: String, agent: String, page: JSONValue, items: [OrcaChatItem]
  ) -> OrcaSessionStatus {
    let latest = page["latestTurn"]
    let turn = latest?["turn"]
    let outcome = turn.map { value in
      OrcaTurnOutcome(wireValue: value["outcome"]?.stringValue ?? "unconfirmed")
    }
    let timestamp = max(
      turn?["completedAt"]?.doubleValue ?? 0, latest?["observedAt"]?.doubleValue ?? 0,
      items.last?.observedAt ?? 0
    )
    // Old-generation prompts can remain pending in the journal indefinitely.
    // Prefer the host's current scope, including an explicitly empty set.
    let scope = page["actionablePromptIds"]?.stringArrayValue.map(Set.init)
    let settled = page["working"] == false && (outcome != nil || turn?["completedAt"]?.doubleValue != nil)
    let current = items.filter { item in
      switch item.kind {
      case .approval, .question: return scope?.contains(item.id) ?? !settled
      default: return true
      }
    }
    return deriveStatusFromItems(
      sessionId: sessionId, workspaceId: workspaceId, agent: agent, items: current,
      working: page["working"]?.boolValue, updatedAt: timestamp, turnOutcome: outcome
    )
  }

  public static func deriveStatusFromItems(
    sessionId: String,
    workspaceId: String,
    agent: String,
    items: [OrcaChatItem],
    working: Bool? = nil,
    updatedAt: Double? = nil,
    turnOutcome: OrcaTurnOutcome? = nil
  ) -> OrcaSessionStatus {
    var pendingApproval: String?
    var pendingQuestion: String?
    var runningTool: (String, String?)?
    var hasStreamingText = false
    var lastAssistant: String?

    for item in items {
      switch item.kind {
      case .approval(let title, _, _, let resState, _) where resState == "pending":
        pendingApproval = title
      case .question(let question, _, let resState, _) where resState == "pending":
        pendingQuestion = question
      case .toolCall(let name, let state, let input, _) where state == "running":
        runningTool = (name, input)
      case .assistantMessage(let text, let streaming):
        if streaming { hasStreamingText = true }
        lastAssistant = text
      case .reasoning(_, let streaming) where streaming:
        hasStreamingText = true
      default:
        break
      }
    }

    let state: OrcaSessionActivityState
    if pendingApproval != nil || pendingQuestion != nil {
      state = .attention
    } else if working ?? (runningTool != nil || hasStreamingText) {
      state = .working
    } else {
      state = .idle
    }

    return OrcaSessionStatus(
      sessionId: sessionId,
      workspaceId: workspaceId,
      agent: agent,
      status: state,
      toolName: runningTool?.0,
      toolInput: runningTool?.1,
      lastAssistantMessage: lastAssistant,
      awaitsApprovalTool: pendingApproval,
      awaitsQuestionText: pendingQuestion,
      turnOutcome: state == .idle ? turnOutcome : nil,
      updatedAt: updatedAt ?? items.last?.observedAt ?? 0
    )
  }

  private static func stateRank(_ state: OrcaSessionActivityState) -> Int {
    switch state {
    case .attention: return 0
    case .working: return 1
    case .idle: return 2
    }
  }

  private static func statusPriorityOrder(
    _ a: OrcaSessionStatus,
    _ b: OrcaSessionStatus
  ) -> Bool {
    let ra = stateRank(a.status)
    let rb = stateRank(b.status)
    if ra != rb { return ra < rb }
    if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
    return a.sessionId < b.sessionId
  }
}
