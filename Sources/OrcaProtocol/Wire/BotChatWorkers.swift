import Foundation

/// A child of a Bot chat, not an independently selectable chat tab.
public struct BotChatTreeWorker: Equatable, Identifiable, Sendable {
  public enum State: String, Sendable {
    case running, unreachable, done, failed
    case needsYou = "needs-you"
    case askingBot = "asking-bot"
  }
  public enum Note: String, Sendable {
    case handedOver = "handed-over"
    case fromClosedChat = "from-closed-chat"
    case automationTerminal = "automation-terminal"
  }
  public enum Whose: Equatable, Sendable {
    case owner
    case person(accountId: String, name: String)
  }
  public struct Run: Equatable, Sendable {
    public let automationId: String
    public let runId: String
  }

  public var id: String { key }
  public let key: String
  public let title: String
  public let branch: String?
  public let state: State
  public let startedAt: Double
  public let settledAt: Double?
  public let settledUndated: Bool
  public let worktreeId: String?
  public let placedWorktreeId: String?
  public let paneKey: String?
  public let note: Note?
  public let waitsOnBackground: Bool
  public let idle: Bool
  public let dispatchId: String?
  public let hostId: String?
  public let host: SessionWorker.Host?
  public let agent: String?
  public let summary: String?
  public let neverStarted: Bool
  public let run: Run?
  public let whose: Whose?

  public var cursorTime: Double { settledAt ?? startedAt }
  public var link: WorkerLink? {
    guard !neverStarted, let dispatchId else { return nil }
    return WorkerLink(dispatch: dispatchId)
  }

  public init?(_ raw: JSONValue) {
    guard let key = raw.nonemptyString("key"), let title = raw["title"]?.stringValue,
      let state = raw["state"]?.stringValue.flatMap(State.init),
      let start = raw["startedAt"]?.doubleValue, start.isFinite
    else { return nil }
    self.key = key
    self.title = title
    self.state = state
    branch = raw.nonemptyString("branch")
    startedAt = start
    settledAt = raw["settledAt"]?.doubleValue.flatMap { $0.isFinite ? $0 : nil }
    settledUndated = raw["settledUndated"] == true
    worktreeId = raw.nonemptyString("worktreeId")
    placedWorktreeId = raw.nonemptyString("placedWorktreeId")
    paneKey = raw.nonemptyString("paneKey")
    note = raw["note"]?.stringValue.flatMap(Note.init)
    waitsOnBackground = raw["waitsOnBackground"] == true
    idle = raw["idle"] == true
    dispatchId = raw.nonemptyString("dispatchId")
    hostId = raw.nonemptyString("hostId")
    host = raw["host"]?.stringValue.flatMap(SessionWorker.Host.init)
    agent = raw.nonemptyString("agent")
    summary = raw.nonemptyString("summary")
    neverStarted = raw["neverStarted"] == true
    if let job = raw["run"], let automation = job.nonemptyString("automationId"),
      let id = job.nonemptyString("runId")
    {
      run = Run(automationId: automation, runId: id)
    } else {
      run = nil
    }
    if raw["whose"] == "owner" {
      whose = .owner
    } else if let person = raw["whose"], let id = person.nonemptyString("accountId"),
      let name = person["name"]?.stringValue
    {
      whose = .person(accountId: id, name: name)
    } else {
      whose = nil
    }
  }
}

public struct BotChatWorkers: Equatable, Sendable {
  public let chatId: String
  public let running: [BotChatTreeWorker]
  public let finished: [BotChatTreeWorker]
  public let runningTotal: Int
  public let finishedTotal: Int
  public let failedTotal: Int
  public var isEmpty: Bool { runningTotal == 0 && finishedTotal == 0 }
  public var needsYou: Bool { running.contains { $0.state == .needsYou } }
  public var working: Bool {
    runningTotal > running.count || running.contains { $0.state == .running && !$0.idle }
  }

  public init(chatId: String, raw: JSONValue = .null, rooms: [JSONValue] = []) {
    self.chatId = chatId
    let group = [raw] + rooms
    var seen = Set<String>()
    let active = group.flatMap { $0.entries("running", BotChatTreeWorker.init) }
      .filter { seen.insert($0.id).inserted }
    running = active.filter { $0.state == .needsYou } + active.filter { $0.state != .needsYou }
    // Home receives all room activity, but only the room history that actually travelled with it.
    let home = raw.entries("finished", BotChatTreeWorker.init).filter { seen.insert($0.id).inserted }
    let moved = rooms.flatMap { $0.entries("finished", BotChatTreeWorker.init) }
      .filter { seen.insert($0.id).inserted }
    finished = (home + moved).sorted(by: Self.newer)
    let count = group.reduce(0) { sum, row in
      let advertised = max(0, row["runningTotal"]?.intValue ?? row["running"]?.arrayValue?.count ?? 0)
      return sum + min(Int.max - sum, advertised)
    }
    runningTotal = max(active.count, count)
    let total = max(home.count, raw["finishedTotal"]?.intValue ?? 0)
    finishedTotal = total + min(Int.max - total, moved.count)
    let failures = min(
      total, max(home.filter { $0.state == .failed }.count, raw["failedTotal"]?.intValue ?? 0))
    failedTotal = failures + min(Int.max - failures, moved.filter { $0.state == .failed }.count)
  }

  private static func newer(_ left: BotChatTreeWorker, _ right: BotChatTreeWorker) -> Bool {
    if left.cursorTime != right.cursorTime { return left.cursorTime > right.cursorTime }
    return right.key.utf16.lexicographicallyPrecedes(left.key.utf16)
  }

  public func mergedFinished(_ earlier: [BotChatTreeWorker]) -> [BotChatTreeWorker] {
    var seen = Set(running.map(\.key))
    return (finished + earlier).filter { seen.insert($0.id).inserted }.sorted(by: Self.newer)
  }

  public func readEarlier(
    botId: String, after: BotChatTreeWorker?, on client: any OrcaUnaryRpcTransport
  ) async throws -> [BotChatTreeWorker] {
    var fields: [String: JSONValue] = ["botId": .string(botId), "chatId": .string(chatId)]
    if let after {
      fields["finishedAfter"] = ["at": .double(after.cursorTime), "key": .string(after.key)]
    }
    let result = try await client.call(method: "bots.chatTree", params: fields, timeoutSeconds: 6)
    guard (result["botId"]?.stringValue ?? botId) == botId,
      let page = result["chats"]?.arrayValue?.first(where: { $0["chatId"]?.stringValue == chatId }),
      (page["botId"]?.stringValue ?? botId) == botId, page["finished"]?.arrayValue != nil
    else { throw OrcaRpcError.invalidResponse }
    return BotChatWorkers(chatId: chatId, raw: page).finished
  }
}
