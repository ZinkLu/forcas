import Foundation

/// What an Agent is doing right now, where the design has a moving icon for it. Exactly these seven.
public enum ActivityPhase: String, Sendable, CaseIterable {
  case thought, read, search, edit, execute, writing, compacting

  public var label: String {
    switch self {
    case .thought: "Thinking"
    case .read: "Reading"
    case .search: "Searching"
    case .edit: "Editing"
    case .execute: "Running"
    case .writing: "Writing"
    case .compacting: "Compacting"
    }
  }
}

/// One small step on the way to an answer.
public struct ActivityStep: Identifiable, Equatable, Sendable {
  public enum Kind: String, Sendable, CaseIterable {
    case thought, read, search, edit, run, web, mcp, subagent, tasks, text, compaction

    /// Nil for web, MCP, subagent and task steps. Their icon stays still while its background breathes.
    public var phase: ActivityPhase? {
      switch self {
      case .thought: .thought
      case .read: .read
      case .search: .search
      case .edit: .edit
      case .run: .execute
      case .text: .writing
      case .compaction: .compacting
      case .web, .mcp, .subagent, .tasks: nil
      }
    }

    init(tool name: String) {
      let word = name.trimmingCharacters(in: .whitespaces).lowercased()
      let plain = word.hasPrefix("functions.") ? String(word.dropFirst(10)) : word
      self = Self.tools.first { $0.names.contains(plain) }?.kind ?? .mcp
    }

    /// Orca's own names for the tools each Agent brings. Any other tool is shown by its name.
    private static let tools: [(kind: Self, names: Set<String>)] = [
      (.read, ["read", "read_file", "readfile", "view_file", "view_image", "viewimage", "open_image"]),
      (.search, ["search", "grep", "glob", "grep_search", "find_by_name", "list", "list_dir", "ls"]),
      (
        .edit,
        [
          "edit", "multiedit", "write", "str_replace", "apply_patch", "write_to_file", "write_file",
          "replace_file_content", "multi_replace_file_content", "edit_file", "notebookedit", "diff"
        ]
      ),
      (
        .run,
        [
          "bash", "shell", "powershell", "terminal", "execute", "exec", "local_shell", "run_command",
          "run_commands", "run_shell_command", "shell_command", "exec_command", "run_terminal_cmd",
          "run_terminal_command"
        ]
      ),
      (
        .web,
        [
          "webfetch", "web_fetch", "websearch", "web_search", "web search", "search_web", "read_url_content"
        ]
      ),
      (.subagent, ["task", "agent", "subagent", "spawn_agent", "invoke_subagent"]),
      (.tasks, ["todowrite", "update_plan", "update_steps"])
    ]
  }

  public enum State: Equatable, Sendable { case running, completed, failed, stopped }

  public let kind: Kind
  public internal(set) var state: State
  /// The newest record of this step. A task list keeps one step and replaces this.
  public internal(set) var item: OrcaChatItem
  /// Diffs of the file this step edited, and pictures it looked at.
  public internal(set) var details: [OrcaChatItem] = []
  /// A file name, a command, a search or a tool.
  public let subject: String?
  public let id: String
  let startedAt: Double
  var milliseconds = 0

  public var duration: Duration { .milliseconds(milliseconds) }

  /// `Editing ChatTranscript.swift`, without the time.
  public var runningLabel: String {
    let verb: String
    switch kind {
    case .web: verb = "Browsing"
    case .mcp: verb = "Using"
    case .subagent: verb = "Subagent"
    case .tasks: verb = "Tasks"
    default: verb = kind.phase?.label ?? ""
    }
    return [verb, kind == .text || kind == .thought ? nil : subject].compactMap { $0 }.joined(separator: " ")
  }

  /// Lines added and removed, when the whole diff is here.
  public var changes: (added: Int, removed: Int)? {
    var added = 0
    var removed = 0
    let diffs = (kind == .edit ? [item] : []) + details
    var seen = false
    for diff in diffs {
      guard case .toolCall(name: "Diff", _, _, let patch?) = diff.kind,
        case .tool(let tool) = diff.annotation
      else { continue }
      guard !tool.clipped else { return nil }
      seen = true
      for line in patch.split(separator: "\n") {
        if line.hasPrefix("+"), !line.hasPrefix("+++ ") { added += 1 }
        if line.hasPrefix("-"), !line.hasPrefix("--- ") { removed += 1 }
      }
    }
    return seen ? (added, removed) : nil
  }

  init(_ item: OrcaChatItem, kind: Kind, state: State) {
    self.item = item
    self.kind = kind
    self.state = state
    id = item.id
    startedAt = item.observedAt
    subject = Self.subject(item, kind)
    if case .tool(let tool) = item.annotation { milliseconds = min(86_400_000, max(0, tool.duration ?? 0)) }
  }

  private static func subject(_ item: OrcaChatItem, _ kind: Kind) -> String? {
    if kind == .tasks { return item.acceptedTasks?.current?.title }
    if case .diff(let path) = item.kind { return fileName(path) }
    guard case .toolCall(let name, _, let input, _) = item.kind else { return nil }
    let query: String?
    if case .tool(let tool) = item.annotation { query = tool.query } else { query = nil }
    switch kind {
    case .read, .edit: return input.map(fileName)
    case .search, .web: return query ?? input
    case .mcp: return name.components(separatedBy: "__").last?.nonEmpty ?? name
    default: return input?.split(whereSeparator: \.isNewline).first.map(String.init)
    }
  }

  static func fileName(_ path: String) -> String {
    let first = path.split(whereSeparator: \.isNewline).first.map(String.init) ?? path
    return first.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? first
  }

  /// A command is tried again when its program and first word match, whatever its flags.
  var attempt: String {
    guard kind == .run, let subject else { return kind.rawValue + ":" + (subject ?? id) }
    let words = subject.split(separator: " ").drop {
      $0.contains("=") || $0 == "env" || $0 == "command" || $0 == "exec"
    }
    return "run:" + words.filter { !$0.hasPrefix("-") }.prefix(2).joined(separator: " ")
  }
}

/// Steps in a row, folded into one strip.
public struct ActivityStack: Identifiable, Equatable, Sendable {
  /// Something under way that is not a step yet. It is in no count and no total.
  public enum Transient: Equatable, Sendable {
    /// Text still being written below the strip. The next step makes it a step; the end of the turn makes
    /// it the answer.
    case writing(OrcaChatItem)
    /// The host writes a record of a compaction only when it is over.
    case compacting
  }

  public static let mostIcons = 10

  public let steps: [ActivityStep]
  public let transient: Transient?
  /// A person ended the turn here.
  public let stopped: Bool

  /// The first step's id, so an opened strip stays open while it grows.
  public var id: String { steps.first?.id ?? "activity:compacting" }

  /// The one icon that moves.
  public var current: ActivityStep? {
    transient == nil ? steps.last { $0.state == .running } : nil
  }
  public var isRunning: Bool { transient != nil || current != nil }
  public var phase: ActivityPhase? {
    switch transient {
    case .writing: .writing
    case .compacting: .compacting
    case nil: current?.kind.phase
    }
  }

  public var icons: ArraySlice<ActivityStep> { steps.suffix(Self.mostIcons) }
  /// The number before the icons, as in `+14`.
  public var foldedCount: Int { max(0, steps.count - Self.mostIcons) }

  /// Steps that failed and were not done again successfully.
  public var failures: [ActivityStep] {
    steps.enumerated().filter { index, step in
      step.state == .failed
        && !steps[(index + 1)...].contains { $0.attempt == step.attempt && $0.state == .completed }
    }.map(\.element)
  }

  public var elapsed: Duration {
    let busy = steps.reduce(0) { $0 + $1.milliseconds }
    guard let first = steps.first?.startedAt, first > 0 else { return .milliseconds(busy) }
    let end = steps.map { $0.startedAt + Double($0.milliseconds) }.max() ?? first
    return .milliseconds(Int(min(86_400_000 * 7, max(0, end - first))))
  }

  /// The closed strip's words. While it runs, a view adds the running time after them.
  public var summary: String {
    switch transient {
    case .writing: return ActivityPhase.writing.label
    case .compacting: return ActivityPhase.compacting.label
    case nil: break
    }
    if let current { return current.runningLabel }
    let count = "\(steps.count) step" + (steps.count == 1 ? "" : "s")
    let time = Self.time(elapsed)
    if stopped { return ["Stopped", count, time].compactMap { $0 }.joined(separator: " · ") }
    let failed = failures.count
    if failed > 0 { return "\(failed) failed" }
    return [count, time].compactMap { $0 }.joined(separator: " · ")
  }

  /// `Thought 8s · Read 3 · Edited 1 · Ran 2`.
  public var totals: String {
    ActivityStep.Kind.allCases.compactMap { kind -> String? in
      let found = steps.filter { $0.kind == kind }
      guard !found.isEmpty else { return nil }
      switch kind {
      case .thought:
        let time = Self.time(.milliseconds(found.reduce(0) { $0 + $1.milliseconds }))
        return ["Thought", time].compactMap { $0 }.joined(separator: " ")
      case .read: return "Read \(found.count)"
      case .search: return "Searched \(found.count)"
      case .edit: return "Edited \(found.count)"
      case .run: return "Ran \(found.count)"
      case .web: return "Web \(found.count)"
      case .mcp: return "MCP \(found.count)"
      case .subagent: return "Subagents \(found.count)"
      case .tasks: return "Tasks"
      case .compaction: return "Compacted"
      case .text: return nil
      }
    }.joined(separator: " · ")
  }

  /// `42s` or `3m 12s`. Nil below one second, which says nothing.
  public static func time(_ duration: Duration) -> String? {
    let seconds = Int(duration.components.seconds)
    guard seconds > 0 else { return nil }
    guard seconds >= 60 else { return "\(seconds)s" }
    guard seconds >= 3600 else { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(seconds / 60 % 60)m"
  }

  /// `0:08`, for a step that is running.
  public static func clock(_ duration: Duration) -> String {
    let seconds = max(0, Int(duration.components.seconds))
    let tail = seconds % 60
    let padded = tail < 10 ? "0\(tail)" : "\(tail)"
    guard seconds >= 3600 else { return "\(seconds / 60):\(padded)" }
    let minutes = seconds / 60 % 60
    return "\(seconds / 3600):" + (minutes < 10 ? "0\(minutes)" : "\(minutes)") + ":\(padded)"
  }
}

/// A transcript in drawing order: strips of steps, and every record that stands on its own.
public enum ActivitySegment: Identifiable, Equatable, Sendable {
  case stack(ActivityStack)
  case item(OrcaChatItem)

  public var id: String {
    switch self {
    case .stack(let stack): "stack:" + stack.id
    case .item(let item): item.id
    }
  }

  /// - Parameters:
  ///   - items: Projected records in order, one block each, with results joined to their calls.
  ///   - working: The turn is running. A step left unfinished by an ended turn was stopped.
  public static func segments(_ items: [OrcaChatItem], working: Bool, compacting: Bool = false) -> [Self] {
    var builder = Builder(working: working)
    for item in items { builder.add(item) }
    return builder.finish(compacting: working && compacting)
  }

  private struct Builder {
    enum Role {
      case step(ActivityStep.Kind)
      case text, picture, silent, alone
    }

    let working: Bool
    var result: [ActivitySegment] = []
    var steps: [ActivityStep] = []
    /// Text after the last step. It is the answer, unless another step follows.
    var texts: [OrcaChatItem] = []

    init(working: Bool) { self.working = working }

    mutating func add(_ item: OrcaChatItem) {
      let role = Self.role(item)
      if case .silent = role { return }
      if let scope = steps.first?.item.scope, scope != item.scope { close(before: nil) }
      switch role {
      case .silent: break
      case .alone:
        close(before: item)
        result.append(.item(item))
      case .text:
        if steps.isEmpty { result.append(.item(item)) } else { texts.append(item) }
      case .picture:
        if texts.isEmpty, !steps.isEmpty {
          steps[steps.count - 1].details.append(item)
        } else {
          close(before: item)
          result.append(.item(item))
        }
      case .step(let kind): add(item, kind)
      }
    }

    private mutating func add(_ item: OrcaChatItem, _ kind: ActivityStep.Kind) {
      steps += texts.map { ActivityStep($0, kind: .text, state: .completed) }
      texts = []
      if kind == .tasks, let index = steps.firstIndex(where: { $0.kind == .tasks }) {
        steps[index].item = item
        steps[index].state = state(of: item)
        return
      }
      if kind == .edit, let paths = Self.diffPaths(item),
        let index = steps.lastIndex(where: { $0.kind == .edit && Self.edits($0, paths) })
      {
        steps[index].details.append(item)
        return
      }
      steps.append(ActivityStep(item, kind: kind, state: state(of: item)))
    }

    private func state(of item: OrcaChatItem) -> ActivityStep.State {
      let status: OrcaToolStatus?
      switch item.kind {
      case .reasoning(_, let streaming): status = streaming ? .running : .completed
      default: status = item.toolStatus
      }
      switch status {
      case .running: return working ? .running : .stopped
      case .failed: return .failed
      case .stopped: return .stopped
      case .completed, .other, nil: return .completed
      }
    }

    mutating func finish(compacting: Bool) -> [ActivitySegment] {
      var transient: ActivityStack.Transient?
      if compacting {
        transient = .compacting
      } else if working, let text = texts.last, case .assistantMessage(_, true) = text.kind {
        transient = .writing(text)
      }
      close(before: nil, transient: transient)
      return result
    }

    private mutating func close(before item: OrcaChatItem?, transient: ActivityStack.Transient? = nil) {
      if !steps.isEmpty || transient == .compacting {
        timeThoughts(until: texts.first ?? item)
        var stopped = steps.last?.state == .stopped
        if case .notice(.stopped) = item?.annotation { stopped = true }
        result.append(.stack(ActivityStack(steps: steps, transient: transient, stopped: stopped)))
      }
      result += texts.map(ActivitySegment.item)
      steps = []
      texts = []
    }

    /// A thought has no length of its own. It lasts until the next record.
    private mutating func timeThoughts(until item: OrcaChatItem?) {
      for index in steps.indices where steps[index].kind == .thought && steps[index].state != .running {
        let next = index + 1 < steps.count ? steps[index + 1].startedAt : item?.observedAt
        guard let next, steps[index].startedAt > 0, next > steps[index].startedAt else { continue }
        steps[index].milliseconds = Int(min(86_400_000, next - steps[index].startedAt))
      }
    }

    private static func role(_ item: OrcaChatItem) -> Role {
      if let card = item.card {
        return card.name == "subagent" || card.name == "subagent-group" ? .step(.subagent) : .alone
      }
      switch item.annotation {
      case .notice(.compacted): return .step(.compaction)
      // A plain line about what the Agent does next, like text between two tools.
      case .notice(.progress):
        if case .systemNote(let text) = item.kind { return text.isEmpty ? .silent : .text }
        return .alone
      case .image(let image): return image.origin == .viewed || image.origin == .tool ? .picture : .alone
      case .notice, .turn, .needsOrca, .compactCommand: return .alone
      case .plain, .tool: break
      }
      switch item.kind {
      case .reasoning: return .step(.thought)
      case .toolCall(let name, _, _, _): return .step(.init(tool: name))
      case .diff: return .step(.edit)
      case .assistantMessage(let text, _):
        // A preview is something to open, so the text that brings it is never folded away.
        return text.contains("::orca-visual{") ? .alone : .text
      case .systemNote(let text): return text.isEmpty ? .silent : .alone
      case .userMessage, .approval, .question: return .alone
      }
    }

    private static func diffPaths(_ item: OrcaChatItem) -> [String]? {
      switch item.kind {
      case .diff(let path): return [path]
      case .toolCall(name: "Diff", _, let paths, _):
        return paths?.split(whereSeparator: \.isNewline).map(String.init) ?? []
      default: return nil
      }
    }

    /// One path can be absolute and the other start at the workspace. A patch tool names no path.
    private static func edits(_ step: ActivityStep, _ paths: [String]) -> Bool {
      guard case .toolCall(let name, _, let input, _) = step.item.kind, name != "Diff" else { return false }
      guard let input, input.split(whereSeparator: \.isNewline).count == 1 else { return true }
      return paths.contains {
        $0 == input || input.hasSuffix("/" + $0) || $0.hasSuffix("/" + input)
      }
    }
  }
}
