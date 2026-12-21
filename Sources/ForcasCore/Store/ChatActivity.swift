import Foundation
import OrcaProtocol

/// A transcript record, not a suggested action. Only a reported outcome permits
/// past tense. Keep tool arguments out of the collapsed heading.
public struct ChatActivity: Sendable, Equatable {
  public typealias Status = OrcaToolStatus

  public enum Operation: Sendable, Equatable {
    case read, edit, write, command, web, computer
    case other(String)

    init(_ raw: String) {
      switch raw.lowercased() {
      case "read", "readfile", "read_file": self = .read
      case "edit", "editfile", "edit_file", "multiedit", "diff": self = .edit
      case "write", "writefile", "write_file": self = .write
      default:
        switch ChatPresentation.toolName(raw) {
        case "Computer use": self = .computer
        case "Web search": self = .web
        case "Editing files": self = .edit
        case "Running a command": self = .command
        case "Using a tool", "tool": self = .other("Tool")
        case let name: self = .other(name)
        }
      }
    }

    fileprivate var label: String {
      switch self {
      case .read: "File read"
      case .edit: "File edit"
      case .write: "File write"
      case .command: "Command"
      case .web: "Web search"
      case .computer: "Computer use"
      case .other(let name): name
      }
    }

    fileprivate func past(_ object: String) -> String {
      switch self {
      case .read: object + " read"
      case .edit: object + " edited"
      case .write: object + " written"
      default: label + " completed"
      }
    }
  }

  public struct Record: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let status: Status
    public let operation: Operation
    public let file: String?
    public let detail: String
    public let error: String?
    public private(set) var outputID: String?
    public private(set) var clipped = false
    public private(set) var rawOutput: String?
    public private(set) var isContext = false

    fileprivate init?(_ action: OrcaChatItem) {
      id = action.id
      if let event = ChatPresentation.browserEvent(action.kind) {
        title = event
        status = .completed
        operation = .computer
        file = nil
        detail = ""
        error = nil
        return
      }
      switch action.kind {
      case .reasoning(let text, _), .systemNote(let text):
        if case .reasoning = action.kind { title = "Reasoning" } else { title = "Status" }
        status = .completed
        operation = .other(title)
        file = nil
        detail = text
        error = nil
        isContext = true
        return
      default: break
      }
      guard case .toolCall(let name, let state, let input, let output) = action.kind else { return nil }
      let op = Operation(name)
      let status = action.toolStatus ?? Status(state)
      let file = Self.fileName(op, input)
      let label = op.label
      self.status = status
      self.operation = op
      self.file = file
      switch status {
      case .completed: title = file.map { op.past($0) } ?? label + " completed"
      case .running:
        switch op {
        case .read: title = "Reading " + (file ?? "file")
        case .edit: title = "Editing " + (file ?? "files")
        case .write: title = "Writing " + (file ?? "file")
        case .command: title = "Running a command"
        case .computer: title = "Using the computer"
        case .web: title = "Searching the web"
        default: title = label + " in progress"
        }
      case .failed: title = label + " failed" + (file.map { " · " + $0 } ?? "")
      case .stopped: title = label + " stopped" + (file.map { " · " + $0 } ?? "")
      case .other(let state): title = label + " · " + state
      }
      rawOutput = output
      let preview = output?.trimmingCharacters(in: .whitespacesAndNewlines)
      error = status == .failed && preview?.isEmpty == false ? preview : nil
      var lines: [String] = []
      if let input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        input != error, input != file || !title.contains(input)
      {
        lines.append(input)
      }
      if let preview, !preview.isEmpty, preview != error, preview != input, preview != title {
        lines.append(preview)
      }
      if case .tool(let metadata) = action.annotation {
        outputID = metadata.detailID
        clipped = metadata.clipped
        let facts = [metadata.exitCode.map { "Exit \($0)" }, metadata.duration.map { "\($0) ms" }].compactMap
        { $0 }
        if !facts.isEmpty { lines.append(facts.joined(separator: " · ")) }
      }
      detail = lines.joined(separator: "\n")
    }

    /// The wire summary can be a command, JSON, or the first 100 characters
    /// of an argument. Only promote an unambiguous filename to the heading.
    private static func fileName(_ operation: Operation, _ input: String?) -> String? {
      guard [.read, .edit, .write].contains(operation),
        let input, input.count < 100, !input.hasSuffix("/"),
        input.allSatisfy({ $0.isLetter || $0.isNumber || "./-_".contains($0) }),
        let leaf = input.split(separator: "/").last, !leaf.hasPrefix("."),
        leaf.contains("."), !leaf.hasSuffix(".")
      else { return nil }
      return String(leaf)
    }
  }

  public let records: [Record]
  public let title: String
  public let status: Status
  public let commonOperation: Operation?
  public let listsFiles: Bool
  /// Preserve distinct outcomes and nonempty previews. Older histories may
  /// contain a run of otherwise identical nameless entries with no preview.
  public var detailRecords: [Record] {
    var seen = Set<String>()
    let rows = records.filter { record in
      !record.detail.isEmpty || record.error != nil || record.clipped || seen.insert(record.title).inserted
    }
    if rows.count == 1, rows[0].detail.isEmpty, rows[0].error == nil, !rows[0].clipped,
      records.count == 1 || commonOperation != nil
    {
      return []
    }
    return rows
  }

  public init(_ items: [OrcaChatItem]) {
    self.records = items.compactMap(Record.init)
    let records = self.records.filter { !$0.isContext }
    let first = records.first
    let common = records.allSatisfy { $0.operation == first?.operation } ? first?.operation : nil
    commonOperation = common
    let done = records.allSatisfy { $0.status == .completed }
    let files = records.compactMap(\.file)
    listsFiles = common != nil && done && records.count > 1 && Set(files).count == records.count
    if let first, records.count == 1 {
      status = first.status
      title = first.title
    } else if done {
      status = .completed
      if let common, listsFiles {
        title = common.past("\(records.count) files")
      } else {
        title = (common.map { $0.label + " · " } ?? "") + "\(records.count) steps completed"
      }
    } else {
      let failed = records.filter { $0.status == .failed }.count
      let stopped = records.filter { $0.status == .stopped }.count
      let running = records.filter { $0.status == .running }.count
      let unknown = records.filter {
        if case .other = $0.status { return true }
        return false
      }.count
      var parts = ["\(records.count) steps"]
      if failed > 0 { parts.append("\(failed) failed") }
      if stopped > 0 { parts.append("\(stopped) stopped") }
      if let current = records.last(where: { $0.status == .running }) {
        parts.append(current.title)
        if running > 1 { parts.append("+\(running - 1) running") }
      }
      if unknown > 0 { parts.append("\(unknown) unconfirmed") }
      title = parts.joined(separator: " · ")
      if failed > 0 {
        status = .failed
      } else if running > 0 {
        status = .running
      } else if stopped > 0 {
        status = .stopped
      } else {
        status = .other("Status unknown")
      }
    }
  }
}
