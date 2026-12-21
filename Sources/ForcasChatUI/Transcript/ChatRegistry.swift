import Foundation
import OrcaProtocol

public struct ChatCardDescriptor: Sendable, Equatable {
  public let name: String
  public let title: String
  public let symbol: String
  public let known: Bool
  public let opensHost: Bool
  public init(_ name: String, _ title: String, _ symbol: String, opensHost: Bool = false, known: Bool = true)
  {
    self.name = name
    self.title = title
    self.symbol = symbol
    self.opensHost = opensHost
    self.known = known
  }
}

/// Names from NativeChatBotCardKind and the direct AgentJournalOrcaCardItem cases.
public enum ChatCardRegistry {
  public static let statusFields = [
    "botMemoryUpdated": "memoryUpdated", "connectorOffer": "connectorOffer",
    "botImportPlan": "importPlan", "botImportDone": "importDone", "botRequest": "botRequest",
    "googleSetup": "googleSetup", "composioSetup": "composioSetup", "botCreateOffer": "createOffer",
    "sentSessionRequest": "sentSessionRequest"
  ]
  public static let botKinds = Set(statusFields.values).union(["toolAdded", "webhook"])
  public static let descriptors: [ChatCardDescriptor] = [
    .init("memoryUpdated", "Memory updated", "brain"),
    .init("connectorOffer", "Connect", "cable.connector", opensHost: true),
    .init("importPlan", "Import plan", "square.and.arrow.down", opensHost: true),
    .init("importDone", "Import complete", "checkmark.circle"),
    .init("botRequest", "Request", "person.crop.circle.badge.questionmark", opensHost: true),
    .init("sentSessionRequest", "Sent", "arrow.up.forward", opensHost: true),
    .init("googleSetup", "Google setup", "key", opensHost: true),
    .init("composioSetup", "Composio setup", "link", opensHost: true),
    .init("createOffer", "New Bot", "plus.circle", opensHost: true),
    .init("toolAdded", "Tool added", "wrench", opensHost: true),
    .init("webhook", "Webhook", "link", opensHost: true),
    .init("agent-start", "Worker", "person.crop.circle"),
    .init("agent-handoff", "Hand off", "person.2"),
    .init("automation-saved", "Automation", "clock"),
    .init("wait-ended", "Wait ended", "clock.badge.checkmark"),
    .init("automation-run-not-started", "Couldn’t start", "exclamationmark.circle", opensHost: true),
    .init("bot-item-note", "Item", "checklist"),
    .init("automationRun", "Automation", "clock"),
    .init("automationResult", "Automation result", "clock.badge.checkmark"),
    .init("threadGoal", "Goal", "target"),
    .init("usageLimit", "Rate limit reached", "exclamationmark.circle", opensHost: true),
    .init("auth", "Sign in required", "key", opensHost: true),
    .init("botContext", "Context", "doc"),
    .init("tidyUp", "Memory", "brain"),
    .init("forkedFrom", "Forked from", "arrow.triangle.branch"),
    .init("tookOver", "Workspace", "folder"),
    .init("subagent", "Agent", "person"),
    .init("subagent-group", "Agents", "person.2"),
    .init("background-task", "Background task", "terminal"),
    .init("mail", "Agent mail", "person.crop.circle"),
    .init("pullRequest", "Pull request", "arrow.triangle.pull"),
    .init("tasks", "Tasks", "checklist")
  ]
  public static func resolve(_ name: String) -> ChatCardDescriptor {
    let aliases = [
      "notSignedIn": "auth", "usageLimitReached": "usageLimit",
      "tool-added": "toolAdded", "botItemNote": "bot-item-note", "automationSaved": "automation-saved",
      "waitEnded": "wait-ended", "automationRunNotStarted": "automation-run-not-started"
    ]
    let key = statusFields[name] ?? aliases[name] ?? name
    return descriptors.first { $0.name == key }
      ?? .init(name, "Orca", "rectangle.on.rectangle", opensHost: true, known: false)
  }
}

public enum ChatBlockRegistry {
  public enum Renderer: String, Sendable, Equatable {
    case user, assistant, thinking, tool, image, diff, approval, question, notice, card, turn, mail, tasks
  }
  public static let nativeBlocks: Set<String> = [
    "text", "tool-call", "tool-result", "image-ref", "subagent-group", "subagent", "background-task"
  ]
  public static let journalKinds: Set<String> = [
    "message", "tool-call", "diff", "approval", "question", "status", "turn", "agent-start", "agent-handoff",
    "automation-saved", "tool-added", "wait-ended", "automation-run-not-started", "bot-item-note"
  ]
  public static func resolve(_ item: OrcaChatItem) -> Renderer {
    if item.card != nil { return .card }
    switch item.annotation {
    case .turn: return .turn
    case .image: return .image
    default: break
    }
    switch item.kind {
    case .userMessage: return item.detail.agentSource == nil ? .user : .mail
    case .assistantMessage: return .assistant
    case .reasoning: return .thinking
    case .toolCall(let name, _, _, _):
      if item.acceptedTasks != nil { return .tasks }
      return name == "Diff" ? .diff : .tool
    case .approval: return .approval
    case .question: return .question
    case .diff: return .diff
    case .systemNote: return .notice
    }
  }
}

public struct ChatRow: Identifiable, Sendable, Equatable {
  public var id: String { item.id }
  public let item: OrcaChatItem
  public let actions: [OrcaChatItem]
  public let approvalTool: OrcaChatItem?
  public let images: [OrcaChatImage]
  public let actionable: Bool
  var directiveLimit = 8
  var workerReceipt: WorkerApprovalEntry?
  var subagentHead: SubagentHead?
  var agentItems: [BotItemNote.Entry] = []
  public init(
    item: OrcaChatItem, actions: [OrcaChatItem] = [], approvalTool: OrcaChatItem? = nil,
    images: [OrcaChatImage] = [], actionable: Bool = false
  ) {
    self.item = item
    self.actions = actions
    self.approvalTool = approvalTool
    self.images = images
    self.actionable = actionable
  }

  /// Separate reasoning, execution summaries and diffs without changing journal identities.
  public static func sections(_ rows: [ChatRow], dockedTaskID: String? = nil, workers: [SessionWorker] = [])
    -> [ChatRow]
  {
    var result: [ChatRow] = []
    var run: [OrcaChatItem] = []
    var images: [OrcaChatImage] = []
    var active: ChatBlockRegistry.Renderer?
    func flush() {
      guard let first = run.first else { return }
      result.append(ChatRow(item: first, actions: run, images: images))
      active = nil
      run = []
      images = []
    }
    var remaining: [String: Int] = [:]
    for row in rows {
      // A projected group ends at the host boundary, even if a hidden interrupt follows.
      if !row.actions.isEmpty { flush() }
      let items = row.actions.isEmpty ? [row.item] : row.actions
      // The host may roll reasoning and multiple tools into one row. The images
      // belong to its tools, not to the first reasoning fragment.
      var dependents = row.images
      let owner = items.first(where: { ChatBlockRegistry.resolve($0) == .tool })?.id ?? items.first?.id
      for item in items {
        let kind = ChatBlockRegistry.resolve(item)
        if case .image(let ref) = item.annotation, dependents.isEmpty { dependents = [ref] }
        let attachments = item.id == owner ? dependents : []
        let merge = kind == .tool
        if !merge || active != kind || run.last?.scope != item.scope { flush() }
        if item.id == dockedTaskID, kind == .tasks, attachments.isEmpty { continue }
        if merge {
          active = kind
          run.append(item)
          images.append(contentsOf: attachments)
        } else if let previous = result.last, previous.item.origin == item.origin,
          previous.item.scope == item.scope, kind == .image || kind == .user || kind == .mail,
          [.image, .user, .mail].contains(ChatBlockRegistry.resolve(previous.item)),
          kind == .image || ChatBlockRegistry.resolve(previous.item) == .image
        {
          let anchor = kind == .image ? previous.item : item
          result[result.count - 1] = ChatRow(item: anchor, images: previous.images + attachments)
        } else {
          result.append(
            ChatRow(
              item: item, approvalTool: row.approvalTool,
              images: attachments, actionable: row.actionable))
          if case .assistantMessage(let text, _) = item.kind {
            let limit = remaining[item.origin] ?? 8
            result[result.count - 1].directiveLimit = limit
            if limit > 0, text.contains("::orca-") {
              remaining[item.origin] = max(0, limit - ChatMarkdown.mountedCount(text))
            }
          }
        }
      }
    }
    flush()
    return AgentTranscript.apply(result, workers: workers)
  }
}

public struct ExecutionSummary: Equatable, Sendable {
  public let title: String
  public let running: Bool
  public let duration: Int
  private static func testInvocation(_ text: String?) -> Bool {
    guard let text else { return false }
    let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.contains(where: { ["||", ";", "|", "&"].contains($0) }) else { return false }
    let argv = words.drop(while: { $0.contains("=") || ["env", "command", "exec"].contains($0) })
    guard let command = argv.first else { return false }
    let program = (command as NSString).lastPathComponent
    if ["pytest", "vitest", "jest", "mocha", "rspec"].contains(program) { return true }
    if ["python", "python3"].contains(program) { return argv.dropFirst().starts(with: ["-m", "pytest"]) }
    let runners = [
      "swift", "xcodebuild", "make", "cargo", "go", "npm", "pnpm", "yarn", "bun", "deno", "gradle", "mvn"
    ]
    return runners.contains(program) && argv.dropFirst().contains("test")
  }

  public init(_ actions: [OrcaChatItem]) {
    var reads = 0
    var edits = 0
    var tests = 0
    var failures = 0
    var stopped = 0
    var active = false
    var elapsed = 0
    var other = 0
    for item in actions {
      guard case .toolCall(let name, let state, let input, _) = item.kind else { continue }
      if case .tool(let metadata) = item.annotation {
        elapsed += max(0, min(86_400_000, metadata.duration ?? 0))
      }
      if item.toolStatus == .running { active = true }
      if item.toolStatus == .failed { failures += 1 }
      if item.toolStatus == .stopped { stopped += 1 }
      switch name.lowercased() {
      case "read", "read_file", "readfile", "view_image": reads += 1
      case "edit", "write", "edit_file", "write_file", "apply_patch", "multiedit": edits += 1
      default:
        if Self.testInvocation(input) {
          if state == "completed" { tests += 1 }
        } else {
          other += 1
        }
      }
    }
    var labels = [active ? "Running" : "Summary"]
    if reads > 0 { labels.append("\(reads) read" + (reads == 1 ? "" : "s")) }
    if edits > 0 { labels.append("\(edits) edit" + (edits == 1 ? "" : "s")) }
    if other > 0 { labels.append("\(other) call" + (other == 1 ? "" : "s")) }
    if stopped > 0 { labels.append("\(stopped) stopped") }
    if failures > 0 {
      labels.append("\(failures) failed")
    } else if tests > 0 && !active && stopped == 0 {
      labels.append("Tests passed")
    }
    title = labels.joined(separator: " · ")
    duration = elapsed
    running = active
  }
}
