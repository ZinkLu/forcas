import Foundation
import OrcaProtocol

public enum ChatPrompt {
  /// Change display order only. Responses must carry the original, host-owned option ID.
  static func orderedApprovalOptions(_ options: [OrcaPromptOption]) -> [OrcaPromptOption] {
    let order = ["allow_once": 0, "allow_always": 1, "reject_once": 2, "reject_always": 3]
    return options.sorted { (order[$0.intent ?? ""] ?? 4) < (order[$1.intent ?? ""] ?? 4) }
  }

  public static func approvalLabel(_ option: OrcaPromptOption) -> String {
    switch option.intent {
    case "allow_once": "Allow Once"
    // Claude and Codex scope this grant to the session. It must never read as permanent.
    case "allow_always":
      option.label.localizedCaseInsensitiveContains("session") ? "Allow for Session" : "Always Allow"
    case "reject_once": "Deny"
    case "reject_always": "Always Deny"
    default: option.label
    }
  }

  /// A plan review keeps the host's own answers, such as "Approve plan" and "Keep planning".
  public static func approvalLabel(_ option: OrcaPromptOption, plan: Bool) -> String {
    plan && !option.label.isEmpty ? option.label : approvalLabel(option)
  }

  /// A question the user can answer holds the keyboard for its options or its text field, so the
  /// composer leaves the keyboard alone while one is on screen.
  public static func ownsFocus(_ row: ChatRow) -> Bool {
    guard row.actionable, row.item.annotation != .needsOrca, case .question = row.item.kind else {
      return false
    }
    return receipt(row.item) == nil && !row.item.detail.questions.isEmpty
  }

  public static func receipt(_ item: OrcaChatItem) -> String? {
    switch item.kind {
    case .approval(_, _, let options, let state, let selected):
      guard state != "pending" else { return nil }
      if state == "cancelled" { return "Cancelled" }
      if case .url(_, let completed) = item.detail.subject, state == "resolved", selected == "open" {
        return completed ? "Completed" : "Page opened"
      }
      if let option = options.first(where: { $0.id == selected }) {
        return "Selected · " + approvalLabel(option, plan: item.detail.approvalSubject == "plan")
      }
    case .question(_, let options, let state, let selected):
      guard state != "pending" else { return nil }
      if state == "cancelled" { return "Cancelled" }
      var labels: [String] = []
      for answer in item.detail.answers {
        guard let question = item.detail.questions.first(where: { $0.id == answer.questionID }) else {
          continue
        }
        labels += answer.optionIDs.compactMap { id in question.options.first(where: { $0.id == id })?.label }
        if let other = answer.other, !other.isEmpty { labels.append(other) }
      }
      if labels.isEmpty, let option = options.first(where: { $0.id == selected }) {
        labels.append(option.label)
      }
      if labels.isEmpty, let selected, let split = selected.firstIndex(of: ":"),
        let id = String(selected[..<split]).removingPercentEncoding,
        item.detail.questions.contains(where: { $0.acceptsText && $0.id == id }),
        let other = String(selected[selected.index(after: split)...]).removingPercentEncoding, !other.isEmpty
      {
        labels.append(other)
      }
      if !labels.isEmpty { return "Selected · " + labels.joined(separator: " · ") }
    default: return nil
    }
    return "Resolved"
  }
}
