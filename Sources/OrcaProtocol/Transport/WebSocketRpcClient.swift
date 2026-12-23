import Foundation
import OSLog

/// Full E2EE v2 WebSocket RPC client for Orca supporting both unary calls (with per-call
/// timeouts, cancellation cleanup, and strictly ordered encrypted frame delivery) and
/// multiplexed real-time streaming subscriptions.
public actor WebSocketRpcClient: OrcaTerminalMultiplexTransport {
  private struct PendingCall {
    let continuation: CheckedContinuation<JSONValue, any Error>
    let timeoutTask: Task<Void, Never>
    /// Its frame is sealed, so it is on its way. Until then the host can’t have seen it.
    var mayHaveLeft = false
  }

  private static let logger = Logger(subsystem: "ai.forcas.app", category: "websocket-rpc")

  private let offer: OrcaPairingOffer
  private let capabilities: [String]?
  private let otherBinary: (@Sendable (Data) -> Void)?
  private var terminalRoutes = TerminalRoutes()
  private let handshakeTimeout: Duration
  private let heartbeat: Duration
  private let openSocket: @Sendable (URL) -> WebSocketConnection
  private var connection: WebSocketConnection?
  private var e2ee: E2EEv2ClientSession?
  private var receiveLoopTask: Task<Void, Never>?
  private var heartbeatTask: Task<Void, Never>?
  /// When the host last sent anything. Time asleep doesn’t count as silence.
  private var lastHeard = SuspendingClock.Instant.now
  private var sendChain: Task<Void, Never>?

  private var pendingCalls: [String: PendingCall] = [:]
  private var streamHandlers: [String: @Sendable (OrcaRpcStreamFrame) -> Void] = [:]
  private var stateHandler: (@Sendable (OrcaRpcTransportState) -> Void)?
  public private(set) var state: OrcaRpcTransportState = .disconnected

  public init(
    offer: OrcaPairingOffer,
    capabilities: [String]? = nil,
    otherBinary: (@Sendable (Data) -> Void)? = nil,
    handshakeTimeout: Duration = .seconds(10)
  ) {
    self.init(
      offer: offer, capabilities: capabilities, otherBinary: otherBinary,
      handshakeTimeout: handshakeTimeout, openSocket: { WebSocketConnection(url: $0) })
  }

  init(
    offer: OrcaPairingOffer, capabilities: [String]? = nil,
    otherBinary: (@Sendable (Data) -> Void)? = nil, handshakeTimeout: Duration = .seconds(10),
    heartbeat: Duration = .seconds(10), openSocket: @escaping @Sendable (URL) -> WebSocketConnection
  ) {
    self.offer = offer
    self.capabilities = capabilities
    self.otherBinary = otherBinary
    self.handshakeTimeout = handshakeTimeout
    self.heartbeat = heartbeat
    self.openSocket = openSocket
  }

  public func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {
    self.stateHandler = handler
  }

  public func connect() async throws {
    disconnect(failureReason: nil)
    updateState(.connecting)

    guard let url = URL(string: offer.endpoint) else {
      let err = OrcaPairingError.invalidURL
      updateState(.failed(err.localizedDescription))
      throw err
    }

    let socket = openSocket(url)
    connection = socket
    // The attempt ends here even if the socket never reports back. Time asleep counts, so an attempt
    // that slept through its deadline is over as soon as the Mac wakes.
    let deadline = Task { [handshakeTimeout] in
      do { try await Task.sleep(for: handshakeTimeout) } catch { return }
      socket.retire(OrcaRpcError.timeout, code: .goingAway)
    }
    defer { deadline.cancel() }

    do {
      try await withTaskCancellationHandler {
        try await handshake(socket)
      } onCancel: {
        socket.retire(CancellationError(), code: .goingAway)
      }
    } catch {
      if connection === socket { disconnect(failureReason: error.localizedDescription) }
      throw error
    }
  }

  private func handshake(_ socket: WebSocketConnection) async throws {
    var e2eeSession = try E2EEv2ClientSession(
      desktopPublicKeyB64: offer.publicKeyB64,
      transport: .direct
    )

    // 1. Send plaintext e2ee_hello v2.
    let hello = try e2eeSession.helloJSON()
    try await socket.send(.string(hello))

    // 2. Receive plaintext e2ee_ready v2.
    let readyMsg = try await socket.receive()
    guard case .string(let readyText) = readyMsg else {
      throw E2EEv2Error.invalidReadyFrame
    }
    try e2eeSession.acceptReadyJSON(readyText)

    // 3. Send sealed e2ee_auth v2 token frame.
    let authFrame = try e2eeSession.sealTokenAuth(
      deviceToken: offer.deviceToken, clientCapabilities: capabilities)
    try await socket.send(.string(authFrame))

    // 4. Receive sealed e2ee_authenticated v2 reply.
    let authReplyMsg = try await socket.receive()
    guard case .string(let authReplyFrame) = authReplyMsg else {
      throw E2EEv2Error.decryptFailed
    }
    let authPlain = try e2eeSession.openText(authReplyFrame)
    guard e2eeSession.isAuthenticatedReply(authPlain) else {
      throw OrcaRpcError.rpcError(
        code: "unauthorized",
        message: "E2EE authentication rejected by host"
      )
    }

    guard connection === socket, !Task.isCancelled else { throw CancellationError() }
    self.e2ee = e2eeSession
    updateState(.connected)
    Self.logger.info("E2EE v2 WebSocket session established")
    startReceiveLoop(socket)
    startHeartbeatLoop(socket)
  }

  public func disconnect(failureReason: String? = nil) {
    receiveLoopTask?.cancel()
    receiveLoopTask = nil
    heartbeatTask?.cancel()
    heartbeatTask = nil
    sendChain?.cancel()
    sendChain = nil
    connection?.retire(OrcaRpcError.closed)
    connection = nil
    e2ee = nil

    let pending = pendingCalls
    pendingCalls.removeAll()
    for (_, call) in pending {
      call.timeoutTask.cancel()
      call.continuation.resume(throwing: call.mayHaveLeft ? OrcaRpcError.closed : OrcaRpcError.notSent)
    }
    for id in terminalRoutes.requests {
      streamHandlers[id]?(.init(id: id, ok: false, errorCode: "connection_closed"))
    }
    streamHandlers.removeAll()
    terminalRoutes = TerminalRoutes()

    if let reason = failureReason {
      updateState(.failed(reason))
    } else {
      updateState(.disconnected)
    }
  }

  public func call(
    method: String,
    params: [String: JSONValue]? = nil,
    timeoutSeconds: TimeInterval = 15
  ) async throws -> JSONValue {
    guard state == .connected, let socket = connection, e2ee != nil else {
      throw OrcaRpcError.notSent
    }
    let interval = ForcasSignposts.beginRPC(method: method)
    defer { ForcasSignposts.end(interval) }
    let requestId = UUID().uuidString
    var req: [String: JSONValue] = [
      "id": .string(requestId),
      "method": .string(method),
      "deviceToken": .string(offer.deviceToken)
    ]
    if let params {
      req["params"] = .object(params)
    }
    let jsonText = try JSONValue.object(req).encodeToString()
    let clampedTimeout = OrcaRpcTimeout.clamped(timeoutSeconds, least: 0.25, fallback: 15)

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        let timeoutTask = Task { [weak self] in
          try? await Task.sleep(for: .seconds(clampedTimeout))
          guard !Task.isCancelled else { return }
          await self?.failPendingCall(id: requestId, error: OrcaRpcError.timeout)
        }
        pendingCalls[requestId] = PendingCall(
          continuation: continuation,
          timeoutTask: timeoutTask
        )
        enqueueFireAndForgetSend(plaintext: jsonText, socket: socket, pendingID: requestId) {
          [weak self] error in
          await self?.failPendingCall(id: requestId, error: error)
        }
      }
    } onCancel: {
      Task {
        await self.failPendingCall(id: requestId, error: CancellationError())
      }
    }
  }

  @discardableResult
  public func subscribe(
    method: String,
    params: [String: JSONValue]? = nil,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) async throws -> String {
    guard state == .connected, let socket = connection, e2ee != nil else {
      throw OrcaRpcError.closed
    }
    try Task.checkCancellation()
    let requestId = UUID().uuidString

    var req: [String: JSONValue] = [
      "id": .string(requestId),
      "method": .string(method),
      "deviceToken": .string(offer.deviceToken)
    ]
    if let params {
      req["params"] = .object(params)
    }
    let jsonText = try JSONValue.object(req).encodeToString()
    try terminalRoutes.register(method, id: requestId)
    streamHandlers[requestId] = onFrame
    do {
      try await enqueueEncryptedSend(plaintext: jsonText, socket: socket)
    } catch {
      cancelLocalStream(requestId: requestId)
      throw error
    }
    return requestId
  }

  public func cancelLocalStream(requestId: String) {
    streamHandlers.removeValue(forKey: requestId)
    terminalRoutes.cancel(requestId)
  }

  public func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) async throws {
    let reserved = try terminalRoutes.prepare(frame, request: requestID)
    do {
      try await sendBinary(frame.encoded, streamID: frame.streamID, requestID: requestID)
      if frame.opcode == .unsubscribe { terminalRoutes.release(frame.streamID, request: requestID) }
    } catch {
      if let reserved { terminalRoutes.release(reserved, request: requestID) }
      throw error
    }
  }

  public func sendAuxiliaryBinary(_ data: Data) async throws {
    guard otherBinary != nil, data.first != 0x74 else { throw OrcaRpcError.invalidResponse }
    try await sendBinary(data, streamID: nil, requestID: nil)
  }

  private func sendBinary(_ data: Data, streamID: UInt32?, requestID: String?) async throws {
    guard state == .connected, let socket = connection, !Task.isCancelled else { throw OrcaRpcError.closed }
    let previous = sendChain
    let send = Task<Void, any Error> { [weak self] in
      await previous?.value
      guard let self, !Task.isCancelled else { throw CancellationError() }
      let frame = try await self.sealBinary(data, socket: socket, streamID: streamID, requestID: requestID)
      try await self.write(.data(frame), to: socket)
    }
    sendChain = Task { _ = try? await send.value }
    try await withTaskCancellationHandler {
      try await send.value
    } onCancel: {
      send.cancel()
    }
  }

  private func sealBinary(
    _ data: Data, socket: WebSocketConnection, streamID: UInt32?, requestID: String?
  ) throws -> Data {
    guard connection === socket, var session = e2ee, !Task.isCancelled else { throw OrcaRpcError.closed }
    if let streamID, terminalRoutes[streamID] != requestID { throw OrcaRpcError.closed }
    let frame = try session.seal(data, payloadKind: .binary)
    e2ee = session
    return frame
  }

  // MARK: - Strictly Ordered E2EE Outbound Queue

  private func sealNextTextFrame(
    _ plaintext: String, socket: WebSocketConnection, pendingID: String? = nil
  ) throws -> String {
    if let pendingID, pendingCalls[pendingID] == nil { throw CancellationError() }
    guard connection === socket, var currentE2EE = e2ee else { throw OrcaRpcError.closed }
    let sealed = try currentE2EE.sealText(plaintext)
    self.e2ee = currentE2EE
    if let pendingID { pendingCalls[pendingID]?.mayHaveLeft = true }
    return sealed
  }

  /// Once an ordered encrypted frame has been sealed, a failed or timed-out
  /// write retires the whole connection. The next message must use a fresh session.
  private func write(_ message: WebSocketConnection.Message, to socket: WebSocketConnection) async throws {
    guard connection === socket else { throw OrcaRpcError.closed }
    let watchdog = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(8)) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.failCurrent(socket, reason: "WebSocket write timed out")
    }
    defer { watchdog.cancel() }
    do {
      try await socket.send(message)
    } catch {
      failCurrent(socket, reason: "WebSocket write failed")
      throw error
    }
  }

  private func failCurrent(_ socket: WebSocketConnection, reason: String) {
    guard connection === socket else { return }
    disconnect(failureReason: reason)
  }

  private func enqueueEncryptedSend(
    plaintext: String,
    socket: WebSocketConnection
  ) async throws {
    let previous = sendChain
    let sendTask = Task<Void, any Error> { [weak self] in
      await previous?.value
      guard !Task.isCancelled, let self else { throw OrcaRpcError.closed }
      let sealed = try await self.sealNextTextFrame(plaintext, socket: socket)
      try await self.write(.string(sealed), to: socket)
    }
    sendChain = Task { _ = try? await sendTask.value }
    try await sendTask.value
  }

  private func enqueueFireAndForgetSend(
    plaintext: String,
    socket: WebSocketConnection,
    pendingID: String,
    onError: @escaping @Sendable (any Error) async -> Void
  ) {
    let previous = sendChain
    sendChain = Task { [weak self] in
      await previous?.value
      guard !Task.isCancelled, let self else {
        await onError(OrcaRpcError.closed)
        return
      }
      do {
        let sealed = try await self.sealNextTextFrame(plaintext, socket: socket, pendingID: pendingID)
        try await self.write(.string(sealed), to: socket)
      } catch {
        await onError(error)
      }
    }
  }

  // MARK: - Internals

  private func failPendingCall(id: String, error: any Error) {
    guard let pending = pendingCalls.removeValue(forKey: id) else { return }
    pending.timeoutTask.cancel()
    if pending.mayHaveLeft || error is CancellationError {
      pending.continuation.resume(throwing: error)
    } else {
      pending.continuation.resume(throwing: OrcaRpcError.notSent)
    }
  }

  private func updateState(_ next: OrcaRpcTransportState) {
    state = next
    let handler = stateHandler
    handler?(next)
  }

  private func startHeartbeatLoop(_ socket: WebSocketConnection) {
    heartbeatTask?.cancel()
    lastHeard = .now
    heartbeatTask = Task { [weak self, heartbeat] in
      var pause = heartbeat
      while !Task.isCancelled {
        do { try await Task.sleep(for: pause, clock: .suspending) } catch { break }
        guard !Task.isCancelled, let next = await self?.sendHeartbeat(socket) else { break }
        pause = next
      }
    }
  }

  /// Anything the host sends shows that it is there, not only its answer to a ping: that one waits
  /// behind a long page on a slow line. Two and a half beats of silence end the connection, as in Orca.
  /// Returns the wait until the next beat, or nil once this connection is over.
  private func sendHeartbeat(_ socket: WebSocketConnection) -> Duration? {
    guard connection === socket else { return nil }
    let left = heartbeat * 2.5 - lastHeard.duration(to: .now)
    guard left > .zero else {
      failCurrent(socket, reason: "Heartbeat timed out")
      return nil
    }
    socket.ping { [weak self] failed in
      Task { await self?.receivePong(socket, failed: failed) }
    }
    return min(heartbeat, left)
  }

  private func receivePong(_ socket: WebSocketConnection, failed: Bool) {
    guard connection === socket else { return }
    if failed { failCurrent(socket, reason: "Heartbeat failed") } else { lastHeard = .now }
  }

  private func startReceiveLoop(_ socket: WebSocketConnection) {
    receiveLoopTask?.cancel()
    receiveLoopTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          let message = try await socket.receive()
          guard let self, !Task.isCancelled else { break }
          try await self.receive(message, on: socket)
        } catch {
          if !Task.isCancelled {
            Self.logger.warning("WebSocket receive loop ended")
            await self?.failCurrent(socket, reason: "WebSocket closed")
          }
          break
        }
      }
    }
  }

  private func receive(_ message: WebSocketConnection.Message, on socket: WebSocketConnection) throws {
    guard connection === socket, !Task.isCancelled else { return }
    lastHeard = .now
    switch message {
    case .string(let sealedFrame): try handleIncomingTextFrame(sealedFrame)
    case .data(let data): try consumeBinaryFrame(data)
    @unknown default: break
    }
  }

  private func consumeBinaryFrame(_ data: Data) throws {
    guard var session = e2ee else { return }
    let payload = try session.open(data, payloadKind: .binary)
    e2ee = session
    guard payload.first == 0x74 else {
      otherBinary?(payload)
      return
    }
    guard let frame = TerminalFrame(decoding: payload),
      let id = terminalRoutes[frame.streamID], let observer = streamHandlers[id]
    else { return }
    observer(OrcaRpcStreamFrame(id: id, ok: true, terminal: frame))
  }

  private func handleIncomingTextFrame(_ frameB64: String) throws {
    guard var currentE2EE = e2ee else { return }
    let plaintext = try currentE2EE.openText(frameB64)
    self.e2ee = currentE2EE

    let decoded: JSONValue
    do {
      decoded = try JSONValue.decode(from: plaintext)
    } catch {
      Self.logger.warning("Failed to decode RPC frame")
      return
    }

    if decoded["_keepalive"]?.boolValue == true { return }
    guard let id = decoded["id"]?.stringValue else { return }
    let ok = decoded["ok"]?.boolValue == true

    if let handler = streamHandlers[id] {
      let err = decoded["error"]
      let frame = OrcaRpcStreamFrame(
        id: id,
        ok: ok,
        result: decoded["result"],
        errorCode: err?["code"]?.stringValue,
        errorMessage: err?["message"]?.stringValue,
        refusal: OrcaRefusal(error: err)
      )
      let type = frame.result?["type"]?.stringValue
      if terminalRoutes.requests.contains(id) {
        let delivery = try terminalRoutes.receive(frame)
        if delivery != .ignore { handler(frame) }
        if delivery == .finish { cancelLocalStream(requestId: id) }
        return
      }
      handler(frame)
      if !ok || type == "end" { cancelLocalStream(requestId: id) }
      return
    }

    if let pending = pendingCalls.removeValue(forKey: id) {
      pending.timeoutTask.cancel()
      if ok {
        pending.continuation.resume(returning: decoded["result"] ?? .null)
      } else if let err = decoded["error"] {
        let code = err["code"]?.stringValue ?? "unknown"
        let msg = err["message"]?.stringValue ?? "RPC error"
        pending.continuation.resume(
          throwing: OrcaRpcError.rpcError(code: code, message: msg, refusal: OrcaRefusal(error: err)))
      } else {
        pending.continuation.resume(throwing: OrcaRpcError.invalidResponse)
      }
    }
  }
}
