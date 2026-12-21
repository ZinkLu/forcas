import OrcaProtocol

/// Numbers only disambiguate siblings. Callers always route by typed identity.
/// Reserve literal names first so an existing "Chat (1)" cannot collide with
/// the generated names of two other untitled chats.
public enum WorkspaceTitles {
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
