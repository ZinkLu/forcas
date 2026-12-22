import Foundation

/// The question a Bot's item waits on, with the replies the Bot offers.
public struct BotItemQuestion: Equatable, Sendable {
  public struct Reply: Equatable, Sendable {
    public let label: String
    public let detail: String?
    public let recommended: Bool

    public init(label: String, detail: String? = nil, recommended: Bool = false) {
      self.label = label
      self.detail = detail
      self.recommended = recommended
    }
  }

  public struct Decision: Equatable, Sendable {
    public let question: String
    public let replies: [Reply]
    /// Several replies may be picked together.
    public let multi: Bool

    public init(question: String, replies: [Reply] = [], multi: Bool = false) {
      self.question = question
      self.replies = replies
      self.multi = multi
    }
  }

  public static let mostDecisions = 5
  public static let mostReplies = 8

  public let eventId: String
  /// The whole question as one text. It repeats every option, so draw it only without `decisions`.
  public let text: String
  /// The first line of what the Bot wrote before its questions.
  public let gist: String?
  public let decisions: [Decision]
  /// An earlier comment answered some of these questions.
  public let partiallyAnswered: Bool

  public init(
    eventId: String, text: String, gist: String? = nil, decisions: [Decision] = [],
    partiallyAnswered: Bool = false
  ) {
    self.eventId = eventId
    self.text = text
    self.gist = gist
    self.decisions = decisions
    self.partiallyAnswered = partiallyAnswered
  }

  /// `question` of an item.
  init?(item raw: JSONValue) {
    guard let id = raw.nonemptyString("eventId") else { return nil }
    let decisions = Self.decisions(raw["decisions"]) { row in
      guard let question = row.nonemptyString("question"),
        let replies = Self.replies(
          row["replies"], recommended: { _, reply in reply["recommended"] == true })
      else { return nil }
      return Decision(question: question, replies: replies, multi: row["multi"] == true)
    }
    self.init(
      eventId: id, text: raw["text"]?.stringValue ?? "", gist: raw.nonemptyString("gist"),
      decisions: decisions, partiallyAnswered: raw["partiallyAnswered"] == true)
  }

  /// `data` of a comment that asks. The same question uses other field names here.
  init(event id: String, data: JSONValue) {
    let ask = data["ask"]
    let decisions = Self.decisions(ask?["questions"]) { row in
      let recommended = row["recommended"]?.intValue
      guard let question = row.nonemptyString("prompt"),
        let replies = Self.replies(row["options"], recommended: { index, _ in index == recommended })
      else { return nil }
      return Decision(question: question, replies: replies, multi: row["multi"] == true)
    }
    let body = decisions.isEmpty ? nil : ask?["context"]?.stringValue
    self.init(
      eventId: id, text: data["text"]?.stringValue ?? "",
      gist: body.map(BotItemAnswerText.questionLine)?.nonEmpty, decisions: decisions)
  }

  /// One unreadable question leaves only the plain text. Answers pair with questions by position,
  /// so a gap would answer the wrong one.
  private static func decisions(_ raw: JSONValue?, _ parse: (JSONValue) -> Decision?) -> [Decision] {
    guard let rows = raw?.arrayValue else { return [] }
    let parsed = rows.compactMap(parse)
    return parsed.count == rows.count ? Array(parsed.prefix(mostDecisions)) : []
  }

  private static func replies(
    _ raw: JSONValue?, recommended: (Int, JSONValue) -> Bool
  ) -> [Reply]? {
    let rows = raw?.arrayValue ?? []
    let parsed = rows.enumerated().compactMap { index, row -> Reply? in
      guard let label = row.nonemptyString("label") else { return nil }
      return Reply(
        label: label, detail: row.nonemptyString("detail"), recommended: recommended(index, row))
    }
    return parsed.count == rows.count ? Array(parsed.prefix(mostReplies)) : nil
  }
}

/// What a person chose for one question. Forms hand back only this; the text is written in one place.
public struct BotItemPick: Equatable, Hashable, Sendable {
  /// Positions in the question's `replies`.
  public var picks: [Int]
  /// Words typed under “Something else…”.
  public var reply: String

  public init(picks: [Int] = [], reply: String = "") {
    self.picks = picks
    self.reply = reply
  }
}

/// The comment that answers a question.
public struct BotItemAnswer: Equatable, Hashable, Sendable {
  public let text: String
  /// Positions of the questions left out, when the ask has several.
  public let skipped: [Int]

  /// Nil until something is chosen. `picks` has one entry per question, or a single one for a question
  /// without options.
  public init?(_ question: BotItemQuestion, picks: [BotItemPick]) {
    guard question.decisions.count > 1 else {
      let pick = picks.first ?? BotItemPick()
      let words = question.decisions.first.flatMap { Self.words($0, pick) } ?? pick.reply
      guard words.contains(where: { !$0.isWhitespace }) else { return nil }
      text = words
      skipped = []
      return
    }
    let answers = question.decisions.enumerated().map { index, decision in
      picks.indices.contains(index) ? Self.words(decision, picks[index]) : nil
    }
    let lines = BotItemAnswerText.answersText(question.decisions, answers)
    guard !lines.isEmpty else { return nil }
    text = lines
    skipped = answers.indices.filter { answers[$0] == nil }
  }

  private static func words(_ decision: BotItemQuestion.Decision, _ pick: BotItemPick) -> String? {
    let chosen = pick.picks.filter(decision.replies.indices.contains)
    let words: String
    if decision.multi {
      words = BotItemAnswerText.picksText(
        decision.replies, checked: Set(chosen.map { decision.replies[$0].label }), other: pick.reply)
    } else if pick.reply.contains(where: { !$0.isWhitespace }) {
      words = pick.reply
    } else {
      words = chosen.first.map { decision.replies[$0].label } ?? ""
    }
    return words.isEmpty ? nil : words
  }
}
