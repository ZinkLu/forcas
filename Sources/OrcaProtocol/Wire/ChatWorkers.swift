import Foundation

/// A Worker of a chat, joined by its dispatch from the two places a host reports it: the dock says what it is
/// doing, the session list says where it runs. A Worker in a terminal and one in a chat look the same here.
public struct ChatWorker: Identifiable, Equatable, Sendable {
  public enum Surface: String, Sendable { case chat, terminal }

  public var id: String { dispatchId }
  public let dispatchId: String
  public let name: String
  public let title: String
  public let agent: String?
  public let model: String?
  public let state: WorkerDockState
  public let startedAt: Double?
  public let note: String?
  /// The Worker's own chat, when it has one. It opens at once, without asking the host where it is.
  public let chatSessionId: String?
  public let paneKey: String?
  public let worktreeId: String?
  /// Orca's id of the paired server it runs on. Nil on the chat's own host.
  public let environmentId: String?

  /// Nil until the session list names it.
  public var surface: Surface? { chatSessionId != nil ? .chat : paneKey != nil ? .terminal : nil }
  public var isRunning: Bool { Self.running.contains(state) }
  public var link: WorkerLink? { WorkerLink(dispatch: dispatchId) }

  static let running: Set<WorkerDockState> = [.running, .starting, .stopping]
}

/// The Workers menu and its number, which always agree.
public struct ChatWorkerRoster: Equatable, Sendable {
  public static let empty = Self(identities: [], entries: [], located: [])

  /// Oldest first, so a change of state never moves a row.
  public let workers: [ChatWorker]
  /// Workers at work. One that waits for a person or finished is not, and neither is a subagent, a command
  /// or a monitor.
  public let running: Int

  public var isVisible: Bool { running > 0 }
  /// Nil at zero, which hides the whole segment.
  public var badge: String? { Self.badge(running) }

  public static func badge(_ count: Int) -> String? { count <= 0 ? nil : count > 99 ? "99+" : "\(count)" }

  /// - Parameters:
  ///   - identities: Every row's state. `entries` can hold only part of a large dock.
  ///   - located: `orchestration.sessionWorkers`. Its `working` means only that the dispatch is open.
  public init(identities: [WorkerDockIdentity], entries: [WorkerDockEntry], located: [SessionWorker]) {
    let details = Dictionary(entries.map { ($0.dispatchId, $0) }, uniquingKeysWith: { _, last in last })
    let places = Dictionary(located.map { ($0.dispatchId, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    func worker(_ dispatch: String, _ kind: WorkerKind?, _ state: WorkerDockState) -> ChatWorker? {
      let entry = details[dispatch]
      guard (kind ?? entry?.kind ?? .worker) == .worker,
        ChatWorker.running.contains(state) || state == .unavailable, seen.insert(dispatch).inserted
      else { return nil }
      let place = places[dispatch]
      return ChatWorker(
        dispatchId: dispatch, name: entry?.name.nonEmpty ?? "Worker",
        title: entry?.title.nonEmpty ?? place?.title ?? "", agent: entry?.agent ?? place?.agent,
        model: entry?.model, state: state, startedAt: entry?.startedAt ?? place?.startedAt,
        note: entry?.progressNote ?? place?.progressNote, chatSessionId: place?.chatSessionId,
        paneKey: place?.paneKey, worktreeId: place?.worktreeId, environmentId: place?.hostEnvironmentId)
    }
    let found =
      identities.isEmpty
      ? entries.compactMap { worker($0.dispatchId, $0.kind, $0.state) }
      : identities.compactMap { worker($0.dispatchId, $0.kind, $0.state) }
    workers = found.sorted {
      ($0.startedAt ?? .infinity, $0.dispatchId) < ($1.startedAt ?? .infinity, $1.dispatchId)
    }
    running = workers.filter(\.isRunning).count
  }
}

/// A Worker's terminal or chat, as the host names it when it is about to close.
public enum WorkerSubject: Hashable, Sendable {
  case session(String)
  case pane(String)
  case terminal(String)

  var params: [String: JSONValue] {
    switch self {
    case .session(let id): ["sessionId": .string(id)]
    case .pane(let key): ["paneKey": .string(key)]
    case .terminal(let handle): ["terminal": .string(handle)]
    }
  }
}

/// Orca closes a finished Worker after about two minutes, unless someone keeps it open.
public enum WorkerClosing: Equatable, Sendable {
  /// Nothing closes it, or the host does not say.
  case never
  case kept
  /// It closes when its work is done. No time is set while it works.
  case whenDone
  case at(Date)

  init(_ reply: JSONValue) {
    guard let state = reply["autoClose"], let kept = state["kept"]?.boolValue else {
      self = .never
      return
    }
    if kept {
      self = .kept
    } else if let time = state["closesAt"]?.stringValue.flatMap(Self.date) {
      self = .at(time)
    } else {
      self = .whenDone
    }
  }

  /// Orca reads a temporary Worker every 15 seconds and any other every minute. The countdown runs locally.
  public var pollInterval: Duration {
    switch self {
    case .never, .kept: .seconds(60)
    case .whenDone, .at: .seconds(15)
    }
  }

  /// `1:46`, or nil when there is nothing to count down and Keep Open is hidden.
  public func countdown(at now: Date = .now) -> String? {
    guard case .at(let end) = self else { return nil }
    let seconds = max(0, Int(min(86_400, end.timeIntervalSince(now)).rounded(.up)))
    let tail = seconds % 60
    return "\(seconds / 60):" + (tail < 10 ? "0\(tail)" : "\(tail)")
  }

  private static func date(_ text: String) -> Date? {
    // Date.ISO8601FormatStyle takes either with or without fractions, never both.
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
      ?? (try? Date.ISO8601FormatStyle().parse(text))
  }
}

/// What a Worker wrote, for one that can no longer be opened. It is read only.
public struct WorkerRecord: Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case chat([OrcaChatItem])
    case terminal([String])
  }

  public let dispatchId: String
  public let content: Content
  /// Reads what came after this record.
  public let cursor: String?
  /// Earlier output was left out.
  public let isPartial: Bool
  public let warnings: [String]

  init?(_ raw: JSONValue) {
    guard let dispatch = raw.nonemptyString("dispatchId") else { return nil }
    dispatchId = dispatch
    warnings = raw["warnings"]?.stringArrayValue ?? []
    switch raw["source"]?.stringValue {
    case "transcript":
      guard let page = raw["transcript"], let messages = page["messages"]?.arrayValue else { return nil }
      content = .chat(messages.enumerated().compactMap { Self.item($0.element, at: $0.offset) })
      cursor = raw.nonemptyString("cursor") ?? page.nonemptyString("nextCursor")
      isPartial = page["limited"]?.boolValue ?? false
    case "terminal":
      guard let screen = raw["terminal"], let rows = screen["tail"]?.stringArrayValue else { return nil }
      content = .terminal(rows)
      cursor = raw.nonemptyString("cursor") ?? screen.nonemptyString("nextCursor")
      isPartial = screen["truncated"]?.boolValue == true || screen["limited"]?.boolValue == true
    default: return nil
    }
  }

  /// A provider's message holds the same blocks as a chat's journal.
  private static func item(_ message: JSONValue, at index: Int) -> OrcaChatItem? {
    guard let id = message.nonemptyString("id"), let role = message["role"], let blocks = message["blocks"]
    else { return nil }
    var body: [String: JSONValue] = ["kind": "message", "role": role, "blocks": blocks]
    for field in ["state", "from", "command"] { body[field] = message[field] }
    return OrcaChatItem.parse([
      "itemId": .string(id), "sequence": .int(Int64(index)), "observedAt": message["timestamp"] ?? .int(0),
      "body": .object(body)
    ])
  }
}

/// One dispatch of a whole host, for the number on the notch.
public struct FleetWorker: Equatable, Sendable {
  public let dispatchId: String
  public let isChat: Bool
  /// Nil for a row another host owns. That host counts it.
  let isWorking: Bool?

  /// It works, on a host that still hears from it, and waits for nobody.
  public var isRunning: Bool { isWorking == true }

  init?(_ raw: JSONValue) {
    guard let dispatch = raw.nonemptyString("dispatchId") else { return nil }
    dispatchId = dispatch
    let handle = raw["agentTerminalHandle"]?.stringValue ?? ""
    isChat = handle.hasPrefix("structworker_") || handle.hasPrefix("orca_session_id:")
    guard let projection = raw["projection"], projection.objectValue != nil else {
      isWorking = nil
      return
    }
    let stage = projection["stage"]
    let asks = projection["attention"]?["categories"]?.stringArrayValue ?? []
    let ended = ["succeeded", "failed", "stopped", "abandoned"].contains(raw["workerState"]?.stringValue)
    isWorking =
      !ended && ["pending", "dispatched"].contains(raw["dispatchStatus"]?.stringValue)
      && projection["liveness"]?["verdict"] == "live" && stage?["backgroundWait"]?.objectValue == nil
      && !asks.contains("input") && !asks.contains("approval")
      && ["working", "unknown"].contains(stage?["activity"]?.stringValue)
  }

  /// Two hosts can name one dispatch: the one that runs it and the one that asked for it.
  public static func merge(_ hosts: [[Self]]) -> [Self] {
    var order: [String] = []
    var rows: [String: Self] = [:]
    for row in hosts.joined() {
      if let known = rows[row.dispatchId] {
        if known.isWorking == nil { rows[row.dispatchId] = row }
      } else {
        order.append(row.dispatchId)
        rows[row.dispatchId] = row
      }
    }
    return order.compactMap { rows[$0] }
  }
}
