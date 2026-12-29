import Foundation
import OrcaProtocol

/// Only allowlisted presentation fields can reach a card. Do not dump a future provider's JSON.
public struct ChatCardContent: Equatable, Sendable {
  public let descriptor: ChatCardDescriptor
  public let title: String
  public let lines: [String]
  public let state: String?

  public init(_ card: OrcaChatCard, fallback: String? = nil) {
    let descriptor = ChatCardRegistry.resolve(card.name)
    self.descriptor = descriptor
    let raw = card.body
    var heading = card.title
    var details: [String] = []
    var status = card.state
    func line(_ fields: String?...) {
      let values = fields.compactMap { $0 }.filter { !$0.isEmpty }
      if !values.isEmpty { details.append(values.joined(separator: " · ")) }
    }
    switch descriptor.name {
    case "memoryUpdated":
      var stats: [String] = []
      for field in ["added", "removed", "topics"] {
        if let n = raw[field]?.arrayValue?.count, n > 0 { stats.append("\(n) \(field)") }
      }
      if let n = raw["otherChanges"]?.intValue, n > 0 { stats.append("\(n) other") }
      line(stats.joined(separator: " · "))
    case "connectorOffer":
      heading = raw["source"]?.stringValue?.capitalized
      line(raw["workspace"]?.stringValue)
      if raw["addAccess"] == true { status = "Add access" }
      if raw["signIn"] == true { status = "Sign in" }
    case "importPlan", "importDone":
      line(raw["app"]?.stringValue)
      for field in ["items", "created"] {
        for entry in raw[field]?.arrayValue?.prefix(40) ?? [] {
          line(
            entry["what"]?.stringValue, entry["to"]?.stringValue,
            entry["why"]?.stringValue ?? entry["detail"]?.stringValue)
        }
      }
      if let n = raw["paused"]?.intValue, n > 0 { line("\(n) paused") }
    case "botRequest":
      line(
        raw["toBotName"]?.stringValue, raw["client"]?["computer"]?.stringValue, raw["refusal"]?.stringValue)
    case "sentSessionRequest":
      heading = raw["recipient"]?.stringValue
      switch raw["purpose"]?.stringValue {
      case "question": status = "Question"
      case "handoff": status = "Handoff"
      default: break
      }
      line(raw["subject"]?.stringValue)
    case "createOffer":
      heading = raw["proposal"]?["name"]?.stringValue
      line(raw["proposal"]?["purpose"]?.stringValue, raw["proposal"]?["agent"]?.stringValue)
    case "agent-start", "agent-handoff":
      let sender = raw["worker"] ?? raw["agent"]
      heading = sender?["name"]?.stringValue ?? sender?["agent"]?.stringValue
      line(raw["task"]?.stringValue)
    case "threadGoal":
      heading = raw["goal"]?["objective"]?.stringValue ?? card.title
      status = raw["goal"]?["status"]?.stringValue ?? card.state
      if let used = raw["goal"]?["tokensUsed"]?.intValue {
        if let budget = raw["goal"]?["tokenBudget"]?.intValue {
          line("\(used) / \(budget) tokens")
        } else {
          line("\(used) tokens")
        }
      }
    case "bot-item-note":
      if let note = BotItemNote(card) {
        let list = note.isAgentOwnStatusNote ? note.statusItems : note.coalescedEntries
        for item in list {
          line("#\(item.number)", item.title, item.status, item.text)
        }
      } else {
        var seen = Set<String>()
        var deduped: [JSONValue] = []
        for item in (raw["entries"]?.arrayValue?.prefix(100) ?? []).reversed() {
          let uid = item["uid"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
          let key = uid ?? item["number"]?.intValue.map { "#\($0)" }
          if let key, !seen.insert(key).inserted { continue }
          deduped.append(item)
        }
        for item in deduped.reversed() {
          line(
            item["number"]?.intValue.map { "#\($0)" }, item["title"]?.stringValue,
            item["status"]?.stringValue, item["note"]?.stringValue ?? item["text"]?.stringValue)
        }
      }
    case "tasks":
      for item in raw["entries"]?.arrayValue?.prefix(100) ?? [] {
        line(
          item["number"]?.intValue.map { "#\($0)" }, item["title"]?.stringValue, item["status"]?.stringValue,
          item["note"]?.stringValue ?? item["text"]?.stringValue)
      }
    case "automation-saved", "wait-ended", "automation-run-not-started":
      heading = raw["automation"]?["name"]?.stringValue ?? raw["run"]?["name"]?.stringValue ?? card.title
      line(raw["ending"]?.stringValue, raw["error"]?.stringValue)
    case "subagent", "subagent-group", "background-task":
      if let limit = card.workflowLimit {
        status = "usage limit"
        line(limit.message)
      }
      // A tool's own output can contain arbitrary exit text. Only the host's one-line
      // background command summary records the exit code for this presentation.
      if descriptor.name == "background-task", raw["kind"] == "command",
        let id = raw["taskId"]?.stringValue, raw["parentToolUseId"]?.stringValue != id,
        let summary = (raw["summary"]?.stringValue ?? raw["error"]?.stringValue)?
          .trimmingCharacters(in: .whitespacesAndNewlines),
        let code = summary.lowercased().wholeMatch(of: #/[^\n]*\bexit code:? ?(-?\d+)\b[^\n]*/#),
        let value = Int(code.1)
      {
        status = "exit \(value)"
      }
      let tokenCount = raw["tokens"]?.intValue.flatMap { $0 >= 0 ? "\($0) tokens" : nil }
      line(raw["agentType"]?.stringValue, raw["model"]?.stringValue, raw["effort"]?.stringValue, tokenCount)
      if status == "working", let operation = raw["operation"]?["toolName"]?.stringValue {
        line(operation, raw["operation"]?["input"]?.stringValue)
      }
      line(raw["lastMessage"]?.stringValue, raw["summary"]?.stringValue, raw["error"]?.stringValue)
    case "usageLimit":
      line(raw["failure"]?["message"]?.stringValue)
      let resets = raw["failure"]?["usageLimit"]?["resetsAt"] ?? raw["resetsAt"]
      if let date = resets?.doubleValue, date > 0, date < 4_102_444_800_000 {
        line(
          "Resets " + Date(timeIntervalSince1970: date / 1000).formatted(date: .abbreviated, time: .shortened)
        )
      }
    case "forkedFrom":
      if raw["sourceMissing"] == true { line("Source unavailable") }
    case "auth":
      line(raw["provider"]?.stringValue)
    case "pullRequest":
      line(raw["state"]?.stringValue, raw["branch"]?.stringValue)
    default: break
    }
    let headline = [descriptor.title, heading].compactMap { $0 }.filter { !$0.isEmpty }
    title = headline.last == descriptor.title ? descriptor.title : headline.joined(separator: " · ")
    state = status
    if let detail = card.detail, !details.contains(where: { $0.contains(detail) }), detail != heading {
      line(detail)
    }
    if details.isEmpty, let fallback, fallback != card.name, fallback != heading,
      !["subagent", "subagent-group", "background-task"].contains(descriptor.name),
      fallback != descriptor.title,
      fallback != card.title
    {
      line(fallback)
    }
    if !descriptor.known, heading == nil && details.isEmpty { line(card.name) }
    lines = details
  }

  var forkLabel: String {
    if let source = lines.first, source.hasPrefix("Forked from ") { return source }
    if lines.isEmpty && title == descriptor.title { return "Forked from another chat" }
    return ([title] + lines).joined(separator: " · ")
  }
}
