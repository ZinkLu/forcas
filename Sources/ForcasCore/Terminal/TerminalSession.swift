import Combine
import Foundation
import OrcaProtocol

@MainActor
public final class TerminalSession: ObservableObject {
  @Published public private(set) var terminals: [OrcaTerminal] = []
  @Published public private(set) var selection: OrcaTerminal?
  @Published public private(set) var screen: TerminalScreen?
  @Published public private(set) var isConnecting = false
  @Published public private(set) var controlling = false
  @Published public private(set) var issue: TerminalIssue?
  @Published public private(set) var listError: String?
  @Published public private(set) var loading = false
  public private(set) var liveState = TerminalLiveState()
  var onStateChange: ((OrcaTerminal, TerminalLiveState) -> Void)?
  var onInspection: ((OrcaTerminal, TerminalForeground?) -> Void)?
  private var inspection: Task<Void, Never>?
  private var recentDirectories: [(OrcaTerminal, TerminalLiveState)] = []
  private var inspectOffset = 0
  public var canControl: Bool { screen != nil && issue == nil && selection?.writable == true }

  private var transport: (any OrcaUnaryRpcTransport)?
  private var workspace: OrcaWorkspace.Key?
  private var runtime: String?
  private var choice: OrcaTerminal?
  private var binding = UUID()
  private var generation = UUID()
  private var request: String?
  private var clientID = ""
  private var streamID: UInt32?
  private var decoder: TerminalDecoder?
  private var viewport: TerminalViewport?
  private var output: Task<Void, Never>?
  private var input: Task<Void, Never>?
  private var resize: Task<Void, Never>?
  private var render: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var scrollTask: Task<Void, Never>?
  private var needsPaint = false
  private var writes: AsyncStream<TerminalFrame>.Continuation?
  private var firstReplies: (time: ContinuousClock.Instant, bytes: Data)?

  public init() {}

  func state(for terminal: OrcaTerminal) -> TerminalLiveState {
    if let selection, terminal.isSameProcess(as: selection) { return liveState }
    return recentDirectories.first(where: { $0.0.isSameProcess(as: terminal) })?.1 ?? TerminalLiveState()
  }

  /// Rotate through visible rows in bounded batches so a large host cannot monopolize inspection.
  func inspectionBatch(_ rows: [OrcaTerminal], priority: OrcaTerminal?) -> [OrcaTerminal] {
    let limit = 6
    var batch = Array(rows.filter { priority?.isSameProcess(as: $0) == true }.prefix(1))
    let remaining = rows.filter { priority?.isSameProcess(as: $0) != true }
    guard !remaining.isEmpty else { return batch }
    let count = min(limit - batch.count, remaining.count)
    for index in 0..<count { batch.append(remaining[(inspectOffset + index) % remaining.count]) }
    inspectOffset = (inspectOffset + count) % remaining.count
    return batch
  }

  private func updateState(_ next: TerminalLiveState, terminal: OrcaTerminal) {
    guard next != liveState else { return }
    let previous = liveState
    liveState = next
    onStateChange?(terminal, next)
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
    if runtime != self.runtime { recentDirectories = [] }
    if !sameContext { choice = nil }
    if let target { choice = target }
    self.workspace = workspace
    self.runtime = runtime
    transport = client
    let id = binding
    defer { if id == binding { unbind() } }
    await refresh()
    guard id == binding, !Task.isCancelled else { return }
    if let chosen = choice {
      if let terminal = terminals.first(where: { $0.isSameProcess(as: chosen) }), terminal.connected {
        select(terminal)
      } else {
        choice = nil
        issue = .mismatch
      }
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
        if updated != selection { self.selection = updated }
        if !updated.writable && controlling { finish(.readOnly) }
      }
    } catch {
      guard binding == id, !Task.isCancelled else { return }
      listError = "Couldn’t load terminals"
      terminals = []
      if selection != nil { finish(.unavailable) }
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
    guard let client = transport as? any OrcaTerminalTransport else {
      issue = .noStream
      return
    }
    let id = generation
    clientID = "forcas-" + id.uuidString
    isConnecting = true
    watchdog = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard self?.generation == id, self?.isConnecting == true else { return }
      self?.finish(.timedOut)
    }
    output = Task { [weak self] in
      do {
        let current = try await Self.list(client, workspace: terminal.workspace, handle: terminal.id)
        guard self?.generation == id, !Task.isCancelled else { return }
        guard let confirmed = current.first(where: { $0.isSameProcess(as: terminal) && $0.connected }) else {
          throw TerminalIssue.mismatch
        }
        // A user may lose write access between listing the chooser and selecting its row.
        self?.selection = confirmed
        self?.choice = confirmed
        if let index = self?.terminals.firstIndex(where: { $0.id == confirmed.id }) {
          self?.terminals[index] = confirmed
        }
        let (frames, sink) = AsyncThrowingStream.makeStream(
          of: OrcaRpcStreamFrame.self, bufferingPolicy: .bufferingOldest(192)
        )
        let viewer = "forcas-" + id.uuidString
        let params: [String: JSONValue] = [
          "terminal": .string(terminal.id),
          "client": ["type": "desktop", "id": .string(viewer)],
          "capabilities": [
            "terminalBinaryStream": 1, "desktopViewportClaims": 1, "outputAck": 1, "writeUnavailable": 1
          ],
          "snapshotByteBudget": .int(2_097_152)
        ]
        let subscription = try await client.subscribe(method: "terminal.subscribe", params: params) { frame in
          if case .dropped = sink.yield(frame) { sink.finish(throwing: TerminalIssue.overloaded) }
          if !frame.ok || frame.result?["type"]?.stringValue == "end" { sink.finish() }
        }
        guard self?.generation == id, !Task.isCancelled else {
          sink.finish()
          Self.cancel(client: client, request: subscription, terminal: terminal.id, viewer: viewer)
          return
        }
        self?.request = subscription
        var token: String?
        var units = 0
        var lastCredit = ContinuousClock.now
        for try await frame in frames {
          guard let self, self.generation == id, !Task.isCancelled else { break }
          guard frame.id == subscription, frame.ok else { throw TerminalIssue.unavailable }
          if let packet = frame.terminal {
            guard let decoder = self.decoder, self.streamID == packet.streamID else { continue }
            let result = try await decoder.consume(packet)
            guard self.generation == id, !Task.isCancelled else { break }
            if !result.replies.isEmpty { self.answer(result.replies) }
            if let state = result.state { self.updateState(state, terminal: confirmed) }
            if result.changed { self.paint(decoder, generation: id) }
            units += result.credit
            if let token, units > 0, units >= 32_768 || lastCredit.duration(to: .now) > .milliseconds(180) {
              let reply = try await client.call(
                method: "terminal.ackOutput",
                params: ["streamToken": .string(token), "units": .int(Int64(units))], timeoutSeconds: 4
              )
              guard reply["credited"]?.boolValue != false else { throw TerminalIssue.ended }
              units = 0
              lastCredit = .now
            }
          } else if let result = frame.result {
            switch result["type"]?.stringValue {
            case "subscribed":
              guard let value = result["streamId"]?.intValue, let stream = UInt32(exactly: value) else {
                throw TerminalIssue.ended
              }
              self.streamID = stream
              self.decoder = TerminalDecoder(stream: stream)
              self.inspectForeground()
              if result["outputAck"]?.boolValue == true { token = result["streamToken"]?.stringValue }
              self.startWriter(client: client, request: subscription, stream: stream, generation: id)
            case "end": throw TerminalIssue.ended
            default: break
            }
          }
        }
      } catch {
        guard self?.generation == id, !Task.isCancelled else { return }
        self?.finish(error as? TerminalIssue ?? .unavailable)
      }
    }
  }

  private func paint(_ decoder: TerminalDecoder, generation id: UUID) {
    needsPaint = true
    guard render == nil else { return }
    render = Task { [weak self] in
      while let self, self.generation == id, !Task.isCancelled {
        guard self.needsPaint else {
          self.render = nil
          return
        }
        self.needsPaint = false
        do {
          let paintInterval = ForcasSignposts.begin("terminal.paint")
          let screen = try await decoder.screen()
          guard self.generation == id, !Task.isCancelled else {
            ForcasSignposts.end(paintInterval)
            return
          }
          if let screen {
            self.watchdog?.cancel()
            self.isConnecting = false
            self.screen = screen
          } else {
            self.needsPaint = true
          }
          ForcasSignposts.end(paintInterval)
          try await Task.sleep(for: .milliseconds(16))
        } catch {
          if self.generation == id, !Task.isCancelled { self.finish(.unavailable) }
          return
        }
      }
    }
  }

  private func startWriter(
    client: any OrcaTerminalTransport, request: String, stream: UInt32, generation id: UUID
  ) {
    let (packets, sink) = AsyncStream.makeStream(
      of: TerminalFrame.self, bufferingPolicy: .bufferingOldest(64))
    writes = sink
    input = Task { [weak self] in
      do {
        for await packet in packets {
          guard let self, self.generation == id, self.streamID == stream, self.controlling, !Task.isCancelled
          else { break }
          try await client.sendTerminalFrame(packet, requestID: request)
        }
      } catch {
        if self?.generation == id, !Task.isCancelled { self?.finish(.readOnly) }
      }
    }
  }

  public func setControl(_ enabled: Bool) {
    guard enabled != controlling, let chosen = selection else { return }
    if !enabled {
      retire()
      select(chosen)
      return
    }
    guard canControl, let viewport else { return }
    controlling = true
    sendDimensions(viewport)
    defer { firstReplies = nil }
    if let firstReplies, firstReplies.time.duration(to: .now) < .milliseconds(100) {
      send(.input, bytes: firstReplies.bytes)
    }
  }

  private func answer(_ bytes: Data) {
    guard selection?.writable == true else { return }
    if controlling {
      send(.input, bytes: bytes)
    } else if isConnecting || screen != nil {
      // Live output can beat SwiftUI's first viewport claim. Never send a late reply to a cooked prompt.
      if firstReplies == nil { firstReplies = (.now, Data()) }
      if let used = firstReplies?.bytes.count, bytes.count <= 65_536 - used {
        firstReplies?.bytes.append(bytes)
      }
    }
  }

  public func updateViewport(_ next: TerminalViewport) {
    guard next != viewport else { return }
    viewport = next
    guard controlling else { return }
    let id = generation
    resize?.cancel()
    resize = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      guard let self, self.generation == id, self.controlling else { return }
      self.sendDimensions(next)
    }
  }

  private func sendDimensions(_ size: TerminalViewport) {
    guard let payload = try? size.json.encodeToData() else { return }
    send(.claimViewport, bytes: payload)
    send(.resize, bytes: payload)
  }

  public func type(_ text: String) {
    guard controlling, canControl, !text.isEmpty else { return }
    guard text.utf8.count <= 65_536 else {
      finish(.overloaded)
      return
    }
    if let screen, !screen.atBottom { scroll(to: screen.totalRows) }
    send(.input, bytes: Data(text.utf8))
    if liveState.phase == .unknown && (text == "\r" || text == "\n" || text == "\u{3}") {
      inspectForeground()
    }
  }

  private func send(_ opcode: TerminalFrame.Opcode, bytes: Data) {
    guard controlling, let streamID, let writes else { return }
    if case .dropped = writes.yield(.init(opcode: opcode, streamID: streamID, payload: bytes)) {
      finish(.overloaded)
    }
  }

  /// A local display action, available even when the viewer has no write access.
  public func clearScrollback() async {
    guard let decoder, screen != nil else { return }
    let id = generation
    scrollTask?.cancel()
    guard let cleared = try? await decoder.clearScrollback(), id == generation,
      self.decoder === decoder
    else { return }
    screen = cleared
  }

  public func scroll(to offset: Int) {
    guard let decoder else { return }
    let id = generation
    scrollTask?.cancel()
    scrollTask = Task { [weak self] in
      guard !Task.isCancelled, let screen = try? await decoder.scroll(to: offset),
        self?.generation == id, !Task.isCancelled
      else { return }
      self?.screen = screen
    }
  }

  private static func cancel(
    client: any OrcaTerminalTransport, request: String, terminal: String, viewer: String
  ) {
    Task {
      await client.cancelLocalStream(requestId: request)
      _ = try? await client.call(
        method: "terminal.unsubscribe",
        params: [
          "requestId": .string(request), "subscriptionId": .string("\(terminal):\(viewer)"),
          "client": ["id": .string(viewer)]
        ], timeoutSeconds: 3
      )
    }
  }

  private func finish(_ problem: TerminalIssue) {
    let previous = selection
    retire()
    selection = previous
    issue = problem
  }

  private func retire() {
    inspection?.cancel()
    inspection = nil
    if let selection, screen != nil {
      recentDirectories.removeAll { $0.0.id == selection.id }
      var last = liveState
      last.phase = .unknown
      last.command = nil
      recentDirectories.insert((selection, last), at: 0)
      if recentDirectories.count > 8 { recentDirectories.removeLast() }
    }
    liveState = TerminalLiveState()
    generation = UUID()
    controlling = false
    writes?.finish()
    writes = nil
    firstReplies = nil
    for task in [input, output, render, resize, watchdog, scrollTask] { task?.cancel() }
    input = nil
    output = nil
    render = nil
    resize = nil
    watchdog = nil
    scrollTask = nil
    if let request, let terminal = selection, let client = transport as? any OrcaTerminalTransport {
      Self.cancel(client: client, request: request, terminal: terminal.id, viewer: clientID)
    }
    request = nil
    streamID = nil
    decoder = nil
    screen = nil
    issue = nil
    selection = nil
    isConnecting = false
    needsPaint = false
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
