import Foundation

extension JSONValue {
  /// A Unix time in milliseconds, as Orca writes every date.
  func date(_ field: String) -> Date? {
    guard let stamp = self[field]?.doubleValue, stamp.isFinite, stamp > 0 else { return nil }
    return Date(timeIntervalSince1970: stamp / 1000)
  }
}

public enum BotItemStatus: String, Sendable, CaseIterable {
  /// In list order.
  case needsYou = "needs_you"
  case working, waiting, planned, done, canceled

  /// Orca shows an older client `working` for a status it does not know. A newer one reads the same here.
  init(wire: String) { self = Self(rawValue: wire) ?? .working }

  public var isOpen: Bool { self != .done && self != .canceled }

  public var label: String {
    switch self {
    case .needsYou: "Needs You"
    case .working: "In Progress"
    case .waiting: "Waiting"
    case .planned: "Planned"
    case .done: "Done"
    case .canceled: "Canceled"
    }
  }
}

public struct BotItemPullRequest: Equatable, Sendable {
  public enum State: String, Sendable { case open, draft, merged, closed }

  /// `owner/repo#42`.
  public let ref: String
  public let number: Int
  public let state: State?
  public let url: URL?

  /// Nil when the host could not read it, which is how work on another server arrives.
  init?(_ raw: JSONValue) {
    guard raw["shown"] == true, let ref = raw.nonemptyString("ref"), let number = raw["number"]?.intValue
    else { return nil }
    self.ref = ref
    self.number = number
    state = raw["state"]?.stringValue.flatMap(State.init)
    url = raw["url"]?.stringValue.flatMap(BotItemLink.webURL)
  }

  /// Only the reference is known, for example `owner/repo#42`.
  public init?(ref: String) {
    let parts = ref.split(separator: "#", omittingEmptySubsequences: false)
    guard parts.count == 2, let number = Int(parts[1]), number > 0,
      parts[0].split(separator: "/", omittingEmptySubsequences: false).count == 2,
      parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-/".contains($0)) })
    else { return nil }
    self.ref = ref
    self.number = number
    state = nil
    url = URL(string: "https://github.com/\(parts[0])/pull/\(number)")
  }
}

public enum BotItemLink: Equatable, Sendable {
  public struct Worker: Equatable, Sendable {
    /// `unknown` and `missing` mean only that the record could not be read. Neither is a result.
    public enum State: String, Sendable { case working, completed, failed, stopped, unknown, missing }

    public let dispatchId: String
    /// The newest dispatch, when a follow-up continued the linked one.
    public let latest: String?
    public let title: String?
    public let state: State
    public let agent: String?
    /// Its start failed before an Agent ran, so there is nothing to open.
    public let neverStarted: Bool
    public let startedAt: Date?
    public let settledAt: Date?
    public let pullRequest: BotItemPullRequest?

    /// Every step of one follow-up chain is the same Worker.
    public var current: String { latest ?? dispatchId }
    public var address: String? { neverStarted ? nil : "dispatch:" + current }
  }

  case worker(Worker)
  case pullRequest(ref: String, BotItemPullRequest?)
  case web(URL)
  /// The path exactly as the Bot wrote it.
  case file(String)
  case automation(id: String, name: String?, active: Bool, wakesAt: Date?)

  init?(_ raw: JSONValue) {
    guard let kind = raw.nonemptyString("kind"), let ref = raw.nonemptyString("ref") else { return nil }
    switch kind {
    case "dispatch":
      self = .worker(
        Worker(
          dispatchId: ref, latest: raw.nonemptyString("latest"), title: raw.nonemptyString("title"),
          state: raw["state"]?.stringValue.flatMap(Worker.State.init) ?? .unknown,
          agent: raw.agentIdentifier(), neverStarted: raw["neverStarted"] == true,
          startedAt: raw.date("startedAt"), settledAt: raw.date("settledAt"),
          pullRequest: raw["pr"].flatMap(BotItemPullRequest.init)))
    case "pr":
      self = .pullRequest(
        ref: ref, raw["pr"].flatMap(BotItemPullRequest.init) ?? BotItemPullRequest(ref: ref))
    case "url":
      guard let url = Self.webURL(ref) else { return nil }
      self = .web(url)
    case "file": self = .file(ref)
    case "automation":
      self = .automation(
        id: ref, name: raw.nonemptyString("name"), active: raw["active"] == true,
        wakesAt: raw.date("wakesAt"))
    default: return nil
    }
  }

  /// A Bot writes these. Only web pages may leave Forcas for the browser.
  public static func webURL(_ text: String) -> URL? {
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), url.host() != nil,
      scheme == "http" || scheme == "https"
    else { return nil }
    return url
  }
}

public struct BotItem: Equatable, Sendable, Identifiable {
  public let uid: String
  public let number: Int
  public let title: String
  public let status: BotItemStatus
  public let description: String?
  /// Only a single item's own read has it.
  public let doneMeans: String?
  public let question: BotItemQuestion?
  let ownerBot: String?
  let ownerChat: String?
  let ownerChatGone: Bool
  let askingChat: String?
  /// The comment the Bot waits on. It can differ from `question`, when a later one left it open.
  public let waitingAsk: String?
  /// What a Waiting item waits on.
  public let wait: String?
  public let links: [BotItemLink]
  public let snoozedUntil: Date?
  public let lastEventId: String?
  public let othersLastEventId: String?
  public let lastActivityAt: Date?

  public var id: String { uid }

  public init?(_ raw: JSONValue) {
    guard let uid = raw.nonemptyString("uid"), let number = raw["number"]?.intValue,
      let title = raw["title"]?.stringValue, let status = raw.nonemptyString("status")
    else { return nil }
    self.uid = uid
    self.number = number
    self.title = title
    self.status = BotItemStatus(wire: status)
    description = raw.nonemptyString("description")
    doneMeans = raw.nonemptyString("doneMeans")
    question = raw["question"].flatMap(BotItemQuestion.init(item:))
    ownerBot = raw["owner"]?.nonemptyString("botId")
    let chat = raw["chat"]
    ownerChat = ["home", "chat"].contains(chat?["kind"]?.stringValue) ? chat?.nonemptyString("id") : nil
    ownerChatGone = chat?["gone"] == true
    let actor = raw["question"]?["asked"]?["actor"]
    askingChat =
      actor?["kind"] == "bot" && actor?.nonemptyString("botId") == ownerBot
      ? actor?.nonemptyString("chatId") : nil
    waitingAsk = raw.nonemptyString("waitingAsk")
    wait = raw["wait"]?.nonemptyString("text")
    links = raw.entries("links", BotItemLink.init)
    snoozedUntil = raw.date("snoozedUntil")
    lastEventId = raw.nonemptyString("lastEventId")
    othersLastEventId = raw.nonemptyString("othersLastEventId")
    lastActivityAt = raw.date("lastActivityAt")
  }

  /// Snoozed is worked out here; the host sends only the time.
  public func isSnoozed(at now: Date) -> Bool {
    status.isOpen && snoozedUntil.map { $0 > now } == true
  }

  /// An item back from a snooze counts from the moment it returned.
  public func activity(at now: Date) -> Date {
    let last = lastActivityAt ?? .distantPast
    guard let snoozedUntil, snoozedUntil <= now else { return last }
    return max(last, snoozedUntil)
  }
}

public struct BotItemEvent: Equatable, Sendable, Identifiable {
  public enum Kind: String, Sendable {
    case made, edited, status, commented, linked, reassigned, snoozed, unsnoozed
    case waitEnded = "wait_ended"
  }

  public struct Person: Equatable, Sendable {
    public let accountId: String?
    public let name: String?

    init(_ raw: JSONValue) {
      accountId = raw.nonemptyString("accountId")
      name = raw["name"]?.stringValue
    }

    public var displayName: String {
      guard let name = OrcaDisplayText.line(name, limit: 200) else { return "Collaborator" }
      return name.lowercased() == "you" ? "You (collaborator)" : name
    }
  }

  public enum Actor: Equatable, Sendable {
    case bot(chatId: String?)
    case owner
    case collaborator(Person)
    case orca
    case unknown(kind: String?, person: Person?)

    var isPerson: Bool {
      switch self {
      case .owner, .collaborator: true
      default: false
      }
    }
  }

  public let id: String
  public let kind: Kind
  public let actor: Actor
  let actorBot: String?
  let reassignedToBot: Bool
  public let at: Date?
  /// A comment's words, or the note on a status change.
  public let text: String?
  public let status: BotItemStatus?
  /// `answer` when the person's reply moved the item. The reply itself is another event.
  public let cause: String?
  /// `pr:acme/app#45`, `dispatch:ctx_1` and so on.
  public let refs: [String]
  /// The comment this one answers.
  public let answers: String?
  /// What a Bot's comment asks.
  public let question: BotItemQuestion?
  fileprivate let askContext: String?

  /// Events are numbered in the order they happened: `e41`.
  public static func order(_ id: String) -> UInt64? {
    let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = id.hasPrefix("e") ? id.dropFirst() : id[...]
    guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return UInt64(digits)
  }

  init?(_ raw: JSONValue) {
    guard let id = raw.nonemptyString("id"), let kind = raw["kind"]?.stringValue.flatMap(Kind.init),
      let data = raw["data"]
    else { return nil }
    self.id = id
    self.kind = kind
    let actor = raw["actor"]
    actorBot = actor?.nonemptyString("botId")
    reassignedToBot = kind == .reassigned && data["to"]?["kind"] == "bot"
    switch actor?["kind"]?.stringValue {
    case "bot": self.actor = .bot(chatId: actor?.nonemptyString("chatId"))
    case "owner":
      if let person = actor?["person"], person != .null {
        self.actor = .collaborator(Person(person))
      } else {
        self.actor = .owner
      }
    case "orca": self.actor = .orca
    default:
      self.actor = .unknown(kind: actor?.nonemptyString("kind"), person: actor?["person"].map(Person.init))
    }
    at = raw.date("at")
    text = data.nonemptyString("text") ?? data.nonemptyString("note")
    status = (data["to"] ?? data["status"])?.stringValue.map(BotItemStatus.init(wire:))
    cause = data.nonemptyString("cause")
    refs = data["links"]?.stringArrayValue ?? []
    answers = data.nonemptyString("answers")
    question =
      kind == .commented && !self.actor.isPerson ? BotItemQuestion(event: id, data: data) : nil
    askContext = data["ask"]?.nonemptyString("context")
  }
}

/// One page of a Bot's items.
public struct BotItemPage: Equatable, Sendable {
  public let items: [BotItem]
  public let counts: [BotItemStatus: Int]
  public let seenEventId: String?
  /// More closed items follow. Open items always arrive together.
  public let nextClosed: String?

  public init?(_ raw: JSONValue) {
    guard raw["items"]?.arrayValue != nil else { return nil }
    items = raw.entries("items", BotItem.init)
    var counts: [BotItemStatus: Int] = [:]
    for (key, value) in raw["counts"]?.objectValue ?? [:] {
      if let count = value.intValue { counts[BotItemStatus(wire: key), default: 0] += count }
    }
    self.counts = counts
    seenEventId = raw.nonemptyString("seenEventId")
    nextClosed = raw.nonemptyString("nextClosedCursor")
  }
}

public struct BotItemDetail: Equatable, Sendable {
  public let item: BotItem
  /// Oldest first.
  public let events: [BotItemEvent]
  public let earlier: String?
  /// A pending ask can predate the newest page. It is not part of that page's timeline.
  var earlierAsk: BotItemEvent?

  public init?(_ raw: JSONValue) {
    guard let item = raw["item"].flatMap(BotItem.init) else { return nil }
    self.item = item
    events = raw.entries("events", BotItemEvent.init)
    earlier = raw.nonemptyString("earlierCursor")
  }

  private var comment: BotItemEvent? {
    guard let id = waitingId else { return nil }
    return events.last { $0.id == id } ?? (earlierAsk?.id == id ? earlierAsk : nil)
  }

  /// Paired clients cannot call bots.items.chatOpenTarget. Use the owner view of
  /// the same ask, and resolve only chats the Bot still lists as reachable.
  public struct AnswerTarget: Equatable, Sendable {
    let bot: String
    let sibling: String?
    let owner: String
    let gone: Bool

    public func session(for botID: String, chats: [OrcaBotChatRow]) -> String? {
      guard botID == bot else { return nil }
      for id in [sibling, gone ? nil : owner].compactMap({ $0 }) {
        guard let row = chats.first(where: { $0.id == id || $0.sessionID == id }) else { return nil }
        if !row.closed { return row.sessionID }
      }
      return chats.first { $0.home && !$0.closed }?.sessionID
    }
  }

  public var answerTarget: AnswerTarget? {
    guard item.status == .needsYou, let bot = item.ownerBot, let owner = item.ownerChat,
      let id = waitingId, let order = BotItemEvent.order(id)
    else { return nil }
    var sibling = item.question?.eventId == id ? item.askingChat : nil
    if let comment, comment.actorBot == bot, case .bot(let chat) = comment.actor {
      sibling = chat
    }
    if events.contains(where: { $0.reassignedToBot && (BotItemEvent.order($0.id) ?? 0) > order }) {
      sibling = nil
    }
    return AnswerTarget(
      bot: bot, sibling: sibling == owner ? nil : sibling, owner: owner, gone: item.ownerChatGone)
  }

  /// The question to answer now. Only the matching comment may supply missing decisions.
  public var waiting: BotItemQuestion? {
    guard let id = waitingId else { return nil }
    guard let question = item.question, question.eventId == id else { return comment?.question }
    if question.decisions.isEmpty, let ask = comment?.question, !ask.decisions.isEmpty { return ask }
    return question
  }

  /// The event carries the full comment. The item's text also includes all the prompts and options.
  public var waitingContext: String? {
    guard let ask = waiting, let first = ask.decisions.first else { return nil }
    if let context = comment?.askContext { return context }
    // Orca's botItemAskText separates the body from its first (possibly numbered) prompt.
    let head = (ask.decisions.count > 1 ? "1. " : "") + first.question
    if let start = ask.text.range(of: "\n\n" + head, options: .backwards) {
      return String(ask.text[..<start.lowerBound]).nonEmpty
    }
    return ask.gist == first.question ? nil : ask.gist
  }

  public var asksElsewhere: Bool { waitingId != nil && waiting == nil }

  private var waitingId: String? {
    guard item.status.isOpen else { return nil }
    return item.waitingAsk ?? (item.status == .needsYou ? item.question?.eventId : nil)
  }

  /// How the question with this id stands.
  public func outcome(of question: String) -> BotItemQuestionOutcome {
    waitingId == question ? .waiting : .settled(question, events: events, open: item.status.isOpen)
  }
}

public enum BotItemQuestionOutcome: Equatable, Sendable {
  case waiting
  case answered(String?)
  case answeredElsewhere(name: String?, reply: String?)
  /// The Bot asks something else now.
  case replaced
  case closed

  /// How a question ended that the item no longer waits on.
  static func settled(_ question: String, events: [BotItemEvent], open: Bool) -> Self {
    if let reply = events.last(where: { $0.kind == .commented && $0.answers == question }) {
      switch reply.actor {
      case .owner: return .answered(reply.text)
      case .collaborator(let person), .unknown(_, .some(let person)):
        return .answeredElsewhere(name: person.displayName, reply: reply.text)
      default: return .answeredElsewhere(name: nil, reply: reply.text)
      }
    }
    return open ? .replaced : .closed
  }
}
