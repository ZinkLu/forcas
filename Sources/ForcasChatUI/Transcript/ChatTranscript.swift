import AppKit
import OrcaProtocol
import QuartzCore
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

extension EnvironmentValues {
  /// The chat stands in a small panel.
  @Entry var isCompactChat = false
  @Entry var transcriptReader: TranscriptReader?
}

public struct ChatTurnIndicator: Equatable, Sendable {
  public var working: Bool
  public var activity: String?
  public var start: Date?
  public var streamingItem: String?
  public var workers: String?
  public var tokens: Int?
  public var roster: [ChatWorker] = []
  public var workerState = ChatWorkerState()
  public var append: InkAppend?
  public var suppressBotMarkers = true
  public init(
    working: Bool = false, activity: String? = nil, start: Date? = nil, streamingItem: String? = nil,
    workers: String? = nil, tokens: Int? = nil
  ) {
    self.working = working
    self.activity = activity
    self.start = start
    self.streamingItem = streamingItem
    self.workers = workers
    self.tokens = tokens
  }
}

/// Only a change in reading position may suspend following. Content growth
/// (including a just-decoded image) must not look like an upward user scroll.
struct TranscriptAnchor {
  private(set) var following = true
  private(set) var positioned = false
  private var last: CGRect?
  private var viewport: CGFloat = 0
  private(set) var nearTop = false
  private(set) var jump = false
  /// The last correction came from new content alone, so the view may move there smoothly.
  private(set) var glides = false

  static var snap: Transaction {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    return transaction
  }

  var needsSnap: Bool { following && (last?.maxY ?? 0) > viewport + 4 }

  mutating func beginReading() {
    if !positioned {
      positioned = true
      following = false
      jump = (last?.maxY ?? 0) > viewport + 48
    }
  }

  mutating func resume() {
    following = true
    jump = false
  }

  /// Something above the end is about to grow, and it has to stay where it is.
  mutating func release() {
    if positioned { following = false }
  }

  mutating func observe(_ frame: CGRect, height: CGFloat, interacting: Bool) -> Bool {
    nearTop = false
    guard height > 0 else { return false }
    defer {
      last = frame
      viewport = height
    }
    let distance = frame.maxY - height
    if interacting { beginReading() }
    if distance <= 4 { positioned = true }
    guard let last else { return following && !positioned && !interacting }
    let resized = abs(height - viewport) > 0.5 || abs(frame.height - last.height) > 0.5
    if resized {
      glides =
        positioned && abs(height - viewport) <= 0.5 && abs(frame.width - last.width) <= 0.5
        && frame.height > last.height
    }
    // The reader can move up on the very frame that the tail grows or the editor wraps.
    if interacting {
      if frame.minY > last.minY + 0.5 && distance > 4 {
        following = false
        nearTop = frame.minY >= -600
      } else if frame.minY < last.minY && distance <= 4 {
        following = true
      }
    }
    jump = !following && distance > 48
    return (!positioned || resized) && following && !interacting && distance > 4
  }
}

/// The row's top may be partially clipped. Keep its pixel offset instead of
/// snapping the oldest loaded row to the viewport when a prefix arrives.
@MainActor
final class TranscriptReader: NSObject {
  var frames: [String: CGRect] = [:]
  var prior: [(String, CGRect)] = []
  var requested: String?
  var onRelease: () -> Void = {}
  weak var scroll: NSScrollView?
  private var visualOffset: CGPoint?
  private var clock: CADisplayLink?
  private var pending: (() -> Void)?
  private var glider: CADisplayLink?
  private var frame: CFTimeInterval?
  /// AppKit keeps whole pixels, so this carries the fraction.
  private var position: CGFloat = 0
  private var put: CGFloat?

  /// Merge geometry updates into one correction on the next display frame.
  func scheduleSnap(_ action: @escaping () -> Void) {
    guard visualOffset == nil else { return }
    pending = action
    guard clock == nil else { return }
    guard let screen = scroll?.window?.screen ?? NSScreen.main else {
      applySnap()
      return
    }
    let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
    clock = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func tick(_ link: CADisplayLink) {
    if clock === link { applySnap() }
  }

  func applySnap() {
    let action = pending
    clearSnap()
    if let action { withTransaction(TranscriptAnchor.snap, action) }
  }

  /// Leaves the view where it is.
  func cancelSnap() {
    clearSnap()
    stopGliding()
  }

  /// Let go of the end of the chat, so what is about to open stays under the pointer.
  func release() {
    cancelSnap()
    onRelease()
  }

  private func clearSnap() {
    clock?.invalidate()
    clock = nil
    pending = nil
  }

  /// The way a view moves in one frame towards `end`, never more than a page behind it.
  static func step(from: CGFloat, to end: CGFloat, page: CGFloat, elapsed: Double) -> CGFloat {
    let share = 1 - exp(-min(0.05, max(0, elapsed)) / 0.08)
    let next = max(from + (end - from) * share, end - page)
    return end - next < 0.5 ? end : next
  }

  /// Follow the end of the chat smoothly. False: there is nothing to move yet.
  func glide() -> Bool {
    guard visualOffset == nil, let scroll, scroll.documentView?.isFlipped == true else { return false }
    guard glider == nil else { return true }
    guard let screen = scroll.window?.screen else { return false }
    let link = screen.displayLink(target: self, selector: #selector(move(_:)))
    glider = link
    frame = nil
    put = nil
    link.add(to: .main, forMode: .common)
    return true
  }

  func stopGliding() {
    glider?.invalidate()
    glider = nil
  }

  @objc private func move(_ link: CADisplayLink) {
    guard glider === link, let scroll, let document = scroll.documentView else {
      stopGliding()
      return
    }
    let clip = scroll.contentView
    let page = clip.bounds.height - scroll.contentInsets.bottom
    let end = document.frame.maxY - page
    // Someone else moved the view, so go on from there.
    if put != clip.bounds.minY { position = clip.bounds.minY }
    position = Self.step(
      from: position, to: end, page: page, elapsed: link.timestamp - (frame ?? link.timestamp - 1 / 60))
    frame = link.timestamp
    clip.scroll(to: CGPoint(x: clip.bounds.minX, y: position))
    scroll.reflectScrolledClipView(clip)
    put = clip.bounds.minY
    if position >= end { stopGliding() }
  }

  func presentingVisual(_ presented: Bool) {
    if presented {
      cancelSnap()
      visualOffset = scroll?.contentView.bounds.origin
    } else {
      defer { visualOffset = nil }
      guard let visualOffset, let scroll else { return }
      scroll.contentView.scroll(to: visualOffset)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
  }

  func capture(height: CGFloat) {
    prior = frames.filter { $0.value.maxY > 0 && $0.value.minY < height }
      .sorted { $0.value.minY < $1.value.minY }
  }

  func restore(rows: [ChatRow], height: CGFloat, proxy: ScrollViewProxy) {
    let surviving = Set(rows.map(\.id))
    guard let (id, frame) = prior.first(where: { surviving.contains($0.0) }) else { return }
    let available = height - frame.height
    if abs(available) > 0.5 {
      // scrollTo aligns the same unit point on the child and viewport.
      proxy.scrollTo(id, anchor: .init(x: 0, y: frame.minY / available))
    } else {
      proxy.scrollTo(id, anchor: .top)
    }
    Task { @MainActor in
      await Task.yield()
      guard let scroll, let actual = frames[id], !prior.isEmpty else { return }
      let delta = actual.minY - frame.minY
      let clip = scroll.contentView
      if abs(delta) > 0.5, abs(delta) < max(height, frame.height) {
        var point = clip.bounds.origin
        point.y += clip.isFlipped ? delta : -delta
        clip.scroll(to: point)
        scroll.reflectScrolledClipView(clip)
      }
      prior.removeAll()
    }
  }
}

private struct ScrollOwner: NSViewRepresentable {
  let reader: TranscriptReader
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async { reader.scroll = view.enclosingScrollView }
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {
    if let scroll = view.enclosingScrollView { reader.scroll = scroll }
  }
}

/// Main-actor counters for SwiftUI invalidation tests. Zero runtime overhead in production.
@MainActor
enum ChatTranscriptMetrics {
  static var transcriptBodies = 0
  static var messageBodies = 0
  static var recordRowIDs = false
  static var evaluatedRowIDs: [String] = []

  static func reset(recordRowIDs: Bool = false) {
    transcriptBodies = 0
    messageBodies = 0
    self.recordRowIDs = recordRowIDs
    evaluatedRowIDs = []
  }
}

public struct ChatTranscript: View {
  private let history: ChatHistory

  /// - Parameters:
  ///   - segments: The same records as strips of steps. With them the chat page draws the messages, without
  ///     them the native list does.
  ///   - isCompact: For a small panel. The native list always draws it, with the same strips.
  public init(
    rows: [ChatRow], turn: ChatTurnIndicator = .init(), callbacks: ChatCallbacks = .init(),
    dockedTaskID: String? = nil, queue: QueuePresentation = .init([], transcript: false),
    queueActions: QueueActions = .init(), segments: [ActivitySegment]? = nil, isCompact: Bool = false
  ) {
    history = ChatHistory(
      rows: rows, turn: turn, callbacks: callbacks, dockedTaskID: dockedTaskID,
      queue: queue, queueActions: queueActions, segments: segments, isCompact: isCompact)
  }

  public var body: some View {
    ChatLayout(history: history, transcriptID: nil, tailReady: true, composer: EmptyView())
  }

  /// Only the scroll view changes identity as history loads or the host switches session.
  /// The editor retains its first responder, selection and undo state.
  public func composerDock<Content: View>(
    transcriptID: String? = nil, tailReady: Bool = true, canvasKey: String? = nil,
    @ViewBuilder content: () -> Content
  ) -> some View {
    ChatLayout(
      history: history, transcriptID: transcriptID, tailReady: tailReady, canvasKey: canvasKey,
      composer: content())
  }
}

struct ChatHistory: View {
  private struct Measurement: Equatable {
    let frame: CGRect
    let height: CGFloat
  }

  private let rows: [ChatRow]
  let threads: SubagentThreads
  private let queue: QueuePresentation
  private let queueActions: QueueActions
  var turn: ChatTurnIndicator
  let callbacks: ChatCallbacks
  /// Nil: this list draws the messages itself.
  let canvas: CanvasProjection.Source?
  let isCompact: Bool
  private let strips: [String: ActivityStack]
  /// A strip or the answer already shows that work goes on.
  private let showsWork: Bool
  @State private var disclosures: [String: Bool] = [:]
  @State private var anchor = TranscriptAnchor()
  @Environment(\.chatReveal) private var reveal
  @State private var interacting = false
  @State private var loadingEarlier = false
  @Environment(\.visualPresenter) private var visuals
  @State private var reader = TranscriptReader()
  @State private var callbackBox = ChatCallbackBox()
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.pauseActivityAnimation) private var paused
  @Namespace private var viewport

  public init(
    rows: [ChatRow], turn: ChatTurnIndicator = .init(), callbacks: ChatCallbacks = .init(),
    dockedTaskID: String? = nil, queue: QueuePresentation = .init([], transcript: false),
    queueActions: QueueActions = .init(), segments: [ActivitySegment]? = nil, isCompact: Bool = false
  ) {
    self.isCompact = isCompact
    self.queue = queue
    self.queueActions = queueActions
    let presented =
      turn.suppressBotMarkers
      ? rows.compactMap { BotAnswers.project($0, streamingItem: turn.streamingItem) } : rows
    let threads = SubagentThreads(
      ChatRow.sections(presented, dockedTaskID: dockedTaskID, workers: turn.workerState.sessions),
      roster: turn.workerState.subagents)
    self.threads = threads
    if isCompact, let segments {
      let list = ActivityRows(
        segments, rows: presented, turn: turn, heads: threads.heads, callbacks: callbacks)
      strips = list.stacks
      showsWork = ActivityRows.showsWork(segments, turn: turn)
      self.rows = list.rows.compactMap { source -> ChatRow? in
        var row = source
        row.subagentHead = list.children[row.id] ?? row.subagentHead
        return turn.suppressBotMarkers ? BotAnswers.project(row, streamingItem: turn.streamingItem) : row
      }
    } else {
      strips = [:]
      showsWork = false
      self.rows = WorkerApprovalTimeline.applying(turn.workerState.receipts, to: threads.conversation)
    }
    self.turn = turn
    self.turn.suppressBotMarkers = false
    self.callbacks = callbacks
    if !isCompact, let segments, CanvasPage.isAvailable {
      canvas = .init(
        segments: segments, rows: rows, turn: turn, heads: threads.heads, queue: queue,
        queueActions: queueActions, callbacks: callbacks)
    } else {
      canvas = nil
    }
  }

  private func earlier(height: CGFloat, automatic: Bool) {
    guard !loadingEarlier, let earlier = callbacks.earlier, let first = rows.first?.id,
      !automatic || reader.requested != first
    else { return }
    reader.requested = first
    reader.capture(height: height)
    loadingEarlier = true
    Task {
      await earlier()
      loadingEarlier = false
    }
  }

  public var body: some View {
    let _ = {
      ChatTranscriptMetrics.transcriptBodies &+= 1
      callbackBox.current = callbacks
      reader.onRelease = { anchor.release() }
    }()
    let provider = WorkerRoster(turn, source: .provider)
    GeometryReader { size in
      let bottom = size.safeAreaInsets.bottom
      // GeometryReader's proposal already excludes the safe-area bar. The scroll view
      // can draw beneath it, but its named coordinate space ends at the visible edge.
      let height = max(1, size.size.height)
      let space = viewport
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: isCompact ? 12 : 4) {
            if callbacks.earlier != nil {
              Button {
                earlier(height: height, automatic: false)
              } label: {
                Text(loadingEarlier ? "Loading…" : "Earlier messages")
                  .font(.chat(11)).foregroundStyle(glass.secondary)
                  .padding(.horizontal, 12).frame(height: 24).glassBox(glass.card, radius: 12)
              }.glassControl().disabled(loadingEarlier).frame(maxWidth: .infinity)
            }
            ForEach(rows) { row in
              let strip = strips[row.id]
              ChatMessage(row: row, turn: turn, callbacks: callbacks, callbackBox: callbackBox, strip: strip)
                .equatable()
                .id(row.id)
                .onGeometryChange(for: CGRect.self) {
                  $0.frame(in: .named(space))
                } action: {
                  reader.frames[row.id] = $0
                }
                .onDisappear { reader.frames[row.id] = nil }
            }
            if provider.visible {
              ProviderTasks(roster: provider, state: turn.workerState, callbacks: callbacks)
            }
            if turn.working, !showsWork { LiveStrip(turn: turn) }
            ForEach(queue.mail) { card in
              WaitingAgentMail(
                card: card, turn: turn, actions: queueActions, callbacks: callbacks,
                resume: queue.composer.isEmpty && queue.mail.first?.id == card.id)
            }
            Color.clear.frame(height: bottom > 0 ? 4 : 12).id(viewport)
          }.padding(.top, 12).padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
            .background(ScrollOwner(reader: reader).allowsHitTesting(false))
            .onGeometryChange(for: Measurement.self) {
              Measurement(frame: $0.frame(in: .named(space)), height: height)
            } action: { sample in
              let follow = withTransaction(TranscriptAnchor.snap) {
                anchor.observe(sample.frame, height: sample.height, interacting: interacting)
              }
              if loadingEarlier && interacting { reader.capture(height: height) }
              if anchor.nearTop { earlier(height: height, automatic: true) }
              guard follow, !loadingEarlier else { return }
              reader.scheduleSnap {
                guard anchor.needsSnap, !interacting, !loadingEarlier else { return }
                if anchor.glides, !reduce, reader.glide() { return }
                reader.stopGliding()
                proxy.scrollTo(viewport, anchor: .bottom)
              }
            }
            .opacity(anchor.positioned || rows.isEmpty ? 1 : 0)
        }.environment(\.chatDisclosures, callbacks.disclosures ?? $disclosures)
          .environment(\.isCompactChat, isCompact)
          .environment(\.transcriptReader, reader)
          .environment(
            \.pauseActivityAnimation, interacting || !anchor.positioned || loadingEarlier || paused
          )
          .coordinateSpace(name: viewport).scrollIndicators(.never, axes: [.vertical, .horizontal])
          .modifier(TranscriptScroll(interacting: $interacting))
          .modifier(HistoryEdge(bottom: bottom, following: anchor.following))
          .scrollDisabled(visuals?.popup != nil)
          .onChange(of: visuals?.popup != nil) { _, shown in reader.presentingVisual(shown) }
          .onAppear { ChatRenderScripts.warmUp() }
          .onDisappear { reader.cancelSnap() }
          .onChange(of: reveal) { _, request in
            guard case .message(let id) = request?.destination, rows.contains(where: { $0.id == id }) else {
              return
            }
            reader.cancelSnap()
            withTransaction(TranscriptAnchor.snap) {
              anchor.beginReading()
              proxy.scrollTo(id, anchor: .center)
            }
          }
          .onChange(of: interacting) { _, active in
            if active {
              reader.cancelSnap()
              withTransaction(TranscriptAnchor.snap) { anchor.beginReading() }
            }
          }
          .onReceive(NotificationCenter.default.publisher(for: NSScrollView.willStartLiveScrollNotification))
        { note in
          if let scroll = note.object as? NSScrollView, scroll === reader.scroll { interacting = true }
        }
          .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didEndLiveScrollNotification)) {
            note in
            if let scroll = note.object as? NSScrollView, scroll === reader.scroll { interacting = false }
          }
          .onChange(of: rows.first?.id) { old, new in
            if old == reader.requested, old != nil, new != nil {
              reader.restore(rows: rows, height: height, proxy: proxy)
              reader.requested = nil
            }
          }
          .overlay(alignment: .bottom) {
            if anchor.jump, !rows.isEmpty || !queue.mail.isEmpty {
              Button {
                reader.cancelSnap()
                anchor.resume()
                withAnimation(reduce ? nil : .easeOut(duration: 0.2)) {
                  proxy.scrollTo(viewport, anchor: .bottom)
                }
              } label: {
                Label("Latest message", systemImage: "arrow.down")
                  .font(.chat(11, medium: true)).foregroundStyle(glass.secondary)
                  .padding(.horizontal, 12).frame(height: 28)
                  .glassSurface(.control, in: Capsule(style: .continuous))
              }.glassControl().accessibilityLabel("Latest message").padding(.bottom, 8)
            }
          }
      }
    }
  }
}

private struct TranscriptScroll: ViewModifier {
  @Binding var interacting: Bool
  func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .onScrollPhaseChange { _, phase in
          interacting = phase == .interacting || phase == .tracking || phase == .decelerating
        }
    } else {
      content.defaultScrollAnchor(.bottom)
    }
  }
}

/// Per-row projection of turn and host capabilities so settled rows skip body evaluation
/// when a streaming token arrives on the final message or unrelated worker stats change.
private struct ChatRowSlice: Equatable {
  let working: Bool
  let isStreamingItem: Bool
  let append: InkAppend?
  let suppressBotMarkers: Bool
  let submissionProblem: String?
  let canCancelPrompt: Bool
  let hasCancelPrompt: Bool
  let hasOpenFile: Bool
  let hasViewDetails: Bool
  let hasOpenWorker: Bool
  let hasStopWorker: Bool
  let hasRewind: Bool
  let workerVisit: UUID?
  let agentParts: [AgentMessagePart]
  let canReadResult: Bool
  let botQuestions: BotItemNote?
  let questionGeneration: Int?

  @MainActor
  init(row: ChatRow, turn: ChatTurnIndicator, callbacks: ChatCallbacks) {
    let item = row.item
    let actions = row.actions.isEmpty ? [item] : row.actions
    let renderer = ChatBlockRegistry.resolve(item)
    let streaming = turn.streamingItem == item.id
    let needsWorking: Bool
    switch renderer {
    case .assistant:
      if case .assistantMessage(_, let live) = item.kind {
        needsWorking = live || streaming
      } else {
        needsWorking = false
      }
    case .thinking:
      if case .reasoning(_, true) = actions.last?.kind {
        needsWorking = true
      } else {
        needsWorking = false
      }
    case .tool:
      needsWorking = actions.contains { $0.toolStatus == .running }
    default:
      needsWorking = false
    }
    working = needsWorking && turn.working
    isStreamingItem = streaming
    append = streaming ? turn.append : nil
    suppressBotMarkers = renderer == .assistant ? turn.suppressBotMarkers : false
    submissionProblem =
      (item.id == item.origin || renderer == .user) ? callbacks.submissionProblems[item.origin] : nil
    canCancelPrompt =
      (renderer == .question || renderer == .approval) ? callbacks.canCancelPrompt(item) : false
    hasCancelPrompt = callbacks.cancelPrompt != nil
    hasOpenFile = callbacks.openFile != nil
    hasViewDetails = callbacks.viewDetails != nil
    workerVisit = renderer == .user || renderer == .card || renderer == .mail ? turn.workerState.visit : nil
    if renderer == .card || renderer == .mail {
      agentParts = actions.flatMap { AgentMessagePart.parts($0, workers: turn.workerState.sessions) }
    } else {
      agentParts = []
    }
    canReadResult = !agentParts.isEmpty && callbacks.workerResult != nil
    if let note = item.card.flatMap(BotItemNote.init), !note.questions.isEmpty {
      botQuestions = note
      questionGeneration = callbacks.botQuestion == nil ? nil : turn.workerState.questionGeneration
    } else {
      botQuestions = nil
      questionGeneration = nil
    }
    hasOpenWorker = callbacks.openWorker != nil
    hasStopWorker = callbacks.stopWorker != nil
    hasRewind =
      renderer == .user && callbacks.rewind != nil
      && callbacks.rewindableItems?.contains(item.origin) != false
  }
}

public struct ChatMessage: View, Equatable {
  public let row: ChatRow
  public let turn: ChatTurnIndicator
  public let callbacks: ChatCallbacks
  private let slice: ChatRowSlice
  private let callbackBox: ChatCallbackBox?
  /// The steps this row stands for.
  private let strip: ActivityStack?

  public init(row: ChatRow, turn: ChatTurnIndicator = .init(), callbacks: ChatCallbacks = .init()) {
    self.row = row
    self.turn = turn
    self.callbacks = callbacks
    self.slice = ChatRowSlice(row: row, turn: turn, callbacks: callbacks)
    self.callbackBox = nil
    self.strip = nil
  }

  init(
    row: ChatRow, turn: ChatTurnIndicator, callbacks: ChatCallbacks, callbackBox: ChatCallbackBox,
    strip: ActivityStack? = nil
  ) {
    self.row = row
    self.turn = turn
    self.callbacks = callbacks
    self.slice = ChatRowSlice(row: row, turn: turn, callbacks: callbacks)
    self.callbackBox = callbackBox
    self.strip = strip
  }

  public nonisolated static func == (lhs: ChatMessage, rhs: ChatMessage) -> Bool {
    guard lhs.row == rhs.row, lhs.slice == rhs.slice, lhs.strip == rhs.strip else { return false }
    if let leftBox = lhs.callbackBox, let rightBox = rhs.callbackBox {
      return leftBox === rightBox
    }
    return lhs.callbackBox == nil && rhs.callbackBox == nil
  }

  private var activeCallbacks: ChatCallbacks {
    callbackBox?.current ?? callbacks
  }

  public var body: some View {
    let _ = {
      ChatTranscriptMetrics.messageBodies &+= 1
      if ChatTranscriptMetrics.recordRowIDs { ChatTranscriptMetrics.evaluatedRowIDs.append(row.id) }
    }()
    let item = row.item
    let callbacks = activeCallbacks
    VStack(alignment: .leading, spacing: 8) {
      if let strip {
        ActivityStrip(stack: strip, callbacks: callbacks)
      } else if let receipt = row.workerReceipt {
        WorkerApprovalReceipt(entry: receipt, callbacks: callbacks)
      } else if let head = row.subagentHead {
        SubagentHeadRow(head: head, callbacks: callbacks)
      } else {
        switch ChatBlockRegistry.resolve(item) {
        case .user:
          if case .userMessage(let text) = item.kind {
            UserBubble(text: text, row: row, callbacks: callbacks)
          }
        case .assistant:
          if case .assistantMessage(let source, let live) = item.kind {
            let text =
              slice.suppressBotMarkers
              ? BotAnswers.words(source, streaming: live || slice.isStreamingItem) : source
            if let event = Self.browserTitle(text) {
              ChatNotice(text: event, annotation: .notice(.information))
            } else if !text.isEmpty {
              ChatMarkdownView(
                text: text, assistant: true,
                streaming: slice.working && (live || slice.isStreamingItem), callbacks: callbacks,
                append: slice.append, directiveLimit: row.directiveLimit, callbackBox: callbackBox
              )
              .equatable()
              .contextMenu {
                Button("Copy") {
                  let prose = item.detail.textBlocks.compactMap { $0["text"]?.stringValue }.joined(
                    separator: "\n\n")
                  activeCallbacks.copy(ChatMarkdown.copyText(prose.isEmpty ? source : prose))
                }
              }
            }
          }
        case .thinking: ThinkingStrip(actions: actions, working: slice.working)
        case .tool:
          ExecutionCard(actions: actions, callbacks: callbacks, working: slice.working, images: row.images)
        case .tasks:
          if let plan = item.acceptedTasks { ChatTasks(list: plan) }
        case .diff:
          if case .toolCall(_, _, let file, let patch) = item.kind {
            ChatDiff(path: file ?? "Changes", patch: patch ?? "", callbacks: callbacks, item: item)
          } else if case .diff(let path) = item.kind {
            ChatDiff(path: path, patch: "", callbacks: callbacks)
          }
        case .question, .approval:
          ChatPromptView(row: row, callbacks: callbacks)
            .animation(.spring(response: 0.26, dampingFraction: 0.86), value: item.isPendingPrompt)
        case .mail, .card:
          if !slice.agentParts.isEmpty {
            AgentMessageCard(parts: slice.agentParts, items: row.agentItems, callbacks: callbacks)
          } else if let questions = slice.botQuestions {
            BotQuestionCard(
              note: questions, visit: slice.workerVisit, generation: slice.questionGeneration,
              callbacks: callbacks)
          } else if let card = item.card {
            let content = ChatCardContent(card, fallback: note)
            if content.descriptor.name == "forkedFrom" {
              ChatNotice(text: content.forkLabel, annotation: .notice(.information), showDivider: true)
            } else {
              ProtocolCard(card: content, callbacks: callbacks)
            }
          }
        case .notice: ChatNotice(text: note, annotation: item.annotation, open: callbacks.openOrca)
        case .image:
          if row.images.isEmpty, case .image(let image) = item.annotation {
            ChatGallery(images: [image], callbacks: callbacks)
          }
        case .turn:
          if case .turn(_, let state, let outcome) = item.annotation, state != "running" {
            ChatNotice(text: (outcome ?? state).capitalized, annotation: item.annotation)
          }
        }
      }
      if let status = slice.submissionProblem {
        Text(verbatim: status).font(.chat(11)).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, alignment: .trailing)
      }
      if !row.images.isEmpty, ![.user, .tool].contains(ChatBlockRegistry.resolve(item)) {
        ChatGallery(images: row.images, callbacks: callbacks)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private var actions: [OrcaChatItem] { row.actions.isEmpty ? [row.item] : row.actions }
  private var note: String {
    guard case .systemNote(let text) = row.item.kind else { return "" }
    return text
  }
  static func browserTitle(_ text: String) -> String? {
    let prefix = "::browser-complete{title=\""
    guard text.utf8.count < 512, text.hasPrefix(prefix), text.hasSuffix("\"}"), !text.contains("\n") else {
      return nil
    }
    let title = text.dropFirst(prefix.count).dropLast(2)
    guard !title.isEmpty, !title.contains(where: { "\"{}".contains($0) }) else { return nil }
    return String(title)
  }
}
