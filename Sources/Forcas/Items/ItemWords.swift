import ForcasCore
import Foundation
import OrcaProtocol

/// The short lines about a Bot's items. Nothing here draws.
enum ItemWords {
  /// `Approval · 2 workers · PR #45 · 12m`
  static func facts(_ row: BotItemRow, at now: Date) -> String {
    ([row.wait].compactMap { $0 } + row.facts + [row.age(at: now)]).filter { !$0.isEmpty }
      .joined(separator: " · ")
  }

  /// `#12 · Needs You · Updated 12:41`
  static func hint(_ row: BotItemRow) -> String {
    var parts = ["#\(row.item.number)", row.item.status.label]
    if row.isSnoozed { parts.append("Snoozed") }
    if row.activity > .distantPast {
      let isToday = Calendar.current.isDateInToday(row.activity)
      parts.append(
        "Updated " + row.activity.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened))
    }
    return parts.joined(separator: " · ")
  }

  static func accessibilityValue(_ row: BotItemRow, at now: Date) -> String {
    var parts = [row.item.status.label]
    if row.isSnoozed { parts.append("Snoozed") }
    if let prompt = row.questionPrompt { parts.append(prompt) }
    let summary = facts(row, at: now)
    if !summary.isEmpty { parts.append(summary) }
    return parts.joined(separator: ", ")
  }

  static func name(_ author: BotItemTrace.Author, bot: String) -> String {
    switch author {
    case .you: "You"
    case .bot: bot
    case .orca: "Orca"
    }
  }

  /// One line of Activity without its age.
  static func fact(_ content: BotItemTrace.Content, bot: String) -> String {
    switch content {
    case .added(let author): "Added by " + name(author, bot: bot)
    case .moved(let status, _): status.label
    case .comment(let author, _): name(author, bot: bot)
    case .linked(let names): names.joined(separator: ", ") + " linked"
    case .worker(let title, let state):
      switch state {
      case nil: title + " started"
      case .completed: title + " finished"
      case .failed: title + " failed"
      case .stopped: title + " stopped"
      case .working, .unknown, .missing: title + " ended"
      }
    }
  }

  /// What someone wrote with it.
  static func text(_ content: BotItemTrace.Content) -> String? {
    switch content {
    case .comment(_, let text): text
    case .moved(_, let note): note
    case .added, .linked, .worker: nil
    }
  }

  static func state(_ state: BotItemPullRequest.State?) -> String? {
    switch state {
    case nil: nil
    case .open: "Open"
    case .draft: "Draft"
    case .merged: "Merged"
    case .closed: "Closed"
    }
  }
}
