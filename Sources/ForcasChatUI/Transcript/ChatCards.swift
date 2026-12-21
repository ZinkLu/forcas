import Foundation
import OrcaProtocol
import SwiftUI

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
    case "bot-item-note", "tasks":
      for item in raw["entries"]?.arrayValue?.prefix(100) ?? [] {
        line(
          item["number"]?.intValue.map { "#\($0)" }, item["title"]?.stringValue, item["status"]?.stringValue,
          item["note"]?.stringValue ?? item["text"]?.stringValue)
      }
    case "automation-saved", "wait-ended", "automation-run-not-started":
      heading = raw["automation"]?["name"]?.stringValue ?? raw["run"]?["name"]?.stringValue ?? card.title
      line(raw["ending"]?.stringValue, raw["error"]?.stringValue)
    case "subagent", "subagent-group", "background-task":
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

struct ProtocolCard: View {
  let card: ChatCardContent
  let callbacks: ChatCallbacks
  @Environment(\.colorScheme) private var scheme
  @State private var expanded = false
  var body: some View {
    let glass = Glass(scheme)
    let summary = card.lines.joined(separator: "\n")
    let attention = ["usageLimit", "auth"].contains(card.descriptor.name)
    let task = ["subagent", "background-task"].contains(card.descriptor.name)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: card.descriptor.symbol).font(.chat(12))
          .foregroundStyle(attention ? glass.amber : glass.secondary)
        Text(card.title).font(.chat(11, medium: true)).foregroundStyle(glass.primary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        Spacer(minLength: 0)
        if let state = card.state {
          if ["running", "in_progress", "working"].contains(state) { ActivityDot(.working) }
          Text(state.capitalized).font(.chat(10)).lineLimit(1).foregroundStyle(
            state == "failed" || (state.hasPrefix("exit ") && state != "exit 0")
              ? glass.error : glass.secondary)
        }
        if card.descriptor.opensHost || task {
          Button(action: callbacks.openOrca) {
            HStack(spacing: 4) {
              Text(task ? "Open" : "Open in Orca")
              Image(systemName: "arrow.up.forward.square")
            }
            .font(.chat(10)).foregroundStyle(glass.secondary).fixedSize()
            .padding(.horizontal, 8).frame(height: 24).glassBox(glass.sheet, radius: 12, stroke: glass.strong)
          }.glassControl()
        }
        if !summary.isEmpty {
          Button {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) { expanded.toggle() }
          } label: {
            ChatChevron(expanded: expanded).frame(width: 16, height: 16)
          }.glassControl().foregroundStyle(glass.tertiary).accessibilityLabel(
            expanded ? "Collapse" : "Expand")
        }
      }
      if !summary.isEmpty {
        Text(summary).font(.chat(11)).foregroundStyle(glass.secondary).lineSpacing(3)
          .lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }.padding(.horizontal, 12).padding(.vertical, 8)
      .glassBox(
        attention ? glass.sheet : glass.sheetSubtle, radius: 12,
        stroke: attention ? glass.needsYouBorder : glass.subtle)
  }
}

struct ChatNotice: View {
  let text: String
  let annotation: OrcaChatAnnotation
  var open: (() -> Void)?
  var showDivider = false
  @Environment(\.colorScheme) private var scheme
  private var notice: OrcaChatNotice {
    if case .notice(let kind) = annotation { return kind }
    return .information
  }
  private var label: String {
    if !text.isEmpty { return text }
    switch notice {
    case .compacted: return "Context compacted"
    case .cleared: return "Context cleared"
    case .skipped: return "Compaction skipped"
    case .stopped: return "Stopped"
    case .failure: return "Turn failed"
    default: return ""
    }
  }
  var body: some View {
    let glass = Glass(scheme)
    if !label.isEmpty {
      let divider = showDivider || [.cleared, .compacted, .skipped].contains(notice)
      HStack(spacing: 8) {
        if divider {
          Rectangle().fill(glass.subtle).frame(minWidth: 8, maxWidth: .infinity).frame(height: 0.5)
            .layoutPriority(-1)
        }
        if notice == .failure || notice == .warning {
          Image(systemName: "exclamationmark.circle").foregroundStyle(
            notice == .failure ? glass.error : glass.warning)
        }
        ViewThatFits(in: .horizontal) {
          Text(verbatim: label).fixedSize()
          Text(verbatim: label).fixedSize(horizontal: false, vertical: true)
        }.textSelection(.enabled).layoutPriority(1)
        if divider {
          Rectangle().fill(glass.subtle).frame(minWidth: 8, maxWidth: .infinity).frame(height: 0.5)
            .layoutPriority(-1)
        }
        if let open, notice == .failure {
          Spacer(minLength: 0)
          Button("Open in Orca ↗", action: open).glassControl().fixedSize()
        }
      }.font(divider ? .chatMono(10) : .chat(11))
        .foregroundStyle(divider ? glass.tertiary : glass.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
  }
}
