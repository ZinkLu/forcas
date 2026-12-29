import OrcaProtocol

/// A list may still describe the previous name after a write or a status push. Keep its
/// other changes, including closes. A matching or different new title ends the override.
struct PendingChatNames {
  private var edits: [String: (before: Set<String?>, saved: String)] = [:]
  var isEmpty: Bool { edits.isEmpty }

  mutating func remember(_ names: [String: String], in rows: some Sequence<OrcaBotChatRow>) {
    for row in rows where !row.home {
      guard let name = names[row.sessionID], name != row.title else { continue }
      var previous = edits[row.sessionID]?.before ?? []
      previous.insert(row.title)
      previous.remove(name)
      edits[row.sessionID] = (previous, name)
    }
  }

  mutating func corrections(for rows: some Sequence<OrcaBotChatRow>) -> [String: String] {
    var names: [String: String] = [:]
    for row in rows {
      guard let edit = edits[row.sessionID] else { continue }
      if edit.before.contains(row.title) {
        names[row.sessionID] = edit.saved
      } else {
        edits[row.sessionID] = nil
      }
    }
    return names
  }
}

/// Numbers only disambiguate siblings. Callers always route by typed identity.
/// Reserve literal names first so an existing "Chat (1)" cannot collide with
/// the generated names of two other untitled chats.
public enum WorkspaceTitles {
  static func applying(_ names: [String: String], to rows: [OrcaBotChatRow]) -> [OrcaBotChatRow] {
    guard !names.isEmpty else { return rows }
    var updated = rows
    for (index, row) in rows.enumerated() where !row.home {
      if let name = names[row.sessionID], name != row.title { updated[index].title = name }
    }
    return updated
  }

  static func applying(_ names: [String: String], to tabs: [OrcaWorkspaceTab]) -> [OrcaWorkspaceTab] {
    guard !names.isEmpty else { return tabs }
    var updated = tabs
    for (index, tab) in tabs.enumerated() {
      guard var row = tab.chat, let name = names[row.sessionID], name != row.title else { continue }
      row.title = name
      updated[index] = .init(chat: row, active: tab.isActive)
    }
    return updated
  }

  public static func chats(_ rows: [OrcaBotChatRow]) -> [String: String] {
    distinct(rows, title: \.displayTitle)
  }

  public static func tabs(_ rows: [OrcaWorkspaceTab]) -> [OrcaWorkspaceTab.Key: String] {
    distinct(rows, title: \.title)
  }

  private static func distinct<Row: Identifiable>(_ rows: [Row], title: KeyPath<Row, String>) -> [Row.ID:
    String]
  {
    let names = rows.map { $0[keyPath: title] }
    let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
    var reserved = Set(names)
    var next: [String: Int] = [:]
    var result: [Row.ID: String] = [:]
    for (row, name) in zip(rows, names) {
      guard counts[name, default: 0] > 1 else {
        result[row.id] = name
        continue
      }
      var n = next[name, default: 1]
      while !reserved.insert("\(name) (\(n))").inserted { n += 1 }
      result[row.id] = "\(name) (\(n))"
      next[name] = n + 1
    }
    return result
  }
}
