import Combine
import Foundation
import Observation
import OrcaProtocol

/// Owns the active chat session's timeline items, batched presentation projection,
/// live turn metadata, interactive request overlays, draft cache, and history/stream state.
@MainActor
@Observable
public final class ChatSession {
  public var activeSessionId: String? {
    didSet {
      if activeSessionId != oldValue {
        clearWorkerState()
        lastInstalledPage = nil
        drafts.select(activeSessionId)
        activeSessionChanged.send(activeSessionId)
      }
    }
  }
  public var chatItems: [OrcaChatItem] = [] {
    didSet {
      if !installingChatPage { lastInstalledPage = nil }
      schedulePresentedRowsUpdate()
    }
  }
  public private(set) var presentedRows: [ChatPresentation.Row] = []
  public internal(set) var liveTurn = ChatLiveTurn() {
    didSet {
      if oldValue.working != liveTurn.working {
        schedulePresentedRowsUpdate()
      }
    }
  }
  public internal(set) var backgroundTasks: BackgroundTaskState?
  public internal(set) var backgroundTasksKnown = false
  public internal(set) var subagentRoster: [SubagentRosterEntry] = []
  public internal(set) var workerFeeds: ChatWorkerFeeds?
  @ObservationIgnored var workerDockSeeds = WorkerDockSeeds()
  public internal(set) var journalEpoch: String?
  public internal(set) var submissionProblems: [String: String] = [:]
  internal var promptLocks: Set<PromptKey> = []
  internal var requests = ChatRequests() {
    didSet {
      if oldValue.rows != requests.rows { schedulePresentedRowsUpdate() }
    }
  }
  public internal(set) var chatReady = false {
    didSet {
      if oldValue != chatReady {
        if !chatReady { clearWorkerState() }
        chatReadyChanged.send(chatReady)
      }
    }
  }
  public internal(set) var historyProblem: String?
  public internal(set) var transcriptOnly = false
  public internal(set) var transcriptLimited = false
  public var isLoadingChat: Bool = false
  public var isSendingMessage: Bool = false

  @ObservationIgnored let chatReadyChanged = PassthroughSubject<Bool, Never>()
  @ObservationIgnored let activeSessionChanged = PassthroughSubject<String?, Never>()

  @ObservationIgnored var drafts = ChatDraftCache()
  @ObservationIgnored var batchWindow = ChatBatchWindow()
  @ObservationIgnored var lastInstalledPage: ChatPageFingerprint?
  @ObservationIgnored var installingChatPage = false
  @ObservationIgnored var liveRetry = ChatLiveRetry()
  @ObservationIgnored var historyRetries = true
  @ObservationIgnored var legacyHistory = false
  @ObservationIgnored var lastChatFailure: String?
  @ObservationIgnored var historyTask: Task<Void, Never>?
  @ObservationIgnored var olderTask: Task<JSONValue, any Error>?
  @ObservationIgnored var subscriptionTask: Task<Void, Never>?
  @ObservationIgnored var requestsTask: Task<Void, Never>?
  @ObservationIgnored var historyID = UUID()
  @ObservationIgnored var pendingSubscription: UUID?
  @ObservationIgnored var chatStreamId: String?
  @ObservationIgnored var seenUnavailable: UUID?
  @ObservationIgnored var seenInFlight: Set<String> = []
  @ObservationIgnored private var deferringPresentation = false
  @ObservationIgnored private var needsPresentation = false
  @ObservationIgnored var presentationRecomputeCount = 0
  @ObservationIgnored private var folded: (round: Int, compacting: Bool, segments: [ActivitySegment])?
  @ObservationIgnored var presentationContext: () -> (fence: Int, isBot: Bool) = { (1, false) }

  public init() {}

  public var activeDraft: ChatDraft { drafts.active }

  public func withBatchedPresentation(_ body: () -> Void) {
    let wasDeferring = deferringPresentation
    deferringPresentation = true
    defer {
      deferringPresentation = wasDeferring
      if !wasDeferring && needsPresentation {
        needsPresentation = false
        updatePresentedRows()
      }
    }
    body()
  }

  public func schedulePresentedRowsUpdate() {
    if deferringPresentation {
      needsPresentation = true
    } else {
      updatePresentedRows()
    }
  }

  public func updatePresentedRows() {
    ForcasSignposts.measure("chat.present") {
      presentationRecomputeCount &+= 1
      let context = presentationContext()
      if !promptLocks.isEmpty, let session = activeSessionId {
        let stale = promptLocks.filter { key in
          guard key.session == session, let item = chatItems.last(where: { $0.id == key.id }) else {
            return false
          }
          return key.fence != context.fence || item.revision > key.revision
            || (item.revision == key.revision && !item.isPendingPrompt)
        }
        if !stale.isEmpty { promptLocks.subtract(stale) }
      }
      presentedRows = ChatPresentation.rows(
        shownItems, working: liveTurn.working, bot: context.isBot,
        aliases: activeDraft.submissions.aliases)
    }
  }

  private var shownItems: [OrcaChatItem] {
    let hidden = activeDraft.queue.hidden.union(activeDraft.submissions.hidden)
    let visible = hidden.isEmpty ? chatItems : chatItems.filter { !hidden.contains($0.id) }
    return requests.overlay(visible)
  }

  /// The transcript as strips of steps and what stands between them. It changes together with
  /// `presentedRows`, and is worked out once for each change when a view asks.
  public func segments(compacting: Bool) -> [ActivitySegment] {
    _ = presentedRows
    if let folded, folded.round == presentationRecomputeCount, folded.compacting == compacting {
      return folded.segments
    }
    let segments = ChatPresentation.segments(
      shownItems, working: liveTurn.working, compacting: compacting, bot: presentationContext().isBot,
      aliases: activeDraft.submissions.aliases)
    folded = (presentationRecomputeCount, compacting, segments)
    return segments
  }

  private func clearWorkerState() {
    workerFeeds?.stop()
    workerFeeds = nil
    backgroundTasks = nil
    backgroundTasksKnown = false
    subagentRoster = []
    journalEpoch = nil
  }

  public func releaseTranscript() {
    legacyHistory = false
    lastChatFailure = nil
    if historyProblem != nil { historyProblem = nil }
    historyRetries = true
    liveRetry.succeeded()
    if transcriptOnly { transcriptOnly = false }
    if transcriptLimited { transcriptLimited = false }
  }

  public func blockStale(_ issue: String) {
    if chatReady { chatReady = false }
    if historyProblem != issue { historyProblem = issue }
  }

  public func resetDrafts() {
    drafts = ChatDraftCache()
  }

  public func clearTransientForDisconnect() {
    releaseTranscript()
    lastInstalledPage = nil
    batchWindow.reset()
    chatReady = false
    liveTurn = ChatLiveTurn()
    if !activeDraft.submitting { activeDraft.releaseDispatch() }
    activeDraft.followUps = nil
    activeDraft.followUpEpoch = nil
    activeDraft.pendingResponse = false
    historyID = UUID()
    historyTask?.cancel()
    historyTask = nil
    olderTask?.cancel()
    olderTask = nil
    subscriptionTask?.cancel()
    subscriptionTask = nil
    requestsTask?.cancel()
    requestsTask = nil
    isSendingMessage = false
    isLoadingChat = false
    chatStreamId = nil
    pendingSubscription = nil
  }

  public func stopObservation(unsubscribe: (String, String) -> Void) {
    releaseTranscript()
    lastInstalledPage = nil
    batchWindow.reset()
    chatReady = false
    liveTurn = ChatLiveTurn()
    if !activeDraft.submitting { activeDraft.releaseDispatch() }
    activeDraft.followUps = nil
    activeDraft.followUpEpoch = nil
    activeDraft.pendingResponse = false
    pendingSubscription = nil
    historyID = UUID()
    historyTask?.cancel()
    historyTask = nil
    olderTask?.cancel()
    olderTask = nil
    subscriptionTask?.cancel()
    subscriptionTask = nil
    if let stream = chatStreamId, let session = activeSessionId {
      unsubscribe(session, stream)
    }
    chatStreamId = nil
    isLoadingChat = false
    isSendingMessage = false
  }

  public func retire(resetFence: () -> Void) {
    if activeDraft.readingOffset != nil, activeDraft.history.head != nil {
      // Bound inactive chat memory. A page beyond this limit is available again on demand.
      activeDraft.history.saved = Array(chatItems.suffix(240))
      if chatItems.count > 240 {
        activeDraft.history = ChatHistoryWindow()
        activeDraft.readingOffset = nil
      }
    }
    activeSessionId = nil
    if !submissionProblems.isEmpty { submissionProblems.removeAll() }
    resetFence()
    chatItems = []
  }
}
