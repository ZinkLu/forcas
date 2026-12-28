import Foundation
import OrcaProtocol

/// Evidence belongs to a single draft/journal. Neither matching text nor a lost RPC
/// response establishes delivery. A queued handoff can rename the client operation.
struct ChatSubmissions {
  var echoes: [String: OrcaChatItem] = [:]
  private var records: [String: JSONValue] = [:]
  private var order: [String] = []
  private var epoch: String?
  private var floor: Int?
  private(set) var hidden = Set<String>()
  private(set) var aliases: [String: String] = [:]
  private(set) var problems: [String: String] = [:]

  static func status(_ row: JSONValue) -> String? {
    if ambiguous(row) { return "Delivery unconfirmed" }
    switch row["dispatchState"]?.stringValue {
    case "pending": return "Sending…"
    case "rejected", "failed", "refused", "cancelled": return "Not sent"
    // Orca has an `unknown` message too. The Agent just hasn’t repeated it yet.
    case "accepted", "unknown": return nil
    default: return "Delivery unconfirmed"
    }
  }

  static func ambiguous(_ row: JSONValue) -> Bool {
    let unknown: [String?] = [
      "durable_send_submission_missing", "agent_session_operation_unknown", "operation_unknown"
    ]
    return unknown.contains(row["reason"]?.stringValue) || unknown.contains(row["code"]?.stringValue)
      || unknown.contains(row["rejection"]?["code"]?.stringValue)
  }

  mutating func echo(_ row: OrcaChatItem, problem: String?) {
    echoes[row.id] = row
    problems[row.id] = problem
  }

  mutating func remove(_ key: String) {
    echoes[key] = nil
    problems[key] = nil
  }

  mutating func observe(_ payload: JSONValue, items: [OrcaChatItem], floor nextFloor: Int?) {
    if let next = payload["epoch"]?.stringValue ?? payload["cursor"]?["epoch"]?.stringValue {
      if let epoch, epoch != next { self = Self() }
      epoch = next
    }
    if let nextFloor, nextFloor != floor {
      floor = nextFloor
      echoes.removeAll()
      problems.removeAll()
      records.removeAll()
      order = []
      aliases = [:]
      hidden = []
    }
    for id in payload["removedItemIds"]?.stringArrayValue ?? [] { remove(id) }
    if !echoes.isEmpty {
      for item in items where item.revision >= 0 { echoes[item.id] = nil }
    }
    defer {
      // A provider can publish its own journal ID before the client-keyed row arrives.
      if !aliases.isEmpty {
        for item in items where item.revision >= 0 {
          if let key = aliases[item.id], key != item.id {
            echoes[key] = nil
            problems[item.id] = problems[key]
          }
        }
      }
    }
    guard let rows = payload["submissions"]?.arrayValue else { return }
    for row in rows {
      guard let id = row["clientMessageId"]?.stringValue else { continue }
      let key = "orca:" + id
      if let floor, (row["acceptedSequence"]?.intValue ?? 0) <= floor { continue }
      if let previous = records[key] {
        if !Self.ambiguous(previous),
          ["accepted", "rejected"].contains(previous["dispatchState"]?.stringValue)
            && ["pending", "unknown"].contains(row["dispatchState"]?.stringValue)
        {
          continue
        }
      } else {
        order.append(key)
      }
      records[key] = row
      let failed =
        Self.ambiguous(row)
        || ["refused", "rejected", "failed", "cancelled"].contains(row["dispatchState"]?.stringValue)
      if failed { echoes[key] = nil }
      problems[key] = Self.status(row)
      if let queued = row["queuedMessageId"]?.stringValue, queued != id {
        let old = "orca:" + queued
        if !failed, let echo = echoes[old], !items.contains(where: { $0.id == key }) {
          echoes[key] = OrcaChatItem(
            itemId: key, sequence: echo.sequence, revision: -1, observedAt: echo.observedAt,
            kind: echo.kind, blocks: echo.blocks, detail: echo.detail)
        }
        remove(old)
        hidden.insert(old)
      }
    }
    // Sort by original send time even when an earlier page arrived last.
    order.sort {
      (records[$0]?["submittedAt"]?.doubleValue ?? 0) < (records[$1]?["submittedAt"]?.doubleValue ?? 0)
    }
    var latest: [String: Double] = [:]
    for provider in aliases.keys { problems[provider] = nil }
    aliases = [:]
    for key in order.reversed() {
      guard let row = records[key] else { continue }
      if let provider = row["providerItemId"]?.stringValue { aliases[provider] = key }
      guard let fingerprint = row["payloadFingerprint"]?.stringValue, !fingerprint.isEmpty,
        row["dispatchState"] != "withdrawn", row["reason"] != "withdrawn",
        row["rejection"]?["kind"] != "cancelled"
      else { continue }
      if row["dispatchState"] == "rejected", let resolved = row["resolvedAt"]?.doubleValue,
        let later = latest[fingerprint], later >= resolved
      {
        hidden.insert(key)
        remove(key)
      }
      if let sent = row["sentAt"]?.doubleValue ?? row["submittedAt"]?.doubleValue {
        latest[fingerprint] = max(latest[fingerprint] ?? -.infinity, sent)
      }
    }
  }

  func permitsRewind(_ id: String) -> Bool {
    guard problems[id] == nil, echoes[id] == nil, !hidden.contains(id) else { return false }
    guard let record = records[id] else { return true }
    guard record["dispatchState"] == "accepted", let key = record["providerItemId"]?.stringValue
    else { return false }
    return key.hasPrefix("codex:") || key.hasPrefix("claude:")
  }

  func includingEchoes(_ rows: [OrcaChatItem]) -> [OrcaChatItem] {
    let journal = rows.filter { $0.revision >= 0 }
    let superseded = Set(journal.compactMap { aliases[$0.id] })
    let retained = echoes.values.filter { !superseded.contains($0.id) && !hidden.contains($0.id) }
    guard !retained.isEmpty else { return journal }
    return BotStatusReducer.sortChatItems(journal + retained)
  }
}
