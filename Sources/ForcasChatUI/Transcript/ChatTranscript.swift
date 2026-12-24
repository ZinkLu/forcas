import OrcaProtocol
import SwiftUI

/// A fresh request also scrolls when the same item is chosen a second time.
public struct ChatReveal: Equatable, Sendable {
  public enum Destination: Hashable, Sendable {
    case message(String)
    case approval(WorkerApprovalEntry.ID)
  }
  public let destination: Destination
  private let request = UUID()
  public init(_ destination: Destination) { self.destination = destination }
}

public extension EnvironmentValues {
  @Entry var chatReveal: ChatReveal?
}

public struct ChatTurnIndicator: Equatable, Sendable {
  public var working: Bool
  public var activity: String?
  public var start: Date?
  public var streamingItem: String?
  public var workers: String?
  public var tokens: Int?
  public var agent: String?
  public var roster: [ChatWorker] = []
  public var workerState = ChatWorkerState()
  public var suppressBotMarkers = true

  public init(
    working: Bool = false, activity: String? = nil, start: Date? = nil, streamingItem: String? = nil,
    workers: String? = nil, tokens: Int? = nil, agent: String? = nil
  ) {
    self.working = working
    self.activity = activity
    self.start = start
    self.streamingItem = streamingItem
    self.workers = workers
    self.tokens = tokens
    self.agent = agent
  }
}

/// Prepared projection inputs for the unified WebView `ChatCanvas`.
@MainActor
struct ChatTranscriptModel {
  let threads: SubagentThreads
  let turn: ChatTurnIndicator
  let callbacks: ChatCallbacks
  let canvas: CanvasProjection.Source
  let isCompact: Bool

  init(
    rows: [ChatRow], turn: ChatTurnIndicator = .init(), callbacks: ChatCallbacks = .init(),
    dockedTaskID: String? = nil, queue: QueuePresentation = .init([], transcript: false),
    queueActions: QueueActions = .init(), segments: [ActivitySegment]? = nil, isCompact: Bool = false
  ) {
    self.isCompact = isCompact
    let presented =
      turn.suppressBotMarkers
      ? rows.compactMap { BotAnswers.project($0, streamingItem: turn.streamingItem) } : rows
    let threads = SubagentThreads(
      ChatRow.sections(presented, dockedTaskID: dockedTaskID, workers: turn.workerState.sessions),
      roster: turn.workerState.subagents)
    self.threads = threads
    let orderedRows = WorkerApprovalTimeline.applying(turn.workerState.receipts, to: threads.conversation)
    var resolvedTurn = turn
    resolvedTurn.suppressBotMarkers = false
    self.turn = resolvedTurn
    self.callbacks = callbacks
    let resolvedSegments =
      segments ?? ActivitySegment.segments(presented.map(\.item), working: resolvedTurn.working)
    canvas = CanvasProjection.Source(
      segments: resolvedSegments, rows: orderedRows, turn: resolvedTurn, heads: threads.heads,
      queue: queue, queueActions: queueActions, callbacks: callbacks)
  }
}

public struct ChatTranscript: View {
  private let model: ChatTranscriptModel

  public init(
    rows: [ChatRow], turn: ChatTurnIndicator = .init(), callbacks: ChatCallbacks = .init(),
    dockedTaskID: String? = nil, queue: QueuePresentation = .init([], transcript: false),
    queueActions: QueueActions = .init(), segments: [ActivitySegment]? = nil, isCompact: Bool = false
  ) {
    model = ChatTranscriptModel(
      rows: rows, turn: turn, callbacks: callbacks, dockedTaskID: dockedTaskID,
      queue: queue, queueActions: queueActions, segments: segments, isCompact: isCompact)
  }

  public var body: some View {
    ChatLayout(model: model, transcriptID: nil, tailReady: true, composer: EmptyView())
  }

  /// Keeps the pooled WebView container above the composer identity boundary so switching sessions
  /// hands off cached pages in place while the composer resets cleanly per draft.
  public func composerDock<Content: View>(
    transcriptID: String? = nil, tailReady: Bool = true, canvasKey: String? = nil,
    @ViewBuilder content: () -> Content
  ) -> some View {
    ChatLayout(
      model: model, transcriptID: transcriptID, tailReady: tailReady, canvasKey: canvasKey,
      composer: content())
  }
}
