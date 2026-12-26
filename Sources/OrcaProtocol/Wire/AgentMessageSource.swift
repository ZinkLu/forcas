import Foundation

public struct AgentMessageSender: Equatable, Sendable {
  public enum Relation: String, Sendable { case worker, coordinator, none }
  public struct Party: Equatable, Sendable {
    public let address: String
    public let terminalHandle: String?
    public let orcaSessionId: String?
  }

  public let party: Party?
  public let name: String?
  public let agent: String?
  public let relation: Relation?
  public let toConversation: Bool
  public let answerDeliveryId: String?
  public let bot: Bool
  public let host: String?
  public let botAvatar: String?
  public let botId: String?
  public let botHostId: String?
  public let teammate: Bool

  public init?(_ raw: JSONValue) {
    if let identity = raw["party"], let address = identity.nonemptyString("address") {
      party = Party(
        address: address, terminalHandle: identity.nonemptyString("terminalHandle"),
        orcaSessionId: identity.nonemptyString("orcaSessionId"))
    } else {
      // Older, display-only records have a name and no actionable address.
      party = nil
    }
    name = raw.nonemptyString("name")
    agent =
      raw.nonemptyString("agent") ?? raw.nonemptyString("agentType")
      ?? raw.nonemptyString("agentKind") ?? raw.nonemptyString("harness")
    guard party != nil || name != nil || agent != nil else { return nil }
    relation = raw["relation"]?.stringValue.flatMap(Relation.init)
    toConversation = raw["toConversation"] == true
    answerDeliveryId = raw.nonemptyString("answerDeliveryId")
    bot = raw["bot"] == true
    host = raw.nonemptyString("host")
    botAvatar = raw.nonemptyString("botAvatar")
    botId = raw.nonemptyString("botId")
    botHostId = raw.nonemptyString("botHostId")
    teammate = raw["teammate"] == true
  }
}

public struct AgentStart: Equatable, Sendable {
  public enum Action: Sendable { case started, reopened, followUp, handedOff }
  public let action: Action
  public let sender: AgentMessageSender
  public let task: String
  public let dispatchId: String?
  public let launchId: String?
  public let follows: String?

  public init?(_ card: OrcaChatCard) {
    guard card.name == "agent-start" || card.name == "agent-handoff" else { return nil }
    let raw = card.body
    var worker = raw["worker"] ?? raw["agent"] ?? .null
    if var values = worker.objectValue, values["agent"] == nil,
      let agent = raw.nonemptyString("agent") ?? raw.nonemptyString("agentType")
        ?? raw.nonemptyString("agentKind") ?? raw.nonemptyString("harness")
    {
      values["agent"] = .string(agent)
      worker = .object(values)
    }
    guard let sender = AgentMessageSender(worker), let task = raw["task"]?.stringValue else { return nil }
    self.sender = sender
    self.task = task
    dispatchId = card.name == "agent-start" ? raw.nonemptyString("dispatchId") : nil
    launchId = raw.nonemptyString("launchId")
    follows = raw["followUp"]?.nonemptyString("of")
    if card.name == "agent-handoff" {
      action = .handedOff
    } else if follows != nil {
      action = raw["followUp"]?["reopened"] == true ? .reopened : .followUp
    } else {
      action = .started
    }
  }
}

public struct AgentMessageSource: Equatable, Sendable {
  public enum Orchestration: Equatable, Sendable {
    case mailNotice(AgentMailNotice)
    case task(runId: String, taskId: String, dispatchId: String)
  }
  public let senders: [AgentMessageSender]
  public let orchestration: Orchestration?
  public var mail: AgentMailNotice? {
    if case .mailNotice(let value) = orchestration { return value }
    return nil
  }

  /// True when every entry on a mail notice comes from Orca's reserved item-mail sender (`orca:items`).
  public var isBotItemMail: Bool {
    guard let mail, !mail.messages.isEmpty else { return false }
    return mail.messages.allSatisfy { $0.from == "orca:items" }
  }

  public init?(_ raw: JSONValue) {
    guard raw["kind"] == "agent" || raw["kind"] == nil else { return nil }
    let list = raw.entries("senders", AgentMessageSender.init)
    if !list.isEmpty {
      senders = list
    } else if let legacy = AgentMessageSender(raw) {
      senders = [legacy]
    } else if raw["kind"] == "agent" {
      senders = []
    } else {
      return nil
    }
    // Unknown discriminants retain the sender but cannot mint a task, result or action.
    guard raw["kind"] == "agent", let message = raw["orchestration"] else {
      orchestration = nil
      return
    }
    if message["message"] == "mail-notice", let notice = AgentMailNotice(message) {
      orchestration = .mailNotice(notice)
    } else if message["message"] == "task", let run = message.nonemptyString("runId"),
      let task = message.nonemptyString("taskId"), let dispatch = message.nonemptyString("dispatchId")
    {
      orchestration = .task(runId: run, taskId: task, dispatchId: dispatch)
    } else {
      orchestration = nil
    }
  }
}

public struct AgentMailNotice: Sendable, Equatable {
  public struct Owner: Sendable, Equatable {
    public let botId: String
    public let name: String
  }
  public struct Message: Sendable, Equatable {
    public let messageId: String
    public let runId: String
    public let from: String
    public let content: AgentMailContent?
    public let explicitOwnerSourced: Bool?
    public var ownerSourced: Bool { explicitOwnerSourced == true }

    init?(_ raw: JSONValue) {
      guard let message = raw.nonemptyString("messageId"), let run = raw.nonemptyString("runId"),
        let from = raw.nonemptyString("from")
      else { return nil }
      messageId = message
      runId = run
      self.from = from
      content = raw["content"].flatMap(AgentMailContent.init)
      explicitOwnerSourced = raw["ownerSourced"]?.boolValue
    }
  }

  public let mailbox: String
  public let dispatchId: String?
  public let messages: [Message]
  public let itemOwner: Owner?

  init?(_ raw: JSONValue) {
    guard let mailbox = raw.nonemptyString("mailbox"), let members = raw["messages"]?.arrayValue,
      !members.isEmpty
    else { return nil }
    self.mailbox = mailbox
    dispatchId = raw.nonemptyString("dispatchId")
    messages = members.compactMap(Message.init)
    guard messages.count == members.count else { return nil }
    if let owner = raw["itemOwner"], let id = owner.nonemptyString("botId"),
      let name = owner.nonemptyString("name")
    {
      itemOwner = Owner(botId: id, name: name)
    } else {
      itemOwner = nil
    }
  }
}

/// JavaScript offsets count UTF-16 code units, including the canonical subject prefix and banner.
public struct AgentMailContent: Equatable, Sendable {
  public let subject: Range<Int>
  public let body: Range<Int>?
  public let payload: Range<Int>?

  public init?(_ raw: JSONValue) {
    func range(_ field: String) -> Range<Int>? {
      guard let pair = raw[field]?.arrayValue, pair.count == 2, let start = pair[0].intValue,
        let end = pair[1].intValue, start >= 0, end >= start
      else { return nil }
      return start..<end
    }
    guard let subject = range("subject") else { return nil }
    self.subject = subject
    body = range("body")
    payload = range("payload")
    if raw["body"] != nil && body == nil || raw["payload"] != nil && payload == nil { return nil }
    if let body, body.lowerBound < subject.upperBound { return nil }
    if let payload, payload.lowerBound < (body ?? subject).upperBound { return nil }
  }

  public struct Fields: Sendable, Equatable {
    public let subject: String
    public let body: String?
    public let payload: String?
    public let messageType: String?
    public let outcome: WorkerDockResult.Outcome?
    public let reportPath: String?
    public let dispatchId: String?
  }

  public func fields(in text: String, shortened: Bool = false) -> Fields? {
    let source = text as NSString
    let limit = source.length - (shortened && text.hasSuffix("…") ? 1 : 0)
    func valid(_ offset: Int) -> Bool {
      offset == limit || offset < limit && !(0xDC00...0xDFFF).contains(source.character(at: offset))
    }
    func slice(_ range: Range<Int>?) -> String? {
      guard let range, valid(range.lowerBound), shortened || range.upperBound <= limit,
        valid(min(limit, range.upperBound))
      else { return nil }
      return source.substring(with: NSRange(range.lowerBound..<min(range.upperBound, limit)))
    }
    guard let subjectText = slice(subject) else { return nil }
    let bodyText = slice(body)
    let payloadText = slice(payload)
    if !shortened && (body != nil && bodyText == nil || payload != nil && payloadText == nil) { return nil }

    // A banner is meaningful only immediately before a range the host marked as this subject.
    let prefix = source.substring(with: NSRange(max(0, subject.lowerBound - 128)..<subject.lowerBound))
    let match = prefix.firstMatch(of: #/\(([a-z_]+)\) ────\nSubject: $/#)
    let type = match.map { String($0.1) }
    let metadata = shortened ? nil : payloadText.flatMap { try? JSONValue.decode(from: $0) }
    let outcome = metadata?["outcome"]?.stringValue.flatMap(WorkerDockResult.Outcome.init)
    return Fields(
      subject: subjectText, body: bodyText, payload: payloadText, messageType: type, outcome: outcome,
      reportPath: metadata?.nonemptyString("reportPath"), dispatchId: metadata?.nonemptyString("dispatchId"))
  }
}

public extension SessionWorker {
  /// Reused worker chats can run multiple dispatches. Never match a name or a future dispatch.
  static func matching(
    _ senders: [AgentMessageSender], at time: Double?, in workers: [SessionWorker]
  ) -> SessionWorker? {
    var match: SessionWorker?
    for sender in senders {
      guard let party = sender.party else { return nil }
      let candidate: SessionWorker?
      if party.address.hasPrefix("dispatch:") {
        candidate = workers.first { "dispatch:" + $0.dispatchId == party.address }
      } else {
        let same = workers.filter {
          $0.address == party.address
            || (party.orcaSessionId != nil && $0.chatSessionId == party.orcaSessionId)
        }
        if let time, time > 0 {
          candidate = same.filter { $0.startedAt <= time }.max { $0.startedAt < $1.startedAt }
        } else {
          candidate = same.count == 1 ? same.first : nil
        }
      }
      guard let candidate, match == nil || match?.id == candidate.id else { return nil }
      match = candidate
    }
    return match
  }
}

/// Structured owner reply extracted from an Orca items mail delivery (`orca:items`).
/// Orca batches status changes and comments; only answer events (or comments that resumed Needs You)
/// own the following angle-bracket fence whose width exceeds every `>` run in the user's answer.
public struct OwnerItemReply: Equatable, Sendable {
  public let number: Int
  public let title: String
  public let text: String

  public init(number: Int, title: String, text: String) {
    self.number = number
    self.title = title
    self.text = text
  }

  private static let envelopeRegex = try? NSRegularExpression(
    pattern: #"^─* *From: ORCA:ITEMS \(orca:items\)"#,
    options: [.caseInsensitive]
  )
  private static let ownerChangedRegex = try? NSRegularExpression(
    pattern: #"^Your owner changed (?:item [1-9]\d* "|\d+ items:)"#,
    options: [.anchorsMatchLines]
  )
  private static let eventRegex = try? NSRegularExpression(
    pattern:
      #"^- item ([1-9]\d{0,9}) "(.*)": (answered your question[^\n]*?|commented)(?: \(event [^)\n]+\))?:\s*(<{3,})[ \t\n]"#,
    options: [.anchorsMatchLines]
  )

  public static func hasItemsEnvelope(_ text: String) -> Bool {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let regex = envelopeRegex else { return false }
    let range = NSRange(normalized.startIndex..., in: normalized)
    return regex.firstMatch(in: normalized, range: range) != nil
  }

  public static func parse(
    text rawText: String?,
    subject: String? = nil,
    payload: String? = nil,
    fromAddress: String? = nil,
    ownerSourced: Bool? = nil
  ) -> [OwnerItemReply] {
    guard let rawText else { return [] }
    let text = rawText.replacingOccurrences(of: "\r\n", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.contains("changed ") else { return [] }

    let payloadJSON = payload.flatMap { try? JSONValue.decode(from: $0) }
    let payloadOwnerSourced = payloadJSON?["ownerSourced"]?.boolValue
    if ownerSourced == false || payloadOwnerSourced == false { return [] }
    let sourced = ownerSourced == true || payloadOwnerSourced == true

    let fullRange = NSRange(text.startIndex..., in: text)
    let isRawEnvelope = envelopeRegex?.firstMatch(in: text, range: fullRange) != nil
    if isRawEnvelope, text.contains("\n──── From: ") {
      // Never drop a second unsplit delivery.
      return []
    }
    if let fromAddress, !fromAddress.isEmpty, fromAddress != "orca:items" { return [] }

    if !sourced {
      let hasOwnerHeader = ownerChangedRegex?.firstMatch(in: text, range: fullRange) != nil
      let startsWithOwner =
        isRawEnvelope || text.hasPrefix("Your owner changed ") || text.hasPrefix("Subject: Your owner ")
      guard hasOwnerHeader, startsWithOwner else { return [] }
      if let subject, !subject.isEmpty, !subject.hasPrefix("Your owner ") { return [] }
    }

    guard let eventRegex else { return [] }
    let resumed = text.contains(" replied on the item, so it moved to In progress.")
    let nsText = text as NSString
    let totalLength = nsText.length
    var cursor = 0
    var result: [OwnerItemReply] = []

    while cursor < totalLength {
      let searchRange = NSRange(location: cursor, length: totalLength - cursor)
      guard let match = eventRegex.firstMatch(in: text, range: searchRange) else { break }
      let numberString = nsText.substring(with: match.range(at: 1))
      let title = nsText.substring(with: match.range(at: 2))
      let action = nsText.substring(with: match.range(at: 3))
      let fence = nsText.substring(with: match.range(at: 4))
      guard let number = Int(numberString) else { return [] }

      let closeFence = String(repeating: ">", count: fence.count)
      let bodyStart = NSMaxRange(match.range)
      let closeRange = nsText.range(
        of: closeFence,
        options: [],
        range: NSRange(location: bodyStart, length: totalLength - bodyStart)
      )
      guard closeRange.location != NSNotFound else { return [] }

      let answer = nsText.substring(
        with: NSRange(location: bodyStart, length: closeRange.location - bodyStart)
      )
      .trimmingCharacters(in: .whitespacesAndNewlines)
      cursor = NSMaxRange(closeRange)

      if answer.isEmpty || (action == "commented" && !resumed) { return [] }
      result.append(OwnerItemReply(number: number, title: title, text: answer))
    }

    return result
  }
}
