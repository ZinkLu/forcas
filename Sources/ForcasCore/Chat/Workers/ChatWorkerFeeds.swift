import Foundation
import Observation
import OrcaProtocol

/// A visit only exists while a real chat surface is visible. Previews, cached drafts and hidden
/// workspaces never own a stream or a poll timer.
@MainActor
@Observable
public final class ChatWorkerFeeds {
  public let id = UUID()
  let visit: UUID
  let session: String
  let connection: UUID
  let party: String
  public let dock: WorkerDockFeed
  public let approvals = WorkerApprovalsFeed()
  public let sessionWorkers: SessionWorkersFeed
  public let questions = BotItemQuestions()
  public internal(set) var pending: Set<String> = []
  public internal(set) var rewinding = false
  public internal(set) var stoppingProvider = false
  public internal(set) var commandGeneration = 0

  init(
    visit: UUID, session: String, party: String, connection: UUID, client: any OrcaUnaryRpcTransport,
    seeds: WorkerDockSeeds
  ) {
    self.visit = visit
    self.session = session
    self.party = party
    self.connection = connection
    dock = WorkerDockFeed(party: party, client: client, seeds: seeds)
    sessionWorkers = SessionWorkersFeed(session: session, client: client)
    sessionWorkers.refresh()
    if let stream = client as? any OrcaStreamingRpcTransport {
      approvals.start(client: stream, party: party)
    }
  }

  func stop() {
    dock.stop()
    sessionWorkers.stop()
    questions.stop()
    approvals.stop()
  }
}

extension ChatSession {
  func observeWorkers(backgroundTasks raw: JSONValue?, roster: JSONValue?, newRow: Bool) {
    // The stream sends sparse updates, including batches with no journal edits.
    // A missing key retains the previous publication. An explicit null revokes it.
    if let raw {
      let next = raw == .null ? nil : BackgroundTaskState(raw)
      if backgroundTasks?.commandDetailsAvailable != next?.commandDetailsAvailable {
        workerFeeds?.commandGeneration &+= 1
      }
      if backgroundTasks != next { backgroundTasks = next }
      if !backgroundTasksKnown { backgroundTasksKnown = true }
      workerFeeds?.dock.observe(next?.workerDock)
    }
    if let roster {
      let next = roster.arrayValue?.compactMap(SubagentRosterEntry.init) ?? []
      if subagentRoster != next { subagentRoster = next }
    }
    if newRow { workerFeeds?.sessionWorkers.refresh(newRow: true) }
  }
}

extension ForcasStore {
  public var canObserveWorkers: Bool {
    chatReady && !workspaceSuspended && !transcriptOnly && historyProblem == nil
      && connectionStatus.isConnected
  }

  public func beginWorkerObservation(visit: UUID, for draft: ChatDraft) {
    guard draft === activeDraft, canObserveWorkers,
      let id = activeSessionId, let party = WorkerParty.address(session: id), let client = transport
    else { return }
    if let feeds = chat.workerFeeds {
      if feeds.visit == visit, feeds.connection == connectionID, feeds.session == id { return }
      feeds.stop()
    }
    if chat.workerDockSeeds.connection != connectionID {
      chat.workerDockSeeds = WorkerDockSeeds(connection: connectionID)
    }
    let feeds = ChatWorkerFeeds(
      visit: visit, session: id, party: party, connection: connectionID, client: client,
      seeds: chat.workerDockSeeds)
    chat.workerFeeds = feeds
    feeds.dock.observe(chat.backgroundTasks?.workerDock)
  }

  public func endWorkerObservation(visit: UUID) {
    guard chat.workerFeeds?.visit == visit else { return }
    chat.workerFeeds?.stop()
    chat.workerFeeds = nil
  }
}
