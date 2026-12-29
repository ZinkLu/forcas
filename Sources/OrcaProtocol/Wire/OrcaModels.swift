import Foundation

// MARK: - Bot Models

public struct OrcaBot: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let agent: String
  public let folderWorkspaceId: String
  /// Always `local`, whichever computer the Bot is on. The connection it was read from says that.
  public let hostId: String
  public let avatar: String?
  public let avatarColor: String
  public let avatarRevision: String?
  public let paused: Bool
  public let chatSessionId: String?
  public let sidebarOrder: Int?
  /// What the Bot may do without asking. A chat or terminal opened in its folder does not inherit it.
  public let permission: OrcaPermissionMode?
  public let launch: OrcaChatSelection?

  public init(
    id: String,
    name: String,
    agent: String,
    folderWorkspaceId: String,
    hostId: String = "local",
    avatar: String? = nil,
    avatarColor: String = "#b3dbf4",
    paused: Bool = false,
    chatSessionId: String? = nil,
    sidebarOrder: Int? = nil, avatarRevision: String? = nil,
    permission: OrcaPermissionMode? = nil, launch: OrcaChatSelection? = nil
  ) {
    self.id = id
    self.name = name
    self.agent = agent
    self.folderWorkspaceId = folderWorkspaceId
    self.hostId = hostId
    self.avatar = avatar
    self.avatarColor = avatarColor
    self.avatarRevision = avatarRevision
    self.paused = paused
    self.chatSessionId = chatSessionId
    self.sidebarOrder = sidebarOrder
    self.permission = permission
    self.launch = launch
  }

  public static func parse(_ value: JSONValue) -> OrcaBot? {
    guard let id = value["id"]?.stringValue,
      let name = value["name"]?.stringValue
    else { return nil }
    return OrcaBot(
      id: id,
      name: name,
      agent: value["agent"]?.stringValue ?? "claude",
      folderWorkspaceId: value["folderWorkspaceId"]?.stringValue ?? "",
      hostId: value["hostId"]?.stringValue ?? "local",
      avatar: value["avatar"]?.stringValue,
      avatarColor: value["avatarColor"]?.stringValue ?? "#b3dbf4",
      paused: value["paused"]?.boolValue ?? false,
      chatSessionId: value["chatSessionId"]?.stringValue,
      sidebarOrder: value["sidebarOrder"]?.intValue,
      avatarRevision: value["avatarRevision"]?.intValue.map {
        (value["avatarRevisionEpoch"]?.stringValue ?? "") + "-" + String($0)
      },
      permission: value["permissionMode"]?.stringValue.flatMap(OrcaPermissionMode.init),
      launch: value["launch"]?.nonemptyString("model").map {
        OrcaChatSelection(model: $0, effort: value["launch"]?["options"]?.nonemptyString("effort"))
      }
    )
  }
}

public struct OrcaBotListSnapshot: Equatable, Sendable {
  public let bots: [OrcaBot]
  public let needsYouCounts: [String: Int]
  /// False when the person turned Bots off on that host. It can't make a new one then.
  public let botsEnabled: Bool

  public init(bots: [OrcaBot], needsYouCounts: [String: Int], botsEnabled: Bool = true) {
    self.bots = bots
    self.needsYouCounts = needsYouCounts
    self.botsEnabled = botsEnabled
  }

  public static func parse(_ result: JSONValue) -> OrcaBotListSnapshot {
    let rawBots = result["bots"]?.arrayValue ?? []
    var seen = Set<String>()
    let bots = rawBots.filter(OrcaSidebarIndex.isOpen).compactMap(OrcaBot.parse)
      .filter { !$0.id.isEmpty && seen.insert($0.id).inserted }.sorted { a, b in
        switch (a.sidebarOrder, b.sidebarOrder) {
        case (let oa?, let ob?) where oa != ob:
          return oa < ob
        case (_?, nil):
          return true
        case (nil, _?):
          return false
        default:
          return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
      }
    var counts: [String: Int] = [:]
    if let rawCounts = result["needsYou"]?.objectValue {
      for (key, val) in rawCounts {
        if let count = val.intValue, count >= 0 {
          counts[key] = count
        }
      }
    }
    return OrcaBotListSnapshot(
      bots: bots, needsYouCounts: counts, botsEnabled: result["botsEnabled"] != false)
  }
}

public struct OrcaBotChatRow: Identifiable, Equatable, Sendable {
  public let id: String
  public var title: String?
  public let lastActivityAt: Double
  public let lastAsked: String?
  public let lastSaid: String?
  public let home: Bool
  public let closed: Bool
  public let unread: Bool
  public let unseen: Bool
  /// Stable conversation identity survives a /clear. Only the successor receives journal RPCs.
  public var sessionID: String { liveSessionID ?? id }
  public let liveSessionID: String?
  public let activity: OrcaSessionActivityState?
  public let completedAt: Double?
  public let workerAttention: Bool
  public let workers: BotChatWorkers
  public let agent: String?

  public init(
    id: String,
    title: String?,
    lastActivityAt: Double,
    lastAsked: String?,
    lastSaid: String?,
    home: Bool,
    closed: Bool,
    agent: String? = nil, unread: Bool = false, unseen: Bool = false, liveSessionID: String? = nil,
    activity: OrcaSessionActivityState? = nil, completedAt: Double? = nil,
    workerAttention: Bool = false, workers: BotChatWorkers? = nil
  ) {
    self.id = id
    self.title = title
    self.lastActivityAt = lastActivityAt
    self.lastAsked = lastAsked
    self.lastSaid = lastSaid
    self.home = home
    self.closed = closed
    self.unread = unread
    self.unseen = unseen
    self.liveSessionID = liveSessionID
    self.activity = activity
    self.completedAt = completedAt
    self.workers = workers ?? BotChatWorkers(chatId: id)
    self.workerAttention = workerAttention || self.workers.needsYou
    self.agent = agent
  }

  public var displayTitle: String {
    if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      title != id, UUID(uuidString: title) == nil, !title.hasPrefix("orca_session_id:")
    {
      return title
    }
    if home { return "Home Chat" }
    if let asked = lastAsked, !asked.isEmpty { return String(asked.prefix(44)) }
    return "Chat"
  }

  public static func parse(_ value: JSONValue) -> OrcaBotChatRow? {
    parse(value, rooms: [])
  }

  static func parse(_ value: JSONValue, rooms: [JSONValue]) -> OrcaBotChatRow? {
    guard let id = (value["chatId"] ?? value["id"])?.stringValue?.nonEmpty else { return nil }
    let live = value["live"]?.stringValue
    return OrcaBotChatRow(
      id: id, title: value.nonemptyString("conversationName") ?? value["title"]?.stringValue,
      lastActivityAt: value["lastActiveAt"]?.doubleValue ?? value["lastActivityAt"]?.doubleValue ?? 0,
      lastAsked: value["lastAsked"]?.stringValue, lastSaid: value["lastSaid"]?.stringValue,
      home: value["origin"] == "home" || value["home"] == true,
      closed: !OrcaSidebarIndex.isOpen(value),
      agent: value.agentIdentifier(),
      unread: value["unread"] == true, unseen: value["unseen"] == true,
      liveSessionID: value["liveSessionId"]?.stringValue?.nonEmpty,
      activity: live.map { OrcaSidebarIndex.activity($0) },
      completedAt: value["turnDone"]?["at"]?.doubleValue,
      workerAttention: ([value] + rooms).contains { row in
        row["running"]?.arrayValue?.contains { $0["state"] == "needs-you" } == true
      }, workers: BotChatWorkers(chatId: id, raw: value, rooms: rooms))
  }
}

// MARK: - Live Session Status Models

public enum OrcaSessionActivityState: String, Equatable, Sendable {
  case working
  case attention
  case idle
}

public enum OrcaTurnOutcome: String, Equatable, Sendable {
  case success, failure, cancellation, superseded, interruption, unconfirmed

  public init(wireValue: String) { self = Self(rawValue: wireValue) ?? .unconfirmed }
}

public struct OrcaSessionRuntime: Equatable, Sendable {
  public let steering: OrcaSteering?
  public let phase: String?
  public let compacting: Bool
  public let fence: Int?
  public let permission: String?
  public let launchPermission: String?
  public let runningPermission: String?
  public let reportedPermission: String?

  init(_ value: JSONValue) {
    steering = value["steering"]?.stringValue.flatMap(OrcaSteering.init)
    phase = value.nonemptyString("hostExecutionPhase")
    compacting = value["compacting"] == true
    fence = value["runtimePermission"]?["fence"]?.intValue
    permission = value.nonemptyString("permissionMode")
    launchPermission = value.nonemptyString("launchPermissionMode")
    runningPermission = value.nonemptyString("runningPermissionMode")
    reportedPermission = fence == nil ? nil : value["runtimePermission"]?.nonemptyString("mode")
  }
}

public struct OrcaSessionStatus: Identifiable, Equatable, Sendable {
  public var id: String { sessionId }
  public let sessionId: String
  public let workspaceId: String
  public let agent: String
  /// The Agent only when the host named it. `agent` can be a fallback for display.
  public var publishedAgent: String?
  /// Another Agent the next message goes to, whichever client chose it.
  public var stagedPick: OrcaStagedPick?
  public let status: OrcaSessionActivityState
  public let latestPrompt: String
  public let toolName: String?
  public let toolInput: String?
  public let lastAssistantMessage: String?
  public var conversationName: String?
  public let awaitsApprovalTool: String?
  public let awaitsApprovalInput: String?
  public let awaitsQuestionText: String?
  public let stopping: Bool
  public let turnOutcome: OrcaTurnOutcome?
  public let updatedAt: Double
  public let statusStartedAt: Double?
  public let backgroundTasks: [BackgroundTask]
  public let children: [AgentChildWorkView]
  public let rewindBlockedReason: String?
  public var runtime: OrcaSessionRuntime?
  public var keepRunningOnClose = false
  public private(set) var usageLimitContinue: OrcaUsageLimit?

  public init(
    sessionId: String,
    workspaceId: String,
    agent: String,
    status: OrcaSessionActivityState,
    latestPrompt: String = "",
    toolName: String? = nil,
    toolInput: String? = nil,
    lastAssistantMessage: String? = nil,
    conversationName: String? = nil,
    awaitsApprovalTool: String? = nil,
    awaitsApprovalInput: String? = nil,
    awaitsQuestionText: String? = nil,
    stopping: Bool = false,
    turnOutcome: OrcaTurnOutcome? = nil,
    updatedAt: Double = Date().timeIntervalSince1970 * 1000,
    statusStartedAt: Double? = nil, backgroundTasks: [BackgroundTask] = [],
    children: [AgentChildWorkView] = [], rewindBlockedReason: String? = nil,
    publishedAgent: String? = nil, stagedPick: OrcaStagedPick? = nil
  ) {
    self.sessionId = sessionId
    self.workspaceId = workspaceId
    self.agent = agent
    self.publishedAgent = publishedAgent
    self.stagedPick = stagedPick
    self.status = status
    self.latestPrompt = latestPrompt
    self.toolName = toolName
    self.toolInput = toolInput
    self.lastAssistantMessage = lastAssistantMessage
    self.conversationName = conversationName
    self.awaitsApprovalTool = awaitsApprovalTool
    self.awaitsApprovalInput = awaitsApprovalInput
    self.awaitsQuestionText = awaitsQuestionText
    self.stopping = stopping
    self.turnOutcome = turnOutcome
    self.updatedAt = updatedAt
    self.statusStartedAt = statusStartedAt
    self.backgroundTasks = backgroundTasks
    self.children = children
    self.rewindBlockedReason = rewindBlockedReason
  }

  public var activitySubtitle: String {
    if stopping { return "Stopping…" }
    if status == .attention {
      if let tool = awaitsApprovalTool {
        return "Approve \(tool)"
      }
      if let question = awaitsQuestionText, !question.isEmpty {
        return question
      }
      return "Needs your input"
    }
    if status == .working {
      if let tool = toolName {
        if let input = toolInput, !input.isEmpty {
          return "\(tool) · \(input)"
        }
        return "Running \(tool)…"
      }
      if let last = lastAssistantMessage, !last.isEmpty {
        return last
      }
      return "Thinking…"
    }
    if let last = lastAssistantMessage, !last.isEmpty {
      return last
    }
    return "Ready"
  }

  public static func parse(_ value: JSONValue) -> OrcaSessionStatus? {
    guard let sessionId = value["sessionId"]?.stringValue else { return nil }
    let blocking =
      value["awaitsApproval"]?.objectValue != nil || value["awaitsBlockingQuestion"]?.objectValue != nil
    let rawStatus =
      value["status"]?.stringValue ?? (blocking && value["turnOutcome"] == nil ? "attention" : "idle")
    let status =
      value["sleptAt"]?.doubleValue != nil || !OrcaSidebarIndex.isOpen(value)
      ? OrcaSessionActivityState.idle
      : OrcaSidebarIndex.activity(rawStatus)
    let approval = value["awaitsApproval"]
    let blockingQ = value["awaitsBlockingQuestion"]
    let asyncQ = value["awaitsQuestion"]

    let parsedAgent = value.agentIdentifier()

    var parsed = OrcaSessionStatus(
      sessionId: sessionId,
      workspaceId: value["workspaceId"]?.stringValue ?? "",
      agent: parsedAgent ?? "claude",
      status: status,
      latestPrompt: value["latestPrompt"]?.stringValue ?? "",
      toolName: value["toolName"]?.stringValue,
      toolInput: value["toolInput"]?.stringValue,
      lastAssistantMessage: value["lastAssistantMessage"]?.stringValue,
      conversationName: value["conversationName"]?.stringValue,
      awaitsApprovalTool: approval?["tool"]?.stringValue,
      awaitsApprovalInput: approval?["input"]?.stringValue,
      awaitsQuestionText: blockingQ?["text"]?.stringValue ?? asyncQ?["text"]?.stringValue,
      stopping: value["stopping"]?.boolValue ?? false,
      turnOutcome: value["turnOutcome"]?.stringValue.map(OrcaTurnOutcome.init(wireValue:)),
      updatedAt: value["updatedAt"]?.doubleValue ?? 0,
      statusStartedAt: value["statusStartedAt"]?.doubleValue,
      backgroundTasks: value.entries("backgroundTasks", BackgroundTask.init),
      children: value.entries("children", AgentChildWorkView.init),
      rewindBlockedReason: value.nonemptyString("rewindBlockedReason"),
      publishedAgent: parsedAgent,
      stagedPick: OrcaStagedPick(value["stagedTargetSelection"])
    )
    parsed.usageLimitContinue = value["usageLimitContinue"].flatMap { OrcaUsageLimit($0) }
    parsed.runtime = OrcaSessionRuntime(value)
    parsed.keepRunningOnClose = value["keepRunningOnClose"] == true
    return parsed
  }
}

// MARK: - Chat Transcript Models

public struct OrcaPromptOption: Identifiable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let description: String?
  public let intent: String?
  public let preview: String?

  public init(
    id: String, label: String, description: String? = nil, intent: String? = nil, preview: String? = nil
  ) {
    self.id = id
    self.label = label
    self.description = description
    self.intent = intent
    self.preview = preview
  }

  public static func parse(_ value: JSONValue) -> OrcaPromptOption? {
    guard let id = value["id"]?.stringValue,
      let label = value["label"]?.stringValue
    else { return nil }
    return OrcaPromptOption(
      id: id,
      label: label,
      description: value["description"]?.stringValue,
      intent: value["intent"]?.stringValue, preview: value["preview"]?.stringValue
    )
  }
}

public enum OrcaChatItemKind: Equatable, Sendable {
  case userMessage(text: String)
  case assistantMessage(text: String, isStreaming: Bool)
  case reasoning(text: String, isStreaming: Bool)
  case toolCall(name: String, state: String, inputSummary: String?, outputPreview: String?)
  case approval(
    title: String,
    detail: String?,
    options: [OrcaPromptOption],
    resolutionState: String,
    selectedOptionId: String?
  )
  case question(
    question: String,
    options: [OrcaPromptOption],
    resolutionState: String,
    selectedOptionId: String?
  )
  case diff(path: String)
  case systemNote(text: String)
}

public struct OrcaChatItem: Identifiable, Equatable, Sendable {
  public var id: String { itemId }
  public let itemId: String
  public let sequence: Int
  public let sequenceIndex: Int
  public let revision: Int
  public let observedAt: Double
  public let kind: OrcaChatItemKind
  public let scope: OrcaChatScope
  public let blocks: [OrcaChatBlock]
  public let origin: String
  public let detail: OrcaChatDetail
  public var card: OrcaChatCard? { blocks.first?.card }

  public var annotation: OrcaChatAnnotation { blocks.first?.annotation ?? .plain }

  /// Stable render keys for mixed messages. Never use a derived key for a
  /// request, submission or journal cursor.
  public func part(_ block: OrcaChatBlock, at offset: Int = 0) -> Self {
    Self(
      itemId: offset == 0 ? itemId : "\u{1F}part:\(offset):\(itemId)", sequence: sequence,
      sequenceIndex: sequenceIndex, revision: revision, observedAt: observedAt,
      kind: block.kind, scope: scope, blocks: [block], origin: origin, detail: detail)
  }

  public var fragments: [Self] {
    if blocks.isEmpty || (blocks.count == 1 && kind == blocks[0].kind) { return [self] }
    return blocks.enumerated().map { part($0.element, at: $0.offset) }
  }

  public init(
    itemId: String,
    sequence: Int,
    sequenceIndex: Int = 0,
    revision: Int = 1,
    observedAt: Double = Date().timeIntervalSince1970 * 1000,
    kind: OrcaChatItemKind,
    scope: OrcaChatScope = OrcaChatScope(), blocks: [OrcaChatBlock] = [], origin: String? = nil,
    detail: OrcaChatDetail = .init()
  ) {
    self.itemId = itemId
    self.sequence = sequence
    self.sequenceIndex = sequenceIndex
    self.revision = revision
    self.observedAt = observedAt
    self.kind = kind
    self.scope = scope
    self.blocks = blocks
    self.origin = origin ?? itemId
    self.detail = detail
  }

  public static func parse(_ value: JSONValue) -> OrcaChatItem? {
    guard let itemId = value["itemId"]?.stringValue,
      let body = value["body"],
      let bodyKind = body["kind"]?.stringValue
    else { return nil }

    let seq = value["sequence"]?.intValue ?? 0
    let seqIdx = value["sequenceIndex"]?.intValue ?? 0
    let rev = value["revision"]?.intValue ?? 1
    let observedAt = value["observedAt"]?.doubleValue ?? 0

    var blocks = OrcaChatBlock.parse(body, id: itemId, shortened: value["shortened"]?.boolValue == true)
    let parsedKind: OrcaChatItemKind?
    switch bodyKind {
    case "message":
      // Keep a plain-text fallback for old callers without pretending that a
      // user-role tool result was a prompt. The transcript uses ordered blocks.
      if body["role"]?.stringValue == "user",
        blocks.contains(where: {
          if case .image = $0.annotation { return true }
          return false
        })
      {
        let fallback = blocks.compactMap { part -> String? in
          if case .userMessage(let text) = part.kind { return text }
          if case .image = part.annotation { return "[Image]" }
          return nil
        }.joined(separator: "\n")
        parsedKind = .userMessage(text: fallback)
      } else {
        parsedKind = blocks.first?.kind ?? .systemNote(text: "")
      }
    case "approval":
      let title =
        body["displayName"]?.stringValue
        ?? body["title"]?.stringValue
        ?? body["toolName"]?.stringValue
        ?? "Approval required"
      let detail = approvalDetails(body, title: title)
      let options = (body["options"]?.arrayValue ?? []).compactMap(OrcaPromptOption.parse)
      let resolution = body["resolution"]
      let resState = resolution?["state"]?.stringValue ?? "pending"
      let selected = resolution?["selectedOptionId"]?.stringValue
      parsedKind = .approval(
        title: title,
        detail: detail,
        options: options,
        resolutionState: resState,
        selectedOptionId: selected
      )

    case "question":
      let subquestions = body["questions"]?.arrayValue?.compactMap { $0["question"]?.stringValue } ?? []
      let qText =
        subquestions.count > 1
        ? subquestions.joined(separator: "\n")
        : (body["question"]?.stringValue ?? subquestions.first ?? "Question from bot")
      let options = (body["options"]?.arrayValue ?? []).compactMap(OrcaPromptOption.parse)
      let resolution = body["resolution"]
      let resState = resolution?["state"]?.stringValue ?? "pending"
      let selected = resolution?["selectedOptionId"]?.stringValue
      parsedKind = .question(
        question: qText,
        options: options,
        resolutionState: resState,
        selectedOptionId: selected
      )

    case "diff":
      let path = body["path"]?.stringValue ?? "Changed file"
      parsedKind = .diff(path: path)

    default:
      parsedKind = blocks.first?.kind
    }

    guard let parsedKind else { return nil }
    let detail = OrcaChatDetail(body, shortened: value["shortened"] == true)
    if bodyKind == "approval" || bodyKind == "question" {
      let options = (body["options"]?.arrayValue ?? []).compactMap(OrcaPromptOption.parse)
      let invalidApproval =
        bodyKind == "approval"
        && (options.isEmpty || options.count != body["options"]?.arrayValue?.count
          || Set(options.map(\.id)).count != options.count)
      if value["shortened"]?.boolValue == true || invalidApproval
        || (bodyKind == "question" && detail.questions.isEmpty)
        || (bodyKind == "approval" && detail.subject == .unknown)
      {
        blocks = [OrcaChatBlock(parsedKind, .needsOrca)]
      }
    }
    return OrcaChatItem(
      itemId: itemId,
      sequence: seq,
      sequenceIndex: seqIdx,
      revision: rev,
      observedAt: observedAt,
      kind: parsedKind, scope: OrcaChatScope(value), blocks: blocks, detail: detail
    )
  }
}

public struct OrcaHistoryPage: Equatable, Sendable {
  public let sessionId: String
  public let fence: Int
  public let items: [OrcaChatItem]
  public let removedItemIds: [String]
  public let hasOlder: Bool
  public let backgroundTasks: BackgroundTaskState?
  public let subagentRoster: [SubagentRosterEntry]

  public init(
    sessionId: String,
    fence: Int,
    items: [OrcaChatItem],
    removedItemIds: [String],
    hasOlder: Bool, backgroundTasks: BackgroundTaskState? = nil, subagentRoster: [SubagentRosterEntry] = []
  ) {
    self.sessionId = sessionId
    self.fence = fence
    self.items = items
    self.removedItemIds = removedItemIds
    self.hasOlder = hasOlder
    self.backgroundTasks = backgroundTasks
    self.subagentRoster = subagentRoster
  }

  public static func parse(_ pageValue: JSONValue, fallbackFence: Int = 1) -> OrcaHistoryPage {
    let sessionId = pageValue["sessionId"]?.stringValue ?? ""
    let fence = pageValue["fence"]?.intValue ?? fallbackFence
    let rawItems = pageValue["items"]?.arrayValue ?? []
    let items = rawItems.compactMap(OrcaChatItem.parse)
    let removed = pageValue["removedItemIds"]?.stringArrayValue ?? []
    let hasOlder = pageValue["hasOlder"]?.boolValue ?? false
    return OrcaHistoryPage(
      sessionId: sessionId,
      fence: fence,
      items: items,
      removedItemIds: removed,
      hasOlder: hasOlder,
      backgroundTasks: pageValue["backgroundTasks"].flatMap(BackgroundTaskState.init),
      subagentRoster: pageValue.entries("subagentRoster", SubagentRosterEntry.init)
    )
  }
}
