import Foundation

/// Immutable facts attached to a journal event. Live item reads may advance its question, never rewrite the note.
public struct BotItemNote: Equatable, Sendable {
  public enum Author: Equatable, Sendable {
    case bot, owner, otherChat, otherAgent
    case chat(id: String, title: String?, home: Bool)

    init?(_ raw: JSONValue) {
      switch raw {
      case "bot": self = .bot
      case "owner": self = .owner
      case "other-chat": self = .otherChat
      case "other-agent": self = .otherAgent
      default:
        guard raw["kind"] == "chat", let id = raw.nonemptyString("chatId") else { return nil }
        self = .chat(id: id, title: raw.nonemptyString("title"), home: raw["home"] == true)
      }
    }
  }

  public struct Question: Equatable, Hashable, Sendable {
    public let uid: String
    public let eventId: String?
    public let text: String
  }

  public struct Entry: Equatable, Sendable {
    public enum Event: String, Sendable { case made, status, edited, commented, linked }
    public let uid: String
    public let number: Int
    public let title: String
    public let status: String
    public let event: Event
    public let refs: [String]
    public let text: String?
    public let question: Question?

    init?(_ raw: JSONValue, author: Author) {
      guard let uid = raw.nonemptyString("uid"), let number = raw["number"]?.intValue,
        let title = raw["title"]?.stringValue, let status = raw.nonemptyString("status"),
        let event = raw["event"]?.stringValue.flatMap(Event.init)
      else { return nil }
      self.uid = uid
      self.number = number
      self.title = title
      self.status = status
      self.event = event
      refs = raw["refs"]?.stringArrayValue ?? []
      text = raw.nonemptyString("text") ?? raw.nonemptyString("note")
      if author != .owner, event == .commented, let ask = raw["question"],
        let id = ask.nonemptyString("id"), let prompt = ask.nonemptyString("text")
      {
        question = Question(uid: uid, eventId: id, text: prompt)
      } else {
        question = nil
      }
    }
  }

  public let noteId: String?
  public let by: Author
  public let entries: [Entry]
  public let owner: String?
  public let ownerName: String?

  public init?(_ card: OrcaChatCard) {
    guard card.name == "bot-item-note" || card.name == "botItemNote",
      let author = card.body["by"].flatMap(Author.init),
      let list = card.body["entries"]?.arrayValue, !list.isEmpty
    else { return nil }
    noteId = card.body.nonemptyString("noteId")
    by = author
    entries = list.compactMap { Entry($0, author: author) }
    guard entries.count == list.count else { return nil }
    owner = card.body["owner"]?.nonemptyString("botId")
    ownerName = card.body["owner"]?.nonemptyString("name")
  }

  /// An older ask is a move to Needs You accompanied by a comment on the same item.
  public var questions: [Question] {
    guard by != .owner else { return [] }
    var asks = entries.compactMap(\.question)
    var seen = Set(asks.map(\.uid))
    let moves = Set(entries.filter { $0.event == .status && $0.status == "needs_you" }.map(\.uid))
    for entry in entries.reversed() where entry.event == .commented && moves.contains(entry.uid) {
      if let text = entry.text, seen.insert(entry.uid).inserted {
        asks.append(Question(uid: entry.uid, eventId: nil, text: text))
      }
    }
    return asks
  }

  public var linkedDispatches: [String]? {
    guard by == .bot, entries.allSatisfy({ $0.event == .linked && !$0.refs.isEmpty }) else { return nil }
    let refs = entries.flatMap(\.refs)
    let prefix = "dispatch:"
    guard refs.allSatisfy({ $0.hasPrefix(prefix) && $0.count > prefix.count }) else { return nil }
    return refs.map { String($0.dropFirst(prefix.count)) }
  }
}

public struct BotItemQuestionState: Equatable, Sendable {
  public let uid: String
  public let status: String
  public let lastEventId: String?
  public let waitingAsk: String?
  /// The question the Bot waits on, with the replies it offers. Nil when only Orca can show it.
  public let question: BotItemQuestion?
  /// Nil when only the item was read. The item itself stays out: Swift 6.1 aborts on an `async let` whose
  /// value is this large.
  private let events: [BotItemEvent]?

  public init?(_ raw: JSONValue) { self.init(item: raw, detail: nil) }

  /// The whole answer of `bots.items.owner.show`. Its events hold a waiting question that is no longer
  /// the item's own, and the replies already given.
  public init?(reply: JSONValue) {
    guard let item = reply["item"] else { return nil }
    self.init(item: item, detail: BotItemDetail(reply))
  }

  private init?(item raw: JSONValue, detail: BotItemDetail?) {
    guard let uid = raw.nonemptyString("uid"), let status = raw.nonemptyString("status") else { return nil }
    self.uid = uid
    self.status = status
    events = detail?.events
    lastEventId = raw.nonemptyString("lastEventId")
    let own = raw["question"].flatMap(BotItemQuestion.init(item:))
    let waiting = raw.nonemptyString("waitingAsk") ?? (status == "needs_you" ? own?.eventId : nil)
    waitingAsk = waiting
    question = detail?.waiting ?? (own?.eventId == waiting ? own : nil)
  }

  /// How a card's question stands now. A card from an older host has no question id, so only the item's
  /// status speaks for it.
  public func outcome(of question: BotItemNote.Question) -> BotItemQuestionOutcome {
    guard answered(question) else { return .waiting }
    guard let id = question.eventId, let events else { return .answered(nil) }
    return .settled(id, events: events, open: BotItemStatus(wire: status).isOpen)
  }

  private func order(_ event: String) -> UInt64? {
    let id = event.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = id.hasPrefix("e") ? id.dropFirst() : id[...]
    guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return UInt64(digits)
  }

  /// Stale snapshots cannot dismiss a question whose journal event has not reached the item yet.
  public func answered(_ question: BotItemNote.Question) -> Bool {
    guard uid == question.uid else { return false }
    guard let id = question.eventId else { return status != "needs_you" }
    if let asked = order(id) {
      guard let last = lastEventId.flatMap(order), last >= asked else { return false }
    }
    return waitingAsk != id
  }
}
