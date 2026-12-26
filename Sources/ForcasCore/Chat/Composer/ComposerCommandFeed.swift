import Foundation
import OrcaProtocol

/// What one chat can run: its Agent's own list, filled up with the skills on the host's disk.
struct ComposerCommandState {
  /// Nil until the chat answered once. A failed read keeps what was there.
  var reported: [OrcaComposerCommand]?
  private(set) var scanned: [OrcaScannedSkill]?
  /// Goes with the next scan, so an unchanged host answers without its list.
  private(set) var snapshot: String?
  private(set) var agent: String?
  private(set) var epoch: UUID?
  /// The host can list the past chats of this chat's workspace, and there is a panel for them.
  var resumes = false
  /// The Agent still loads its own commands, so the list can grow.
  var isPending = false
  var failures = 0
  /// The connection whose host does not know the call. It is not asked again.
  var unsupported: UUID?
  /// Counts the lists that came with the stream. They are newer than the answer to a question before them.
  var pushes = 0
  /// Something changed during the running read.
  var isStale = false
  var reading: Task<Void, Never>?

  var entries: [OrcaComposerCommand] {
    OrcaComposerCatalog(agent: agent, reported: reported ?? [], scanned: scanned ?? [], resumes: resumes)
      .entries
  }

  /// Once the chat reports skills, a scan only adds the descriptions that are missing.
  var wantsScan: Bool {
    let skills = (reported ?? []).filter { $0.category == .skill }
    return skills.isEmpty || scanned == nil && skills.contains { $0.description == nil }
  }

  /// The names and sigils of one Agent mean nothing to another.
  @discardableResult
  mutating func adopt(_ next: String?, connection: UUID) -> Bool {
    guard agent != next || epoch != connection else { return false }
    agent = next
    epoch = connection
    reported = nil
    scanned = nil
    snapshot = nil
    isPending = false
    failures = 0
    resumes = false
    return true
  }

  mutating func install(_ scan: OrcaSkillScan) {
    guard let skills = scan.skills else { return }
    scanned = skills
    snapshot = scan.snapshot
  }
}

extension ForcasStore {
  /// The workspace of the open chat. Nil when it belongs to another host than this connection's.
  var chatWorkspace: OrcaWorkspace.Key? {
    let key: OrcaWorkspace.Key?
    if let guest {
      key = guest.workspace
    } else if navigation.sidebar == .bots {
      key = selectedBot?.folderKey
    } else {
      key = navigation.worktreeID
    }
    return key?.host == "local" ? key : nil
  }

  /// The Agent that will read the next message. Its commands are the ones to list.
  var commandAgent: String? { nextAgent?.target.agent ?? chatModelContext.agent }

  /// Reads what this chat can run: when it opens, when its menu does, and when Orca says that it changed.
  /// Callers that come during a read wait for the next one.
  public func loadCommands(for draft: ChatDraft) async {
    guard draft === activeDraft else { return }
    if draft.commandState.adopt(commandAgent, connection: connectionID) {
      draft.installCommands()
    }
    if let reading = draft.commandState.reading {
      draft.commandState.isStale = true
      await reading.value
      return
    }
    draft.showCommandProgress(isFirst: draft.commandState.reported == nil && draft.commands.isEmpty)
    // Closing the menu must not cancel a read that somebody else waits for.
    let task = Task { [weak self] in
      repeat {
        draft.commandState.isStale = false
        await self?.readCommands(for: draft)
      } while draft.commandState.isStale && self?.activeDraft === draft
      draft.commandState.reading = nil
      draft.showCommandProgress()
    }
    draft.commandState.reading = task
    await task.value
  }

  /// Keeps the list fresh while its menu is open. It ends with the caller's task.
  /// - Parameter pause: Between pending reads or the two retries after a transient failure.
  public func followCommands(for draft: ChatDraft, every pause: Duration = .seconds(10)) async {
    draft.commandState.failures = 0
    await loadCommands(for: draft)
    while !Task.isCancelled, draft === activeDraft {
      do { try await Task.sleep(for: pause, tolerance: pause / 10) } catch { return }
      if draft.commandState.isPending || (1...2).contains(draft.commandState.failures) {
        await loadCommands(for: draft)
      }
    }
  }

  private func readCommands(for draft: ChatDraft) async {
    guard let client = transport, let session = activeSessionId, activeDraft === draft, allowsChatActions
    else { return }
    let epoch = connectionID
    let picked = nextAgent?.target.agent
    let agent = commandAgent
    if draft.commandState.adopt(agent, connection: epoch) { draft.installCommands() }
    let pushes = draft.commandState.pushes
    let current = { [weak self] in
      guard let self else { return false }
      return draft === activeDraft && epoch == connectionID && activeSessionId == session
        && commandAgent == agent && nextAgent?.target.agent == picked
    }
    let capabilities = try? await connection.readCapabilities()
    guard current() else { return }
    draft.commandState.resumes = pastChatsFolder != nil && capabilities?.has(.agentHistory) == true
    // An older host would answer for the Agent that the chat is about to leave.
    let canAsk = picked == nil || capabilities?.has(.pickedAgentCommands) == true
    if canAsk, draft.commandState.unsupported != epoch {
      var fields: [String: JSONValue] = ["sessionId": .string(session)]
      if let picked { fields["pickedAgent"] = ["agent": .string(picked)] }
      do {
        let answer = try await client.call(
          method: "agentSession.commands", params: fields, timeoutSeconds: 15)
        guard current() else { return }
        if draft.commandState.pushes == pushes {
          let pending = answer["commandsPending"] == true
          // An inventory still being discovered can omit the list. A settled empty answer retires it.
          if answer["commands"] != nil || !pending {
            draft.commandState.reported = OrcaComposerCommand.parse(answer, agent: agent)
          }
          draft.commandState.isPending = pending
          draft.commandState.failures = 0
        }
      } catch {
        guard current() else { return }
        if draft.commandState.pushes == pushes {
          draft.commandState.isPending = false
          if (error as? OrcaRpcError)?.code == "method_not_found" {
            draft.commandState.unsupported = epoch
            draft.commandState.failures = 0
          } else {
            draft.commandState.failures += 1
          }
        }
      }
    }
    draft.installCommands()
    guard let agent, capabilities?.has(.compactSkills) == true, let folder = chatWorkspace,
      draft.commandState.wantsScan
    else { return }
    let known = draft.commandState.snapshot
    let answer = try? await client.call(
      method: "skills.discover",
      params: [
        "worktreeId": .string(folder.worktree), "agent": .string(agent), "compact": true,
        "afterSnapshotId": known.map(JSONValue.string) ?? .null
      ], timeoutSeconds: 30)
    guard current(), let answer else { return }
    draft.commandState.install(OrcaSkillScan(answer))
    draft.installCommands()
  }

  /// Stream frames carry the whole new list, or only say that there is one.
  func applyCommands(_ frame: JSONValue) {
    guard frame["commands"] != nil || frame["commandsChanged"] != nil else { return }
    let draft = activeDraft
    let agent = chatModelContext.agent
    switch OrcaCommandUpdate(frame: frame, agent: agent) {
    case .unchanged: return
    case .replace(let commands):
      // The chat's own Agent sent it. The menu lists what the next one can do.
      guard nextAgent == nil else { return }
      draft.commandState.adopt(agent, connection: connectionID)
      // A reset can clear the live list while a read is discovering the resting one.
      if frame["commands"] == .null && draft.commandState.reading != nil {
        draft.commandState.isStale = true
      }
      draft.commandState.reported = commands
      draft.commandState.pushes += 1
      draft.commandState.failures = 0
      draft.commandState.isPending = false
      draft.installCommands()
    case .reread: Task { [weak self] in await self?.loadCommands(for: draft) }
    }
  }
}
