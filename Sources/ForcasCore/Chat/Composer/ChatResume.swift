import Foundation
import Observation
import OrcaProtocol

/// The panel that `/resume` opens: past chats of the open chat's workspace and Agent.
@MainActor
@Observable
public final class ChatResume {
  public enum Phase: Equatable, Sendable { case loading, ready, failed }

  public var query: String
  public private(set) var phase = Phase.loading
  /// The row that is being opened. Nothing else opens meanwhile.
  public internal(set) var opening: OrcaPastChat.ID?
  /// Why the last one did not open. The panel stays, so another one can be tried.
  public internal(set) var problem: String?

  let agent: String
  let session: String
  private var chats: OrcaPastChats?
  /// A lost answer is asked for again under the same ids, so no second chat starts.
  @ObservationIgnored private var attempts: [OrcaPastChat.ID: (session: String, operation: String)] = [:]

  init(agent: String, session: String, query: String) {
    self.agent = agent
    self.session = session
    self.query = query
  }

  /// Newest first, without the open chat itself.
  public var rows: [OrcaPastChat] {
    chats?.rows(agent: agent, except: session, matching: query) ?? []
  }

  /// What stands in place of the rows.
  public var note: String? {
    guard rows.isEmpty else { return nil }
    guard let chats else { return phase == .failed ? "Couldn’t load past chats" : "Loading…" }
    return chats.rows(agent: agent, except: session).isEmpty
      ? "No past chats in this workspace" : "No matches"
  }

  func begin() { phase = .loading }

  func show(_ next: OrcaPastChats, isFresh: Bool) {
    if chats != next { chats = next }
    phase = isFresh ? .ready : .loading
  }

  /// Rows from an earlier scan stay.
  func fail() { phase = chats == nil ? .failed : .ready }

  func attempt(_ past: OrcaPastChat) -> (session: String, operation: String) {
    if let known = attempts[past.id] { return known }
    let next = (UUID().uuidString.lowercased(), CanonicalFingerprint.makeOperationId())
    attempts[past.id] = next
    return next
  }

  func settle(_ past: OrcaPastChat) { attempts[past.id] = nil }
}

public extension OrcaPastChat {
  /// When it was last used: `now`, `12m` or `2h` today, then `Yesterday`, `Dec 18`, or `Dec 2025`.
  func age(at now: Date = .now, in calendar: Calendar = .current) -> String? {
    guard let date = updatedAt else { return nil }
    if date > now || calendar.isDate(date, inSameDayAs: now) { return BotItemRow.age(date, at: now) }
    if let day = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: day) {
      return "Yesterday"
    }
    let style = Date.FormatStyle(
      locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone
    ).month(.abbreviated)
    let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
    return date.formatted(isThisYear ? style.day() : style.year())
  }
}

/// The last scan of each folder. A host's first one can take minutes.
struct PastChatScans {
  private var epoch: UUID?
  private var known: [String: OrcaPastChats] = [:]
  private var running: [String: Task<OrcaPastChats, any Error>] = [:]

  /// A new connection can reach another version of Orca, which opens other rows.
  mutating func begin(_ epoch: UUID) {
    guard self.epoch != epoch else { return }
    self = Self(epoch: epoch)
  }

  init(epoch: UUID? = nil) { self.epoch = epoch }

  func chats(in folder: String) -> OrcaPastChats? { known[folder] }
  func scan(of folder: String) -> Task<OrcaPastChats, any Error>? { running[folder] }

  mutating func start(_ folder: String, _ task: Task<OrcaPastChats, any Error>) { running[folder] = task }

  mutating func finish(_ folder: String, _ chats: OrcaPastChats?, during epoch: UUID) {
    guard self.epoch == epoch else { return }
    running[folder] = nil
    if let chats { known[folder] = chats }
  }
}

extension ForcasStore {
  /// The folder whose past chats this connection can list and open.
  var pastChatsFolder: String? {
    guard drawsPastChats, wsClient != nil, let folder = focusedWorkspace, folder.id.host == "local",
      let path = folder.path, !path.isEmpty
    else { return nil }
    return path
  }

  /// When the panel is unavailable, only an explicitly reported command or a picked skill goes out.
  /// - Returns: False for an ordinary message.
  @discardableResult
  public func openPastChats(from draft: ChatDraft) -> Bool {
    guard draft === activeDraft, let query = OrcaResumeText.query(draft.text),
      let word = draft.text.split(whereSeparator: \.isWhitespace).first,
      !draft.chosenSkills.contains(where: { $0.token == word }),
      draft.commandState.resumes
        || !currentCommandRows.contains(where: { $0.category == .command && $0.token == word })
    else { return false }
    guard pastChatsFolder != nil, let session = activeSessionId, let agent = chatModelContext.agent else {
      draft.actionError = "Past chats can’t be opened here."
      return true
    }
    draft.text = ""
    draft.dismissActionNotice()
    let panel = ChatResume(agent: agent, session: session, query: query)
    draft.pastChats = panel
    Task { [weak self] in await self?.loadPastChats(for: draft) }
    return true
  }

  public func closePastChats(of draft: ChatDraft) { draft.pastChats = nil }

  /// Shows what the last scan found, then what changed since.
  public func loadPastChats(for draft: ChatDraft) async {
    guard let panel = draft.pastChats, draft === activeDraft, let client = wsClient,
      let folder = pastChatsFolder
    else { return }
    panel.begin()
    let epoch = connectionID
    do {
      let capabilities = try await connection.readCapabilities()
      guard draft.pastChats === panel else { return }
      guard let history = AgentHistoryClient(client, capabilities: capabilities) else {
        draft.pastChats = nil
        draft.actionError = "Update Orca on this host to open past chats."
        return
      }
      pastChatScans.begin(epoch)
      let known = pastChatScans.chats(in: folder)
      if let known { panel.show(known, isFresh: false) }
      let scan: Task<OrcaPastChats, any Error>
      if let running = pastChatScans.scan(of: folder) {
        scan = running
      } else {
        // It goes on after the panel closes, so opening it again has the answer.
        scan = Task { [weak self] in
          let result: Result<OrcaPastChats, any Error>
          do {
            let next = try await history.chats(in: folder, after: known?.fingerprint)
            guard let chats = next ?? known else { throw OrcaRpcError.invalidResponse }
            result = .success(chats)
          } catch { result = .failure(error) }
          self?.pastChatScans.finish(folder, try? result.get(), during: epoch)
          return try result.get()
        }
        pastChatScans.start(folder, scan)
      }
      let chats = try await scan.value
      if draft.pastChats === panel { panel.show(chats, isFresh: true) }
    } catch {
      if draft.pastChats === panel { panel.fail() }
    }
  }

  /// Shows a past chat in place of the open one. It works while the open one runs.
  public func openPastChat(_ past: OrcaPastChat, from draft: ChatDraft) async {
    guard let panel = draft.pastChats, panel.opening == nil, draft === activeDraft, let client = wsClient,
      let folder = chatWorkspace
    else { return }
    panel.opening = past.id
    panel.problem = nil
    defer { panel.opening = nil }
    let epoch = connectionID
    let target: String
    do {
      let capabilities = try await connection.readCapabilities()
      guard let history = AgentHistoryClient(client, capabilities: capabilities) else {
        throw OrcaResumeFailure.other
      }
      switch past.route {
      case .reveal(let session):
        try await history.reveal(session)
        target = session
      case .resume:
        let ids = panel.attempt(past)
        try await history.resume(
          past, agent: panel.agent, worktree: folder.selector, session: ids.session,
          operation: ids.operation, permission: permission(in: folder))
        target = ids.session
      }
    } catch {
      let failure = OrcaResumeFailure(error)
      if failure != .unconfirmed { panel.settle(past) }
      guard case .owned(let session) = failure else {
        panel.problem = failure.text(agent: panel.agent)
        return
      }
      target = session
    }
    guard draft.pastChats === panel, draft === activeDraft, epoch == connectionID else { return }
    draft.pastChats = nil
    await showSibling(target, title: past.title, agent: panel.agent)
  }

  /// How careful the Bot of this folder is. Orca keeps it to the chats that the Bot starts itself.
  func permission(in folder: OrcaWorkspace.Key) -> OrcaPermissionMode? {
    bots.first { $0.folderKey == folder }?.permission
  }

  /// Replaces the open chat with another one of its workspace, which its list may not have yet.
  func showSibling(_ id: String, title: String, agent: String) async {
    guard let source = activeSessionId else { return }
    if let guest {
      chatRedirects.send((source, id))
      await visit(GuestChat(session: id, workspace: guest.workspace, agent: agent))
      return
    }
    let row = OrcaBotChatRow(
      id: id, title: title, lastActivityAt: Date().timeIntervalSince1970 * 1000, lastAsked: nil,
      lastSaid: nil, home: false, closed: false, agent: agent)
    if let bot = selectedBotId, navigation.sidebar == .bots {
      if !activeBotChats.contains(where: { $0.sessionID == id }) { activeBotChats.insert(row, at: 0) }
      outline.install(activeBotChats, botID: bot)
    } else if let key = navigation.worktreeID {
      if !navigation.projectChats.contains(where: { $0.id == id }) {
        navigation.currentTabs.append(.init(chat: row))
      }
      outline.install(navigation.currentTabs, tree: key)
    }
    chatRedirects.send((source, id))
    await selectChat(sessionId: id)
  }
}
