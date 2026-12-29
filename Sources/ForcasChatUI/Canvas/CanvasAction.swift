import Foundation
import OrcaProtocol

/// What the page may ask for. Everything it sends is checked here, and anything else is dropped: the page
/// shows text that a model wrote.
enum CanvasAction: Equatable {
  /// Positions of the chosen replies, and own words.
  struct Pick: Equatable {
    let picks: [Int]
    let reply: String?
  }

  enum Asset: String { case image, mermaid, icon }

  case answerItem(uid: String, question: String, answers: [Pick])
  case decide(item: String, option: String)
  case answerQuestion(item: String, answers: [Pick])
  case cancelPrompt(item: String)
  case openWorker(WorkerLink)
  case openReport(dispatch: String?)
  case openAgent(String)
  case openPreview(file: String, title: String)
  case openDiagram(String)
  case openImage(String)
  case openFile(String)
  case openLink(URL)
  /// A Bot item's page by its number, from an `item:<n>` link in a message.
  case openItem(number: Int)
  /// A custom jump link (`bot:`, `bot-chat:`, `conversation:` or `orca:`) that is neither web nor file.
  case openCustomLink(URL)
  /// A file by the path that a message links, with its line if there is one.
  case openPath(String)
  case openOrca
  case copy(String)
  case loadOlder(session: String)
  case asset(key: String, kind: Asset, text: String?, width: Double)
  case detail(step: String)
  case rewind(item: String)
  case choose(item: String, choice: String)
  case disclosure(key: String, open: Bool)
  case menu(Bool)
  case latest(Bool, gap: Double = 0)
  case painted(session: String, rev: Int)
  case resync(session: String)
  #if DEBUG
    case ready
  #endif

  static let longestMessage = 8 * 1_048_576
  private static let longestDiagram = 49_152

  init?(_ raw: JSONValue) {
    func word(_ key: String, most: Int = 4096) -> String? {
      guard let text = raw[key]?.stringValue, !text.isEmpty, text.utf8.count <= most else { return nil }
      return text
    }
    let item = word("itemId")
    var result: Self?
    switch raw["action"]?.stringValue {
    case "answerItem":
      if let uid = word("uid"), let question = word("questionId"), let answers = Self.picks(raw["answers"]) {
        result = .answerItem(uid: uid, question: question, answers: answers)
      }
    case "decide":
      if let item, let option = word("optionId") { result = .decide(item: item, option: option) }
    case "answerQuestion":
      if let item, let answers = Self.picks(raw["answers"], limit: OrcaQuestion.maximumCount) {
        result = .answerQuestion(item: item, answers: answers)
      }
    case "cancelPrompt": result = item.map { .cancelPrompt(item: $0) }
    case "openWorker":
      result = word("address").flatMap {
        WorkerLink(address: $0, messageIds: raw["messageIds"]?.stringArrayValue ?? [])
      }.map { .openWorker($0) }
    case "openReport": result = .openReport(dispatch: word("dispatchId"))
    case "openAgent": result = word("agentId").map { .openAgent($0) }
    case "openPreview":
      if let file = word("file"), ChatMarkdown.validVisualFile(file) {
        result = .openPreview(file: file, title: word("title") ?? file)
      }
    case "openDiagram": result = word("text", most: Self.longestDiagram).map { .openDiagram($0) }
    case "openImage": result = word("key").map { .openImage($0) }
    case "openFile": result = word("path").map { .openFile($0) }
    case "openLink":
      if let text = word("url", most: 16_384) {
        if let number = Self.itemNumber(text) {
          result = .openItem(number: number)
        } else if Self.opensCustom(text) {
          result = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
            .map { .openCustomLink($0) }
        } else if let url = URL(string: text), Self.opens(url) {
          result = .openLink(url)
        } else {
          result = Self.path(text).map { .openPath($0) }
        }
      }
    case "openOrca": result = .openOrca
    case "copy": result = word("text", most: Self.longestMessage).map { .copy($0) }
    case "loadOlder": result = word("session").map { .loadOlder(session: $0) }
    case "asset":
      if let key = word("key"), let kind = raw["kind"]?.stringValue.flatMap(Asset.init) {
        let width = min(2000, max(160, raw["width"]?.doubleValue ?? 640))
        // The canvas should only offer a clickable snapshot when the same source can be opened.
        let limit = kind == .mermaid ? Self.longestDiagram : 262_144
        result = .asset(key: key, kind: kind, text: word("text", most: limit), width: width)
      }
    case "detail": result = item.map { .detail(step: $0) }
    case "rewind": result = item.map { .rewind(item: $0) }
    case "choose":
      if let item, let choice = word("choice") { result = .choose(item: item, choice: choice) }
    case "disclosure":
      if let key = word("key"), let open = raw["open"]?.boolValue {
        result = .disclosure(key: key, open: open)
      }
    case "menu": result = raw["open"]?.boolValue.map { .menu($0) }
    case "latest":
      result = raw["show"]?.boolValue.map { .latest($0, gap: max(0, raw["gap"]?.doubleValue ?? 0)) }
    case "painted":
      if let session = word("session"), let rev = raw["rev"]?.intValue, rev >= 0 {
        result = .painted(session: session, rev: rev)
      }
    case "resync": result = word("session").map { .resync(session: $0) }
    #if DEBUG
      case "ready": result = .ready
    #endif
    default: break
    }
    guard let action = result else { return nil }
    self = action
  }

  static func opens(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return scheme == "mailto" || ["http", "https"].contains(scheme) && url.host?.isEmpty == false
  }

  /// The number in Orca's `item:<number>` link target (`/^item:([1-9]\d{0,9})$/`), else nil.
  static func itemNumber(_ link: String) -> Int? {
    let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix("item:") else { return nil }
    let digits = text.dropFirst(5)
    guard (1...10).contains(digits.count), digits.first != "0",
      digits.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(digits),
      isItemNumber(number)
    else { return nil }
    return number
  }

  static func isItemNumber(_ number: Int) -> Bool { (1..<10_000_000_000).contains(number) }

  /// Custom schemes the host can route: Bot mentions, another chat of a Bot, or Orca deep links.
  static func opensCustom(_ link: String) -> Bool {
    let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.utf8.count <= 2_048,
      !text.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
      let url = URL(string: text), let scheme = url.scheme?.lowercased()
    else { return false }
    switch scheme {
    case "bot", "bot-chat", "conversation": return true
    case "orca": return url.host?.isEmpty == false
    default: return false
    }
  }

  /// The file that a link leads to: `Sources/A.swift:12`, `/srv/a.md` or `file:///srv/a.md`. Nil for the
  /// addresses of other apps and for parts of a page.
  static func path(_ link: String) -> String? {
    var path = link
    if link.lowercased().hasPrefix("file://") {
      // What stands before the path is a host, as in `file://localhost/srv`.
      guard let slash = link.dropFirst(7).firstIndex(of: "/") else { return nil }
      path = String(link[slash...])
    }
    path = path.removingPercentEncoding ?? path
    if let mark = path.lastIndex(of: "#"), mark > path.startIndex, !path[mark...].contains("/") {
      path = String(path[..<mark])
    }
    guard !path.isEmpty, path.utf8.count <= 4096, !path.hasPrefix("#"), !path.contains("://"),
      !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
    else { return nil }
    // App link schemes are never files, even when digits follow their colon (`item:3`, `bot:12`).
    let lower = path.lowercased()
    guard !["item:", "bot:", "bot-chat:", "conversation:", "orca:"].contains(where: { lower.hasPrefix($0) })
    else { return nil }
    if OrcaHostPath.isWindows(path) { return path.hasPrefix("/") || path.hasPrefix("\\") ? nil : path }
    // `A.swift:12` is a place in a file, `mail:me` belongs to an app.
    if let colon = path.firstIndex(of: ":"), !path[..<colon].contains("/") {
      let rest = path[path.index(after: colon)...]
      guard !rest.isEmpty, rest.utf8.allSatisfy({ (48...58).contains($0) }) else { return nil }
    }
    return path
  }

  private static func picks(_ raw: JSONValue?, limit: Int = 8) -> [Pick]? {
    guard let list = raw?.arrayValue, (1...limit).contains(list.count) else { return nil }
    var result: [Pick] = []
    for entry in list {
      guard let chosen = entry["picks"]?.arrayValue, chosen.count <= 64 else { return nil }
      let picks = chosen.compactMap(\.intValue)
      guard picks.count == chosen.count, picks.allSatisfy({ (0..<64).contains($0) }),
        Set(picks).count == picks.count
      else { return nil }
      let reply = entry["reply"]?.stringValue
      guard (reply?.utf8.count ?? 0) <= 65_536 else { return nil }
      result.append(Pick(picks: picks, reply: reply))
    }
    return result
  }
}

extension Array where Element == CanvasAction.Pick {
  var itemPicks: [BotItemPick] { map { BotItemPick(picks: $0.picks, reply: $0.reply ?? "") } }

  /// Nil when they don't answer these questions.
  func answers(to questions: [OrcaQuestion]) -> [OrcaQuestionAnswer]? {
    guard count == questions.count else { return nil }
    let answers = zip(self, questions).map { pick, question in
      var reply = pick.reply
      if let text = reply, !question.allowEmpty, !text.contains(where: { !$0.isWhitespace }) { reply = nil }
      let ids = pick.picks.filter(question.options.indices.contains).map { question.options[$0].id }
      return OrcaQuestionAnswer(
        questionID: question.id, optionIDs: question.multiple || reply == nil ? ids : [], other: reply)
    }
    return OrcaQuestionAnswer.valid(answers, for: questions) ? answers : nil
  }
}
