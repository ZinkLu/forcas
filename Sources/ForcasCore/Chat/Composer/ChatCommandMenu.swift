import Foundation
import OrcaProtocol

/// Session operations and local controls are layered over the Agent's open-ended text catalog.
/// The picker and submission must agree on which names Forcas owns.
struct ChatCommandMenu {
  enum Control: Equatable {
    case conversation(String)
    case fork
    case model, effort
    case interaction(String)
  }

  enum Action: Equatable {
    case control(Control)
    case compact
    case unavailable(String)
    case message(String)
  }

  private let reported: [OrcaComposerCommand]
  private var controls: [(row: OrcaComposerCommand, action: Action)] = []

  init(
    agent: String?, reported: [OrcaComposerCommand], session: OrcaModelCatalog?,
    canChoose: Bool, hasEfforts: Bool, canFork: Bool, agentCompact: Bool?, switching: Bool
  ) {
    self.reported = reported
    let names = switching ? nil : session?.conversationCommands
    for name in names ?? [] where name != "compact" {
      add(name, name == "clear" ? "Clear conversation context" : nil, .control(.conversation(name)))
    }
    if canChoose {
      add("model", "Choose a model", .control(.model))
      if hasEfforts { add("effort", "Choose reasoning effort", .control(.effort)) }
    }
    guard !switching else { return }
    if session?.options.interaction != nil {
      add("plan", "Switch to Plan mode", .control(.interaction("plan")))
      if agent == "codex" { add("default", "Switch to Build mode", .control(.interaction("default"))) }
    }
    if canFork {
      add("fork", "Fork from the latest reply", .control(.fork))
    }

    let compact = names?.contains("compact") ?? agentCompact
    let gemini = agent == "gemini" || agent == "antigravity"
    if compact == true {
      add(
        "compact", "Compact conversation context", .compact,
        hint: session?.compactInstructions == true ? "[instructions]" : nil)
    } else if gemini && !reported.contains(where: { $0.category == .command && $0.name == "compact" }) {
      // Gemini CLI's terminal and ACP catalogs differ. Only translate to an advertised command.
      if let compress = reported.first(where: { $0.category == .command && $0.name == "compress" }) {
        add(
          "compact", "Compact conversation context", .message("/compress"),
          unavailable: compress.unavailableReason)
      } else if compact == nil {
        // Mixed-version hosts may omit both capability fields. Ask the typed RPC, never the model.
        add("compact", "Compact conversation context", .compact)
      } else {
        let reason = "Unavailable. This Gemini session does not support compaction."
        add("compact", "Compact conversation context", .unavailable(reason), unavailable: reason)
      }
    }
  }

  private mutating func add(
    _ name: String, _ description: String?, _ action: Action, hint: String? = nil, unavailable: String? = nil
  ) {
    guard !controls.contains(where: { $0.row.name == name }) else { return }
    let row = OrcaComposerCommand(
      .command, name: name, description: description,
      argumentHint: hint, unavailableReason: unavailable)
    controls.append((row, action))
  }

  var entries: [OrcaComposerCommand] {
    guard !controls.isEmpty else { return reported }
    // Keep the host's wording and flags on a collision. A namesake skill is still a separate pick.
    let names = Set(controls.map { $0.row.name })
    let others = reported.filter { $0.isMCP || $0.category != .command || !names.contains($0.name) }
    let rows = controls.map { control in
      let original = reported.first { !$0.isMCP && $0.category == .command && $0.name == control.row.name }
      return original?.described(by: control.row.description, hint: control.row.argumentHint) ?? control.row
    }
    let split = others.first == OrcaComposerCatalog.resume ? 1 : 0
    return Array(others.prefix(split)) + rows + others.dropFirst(split)
  }

  func action(for text: String, skills: [OrcaComposerCommand] = []) -> Action {
    let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    guard let word = words.first, word.first == "/", !skills.contains(where: { $0.token == word })
    else { return .message(text) }
    let name = word.dropFirst().lowercased()
    let command = reported.first { $0.category == .command && $0.token == word }
    if let reason = command?.unavailableReason { return .unavailable(reason) }
    if command?.isMCP == true { return .message(text) }
    if let control = controls.first(where: { $0.row.token == word || ($0.row.name == name && command == nil) }
    ) {
      if let reason = control.row.unavailableReason { return .unavailable(reason) }
      // Only bare mode switches are local. For example, /plan <task> belongs to the Agent.
      if case .control(.interaction) = control.action, words.count > 1 { return .message(text) }
      if case .message = control.action, words.count > 1 {
        return .unavailable("This command takes no arguments.")
      }
      return control.action
    }
    if command == nil && ["clear", "compact", "fork"].contains(name) {
      return .unavailable("This command is unavailable for this chat.")
    }
    return .message(text)
  }
}

extension ForcasStore {
  /// A switch can be published by another client before the fresh menu has arrived.
  var currentCommandRows: [OrcaComposerCommand] {
    let draft = activeDraft
    // Read the observable rows even while the first catalog for this connection is pending.
    let rows = draft.commands
    let state = draft.commandState
    guard state.agent == commandAgent, state.epoch == connectionID else { return [] }
    return rows
  }

  var commandMenu: ChatCommandMenu {
    let models = shownModels
    let switching = nextAgent != nil
    let agent = commandAgent
    let owner = switching ? activeDraft.agentMenu.modelsAgent : models.agent
    let current = models.epoch == connectionID && (owner == nil || owner == agent)
    return ChatCommandMenu(
      agent: agent, reported: currentCommandRows, session: current && !switching ? models.catalog : nil,
      canChoose: current && models.canChoose,
      hasEfforts: models.row?.efforts.isEmpty == false,
      canFork: chatWorkspace != nil && followUps?.capabilities?.fork == true
        && ((current ? models.catalog?.forkSupported : nil) ?? followUps?.fork) == true,
      agentCompact: followUps?.compact,
      switching: switching)
  }

  public var composerCommands: [OrcaComposerCommand] { commandMenu.entries }
}
