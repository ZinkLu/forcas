import Combine
import Foundation
import OrcaProtocol

@MainActor
public final class TerminalSession: ObservableObject {
  @Published public private(set) var terminals: [OrcaTerminal] = []
  @Published public private(set) var selection: OrcaTerminal?
  @Published public private(set) var screen: TerminalScreen?
  /// The last frame may outlive an ended or read-only PTY. Never use it as a live input surface.
  @Published public private(set) var finalFrame: TerminalScreen?
  @Published public private(set) var syncingSnapshot = false
  public var reconnecting: Bool {
    (issue?.retryable == true && reconnect != nil) || (isConnecting && screen != nil)
  }
  @Published public private(set) var textSelection: TerminalSelection?
  @Published public private(set) var isConnecting = false
  @Published public private(set) var controlling = false
  @Published public private(set) var issue: TerminalIssue?
  @Published public private(set) var listError: String?
  @Published public private(set) var loading = false
  public private(set) var liveState = TerminalLiveState()
  var localFileScope: OrcaTerminal?
  var onStateChange: ((OrcaTerminal, TerminalLiveState, TerminalLiveState) -> Void)?
  var onInspection: ((OrcaTerminal, TerminalForeground?) -> Void)?
  var onSSHInput: (() -> Void)?
  private var inspection: Task<Void, Never>?
  private var recentDirectories: [(OrcaTerminal, TerminalLiveState)] = []
  private var inspectOffset = 0
  public var canControl: Bool {
    !isConnecting && streamID != nil && screen != nil && issue == nil && selection?.writable == true
  }

  /// A responder may outlive its writer. Key releases only belong to the attachment that saw the press.
  public var inputGeneration: UUID? { controlling && canControl ? generation : nil }

  private struct Retained {
    let terminal: OrcaTerminal
    let screen: TerminalScreen
    let decoder: TerminalDecoder
    let state: TerminalLiveState
    let palette: TerminalPalette
    let until: ContinuousClock.Instant
  }

  private var retained: [Retained] = []
  private var evict: Task<Void, Never>?
  private var reconnect: Task<Void, Never>?
  private var backoff = ReconnectBackoff(baseDelaySeconds: 0.3, maxDelaySeconds: 8)
  private var reclaimControl = false

  private var transport: (any OrcaUnaryRpcTransport)?
  private var workspace: OrcaWorkspace.Key?
  private var runtime: String?
  private var choice: OrcaTerminal?
  private var binding = UUID()
  private var generation = UUID()
  private var multiplex: TerminalMultiplexer?
  private var subscription: TerminalSubscription?
  var activeMultiplexSlot: UInt32? { subscription?.slot }
  private var streamID: UInt32?
  private var decoder: TerminalDecoder?
  /// Draws the final frame. It gets no more output, only new colours.
  private var finalDecoder: TerminalDecoder?
  private var viewport: TerminalViewport?
  private var cellSize = TerminalCellSize.fallback
  @Published public private(set) var palette = TerminalPalette.dark
  private var recolor: Task<Void, Never>?
  private var reflow: Task<Void, Never>?
  private var output: Task<Void, Never>?
  private var input: Task<Void, Never>?
  private var resize: Task<Void, Never>?
  private var render: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var scrollTask: Task<Void, Never>?
  private var selectionTask: Task<Void, Never>?
  private var selectionID: UUID?
  private var searchTask: Task<Void, Never>?
  private var searchRequest = UUID()
  private var searchText = ""
  private var clearTask: Task<Bool, Never>?
  private var needsPaint = false
  private var waitingToPaint = false
  private var nextPaint: ContinuousClock.Instant?
  private var echoDeadline: ContinuousClock.Instant?
  private enum Write: Sendable {
    case frame(TerminalFrame)
    case event(TerminalInput)
  }

  private var writes: AsyncStream<Write>.Continuation?
  private var firstReplies: (time: ContinuousClock.Instant, bytes: Data)?

  public init() {}

  func state(for terminal: OrcaTerminal) -> TerminalLiveState {
    if let selection, terminal.isSameProcess(as: selection) { return liveState }
    guard let cached = recentDirectories.first(where: { $0.0.isSameProcess(as: terminal) }) else {
      return TerminalLiveState()
    }
    var state = cached.1
    // When Orca's headless VT reports a fresher OSC title while unselected, prefer it over the retired snapshot.
    if terminal.title != cached.0.title, terminal.title != "Terminal" {
      state.setTitle(nil, source: nil)
    }
    return state
  }

  /// Rotate through visible rows in bounded batches so a large host cannot monopolize inspection,
  /// prioritizing uninspected terminals first so newly visible Projects terminals resolve immediately.
  func inspectionBatch(
    _ rows: [OrcaTerminal], priority: OrcaTerminal?, uninspected: Set<String> = []
  ) -> [OrcaTerminal] {
    let limit = 12
    var batch = Array(rows.filter { priority?.isSameProcess(as: $0) == true }.prefix(1))
    let remaining = rows.filter { priority?.isSameProcess(as: $0) != true }
    guard !remaining.isEmpty else { return batch }
    if !uninspected.isEmpty {
      for row in remaining where batch.count < limit && uninspected.contains(row.id) {
        batch.append(row)
      }
    }
    let rotated = remaining.filter { row in !batch.contains(where: { $0.isSameProcess(as: row) }) }
    guard !rotated.isEmpty, batch.count < limit else { return batch }
    let count = min(limit - batch.count, rotated.count)
    let start = inspectOffset % rotated.count
    for index in 0..<count { batch.append(rotated[(start + index) % rotated.count]) }
    inspectOffset = (start + count) % rotated.count
    return batch
  }

  private func updateState(_ next: TerminalLiveState, terminal: OrcaTerminal) {
    guard next != liveState else { return }
    let previous = liveState
    liveState = next
    onStateChange?(terminal, previous, next)
    if previous.phase != next.phase {
      inspection?.cancel()
      if next.phase == .running, next.command == nil { inspectForeground() }
    }
  }

  private func inspectForeground() {
    guard let transport, let selection, onInspection != nil else { return }
    let id = generation
    inspection?.cancel()
    inspection = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(100))
        let reading = try await CompanionRPC(transport).inspect(selection)
        guard !Task.isCancelled, self?.generation == id else { return }
        self?.onInspection?(selection, reading)
      } catch {}
    }
  }

  func bind(
    workspace: OrcaWorkspace.Key, runtime: String, client: any OrcaUnaryRpcTransport,
    target: OrcaTerminal? = nil
  ) async {
    guard !Task.isCancelled else { return }
    let sameContext = workspace == self.workspace && runtime == self.runtime
    unbind()
    if let multiplex,
      runtime != self.runtime || multiplex.client !== (client as? any OrcaTerminalMultiplexTransport)
    {
      multiplex.shutdown()
      self.multiplex = nil
    }
    if runtime != self.runtime {
      recentDirectories = []
      retained = []
      evict?.cancel()
    }
    if !sameContext { choice = nil }
    if let target { choice = target }
    self.workspace = workspace
    self.runtime = runtime
    transport = client
    let id = binding
    defer { if id == binding { unbind() } }
    if let chosen = choice, chosen.workspace == workspace, chosen.connected {
      // attach always verifies this exact handle with requireFreshPtyLiveness.
      terminals = [chosen]
      select(chosen)
    } else {
      await refresh()
    }
    while !Task.isCancelled, id == binding {
      do { try await Task.sleep(for: .seconds(8), tolerance: .seconds(1)) } catch { break }
      guard id == binding else { return }
      await refresh()
    }
  }

  public func refresh() async {
    guard let workspace, let transport, !loading else { return }
    let id = binding
    loading = true
    defer { if binding == id { loading = false } }
    do {
      let rows = try await Self.list(transport, workspace: workspace)
      guard binding == id, !Task.isCancelled else { return }
      if rows != terminals { terminals = rows }
      listError = nil
      if let selection {
        guard let updated = rows.first(where: { $0.isSameProcess(as: selection) }), updated.connected else {
          finish(.ended)
          choice = nil
          return
        }
        if updated.unverifiable {
          finish(.unavailable)
          return
        }
        if updated != selection { self.selection = updated }
        if !updated.writable && controlling { finish(.readOnly) }
      }
    } catch {
      guard binding == id, !Task.isCancelled else { return }
      listError = "Couldn’t load terminals"
      terminals = []
      if selection != nil, issue == nil { finish(.failure(error)) }
    }
  }

  nonisolated static func list(
    _ transport: any OrcaUnaryRpcTransport, workspace: OrcaWorkspace.Key, handle: String? = nil
  ) async throws -> [OrcaTerminal] {
    try await CompanionRPC(transport).terminals(workspace: workspace, handle: handle)
  }

  public func select(_ terminal: OrcaTerminal) {
    guard terminals.contains(terminal), terminal.workspace == workspace, terminal.connected else { return }
    guard selection != terminal || issue != nil else { return }
    retire()
    choice = terminal
    selection = terminal
    retained.removeAll { $0.until <= .now }
    if let index = retained.firstIndex(where: { $0.terminal.isSameProcess(as: terminal) }) {
      let cached = retained.remove(at: index)
      decoder = cached.decoder
      screen = cached.screen
      liveState = cached.state
      if cached.palette != palette { repaint() }
    }
    attach(terminal)
  }

  private func open(
    _ terminal: OrcaTerminal, on client: any OrcaTerminalTransport
  ) async throws -> TerminalSubscription {
    let prior = decoder
    if let socket = client as? any OrcaTerminalMultiplexTransport {
      if multiplex?.retired != false { multiplex = TerminalMultiplexer(socket) }
      if let lease = try await multiplex?.open(terminal, prior: prior) { return lease }
    }
    return try await TerminalSubscription.open(client, terminal: terminal.id, prior: prior)
  }

  private func attach(_ terminal: OrcaTerminal) {
    guard let client = transport as? any OrcaTerminalTransport else {
      finish(.noStream)
      return
    }
    isConnecting = true
    let id = generation
    watchdog = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard self?.generation == id, self?.isConnecting == true else { return }
      self?.finish(.timedOut)
    }
    output = Task { [weak self] in
      do {
        let current = try await Self.list(client, workspace: terminal.workspace, handle: terminal.id)
        guard self?.generation == id, !Task.isCancelled else { return }
        guard let confirmed = current.first(where: { $0.isSameProcess(as: terminal) }) else {
          throw TerminalIssue.mismatch
        }
        guard !confirmed.unverifiable else { throw TerminalIssue.unavailable }
        guard confirmed.connected else { throw TerminalIssue.ended }
        // A chooser entry, reconnect or cached frame never grants write permission.
        self?.selection = confirmed
        self?.choice = confirmed
        self?.listError = nil
        if let index = self?.terminals.firstIndex(where: { $0.id == confirmed.id }) {
          self?.terminals[index] = confirmed
        } else {
          self?.terminals.append(confirmed)
        }
        guard let connection = try await self?.open(confirmed, on: client) else { return }
        guard self?.generation == id, !Task.isCancelled else {
          connection.close()
          return
        }
        self?.subscription = connection
        if connection.reused, let slot = connection.slot, let prior = self?.decoder {
          self?.streamID = slot
          self?.inspectForeground()
          self?.startWriter(connection, stream: slot, generation: id)
          self?.paint(prior, generation: id)
        }
        var token: String?
        for try await frame in connection.frames {
          guard let self, self.generation == id, !Task.isCancelled else { return }
          guard frame.id == connection.request else { throw OrcaRpcError.invalidResponse }
          guard frame.ok else { throw TerminalIssue.failure(code: frame.errorCode) }
          if let packet = frame.terminal {
            guard let decoder = self.decoder, self.streamID == packet.streamID else { continue }
            let result = try await decoder.consume(packet)
            guard self.generation == id, !Task.isCancelled else { return }
            if packet.opcode == .snapshotEnd {
              self.syncingSnapshot = false
              self.resetSelection()
              if !self.searchText.isEmpty { self.find(self.searchText) }
            }
            if !result.replies.isEmpty { self.answer(result.replies) }
            if let state = result.state { self.updateState(state, terminal: confirmed) }
            if result.changed {
              let output = packet.opcode == .output || packet.opcode == .outputSpan
              let echo = output && self.echoDeadline.map { $0 >= .now } == true
              if output { self.echoDeadline = nil }
              self.paint(decoder, generation: id, immediate: echo || packet.opcode == .snapshotEnd)
            }
            connection.acknowledge(packet, units: result.credit, token: token)
          } else if let result = frame.result {
            switch result["type"]?.stringValue {
            case "subscribed":
              guard self.streamID == nil, let value = result["streamId"]?.intValue,
                let stream = UInt32(exactly: value), stream > 0,
                connection.slot == nil || connection.slot == stream
              else { throw OrcaRpcError.invalidResponse }
              if result["outputAck"] == true { token = result["streamToken"]?.stringValue }
              if result["resumed"] == true {
                guard connection.offeredResume, let prior = self.decoder else {
                  throw OrcaRpcError.invalidResponse
                }
                let state = try await prior.resume(
                  stream: stream, token: token, size: TerminalViewport(result))
                guard self.generation == id, !Task.isCancelled else { return }
                self.updateState(state, terminal: confirmed)
                self.paint(prior, generation: id)
              } else {
                self.syncingSnapshot = self.screen != nil
                // Keep the old image while a distinct decoder assembles the replacement.
                self.decoder = TerminalDecoder(
                  stream: stream, token: token,
                  scrollOffset: self.screen.flatMap { $0.atBottom ? nil : $0.scrollOffset },
                  cellSize: self.cellSize, palette: self.palette, previousState: self.liveState)
              }
              self.streamID = stream
              self.inspectForeground()
              self.startWriter(connection, stream: stream, generation: id)
            case "end":
              throw result["verdict"] == "unverifiable" ? TerminalIssue.unavailable : TerminalIssue.ended
            default: break
            }
          }
        }
        throw TerminalIssue.unavailable
      } catch {
        guard self?.generation == id, !Task.isCancelled else { return }
        self?.finish(.failure(error))
      }
    }
  }

  /// Throttle continuous PTY output, but never leave a keystroke echo behind a sleeping
  /// frame. At most one native screen read is in flight. Idle terminals have no frame timer.
  private func paint(_ decoder: TerminalDecoder, generation id: UUID, immediate: Bool = false) {
    needsPaint = true
    if immediate {
      nextPaint = nil
      if waitingToPaint {
        render?.cancel()
        render = nil
      }
    }
    guard render == nil else { return }
    let deadline = nextPaint
    waitingToPaint = deadline.map { $0 > .now } == true
    render = Task { [weak self] in
      if let deadline, deadline > .now {
        do { try await Task.sleep(until: deadline, tolerance: .milliseconds(1)) } catch { return }
      }
      guard let self, self.generation == id, !Task.isCancelled else { return }
      self.waitingToPaint = false
      self.needsPaint = false
      self.nextPaint = .now + .milliseconds(16)
      do {
        let interval = ForcasSignposts.begin("terminal.paint")
        defer { ForcasSignposts.end(interval) }
        let screen = try await decoder.screen()
        guard self.generation == id, !Task.isCancelled else { return }
        if let screen {
          self.watchdog?.cancel()
          self.isConnecting = false
          self.issue = nil
          self.backoff.reset()
          self.present(screen)
          if self.reclaimControl {
            self.reclaimControl = false
            self.setControl(true)
          }
        } else {
          self.needsPaint = true
        }
        self.render = nil
        if self.needsPaint { self.paint(decoder, generation: id) }
      } catch {
        if self.generation == id, !Task.isCancelled { self.finish(.unavailable) }
      }
    }
  }

  private func startWriter(
    _ connection: TerminalSubscription, stream: UInt32, generation id: UUID
  ) {
    guard let decoder else { return }
    let (packets, sink) = AsyncStream.makeStream(
      of: Write.self, bufferingPolicy: .bufferingOldest(192))
    writes = sink
    input = Task { [weak self] in
      do {
        for await packet in packets {
          guard let self, self.generation == id, self.streamID == stream, self.controlling, !Task.isCancelled
          else { break }
          switch packet {
          case .frame(let frame):
            try await connection.send(frame)
          case .event(let event):
            for bytes in await decoder.encode(event) {
              guard self.generation == id, self.controlling, !Task.isCancelled else { return }
              try await connection.send(.init(opcode: .input, streamID: stream, payload: bytes))
              self.inspectAfterInput(bytes)
            }
          }
        }
      } catch {
        if self?.generation == id, !Task.isCancelled { self?.finish(.failure(error)) }
      }
    }
  }

  public func setControl(_ enabled: Bool) {
    guard enabled != controlling, let chosen = selection else { return }
    if !enabled {
      retire(remember: false)
      select(chosen)
      return
    }
    guard canControl, let viewport else { return }
    controlling = true
    sendDimensions(viewport)
    previewViewport()
    defer { firstReplies = nil }
    if let firstReplies, firstReplies.time.duration(to: .now) < .milliseconds(100) {
      send(.input, bytes: firstReplies.bytes, reply: true)
    }
  }

  private func answer(_ bytes: Data) {
    guard selection?.writable == true else { return }
    if controlling {
      send(.input, bytes: bytes, reply: true)
    } else if isConnecting || screen != nil {
      // Live output can beat SwiftUI's first viewport claim. Never send a late reply to a cooked prompt.
      if firstReplies == nil { firstReplies = (.now, Data()) }
      if let used = firstReplies?.bytes.count, bytes.count <= 65_536 - used {
        firstReplies?.bytes.append(bytes)
      }
    }
  }

  public func updateViewport(_ next: TerminalViewport, cellSize metrics: TerminalCellSize? = nil) {
    let changed = next != viewport
    let measured = metrics ?? cellSize
    guard changed || cellSize != measured else { return }
    viewport = next
    cellSize = measured
    guard controlling else { return }
    previewViewport()
    // Sample the most recent size while dragging, including the final size. Restarting a
    // debounce timer for every mouse event would leave a continuous drag stale indefinitely.
    guard changed, resize == nil else { return }
    let id = generation
    resize = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
      guard let self, self.generation == id, self.controlling, let viewport = self.viewport else { return }
      self.resize = nil
      self.sendDimensions(viewport)
    }
  }

  /// Changes the colours in place: the text and the scroll position stay, and a program that follows light
  /// and dark hears about it.
  public func use(_ next: TerminalPalette) {
    guard next != palette else { return }
    palette = next
    repaint()
  }

  private func repaint() {
    recolor?.cancel()
    guard let decoder = decoder ?? finalDecoder else { return }
    let next = palette
    recolor = Task { [weak self] in
      guard let result = try? await decoder.use(next), let self, !Task.isCancelled else { return }
      if self.finalDecoder === decoder {
        self.finalFrame = result.screen
        return
      }
      guard self.decoder === decoder else { return }
      // Only the one who types answers for the terminal.
      if !result.notice.isEmpty, self.controlling { self.send(.input, bytes: result.notice, reply: true) }
      if self.screen != nil { self.present(result.screen) }
    }
  }

  private func previewViewport() {
    guard reflow == nil, let decoder else { return }
    let id = generation
    reflow = Task { [weak self] in
      // Coalesce layout passes in the same event turn without waiting for the network.
      await Task.yield()
      guard let self, self.generation == id, self.controlling, let size = self.viewport else { return }
      self.reflow = nil
      do {
        let result = try await decoder.preview(size, cellSize: self.cellSize)
        guard self.generation == id, self.controlling else { return }
        if !result.replies.isEmpty { self.answer(result.replies) }
        if result.changed { self.paint(decoder, generation: id, immediate: true) }
      } catch {
        if self.generation == id, !Task.isCancelled { self.finish(.failure(error)) }
      }
    }
  }

  private func sendDimensions(_ size: TerminalViewport) {
    guard let payload = try? size.json.encodeToData() else { return }
    send(.claimViewport, bytes: payload)
    send(.resize, bytes: payload)
  }

  /// Encode in the ordered writer, after all preceding events and against live VT state.
  public func input(_ event: TerminalInput) {
    guard controlling, canControl, let writes else { return }
    switch event {
    case .key(let key) where key.action != .release:
      if case .modifier = key.key { break }
      echoDeadline = .now + .milliseconds(200)
      if let screen, !screen.atBottom { scroll(to: screen.totalRows) }
    case .paste:
      echoDeadline = .now + .milliseconds(200)
      if let screen, !screen.atBottom { scroll(to: screen.totalRows) }
    default: break
    }
    if case .dropped = writes.yield(.event(event)) {
      if case .pointer(let pointer) = event, pointer.action == .motion { return }
      finish(.overloaded)
    }
  }

  public func type(_ text: String) {
    guard controlling, canControl, !text.isEmpty else { return }
    guard text.utf8.count <= 65_536 else {
      finish(.overloaded)
      return
    }
    if let screen, !screen.atBottom { scroll(to: screen.totalRows) }
    echoDeadline = .now + .milliseconds(200)
    let bytes = Data(text.utf8)
    send(.input, bytes: bytes)
    inspectAfterInput(bytes)
  }

  /// A local shell's last OSC 133 C can span the entire SSH login. Use only the submit
  /// or interrupt boundary, never collect the text typed into a remote session.
  private func inspectAfterInput(_ bytes: Data) {
    guard let last = bytes.last, last == 13 || last == 10 || last == 3 else { return }
    if let onSSHInput {
      onSSHInput()
    } else if liveState.phase == .unknown && bytes.count == 1 {
      inspectForeground()
    }
  }

  private func send(_ opcode: TerminalFrame.Opcode, bytes: Data, reply: Bool = false) {
    guard controlling, let streamID, let writes else { return }
    let flags: UInt8 = reply && subscription?.slot != nil ? TerminalFrame.queryReply : 0
    let packet = TerminalFrame(opcode: opcode, streamID: streamID, flags: flags, payload: bytes)
    if case .dropped = writes.yield(.frame(packet)) {
      finish(.overloaded)
    }
  }

  private func present(_ next: TerminalScreen) {
    if screen?.alternate != next.alternate {
      resetSelection()
    } else if let selectionID, selectionID == next.selectionID, textSelection != next.selectedRange {
      textSelection = next.selectedRange
    }
    screen = next
  }

  private func resetSelection() {
    selectionTask?.cancel()
    selectionTask = nil
    selectionID = nil
    if textSelection != nil { textSelection = nil }
  }

  public func selectText(_ range: TerminalSelection?, unit: TerminalSelectionUnit = .cells) {
    guard let decoder, screen != nil else { return }
    if range == nil, textSelection == nil, selectionID == nil { return }
    selectionTask?.cancel()
    let id = UUID()
    selectionID = id
    if textSelection != range { textSelection = range }
    selectionTask = Task { [weak self] in
      let actual = await decoder.select(range, unit: unit, id: id)
      guard let self, self.selectionID == id, self.decoder === decoder, !Task.isCancelled else { return }
      if actual != self.textSelection { self.textSelection = actual }
      self.selectionTask = nil
      if actual == nil { self.selectionID = nil }
    }
  }

  public func selectedText() async -> String? {
    guard let id = selectionID, let decoder else { return nil }
    await selectionTask?.value
    let text = await decoder.copySelection(id: id)
    guard selectionID == id, self.decoder === decoder else { return nil }
    return text
  }

  public func find(_ text: String, step: TerminalSearchStep = .initial) {
    let previous = step != .initial && searchText == text ? searchTask : nil
    if previous == nil { searchTask?.cancel() }
    searchText = text
    searchRequest = UUID()
    guard let decoder else { return }
    let request = searchRequest
    let id = generation
    searchTask = Task { [weak self] in
      await previous?.value
      if step == .initial && !text.isEmpty {
        do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
      }
      guard !Task.isCancelled, self?.generation == id, self?.searchText == text,
        let next = try? await decoder.find(text, step: step),
        let self, self.generation == id, self.decoder === decoder, self.searchRequest == request,
        !Task.isCancelled
      else { return }
      self.searchTask = nil
      self.present(next)
    }
  }

  public enum ClearResult: Equatable, Sendable { case local, synchronized, unavailable }

  /// Always clear the local emulator immediately. Only a verified controller can also
  /// clear the provider and headless buffers used for a later attachment.
  @discardableResult
  public func clearScrollback() async -> ClearResult {
    guard let decoder, screen != nil else { return .unavailable }
    let id = generation
    scrollTask?.cancel()
    resetSelection()
    guard let cleared = try? await decoder.clearScrollback(), id == generation,
      self.decoder === decoder
    else { return .unavailable }
    screen = cleared
    guard canControl, controlling, let selection, let transport else { return .local }
    clearTask?.cancel()
    let work = Task {
      do {
        try await CompanionRPC(transport).clearBuffer(selection)
        return true
      } catch { return false }
    }
    clearTask = work
    let synchronized = await work.value
    return synchronized && id == generation ? .synchronized : .unavailable
  }

  public func scroll(to offset: Int) {
    guard let decoder else { return }
    let id = generation
    scrollTask?.cancel()
    scrollTask = Task { [weak self] in
      guard !Task.isCancelled, let screen = try? await decoder.scroll(to: offset),
        self?.generation == id, !Task.isCancelled
      else { return }
      self?.present(screen)
    }
  }

  public func jumpToPrompt(_ delta: Int) {
    guard delta != 0, let decoder else { return }
    let id = generation
    let previous = scrollTask
    scrollTask = Task { [weak self] in
      await previous?.value
      guard !Task.isCancelled, self?.generation == id, let screen = try? await decoder.jumpToPrompt(delta),
        self?.generation == id, !Task.isCancelled
      else { return }
      self?.present(screen)
    }
  }

  /// Resolve file attributes away from both the main actor and the VT parser. SSH aliases
  /// can be represented as local floating shells and therefore need an explicit scope.
  public func link(at cell: TerminalCell) async -> TerminalLink? {
    guard let decoder, let selection, let screen else { return nil }
    let id = generation
    let cwd = screen.state.directoryPath ?? selection.worktreePath
    let reported = screen.state.workingDirectory
    let localCWD =
      reported?.hasPrefix("file:") != true
      || TerminalLinkCandidate.localHost(reported.flatMap { URLComponents(string: $0)?.host })
    let local =
      localCWD && selection.workspace.host == "local" && localFileScope?.isSameProcess(as: selection) == true
    guard let candidate = await decoder.link(at: cell), !Task.isCancelled, id == generation else {
      return nil
    }
    let link = await Task.detached(priority: .userInitiated) {
      candidate.resolve(local: local, directory: cwd)
    }.value
    guard id == generation, !Task.isCancelled, self.decoder === decoder,
      self.screen?.scrollOffset == screen.scrollOffset,
      self.screen?.viewport == screen.viewport, self.screen?.rows == screen.rows
    else { return nil }
    return link
  }

  private func finish(_ problem: TerminalIssue) {
    guard problem.retryable, let chosen = selection, transport != nil else {
      let previous = selection
      let last = problem == .ended || problem == .readOnly ? screen : nil
      let painter = last == nil ? nil : decoder
      retire(remember: false)
      selection = previous
      finalFrame = last
      finalDecoder = painter
      issue = problem
      return
    }
    reclaimControl = reclaimControl || controlling
    stopStream()
    issue = problem
    let id = generation
    let delay = backoff.nextDelaySeconds()
    reconnect = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, self.generation == id, !Task.isCancelled else { return }
      self.attach(chosen)
    }
  }

  /// Stop delivery before inspecting the decoder cursor. Never replay input across a disconnect.
  private func stopStream(keepWarm: Bool = false) {
    generation = UUID()
    searchTask?.cancel()
    searchTask = nil
    clearTask?.cancel()
    clearTask = nil
    controlling = false
    writes?.finish()
    writes = nil
    firstReplies = nil
    for task in [input, output, render, reflow, resize, watchdog, scrollTask, inspection, reconnect] {
      task?.cancel()
    }
    input = nil
    output = nil
    render = nil
    reflow = nil
    resize = nil
    watchdog = nil
    scrollTask = nil
    inspection = nil
    reconnect = nil
    subscription?.close(keeping: keepWarm ? decoder : nil)
    subscription = nil
    streamID = nil
    syncingSnapshot = false
    isConnecting = false
    needsPaint = false
    nextPaint = nil
    echoDeadline = nil
    waitingToPaint = false
  }

  private func retire(remember: Bool = true) {
    stopStream(keepWarm: remember && controlling && canControl)
    resetSelection()
    if !searchText.isEmpty, let decoder {
      Task { await decoder.clearSearch() }
    }
    searchText = ""
    backoff.reset()
    reclaimControl = false
    if let selection {
      recentDirectories.removeAll { $0.0.id == selection.id }
      retained.removeAll { $0.terminal.id == selection.id || $0.until <= .now }
      if remember, let screen, let decoder {
        var last = liveState
        last.phase = .unknown
        last.command = nil
        last.alternate = false
        recentDirectories.insert((selection, last), at: 0)
        if recentDirectories.count > 16 { recentDirectories.removeLast() }
        retained.insert(
          .init(
            terminal: selection, screen: screen, decoder: decoder, state: liveState, palette: palette,
            until: .now + .seconds(120)), at: 0)
        if retained.count > 2 { retained.removeLast() }
        evict?.cancel()
        evict = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(120)) } catch { return }
          self?.retained.removeAll { $0.until <= .now }
        }
      }
    }
    liveState = TerminalLiveState()
    decoder = nil
    finalDecoder = nil
    finalFrame = nil
    screen = nil
    issue = nil
    selection = nil
  }

  public func unbind() {
    binding = UUID()
    retire()
    transport = nil
    terminals = []
    loading = false
    listError = nil
  }
}
