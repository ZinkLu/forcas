import Foundation

/// Successful TodoWrite and update_plan snapshots use different field names for the same list.
/// A valid empty list clears the dock. Malformed updates leave the previous snapshot in place.
public struct OrcaTaskList: Equatable, Sendable {
  public enum Source: String, Sendable {
    case todo = "todowrite"
    case plan = "update_plan"
  }
  public enum State: String, Sendable {
    case pending
    case active = "in_progress"
    case completed
  }

  public struct Entry: Equatable, Sendable {
    public let text: String
    public let activeForm: String?
    public let state: State
    public var title: String { state == .active ? activeForm ?? text : text }
  }

  public let source: Source
  public let shortened: Bool
  public let explanation: String?
  public let entries: [Entry]
  public var completed: Int { entries.filter { $0.state == .completed }.count }
  public var current: Entry? {
    entries.first(where: { $0.state == .active }) ?? entries.first(where: { $0.state == .pending })
  }

  public init?(name: String, input: JSONValue?, shortened: Bool = false) {
    self.shortened = shortened
    guard let source = Source(rawValue: name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    else { return nil }
    var value = input
    if let text = value?.stringValue {
      guard text.utf8.count <= 524_288 else { return nil }
      value = try? JSONValue.decode(from: text)
    }
    guard let rows = value?[source == .todo ? "todos" : "plan"]?.arrayValue else { return nil }
    func trimmed(_ field: JSONValue?) -> String? {
      field?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }
    self.source = source
    explanation = source == .plan ? trimmed(value?["explanation"]) : nil
    let parsed = rows.compactMap { row -> Entry? in
      guard let text = trimmed(row[source == .todo ? "content" : "step"]) else { return nil }
      let status = row["status"]?.stringValue ?? ""
      let state: State =
        status == "inProgress" && source == .plan ? .active : State(rawValue: status) ?? .pending
      return Entry(text: text, activeForm: source == .todo ? trimmed(row["activeForm"]) : nil, state: state)
    }
    guard rows.isEmpty || !parsed.isEmpty else { return nil }
    entries = parsed
  }
}

public extension OrcaChatItem {
  var acceptedTasks: OrcaTaskList? {
    guard case .toolCall(_, let state, _, _) = kind, !["error", "interrupted", "failed"].contains(state),
      case .tool(let info) = annotation, !info.result, (info.exitCode ?? 0) == 0
    else { return nil }
    return info.tasks
  }
}
