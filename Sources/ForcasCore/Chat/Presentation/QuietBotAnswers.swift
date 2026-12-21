import Foundation
import OrcaProtocol

/// Compute membership from the merged journal. A steer is a member, never a new opener.
struct QuietBotAnswers {
  private var membership: [String: String] = [:]
  private var hidden = Set<String>()

  static func words(_ text: String, streaming: Bool) -> String {
    OrcaChatText.words(text, streaming: streaming)
  }

  init(_ items: [OrcaChatItem], aliases: [String: String] = [:]) {
    var settled = Set<String>()
    var protected = Set<String>()
    var markerOnly = Set<String>()
    var prior: String?
    for row in items where row.scope.agent == nil {
      if row.scope.unknown || row.scope.thread {
        prior = nil
        continue
      }
      if row.detail.role == "user", !row.detail.noise { prior = row.id }
      if case .turn(let user, let state, let outcome) = row.annotation {
        if let opener = user ?? prior {
          membership[aliases[opener] ?? opener] = row.id
        }
        if state == "completed", outcome == nil || outcome == "success", row.detail.workedSeconds != nil {
          settled.insert(row.id)
        }
        prior = nil
      }
    }
    var current: String?
    for row in items {
      if row.scope.unknown || row.scope.thread { continue }
      if row.detail.noise { continue }
      if case .turn = row.annotation, row.scope.agent == nil { current = row.id }
      let human =
        row.fragments.contains {
          if case .userMessage = $0.kind { return true }
          return false
        }
        || (row.detail.role == "user"
          && !row.fragments.allSatisfy {
            if case .tool = $0.annotation { return true }
            return false
          })
      if let opener = membership[row.id] { current = opener }
      guard let key = row.scope.turn ?? membership[row.id] ?? current else { continue }
      membership[row.id] = key
      if human && !row.detail.automatic { protected.insert(key) }
      var prose: [String] = []
      for part in row.fragments {
        switch part.kind {
        case .diff, .approval, .question: protected.insert(key)
        case .toolCall(let name, let state, let summary, _):
          if name == "Diff" || (state != "running" && Self.createsPullRequest(part, summary: summary)) {
            protected.insert(key)
          }
        case .assistantMessage(let text, _) where row.scope.agent == nil:
          if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { prose.append(text) }
        default: break
        }
      }
      if !prose.isEmpty {
        if Self.words(prose.joined(separator: "\n\n"), streaming: false).isEmpty {
          markerOnly.insert(key)
        } else {
          markerOnly.remove(key)
        }
      }
    }
    hidden = markerOnly.intersection(settled).subtracting(protected)
  }

  func visible(_ item: OrcaChatItem) -> Bool {
    if item.detail.role == "user", item.detail.origin == "card-answer",
      item.card == nil || item.card?.name == "card-answer"
    {
      return false
    }
    guard let key = membership[item.origin], hidden.contains(key) else { return true }
    if item.card != nil { return item.card?.name != "card-answer" }
    return item.detail.role == "user" && item.detail.automatic && item.detail.origin != "card-answer"
  }

  static func fragments(_ row: OrcaChatItem, streaming: Bool) -> [OrcaChatItem] {
    var parts = row.fragments
    guard
      let index = parts.lastIndex(where: {
        if case .assistantMessage = $0.kind { return true }
        return false
      }), case .assistantMessage(let original, let live) = parts[index].kind
    else { return parts }
    let text = words(original, streaming: streaming && index == parts.count - 1)
    if text.isEmpty {
      parts.remove(at: index)
    } else if text != original {
      let part = parts[index]
      parts[index] = part.part(.init(.assistantMessage(text: text, isStreaming: live), part.annotation))
    }
    return parts
  }

  /// Ignore quoted examples, escaped separators, comments and heredoc bodies.
  private static func createsPullRequest(_ part: OrcaChatItem, summary: String?) -> Bool {
    let script: String
    if case .tool(let tool) = part.annotation {
      if let args = tool.command?.stringArrayValue {
        guard args.count >= 3,
          ["sh", "bash", "zsh", "ksh", "dash", "fish"].contains((args[0] as NSString).lastPathComponent),
          args[1].range(of: #"^-[a-zA-Z]*c$"#, options: .regularExpression) != nil
        else { return false }
        script = args[2]
      } else {
        script = tool.command?.stringValue ?? ""
      }
    } else {
      script = summary ?? ""
    }
    guard script.contains("create") else { return false }
    let here = #"<<-?[ \t]*(['"]?)(\w+)\1[^\n]*\n(?:(?:[\s\S]*?\n)?[ \t]*\2[ \t]*(?=\n|$)|[\s\S]*$)"#
    let quoted = #"'[^']*'|"(?:\\[\s\S]|[^"\\])*"|(?:^|(?<=[\s;&|(]))#[^\n]*|\\[\s\S]"#
    let code = script.replacingOccurrences(of: here, with: "<<", options: .regularExpression)
      .replacingOccurrences(of: "\\\n", with: "")
      .replacingOccurrences(of: quoted, with: "''", options: .regularExpression)
    let start = #"(?:^|[;&|({`\n]|\b(?:do|then|else)\s)\s*(?:(?:\w+=\S*|env|time|nohup|timeout\s+\S+)\s+)*"#
    return code.range(
      of: start + #"(?:gh\s+pr|glab\s+mr)\s+create(?=$|[\s;&|)])"#, options: .regularExpression) != nil
  }
}
