import Foundation

extension JSONValue {
  func nonemptyString(_ field: String) -> String? {
    self[field]?.stringValue?.nonEmpty
  }

  /// Reads the first non-blank harness identifier across wire aliases.
  func agentIdentifier(
    preferring fields: [String] = ["agent", "agentType", "agentKind", "provider", "harness", "backend"]
  ) -> String? {
    for field in fields {
      if let value = self[field]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.isEmpty
      {
        return value
      }
    }
    return nil
  }

  func entries<T>(_ field: String, _ parse: (JSONValue) -> T?) -> [T] {
    self[field]?.arrayValue?.compactMap(parse) ?? []
  }
}

/// Only a structured session ID can become the owning party of a dock.
public enum WorkerParty {
  public static func address(session: String) -> String? {
    guard (8...128).contains(session.utf8.count), !session.hasPrefix("term_"),
      !session.hasPrefix("structworker_"),
      session.utf8.allSatisfy({ byte in
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
          || byte == 45 || byte == 95
      })
    else { return nil }
    return "orca_session_id:" + session
  }
}

public struct WorkerDockPresence: Equatable, Sendable {
  public let revision: String
  public let open: Bool

  public init?(_ raw: JSONValue) {
    guard let revision = raw["revision"]?.stringValue, let open = raw["open"]?.boolValue else { return nil }
    self.revision = revision
    self.open = open
  }
}

public enum WorkerDockState: String, Sendable {
  case starting, running, waiting, saving, failed, unexpected, stopping, unavailable, idle, coordinator
  case needsYou = "needs-you"

  public var failure: Bool { self == .failed || self == .unexpected }
  /// Counted in the number of running Workers. One that waits, for a person or for anything else, is not.
  public var isAtWork: Bool { self == .running || self == .starting || self == .stopping }
}

public enum WorkerKind: String, Sendable {
  case worker, agent, command, workflow, monitor, unknown
}

public struct WorkerDockIdentity: Identifiable, Sendable, Equatable {
  public let id: String
  public let dispatchId: String
  public let kind: WorkerKind?
  public let state: WorkerDockState
  public let changedAt: Double?
  public let settlement: String?
  public let ownerActionsAvailable: Bool
  public let hasModel: Bool

  public init?(_ raw: JSONValue) {
    guard let id = raw.nonemptyString("id"), let dispatch = raw.nonemptyString("dispatchId"),
      let state = raw["state"]?.stringValue.flatMap(WorkerDockState.init)
    else { return nil }
    self.id = id
    dispatchId = dispatch
    kind = raw["kind"]?.stringValue.map { WorkerKind(rawValue: $0) ?? .unknown }
    self.state = state
    changedAt = raw["changedAt"]?.doubleValue
    settlement = raw.nonemptyString("settlement")
    ownerActionsAvailable = raw["ownerActionsAvailable"] == nil || raw["ownerActionsAvailable"] == true
    hasModel = raw["hasModel"] == true
  }
}

public struct WorkerDockEntry: Identifiable, Sendable, Equatable {
  public let id: String
  public let dispatchId: String
  public let source: String
  public let name: String
  public let title: String
  public let agent: String?
  public let model: String?
  public private(set) var kind: WorkerKind
  public private(set) var state: WorkerDockState
  public private(set) var changedAt: Double?
  public let startedAt: Double?
  public let reason: String?
  public let progressNote: String?
  public let progressUpdatedAt: Double?
  public private(set) var settlement: String?
  public let resultId: String?
  public let stoppable: Bool
  public private(set) var ownerActionsAvailable: Bool

  public var canStop: Bool {
    ownerActionsAvailable && stoppable && ![.failed, .stopping, .saving].contains(state)
      && settlement == nil
  }
  public var canClear: Bool { ownerActionsAvailable && state.failure && settlement != nil }

  public init?(_ raw: JSONValue) {
    guard let identity = WorkerDockIdentity(raw), let name = raw["name"]?.stringValue,
      let title = raw["title"]?.stringValue, let source = raw["source"]?.stringValue
    else { return nil }
    id = identity.id
    dispatchId = identity.dispatchId
    self.source = source
    self.name = name
    self.title = title
    agent = raw.agentIdentifier()
    model = raw.nonemptyString("model")
    kind = identity.kind ?? .worker
    state = identity.state
    changedAt = identity.changedAt
    startedAt = raw["startedAt"]?.doubleValue
    reason = raw.nonemptyString("reason")
    progressNote = raw.nonemptyString("progressNote")
    progressUpdatedAt = raw["progressUpdatedAt"]?.doubleValue
    settlement = identity.settlement
    resultId = raw.nonemptyString("resultId")
    stoppable = raw["stoppable"] == true
    ownerActionsAvailable = identity.ownerActionsAvailable
  }

  /// A detail window can lag the identity list. Never splice two dispatches or elevate ownership.
  fileprivate func updated(with identity: WorkerDockIdentity) -> Self? {
    guard identity.dispatchId == dispatchId, identity.id == id else { return nil }
    var row = self
    row.state = identity.state
    row.changedAt = identity.changedAt
    row.kind = identity.kind ?? kind
    row.settlement = identity.settlement ?? settlement
    row.ownerActionsAvailable = ownerActionsAvailable && identity.ownerActionsAvailable
    return row
  }
}

public struct WorkerDockElsewhere: Identifiable, Sendable, Equatable {
  public var id: String { source }
  public let source: String
  public let sessionId: String
  public let workspaceId: String?
  public let title: String?
  public let running: Int

  public init?(_ raw: JSONValue) {
    guard let source = raw.nonemptyString("source"), let session = raw.nonemptyString("sessionId"),
      let running = raw["running"]?.intValue, running >= 0
    else { return nil }
    self.source = source
    sessionId = session
    workspaceId = raw.nonemptyString("workspaceId")
    title = raw.nonemptyString("title")
    self.running = running
  }
}

public struct WorkerDockSnapshot: Equatable, Sendable {
  public let revision: Int
  public let currentOnly: Bool
  public let nextExpiry: Double?
  public let hasUnverifiedWorkers: Bool
  public let elsewhere: [WorkerDockElsewhere]
  public let relations: Bool
  public let hasUnverifiedElsewhere: Bool
  public let unavailable: Bool
  public let expired: Bool
  public let identities: [WorkerDockIdentity]
  public let rows: [WorkerDockEntry]
  public let anchor: String?

  public init?(_ raw: JSONValue) {
    guard let revision = raw["revision"]?.intValue, revision >= 0,
      raw["identities"]?.arrayValue != nil, raw["rows"]?.arrayValue != nil
    else { return nil }
    self.revision = revision
    currentOnly = raw["currentOnly"] == true
    nextExpiry = raw["nextExpiry"]?.doubleValue
    hasUnverifiedWorkers = raw["hasUnverifiedWorkers"] == true
    elsewhere = raw.entries("elsewhere", WorkerDockElsewhere.init)
    relations = raw["relations"] == true
    hasUnverifiedElsewhere = raw["hasUnverifiedElsewhere"] == true
    unavailable = raw["unavailable"] == true
    expired = raw["expired"] == true
    identities = raw.entries("identities", WorkerDockIdentity.init)
    rows = raw.entries("rows", WorkerDockEntry.init)
    anchor = raw.nonemptyString("anchor")
  }

  public func currentRows(cached: [WorkerDockEntry] = []) -> [WorkerDockEntry] {
    guard !unavailable, !expired else { return [] }
    var details: [String: WorkerDockEntry] = [:]
    for row in cached { details[row.id] = row }
    for row in rows { details[row.id] = row }
    return identities.compactMap { details.removeValue(forKey: $0.id)?.updated(with: $0) }
  }
}

public struct WorkerDockResult: Equatable, Sendable, Identifiable {
  public enum Outcome: String, Sendable { case succeeded, failed, stopped, unexpected }
  public let id: String
  public let dispatchId: String
  public let name: String
  public let title: String
  public let outcome: Outcome
  public let body: String
  public let report: Bool
  public let at: Double?
  public let settlement: String
  public let acknowledged: Bool
  public let ownerActionsAvailable: Bool
  public let workspaceId: String?

  public init?(_ raw: JSONValue) {
    guard let id = raw.nonemptyString("id"), let dispatch = raw.nonemptyString("dispatchId"),
      let outcome = raw["outcome"]?.stringValue.flatMap(Outcome.init),
      let body = raw["body"]?.stringValue, let settlement = raw.nonemptyString("settlement")
    else { return nil }
    self.id = id
    dispatchId = dispatch
    name = raw["name"]?.stringValue ?? ""
    title = raw["title"]?.stringValue ?? ""
    self.outcome = outcome
    self.body = body
    report = raw["report"] != false
    at = raw["at"]?.doubleValue
    self.settlement = settlement
    acknowledged = raw["acknowledged"] == true
    ownerActionsAvailable = raw["ownerActionsAvailable"] == nil || raw["ownerActionsAvailable"] == true
    workspaceId = raw.nonemptyString("workspaceId")
  }
}

/// A server that another host is paired with.
public struct OrcaPairedPeer: Sendable, Equatable {
  /// Its id in the registry of the host that answered. No other computer knows it by this.
  public let id: String
  /// Made from its public key, so it is the same everywhere. Older hosts leave it out.
  public let fingerprint: String?

  init?(_ id: String?, fingerprint: String?) {
    guard let id else { return nil }
    self.id = id
    self.fingerprint = fingerprint
  }
}

public enum WorkerPartyLocation: Sendable, Equatable {
  case chat(session: String, worktree: String)
  case terminal(handle: String, environment: OrcaPairedPeer?)
  case lost(kind: String?, pairedServer: OrcaPairedPeer?)

  public init?(_ result: JSONValue) {
    guard let location = result["location"] else { return nil }
    if location == .null {
      self = .lost(
        kind: result.nonemptyString("lost"),
        pairedServer: OrcaPairedPeer(
          result.nonemptyString("pairedServer"),
          fingerprint: result.nonemptyString("pairedServerFingerprint")))
    } else if location["kind"] == "chat", let session = location.nonemptyString("sessionId"),
      let worktree = location.nonemptyString("worktreeId")
    {
      self = .chat(session: session, worktree: worktree)
    } else if location["kind"] == "terminal", let handle = location.nonemptyString("handle") {
      self = .terminal(
        handle: handle,
        environment: OrcaPairedPeer(
          location.nonemptyString("environmentId"), fingerprint: location.nonemptyString("peerFingerprint")))
    } else {
      return nil
    }
  }
}
