import Foundation

public struct OrcaQuestion: Identifiable, Equatable, Sendable {
  public static let maximumCount = 64
  public static let legacyCount = 4
  public let id: String
  public let title: String
  public let header: String?
  public let options: [OrcaPromptOption]
  public let multiple: Bool
  public let skippable: Bool
  public let acceptsText: Bool
  public let allowEmpty: Bool
  public let multiline: Bool
  public let initialText: String
  public let placeholder: String?

  public init?(_ raw: JSONValue, grouped: Bool) {
    guard let id = (grouped ? raw["id"]?.stringValue : raw["freeTextQuestionId"]?.stringValue ?? "q1"),
      !id.isEmpty, id.utf16.count <= 1024, let title = raw["question"]?.stringValue
    else { return nil }
    self.id = id
    self.title = title
    header = raw["header"]?.stringValue
    let choices = raw["options"]?.arrayValue ?? []
    options = choices.compactMap(OrcaPromptOption.parse)
    guard choices.count == options.count, Set(options.map(\.id)).count == choices.count,
      options.allSatisfy({ !$0.id.isEmpty && $0.id.utf16.count <= 1024 })
    else { return nil }
    multiple = raw["multiSelect"]?.boolValue == true
    skippable = raw["skippable"]?.boolValue == true
    acceptsText = raw["freeTextQuestionId"]?.stringValue?.isEmpty == false
    let input = raw["freeTextInput"]
    allowEmpty = input?["allowEmpty"]?.boolValue == true
    multiline = input?["multiline"]?.boolValue == true
    initialText = input?["initialValue"]?.stringValue ?? ""
    placeholder = input?["placeholder"]?.stringValue
    if options.isEmpty && !acceptsText && !skippable { return nil }
  }

  public static func parse(_ body: JSONValue) -> [Self] {
    guard body["kind"] == "question" else { return [] }
    let grouped = body["questions"] != nil
    let raw = body["questions"]?.arrayValue ?? [body]
    guard (1...maximumCount).contains(raw.count) else { return [] }
    let questions = raw.compactMap { Self($0, grouped: grouped) }
    guard questions.count == raw.count, Set(questions.map(\.id)).count == raw.count
    else { return [] }
    return questions
  }
}

public struct OrcaQuestionAnswer: Equatable, Sendable {
  public let questionID: String
  public var optionIDs: [String]
  public var other: String?
  public init(questionID: String, optionIDs: [String] = [], other: String? = nil) {
    self.questionID = questionID
    self.optionIDs = optionIDs
    self.other = other
  }
  public var wire: JSONValue {
    var fields: [String: JSONValue] = [
      "questionId": .string(questionID), "optionIds": .array(optionIDs.map(JSONValue.string))
    ]
    if let other { fields["other"] = .string(other) }
    return .object(fields)
  }
  public func valid(for question: OrcaQuestion) -> Bool {
    guard question.id == questionID, Set(optionIDs).count == optionIDs.count, optionIDs.count <= 64,
      Set(optionIDs).isSubset(of: Set(question.options.map(\.id)))
    else { return false }
    if let other {
      guard question.acceptsText, other.utf8.count <= 65_536,
        question.allowEmpty || !other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return false }
    }
    let count = optionIDs.count + (other == nil ? 0 : 1)
    return count == 0 ? question.skippable : (question.multiple || count == 1)
  }
  public static func valid(_ answers: [Self], for questions: [OrcaQuestion]) -> Bool {
    answers.count <= OrcaQuestion.maximumCount && answers.count == questions.count
      && answers.contains { !$0.optionIDs.isEmpty || $0.other != nil }
      && zip(answers, questions).allSatisfy { $0.valid(for: $1) }
  }
  static func receipts(_ body: JSONValue) -> [Self] {
    let resolution = body["resolution"]
    var rows = resolution?["answers"]?.arrayValue
    if rows == nil, let packed = resolution?["selectedOptionId"]?.stringValue,
      packed.hasPrefix("question-group:"),
      let json = String(packed.dropFirst("question-group:".count)).removingPercentEncoding
    {
      rows = try? JSONValue.decode(from: json).arrayValue
    }
    return (rows ?? []).compactMap { row in
      guard let id = row["questionId"]?.stringValue, let ids = row["optionIds"]?.stringArrayValue else {
        return nil
      }
      return Self(questionID: id, optionIDs: ids, other: row["other"]?.stringValue)
    }
  }
}

/// Display fields cross the protocol boundary without exposing unrelated host metadata.
public enum OrcaApprovalSubject: Equatable, Sendable {
  case tool
  case plan(text: String, file: String?)
  case url(URL?, completed: Bool)
  case unknown

  init(_ subject: JSONValue?) {
    guard let subject else {
      self = .tool
      return
    }
    switch subject["kind"]?.stringValue {
    case "plan":
      guard let text = subject["text"]?.stringValue else {
        self = .unknown
        return
      }
      self = .plan(text: text, file: subject["filePath"]?.stringValue)
    case "url":
      let url = subject["url"]?.stringValue.flatMap { URL(string: $0) }
      let valid = ["http", "https"].contains(url?.scheme?.lowercased()) && url?.host?.isEmpty == false
      self = .url(valid ? url : nil, completed: subject["completedAt"]?.doubleValue != nil)
    default: self = .unknown
    }
  }

  public func allows(_ option: String) -> Bool {
    switch self {
    case .unknown: false
    case .url(let url, _): option == "decline" || (option == "open" && url != nil)
    default: true
    }
  }
}

public struct OrcaChatDetail: Equatable, Sendable {
  public let usageLimit: OrcaUsageLimit?
  public let questions: [OrcaQuestion]
  public let answers: [OrcaQuestionAnswer]
  public let completedAt: Double?
  public let sender: String?
  public let origin: String?
  public let role: String?
  public let from: JSONValue?
  public let agentSource: AgentMessageSource?
  public let shortened: Bool
  public let typedBy: JSONValue?
  public let sentAs: String?
  public let lifecycle: JSONValue?
  public let textBlocks: [JSONValue]
  public let noise: Bool
  public let interrupt: Bool
  public let contextClear: Bool
  public let automatic: Bool
  public let personalPrompt: Bool
  public let forkBoundary: Bool
  /// This row marks where the chat moved to another Agent or model.
  public let chatSwitch: OrcaChatSwitch?
  public var workedSeconds: Double? {
    if let seconds = lifecycle?["workedSeconds"]?.doubleValue { return seconds }
    if let duration = lifecycle?["durationMs"]?.doubleValue { return max(0, floor(duration / 1000)) }
    guard let start = lifecycle?["startedAt"]?.doubleValue,
      let end = lifecycle?["completedAt"]?.doubleValue ?? lifecycle?["endedAt"]?.doubleValue
    else { return nil }
    return max(0, floor((end - start) / 1000))
  }
  /// What this turn row says about the context. Orca revises it while the turn runs and after it ends.
  public var context: OrcaContextFacts? { OrcaContextFacts(lifecycle?["contextUsage"]) }
  public let userOrigin: String?
  public let grouped: Bool
  public let subject: OrcaApprovalSubject
  public let approvalSubject: String?
  public let restricted: Bool
  public init(_ raw: JSONValue = .null, shortened: Bool = false) {
    questions = OrcaQuestion.parse(raw)
    usageLimit =
      raw["kind"] == "status" && raw["failure"]?["kind"] == "usageLimitReached"
      ? OrcaUsageLimit(failure: raw) : nil
    self.shortened = shortened
    answers = OrcaQuestionAnswer.receipts(raw)
    grouped = raw["questions"]?.arrayValue != nil
    completedAt = raw["completedAt"]?.doubleValue
    origin = raw["origin"]?.stringValue ?? raw["orcaNotice"]?.stringValue
    role = raw["role"]?.stringValue
    from = raw["from"]
    agentSource = from.flatMap(AgentMessageSource.init)
    typedBy = raw["typedBy"]
    sentAs = raw["sentAs"]?.stringValue
    lifecycle = raw["kind"] == "turn" ? raw : raw["turnLifecycle"]
    let blocks = raw["blocks"]?.arrayValue ?? []
    textBlocks = blocks.filter { $0["type"] == "text" }
    (noise, interrupt) = OrcaChatText.noise(raw, blocks: blocks)
    contextClear = raw["kind"] == "status" && raw["contextClear"]?.objectValue != nil
    chatSwitch = raw["kind"] == "status" ? OrcaChatSwitch(raw) : nil
    automatic =
      from?.objectValue != nil || raw["automationRun"]?.objectValue != nil
      || origin == "card-answer" || origin == "bot-created"
    personalPrompt =
      role == "user" && raw["kind"] == "message"
      && from == nil && !automatic && origin == nil && sentAs == nil && raw["asker"] == nil
      && raw["command"] == nil && !shortened && !blocks.isEmpty
      && blocks.allSatisfy { $0["type"] == "text" || $0["type"] == "image-ref" }
    forkBoundary =
      raw["kind"] == "status"
      && (raw["forkedFrom"] != nil || raw["presentation"] == "forked-from")
    sender =
      raw["from"]?["senders"]?.arrayValue?.compactMap { $0["name"]?.stringValue ?? $0["agent"]?.stringValue }
      .joined(separator: ", ") ?? raw["from"]?["name"]?.stringValue
    userOrigin = raw["origin"]?.stringValue ?? raw["sentAs"]?.stringValue
    subject = OrcaApprovalSubject(raw["subject"])
    approvalSubject = raw["subject"]?["kind"]?.stringValue
    restricted = raw["personOnly"]?.boolValue == true
  }
}

/// A workflow can settle successfully while a subset of its agents ran out of quota.
public struct OrcaWorkflowLimit: Equatable, Sendable {
  public let agents: Int
  public let turnItemID: String?
  public var message: String {
    agents == 1 ? "1 agent stopped at the usage limit." : "\(agents) agents stopped at the usage limit."
  }

  init?(_ value: JSONValue) {
    guard value["kind"] == "workflow", let count = value["usageLimitedAgents"]?.intValue, count > 0
    else { return nil }
    agents = count
    turnItemID = value.nonemptyString("usageLimitTurnItemId")
  }
}

public struct OrcaChatCard: Equatable, Sendable {
  public let name: String
  public let title: String?
  public let detail: String?
  public let state: String?
  public let body: JSONValue
  public let workflowLimit: OrcaWorkflowLimit?

  public init(_ name: String, _ payload: JSONValue) {
    workflowLimit = name == "background-task" ? OrcaWorkflowLimit(payload) : nil
    self.name = name
    body = payload
    title =
      ["title", "label", "name", "summary", "header", "objective", "subject", "task"].compactMap {
        payload[$0]?.stringValue?.nonEmpty
      }.first ?? payload["tool"]?["name"]?.stringValue ?? payload["automation"]?["name"]?.stringValue
    detail =
      ["text", "description", "message", "detail", "lastMessage", "error", "reason"].compactMap {
        payload[$0]?.stringValue?.nonEmpty
      }.first
    state = payload["state"]?.stringValue ?? payload["status"]?.stringValue ?? payload["change"]?.stringValue
  }

  static func embedded(_ raw: JSONValue) -> [Self] {
    var cards: [Self] = []
    for field in [
      "botMemoryUpdated", "connectorOffer", "botImportPlan", "botImportDone", "botRequest",
      "googleSetup", "composioSetup", "botCreateOffer", "toolAdded", "threadGoal", "automationResult",
      "botContext", "tidyUp", "forkedFrom", "automationRun", "tookOver", "botItemNote", "automationSaved",
      "waitEnded", "automationRunNotStarted", "sentSessionRequest"
    ] {
      if let value = raw[field], value.objectValue != nil { cards.append(Self(field, value)) }
    }
    if raw["presentation"] == "sent-session-request", raw["sentSessionRequest"]?.objectValue == nil {
      cards.append(Self("sentSessionRequest", raw))
    }
    if let card = raw["botCard"] ?? raw["card"], let kind = card["kind"]?.stringValue {
      cards.append(Self(kind, card["value"] ?? card))
    }
    // On a background task this field links its own workflow card to a turn.
    if (raw["usageLimitTurnItemId"] != nil && raw["type"] != "background-task")
      || raw["presentation"] == "usage-limit"
      || raw["failure"]?["kind"] == "usage-limit" || raw["failure"]?["kind"] == "usageLimitReached"
    {
      cards.append(Self("usageLimit", raw))
    }
    return cards
  }
}
