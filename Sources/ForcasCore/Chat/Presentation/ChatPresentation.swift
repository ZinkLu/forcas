import Foundation
import OrcaProtocol

/// Tool arguments and internal control lines are never a bot's public activity label.
public enum ChatPresentation {
  public static func toolName(_ raw: String) -> String {
    let normalized = raw.lowercased()
    if normalized.contains("cua_repl") || normalized.contains("computer_use") { return "Computer use" }
    if normalized.contains("web__") || normalized.hasPrefix("web.") { return "Web search" }
    if normalized.contains("apply_patch") { return "Editing files" }
    if ["bash", "shell", "functions.exec", "exec_command", "terminal"].contains(normalized) {
      return "Running a command"
    }
    if normalized.hasPrefix("mcp__") || normalized.hasPrefix("functions.") { return "Using a tool" }
    guard !raw.isEmpty, raw.count <= 60,
      !raw.contains(where: { "{}[]()\n\t=\u{0022}".contains($0) }),
      UUID(uuidString: raw) == nil
    else { return "Using a tool" }
    return raw
  }

  /// Match only a standalone assistant control with the precise, quoted title syntax.
  /// Never strip embedded examples, fenced code, or the user's own text.
  public static func browserEvent(_ kind: OrcaChatItemKind) -> String? {
    guard case .assistantMessage(let text, _) = kind, text.utf8.count < 512 else { return nil }
    let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix = "::browser-complete{title=\""
    guard line.hasPrefix(prefix), line.hasSuffix("\"}"), !line.contains("\n") else { return nil }
    let title = line.dropFirst(prefix.count).dropLast(2)
    guard !title.isEmpty, !title.contains("\""), !title.contains("{"), !title.contains("}") else {
      return nil
    }
    return String(title)
  }

  public static func summary(lead: OrcaSessionStatus?, waiting: Int, paused: Bool, agent: String) -> String {
    if let lead, lead.status == .attention {
      if lead.awaitsApprovalTool != nil { return "Approval requested" }
      if lead.awaitsQuestionText != nil { return "Question waiting" }
      return "Response requested"
    }
    if waiting > 0 { return "\(waiting) item\(waiting == 1 ? "" : "s") waiting" }
    if let lead, lead.status == .working {
      if lead.stopping { return "Stopping…" }
      if let tool = lead.toolName {
        switch tool.lowercased() {
        case "read", "read_file": return "Reading files"
        case "edit", "write", "write_file": return "Editing files"
        default: return toolName(tool)
        }
      }
      return "Working…"
    }
    if paused { return "Paused" }
    if let outcome = lead?.turnOutcome {
      switch outcome {
      case .success: return "Completed"
      case .failure: return "Turn failed"
      case .cancellation, .interruption: return "Stopped"
      default: break
      }
    }
    return agent.isEmpty ? "Ready" : "\(agent.capitalized) · Ready"
  }

  public struct Row: Identifiable, Equatable, Sendable {
    public let item: OrcaChatItem
    public var id: String { item.id }
    public fileprivate(set) var actions: [OrcaChatItem]
    public fileprivate(set) var approvalTool: OrcaChatItem? = nil
    public fileprivate(set) var images: [OrcaChatImage] = []
    public var isGroup: Bool { actions.count > 1 }
    public var activityTitle: String {
      var names = Set<String>()
      for action in actions {
        if case .toolCall(let name, _, _, _) = action.kind { names.insert(toolName(name)) }
      }
      if names.count == 1, let single = names.first { return "\(single) · \(actions.count)" }
      return "\(actions.count) actions"
    }
    public var executing: Bool {
      actions.contains {
        guard case .toolCall(_, let state, _, _) = $0.kind else { return false }
        return ["running", "pending", "in_progress"].contains(state)
      }
    }
    public var failures: Int {
      actions.filter { $0.toolStatus == .failed }.count
    }
  }

  public static func rows(
    _ items: [OrcaChatItem], working: Bool? = nil, bot: Bool = false, aliases: [String: String] = [:]
  ) -> [Row] {
    var projection = ChatProjection()
    let entries = projection.project(items, bot: bot, working: working, aliases: aliases)
    var result: [Row] = []
    var run: [OrcaChatItem] = []
    var pendingNotes: [OrcaChatItem] = []
    var hasTool = false
    var scope: OrcaChatScope?
    var pictures: [OrcaChatImage] = []

    func flush() {
      if let first = run.first, hasTool {
        result.append(Row(item: first, actions: run, images: pictures))
      } else {
        result += run.map { Row(item: $0, actions: []) }
      }
      // A plain status line belongs inside a run only between two actions.
      result += pendingNotes.map { Row(item: $0, actions: []) }
      run = []
      pendingNotes = []
      hasTool = false
      pictures = []
    }

    for entry in entries {
      if entry.boundary {
        flush()
        continue
      }
      let item = entry.item
      if item.scope != scope {
        flush()
        scope = item.scope
      }
      var activity = browserEvent(item.kind) != nil
      var independent = false
      switch item.kind {
      case .toolCall(let name, _, _, _):
        activity = true
        independent = ["askuserquestion", "request_user_input", "ask_user"].contains(name.lowercased())
      case .reasoning(let text, let streaming):
        if text.isBlank { continue }
        if !(streaming && working != false) {
          if pendingNotes.isEmpty { run.append(item) } else { pendingNotes.append(item) }
          continue
        }
      case .systemNote(let text):
        if item.annotation == .notice(.progress), hasTool {
          if !text.isBlank { pendingNotes.append(item) }
          continue
        }
      case .assistantMessage(let text, _):
        if text.isBlank { continue }
      default: break
      }
      if independent { flush() }
      if activity {
        run += pendingNotes
        pendingNotes = []
        run.append(item)
        hasTool = true
        pictures.append(contentsOf: entry.images)
        if independent { flush() }
        continue
      }
      // Preserve the prompt identity and options. Remove only a matching
      // immediately preceding activity, never a whole group.
      var approvalTool: OrcaChatItem?
      if pictures.isEmpty, pendingNotes.isEmpty, let prior = run.last, asks(item, for: prior) {
        approvalTool = run.removeLast()
        hasTool = run.contains {
          if case .toolCall = $0.kind { return true }
          return browserEvent($0.kind) != nil
        }
      }
      flush()
      result.append(Row(item: item, actions: [], approvalTool: approvalTool, images: entry.images))
    }
    flush()
    return result
  }

  /// The same records as strips of steps, with every card, message and answer on its own between them.
  public static func segments(
    _ items: [OrcaChatItem], working: Bool, compacting: Bool = false, bot: Bool = false,
    aliases: [String: String] = [:]
  ) -> [ActivitySegment] {
    var asked: [OrcaChatScope: Int] = [:]
    for item in items {
      if case .question = item.kind { asked[item.scope, default: 0] += 1 }
    }
    var projection = ChatProjection()
    var parts: [[OrcaChatItem]] = [[]]
    func add(_ item: OrcaChatItem) { parts[parts.count - 1].append(item) }
    for entry in projection.project(items, bot: bot, working: working, aliases: aliases) {
      // Nothing after an interrupt continues a strip from before it.
      if entry.boundary {
        parts.append([])
        continue
      }
      let item = entry.item
      switch item.kind {
      case .reasoning(let text, let streaming) where text.isBlank && !(streaming && working): continue
      case .assistantMessage(let text, _) where text.isBlank: continue
      case .toolCall(let name, _, _, _):
        // Its card shows the same question. Orca leaves the call out too.
        let word = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if ["askuserquestion", "requestuserinput"].contains(word), item.toolStatus != .failed,
          let count = asked[item.scope], count > 0
        {
          asked[item.scope] = count - 1
          continue
        }
        add(item)
        for image in entry.images { add(item.part(OrcaChatBlock(.systemNote(text: ""), .image(image)))) }
      case .approval:
        // Nothing runs while Orca waits for the answer, and the card names the call.
        if let prior = parts.last?.last, asks(item, for: prior) { parts[parts.count - 1].removeLast() }
        add(item)
      default: add(item)
      }
    }
    return parts.enumerated().flatMap { index, part in
      let isLast = index == parts.count - 1
      return ActivitySegment.segments(part, working: working && isLast, compacting: compacting && isLast)
    }
  }

  /// This card waits for permission to run that call.
  private static func asks(_ card: OrcaChatItem, for call: OrcaChatItem) -> Bool {
    guard case .approval(let title, _, _, "pending", _) = card.kind,
      case .toolCall(let name, let state, _, _) = call.kind, !name.isEmpty
    else { return false }
    return ["running", "pending", "in_progress"].contains(state)
      && name.trimmingCharacters(in: .whitespacesAndNewlines)
        == title.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private extension String {
  var isBlank: Bool {
    allSatisfy(\.isWhitespace)
  }
}
