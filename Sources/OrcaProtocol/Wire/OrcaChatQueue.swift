import Foundation

public enum OrcaChatDelivery: String, Sendable {
  case message, steer, queue

  /// Orca's default delivery can steer. "steer" is not a legal wire value.
  public func fields(_ text: String, attachments: [OrcaChatUpload.Reference] = []) -> [String: JSONValue] {
    var blocks: [JSONValue] = []
    if attachments.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      blocks.append(["type": "text", "text": .string(text)])
    }
    blocks += attachments.map { ["type": "image-ref", "path": .string($0.path)] }
    var fields: [String: JSONValue] = [
      "body": ["kind": "message", "role": "user", "blocks": .array(blocks)]
    ]
    if self == .queue { fields["delivery"] = "queue-if-active" }
    return fields
  }
}

public enum OrcaSteering: String, Sendable {
  case queue, inject
}

public struct OrcaFollowUps: Equatable, Sendable {
  public let fork: Bool
  public let compact: Bool?
  public private(set) var steer: Bool
  public let queue: Bool
  public let images: Bool
  public let capabilities: OrcaModelCapabilities?

  public init(agent: String?, inventory: JSONValue?, capabilities: OrcaModelCapabilities?) {
    let agents = inventory?["agents"]?.arrayValue ?? []
    let matching = agents.filter { $0["agent"]?.stringValue == agent }
    compact = matching.count == 1 ? matching.first?["capabilities"]?["compact"]?.boolValue : nil
    fork =
      capabilities?.fork == true && matching.count == 1
      && (["checkpoint", "tip", "portable"].contains(matching.first?["capabilities"]?["fork"]?.stringValue)
        || matching.first?["capabilities"]?["portableFork"] == true)
    steer =
      agent?.isEmpty == false && matching.count == 1
      && matching.first?["capabilities"]?["steering"]?.stringValue == "inject"
    queue = capabilities?.queuedMessages == true
    self.capabilities = capabilities
    images =
      capabilities?.attachments == true && agent?.isEmpty == false && matching.count == 1
      && matching.first?["capabilities"]?["imagePrompts"]?.boolValue == true
  }

  public func resolving(_ steering: OrcaSteering?) -> Self {
    var result = self
    if let steering { result.steer = steering == .inject }
    return result
  }

  /// The Agents that read images, from an `agentSession.agents` answer.
  public static func imageAgents(_ inventory: JSONValue?) -> Set<String> {
    let rows = inventory?["agents"]?.arrayValue ?? []
    return Set(
      rows.filter { $0["capabilities"]?["imagePrompts"]?.boolValue == true }
        .compactMap { $0.nonemptyString("agent") })
  }
}

/// Absolute times are milliseconds. A scheduled continuation can differ from the provider reset.
public struct OrcaUsageLimit: Equatable, Sendable {
  public let turnItemID: String?
  public let date: Date?
  public let scheduled: Bool

  init?(_ status: JSONValue) {
    guard let turn = status.nonemptyString("turnItemId") else { return nil }
    turnItemID = turn
    scheduled = status["state"] == "scheduled"
    date = status.date("continueAt") ?? status.date("resetsAt")
  }

  init(failure: JSONValue) {
    turnItemID = failure.nonemptyString("usageLimitTurnItemId")
    date = failure["failure"]?["usageLimit"]?.date("resetsAt")
    scheduled = false
  }
}

public struct OrcaQueueCard: Sendable, Equatable, Identifiable {
  public enum State: String, Sendable { case waiting, returned, dispatched, withdrawn }
  public let id: String
  public let position: Int
  public let text: String
  public let state: State
  public let paused: Bool
  public let failed: Bool
  public var steerable: Bool {
    state == .waiting && !paused && !failed && !isCommand && !steering && !held
      && (isPersonal || waitingAgentMail)
  }
  private let held: Bool
  public let limitHeld: Bool
  public let steering: Bool
  public let fromAgent: Bool
  public let waitingAgentMail: Bool
  public let body: JSONValue?
  public let isPersonal: Bool
  public let editText: String?
  public let isCommand: Bool
  public let hasImages: Bool
  public let failureKind: String?
  /// The Agent it was sent to, when its sender picked one.
  public let targetAgent: String?

  public func fingerprint(session: String) -> String? {
    guard isPersonal || waitingAgentMail, var payload = body?.objectValue else { return nil }
    for key in [
      "from", "typedBy", "quoted", "origin", "asker", "connectorConversation", "leaveEligible",
      "connectorDelivery", "connectorClaim", "carriedCards", "carriedAskers", "memorySource",
      "triggeredBy", "automationRun", "itemOwner"
    ] { payload[key] = nil }
    // Orca 1.4.324 hashes only the sanitized message body. targetSelection belongs
    // to the send envelope, and is projected separately as targetAgent on the card.
    return CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.send",
      sessionId: session, fields: ["body": .object(payload)])
  }

  public init?(_ value: JSONValue, fallback: String? = nil) {
    guard let id = value["messageId"]?.stringValue, !id.isEmpty,
      let position = value["position"]?.intValue, position >= 0,
      let state = State(rawValue: value["state"]?.stringValue ?? "")
    else { return nil }
    self.id = id
    self.position = position
    self.state = state
    let body = value["body"]
    let parts = (body?["blocks"]?.arrayValue ?? []).compactMap { item -> String? in
      switch item["type"]?.stringValue {
      case "text": return item["text"]?.stringValue
      case "image-ref": return "[Image]"
      default: return nil
      }
    }
    text = parts.isEmpty ? fallback ?? "" : parts.joined(separator: "\n")
    self.body = body
    fromAgent = body?["from"] != nil
    failureKind = value["returnedRejection"]?["kind"]?.stringValue
    targetAgent = value.nonemptyString("targetAgent")
    isCommand = body?["command"] != nil
    // A receipt has no body. Do not expose controls until the card itself is published.
    let protectedKeys = [
      "from", "origin", "asker", "triggeredBy", "automationRun", "itemOwner", "connectorClaim",
      "connectorConversation",
      "connectorDelivery", "carriedCards", "carriedAskers", "sentAs"
    ]
    isPersonal =
      body?["kind"]?.stringValue == "message" && body?["role"]?.stringValue == "user"
      && protectedKeys.allSatisfy { body?[$0] == nil } && value["itemOwner"] == nil
    let blocks = body?["blocks"]?.arrayValue ?? []
    hasImages = blocks.contains { $0["type"]?.stringValue == "image-ref" }
    let textBlocks = blocks.filter { $0["type"]?.stringValue == "text" }
    paused = value["paused"]?.boolValue == true || value["pausedReason"]?.stringValue != nil
    failed =
      value["pausedReason"]?.stringValue == "send_failed" || value["returnedRejection"]?.objectValue != nil
      || value["returnedReason"]?.stringValue != nil
    // A published agent message can be managed by its queue ID, never re-sent as a personal
    // prompt. Commands, receipts, automation runs and malformed or failed deliveries stay in the strip.
    let source = body?["from"].flatMap(AgentMessageSource.init)
    waitingAgentMail =
      state == .waiting && !isCommand && !paused && !failed
      && body?["kind"] == "message" && body?["role"] == "user" && body?["from"]?["kind"] == "agent"
      && (source?.senders.isEmpty == false || source?.orchestration != nil)
      && body?["origin"] != "automation-run" && body?["automationRun"] == nil && !blocks.isEmpty
      && blocks.allSatisfy { block in
        (block["type"] == "text" && block["text"]?.stringValue != nil) || block["type"] == "image-ref"
      }
    // Edit only the text field. Omitting images and skills preserves both at the host.
    if isPersonal || waitingAgentMail, !isCommand, !blocks.isEmpty, waitingAgentMail || textBlocks.count <= 1,
      blocks.allSatisfy({ $0["type"]?.stringValue == "text" || $0["type"]?.stringValue == "image-ref" })
    {
      editText = textBlocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    } else {
      editText = nil
    }
    limitHeld = value["limitHeld"] == true
    held = limitHeld || value["queuePaused"] == true
    steering = value["steers"]?.boolValue == true && !fromAgent
  }
}

public struct OrcaQueuePublication: Equatable, Sendable {
  public let cards: [OrcaQueueCard]
  public let pause: String?
  public let next: String?
  public let hasNextField: Bool

  public init?(_ value: JSONValue) {
    guard let list = value["queuedMessages"], list == .null || list.arrayValue != nil else { return nil }
    var unique: [String: OrcaQueueCard] = [:]
    for entry in list.arrayValue ?? [] {
      guard let card = OrcaQueueCard(entry), card.state == .waiting || card.state == .returned else {
        continue
      }
      unique[card.id] = card
    }
    cards = unique.values.sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    pause = value["queuePause"]?["reason"]?.stringValue
    hasNextField = value["nextQueuedMessageId"] != nil
    next = value["nextQueuedMessageId"]?.stringValue
  }
}

public enum OrcaSendReceipt: Equatable, Sendable {
  case queued(OrcaQueueCard)
  case submission(JSONValue)

  /// The hand-off's clientMessageId can differ from the draft's. Only the
  /// explicit queuedMessageId relationship establishes that association.
  public init?(_ result: JSONValue, operation: String, text: String) {
    guard let value = result["value"], value["clientMessageId"]?.stringValue.map({ $0 == operation }) != false
    else { return nil }
    if let submission = value["submission"], value["queued"] == nil,
      let id = submission["clientMessageId"]?.stringValue, !id.isEmpty,
      id == operation || submission["queuedMessageId"]?.stringValue == operation,
      submission["dispatchState"]?.stringValue != nil
    {
      self = .submission(submission)
    } else if value["submission"] == nil, let queued = value["queued"],
      value["clientMessageId"]?.stringValue == operation, let card = OrcaQueueCard(queued, fallback: text),
      card.id == operation
    {
      self = .queued(card)
    } else {
      return nil
    }
  }
}

/// A thrown transport error may follow admission. A structured refusal to
/// this operation's single attempt usually proves it was not recorded.
public struct OrcaSendRefusal: LocalizedError, Sendable {
  public let uncertain: Bool
  /// The host turned down the ID, not the message. Only a new ID can get this message through.
  public let idIsSpent: Bool
  /// It also proves that an earlier try with the same ID left nothing behind.
  public let settlesEarlierTries: Bool
  public let errorDescription: String?

  /// - Parameter agent: The Agent the message was for.
  public init?(_ reply: JSONValue, agent: String? = nil) {
    guard reply["ok"]?.boolValue == false else { return nil }
    let refusal = reply["refusal"] ?? reply["error"]
    let code = refusal?["code"]?.stringValue
    let reason = refusal?["details"]?["reason"]?.stringValue
    // An open rewind stops a message before it is written, although the host uses its doubtful code here.
    let awaitsRewind = code == "agent_session_operation_unknown" && reason == "rewindUnconfirmed"
    let doubtful: [String?] = [
      nil, "agent_session_operation_unknown", "operation_unknown", "durable_send_submission_missing"
    ]
    let turnedAway: [String?] = [
      "method_not_found", "method_not_supported", "invalid_argument", "unauthorized"
    ]
    uncertain =
      !awaitsRewind && (doubtful.contains(code) || (reply["refusal"] == nil && !turnedAway.contains(code)))
    idIsSpent =
      ["agent_session_operation_expired", "agent_session_operation_conflict"].contains(code)
      || reason == "messageIdReused"
    settlesEarlierTries =
      !uncertain && !idIsSpent && reply["refusal"] != nil && reason != "sessionNotAttached"
    errorDescription =
      switch code {
      case "agent_session_checkpoint_stale", "agent_session_conflict":
        "The chat changed. Review the draft."
      case "structured_agent_session_unsupported":
        "Sending is unavailable in this chat."
      case "unauthorized", "agent_session_identity_required":
        "This host denied the send."
      case "agent_session_operation_unknown" where awaitsRewind:
        "The last rewind isn’t confirmed yet. Check the chat, then send again."
      case "agent_session_operation_invalid":
        OrcaRejection(kind: reason, agent: agent)?.explanation ?? "Orca didn’t accept this message."
      default: "Orca didn’t accept this message."
      }
  }
}
