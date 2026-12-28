import Foundation

/// Queue cards, not the original submission ID, are the unit of mutation.
/// There is intentionally no path to rebuild an edit with send + delete.
public enum OrcaChatAction: Equatable, Sendable {
  case resume
  /// A host-listed, argument-free conversation operation. Only compact has queue and instruction fields.
  case conversation(String)
  public static let clear = Self.conversation("clear")
  case move(id: String, anchor: String, after: Bool)
  case sendNow(String, fingerprint: String? = nil)
  case remove(String)
  case edit(id: String, fingerprint: String, text: String)
  case compact(instructions: String?, queue: Bool)

  public enum Result: Equatable, Sendable {
    case updated, removed, compacted
    case resumed(Bool)
    case queued(OrcaQueueCard)
    case submission(JSONValue)
  }

  public enum Failure: LocalizedError, Equatable {
    case changed, gone, alreadySent, denied, rejected, unconfirmed
    case compact(String)
    public var errorDescription: String? {
      switch self {
      case .changed: "The queued message changed. Review it again."
      case .gone: "This message is no longer in the queue."
      case .alreadySent: "Already handed to the agent."
      case .denied: "This host denied the change."
      case .rejected: "Orca declined the change."
      case .unconfirmed: "No confirmation. Refresh before retrying."
      case .compact(let message): message
      }
    }
  }

  public var method: String {
    switch self {
    case .conversation: "agentSession.conversationCommand"
    case .move: "agentSession.queuedMessageMove"
    case .resume: "agentSession.queuedMessagesResume"
    case .sendNow: "agentSession.queuedMessageSend"
    case .remove: "agentSession.queuedMessageDelete"
    case .edit: "agentSession.queuedMessageUpdate"
    case .compact: "agentSession.conversationCommand"
    }
  }

  public var fields: [String: JSONValue] {
    switch self {
    case .conversation(let name): return ["command": .string(name)]
    case .move(let id, let anchor, let after):
      return ["messageId": .string(id), after ? "afterMessageId" : "beforeMessageId": .string(anchor)]
    case .resume: return [:]
    case .sendNow(let id, let fingerprint):
      var fields: [String: JSONValue] = ["messageId": .string(id)]
      if let fingerprint { fields["expectedBodyFingerprint"] = .string(fingerprint) }
      return fields
    case .remove(let id): return ["messageId": .string(id)]
    case .edit(let id, let fingerprint, let text):
      return [
        "messageId": .string(id), "expectedBodyFingerprint": .string(fingerprint), "text": .string(text)
      ]
    case .compact(let instructions, let queue):
      var values: [String: JSONValue] = ["command": "compact"]
      if let instructions, !instructions.isEmpty { values["instructions"] = .string(instructions) }
      if queue { values["delivery"] = "queue-if-active" }
      return values
    }
  }

  public func read(_ reply: JSONValue, operation: String) throws -> Result {
    if reply["ok"]?.boolValue == false {
      if case .sendNow = self, let refusal = OrcaSwitchRefusal(reply) { throw refusal }
      let refusal = reply["refusal"] ?? reply["error"]
      if case .sendNow(_, .some) = self, refusal?["code"] == "agent_session_operation_invalid",
        refusal?["message"] == "The queue changed. Check the latest messages and try again."
      {
        throw Failure.changed
      }
      switch refusal?["code"]?.stringValue {
      case "unauthorized", "agent_session_identity_required": throw Failure.denied
      case "agent_session_operation_unknown", "operation_unknown": throw Failure.unconfirmed
      default: throw Failure.rejected
      }
    }
    guard reply["ok"]?.boolValue == true, let value = reply["value"] else { throw Failure.unconfirmed }
    switch self {
    case .conversation(let name):
      guard value["command"]?.stringValue == name, value["state"] == "completed", value["failure"] == nil,
        value["queued"] == nil, value["error"] == nil
      else { throw Failure.unconfirmed }
      return .updated
    case .move(let id, _, _):
      guard value["messageId"]?.stringValue == id else { throw Failure.unconfirmed }
      switch value["status"]?.stringValue {
      case "moved", "unchanged": return .updated
      case "gone": throw Failure.gone
      case "stale": throw Failure.changed
      default: throw Failure.unconfirmed
      }
    case .compact(let instructions, let queue):
      guard value["command"] == "compact" else { throw Failure.unconfirmed }
      if let reason = value["error"]?.stringValue, !reason.isEmpty {
        throw Failure.compact(String(reason.prefix(512)))
      }
      guard value["state"] == "completed", value["failure"] == nil else { throw Failure.unconfirmed }
      if let raw = value["queued"] {
        let command = instructions.map { "/compact " + $0 } ?? "/compact"
        guard queue, let card = OrcaQueueCard(raw, fallback: command), card.id == operation else {
          throw Failure.unconfirmed
        }
        return .queued(card)
      }
      return .compacted
    case .resume:
      guard let resumed = value["resumed"]?.boolValue else { throw Failure.unconfirmed }
      return .resumed(resumed)
    case .sendNow(let id, _):
      if let raw = value["queued"], value["submission"] == nil,
        let card = OrcaQueueCard(raw), card.id == id,
        value["clientMessageId"]?.stringValue == operation
      {
        return .queued(card)
      }
      guard let record = value["submission"], value["queued"] == nil,
        record["queuedMessageId"]?.stringValue == id, record["dispatchState"]?.stringValue != nil,
        let sent = record["clientMessageId"]?.stringValue, !sent.isEmpty,
        value["clientMessageId"]?.stringValue == sent || value["clientMessageId"]?.stringValue == operation
      else { throw Failure.unconfirmed }
      return .submission(record)
    case .remove(let id):
      guard value["messageId"]?.stringValue == id else { throw Failure.unconfirmed }
      if value["deleted"]?.boolValue == true { return .removed }
      throw Self.gone(value)
    case .edit(let id, _, _):
      guard value["messageId"]?.stringValue == id else { throw Failure.unconfirmed }
      switch value["status"]?.stringValue {
      case "updated", "unchanged":
        guard value["fingerprint"]?.stringValue?.count == 64 else { throw Failure.unconfirmed }
        return .updated
      case "gone": throw Self.gone(value)
      case "changed", "not-editable": throw Failure.changed
      default: throw Failure.unconfirmed
      }
    }
  }

  private static func gone(_ value: JSONValue) -> Failure {
    switch value["disposition"]?.stringValue {
    case "dispatched": .alreadySent
    case "withdrawn", "missing": .gone
    default: .unconfirmed
    }
  }
}

public struct OrcaEditLease: Sendable {
  public enum Action: String, Sendable { case acquire, renew, release }
  public let id = CanonicalFingerprint.makeOperationId()
  public let session: String
  public let messageID: String
  public let fingerprint: String

  public init?(card: OrcaQueueCard, session: String) {
    guard card.editText != nil, let digest = card.fingerprint(session: session) else { return nil }
    self.session = session
    messageID = card.id
    fingerprint = digest
  }

  public func change(_ action: Action, on client: any OrcaUnaryRpcTransport) async throws -> Duration {
    var params: [String: JSONValue] = [
      "sessionId": .string(session), "messageId": .string(messageID),
      "editId": .string(id), "action": .string(action.rawValue)
    ]
    if action == .acquire { params["expectedBodyFingerprint"] = .string(fingerprint) }
    let reply = try await client.call(
      method: "agentSession.queuedMessageEditHold", params: params, timeoutSeconds: 5)
    if action == .release { return .zero }
    guard reply["status"] == "held", reply["fingerprint"]?.stringValue == fingerprint,
      let remaining = reply["remainingMs"]?.intValue, remaining >= 500
    else { throw OrcaChatAction.Failure.changed }
    return .milliseconds(min(15_000, remaining / 2))
  }
}
