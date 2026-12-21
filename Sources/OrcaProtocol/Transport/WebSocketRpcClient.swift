import Foundation
import OSLog

/// Full E2EE v2 WebSocket RPC client for Orca supporting both unary calls (with per-call
/// timeouts, cancellation cleanup, and strictly ordered encrypted frame delivery) and
/// multiplexed real-time streaming subscriptions.
public actor WebSocketRpcClient: OrcaTerminalTransport {
  private struct PendingCall {
    let continuation: CheckedContinuation<JSONValue, any Error>
    let timeoutTask: Task<Void, Never>
  }

  private static let logger = Logger(subsystem: "ai.forcas.app", category: "websocket-rpc")

  private let offer: OrcaPairingOffer
  private let capabilities: [String]?
  private let otherBinary: (@Sendable (Data) -> Void)?
  private var terminalRequests: Set<String> = []
  private var terminalStreams: [UInt32: String] = [:]
  private var session: URLSession?
  private var task: URLSessionWebSocketTask?
  private var e2ee: E2EEv2ClientSession?
  private var receiveLoopTask: Task<Void, Never>?
  private var heartbeatTask: Task<Void, Never>?
  private var awaitingPong = false
  private var sendChain: Task<Void, Never>?

  private var pendingCalls: [String: PendingCall] = [:]
  private var streamHandlers: [String: @Sendable (OrcaRpcStreamFrame) -> Void] = [:]
  private var stateHandler: (@Sendable (OrcaRpcTransportState) -> Void)?
  public private(set) var state: OrcaRpcTransportState = .disconnected

  public init(
    offer: OrcaPairingOffer,
    capabilities: [String]? = nil,
    otherBinary: (@Sendable (Data) -> Void)? = nil
  ) {
    self.offer = offer
    self.capabilities = capabilities
    self.otherBinary = otherBinary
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

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 10
    config.waitsForConnectivity = false
    let urlSession = URLSession(configuration: config)
    let wsTask = urlSession.webSocketTask(with: url)
    wsTask.maximumMessageSize = 16 * 1024 * 1024
    wsTask.resume()

    self.session = urlSession
    self.task = wsTask
    let timeout = Task {
      do { try await Task.sleep(for: .seconds(10)) } catch { return }
      wsTask.cancel(with: .goingAway, reason: nil)
    }
    defer { timeout.cancel() }

    do {
      try await withTaskCancellationHandler {
        try await handshake(wsTask)
      } onCancel: {
        wsTask.cancel(with: .goingAway, reason: nil)
      }
    } catch {
      if task === wsTask { disconnect(failureReason: error.localizedDescription) }
      throw error
    }
  }

  private func handshake(_ wsTask: URLSessionWebSocketTask) async throws {
    var e2eeSession = try E2EEv2ClientSession(
      desktopPublicKeyB64: offer.publicKeyB64,
      transport: .direct
    )

    // 1. Send plaintext e2ee_hello v2.
    let hello = try e2eeSession.helloJSON()
    try await wsTask.send(.string(hello))

    // 2. Receive plaintext e2ee_ready v2.
    let readyMsg = try await wsTask.receive()
    guard case .string(let readyText) = readyMsg else {
      throw E2EEv2Error.invalidReadyFrame
    }
    try e2eeSession.acceptReadyJSON(readyText)

    // 3. Send sealed e2ee_auth v2 token frame.
    let authFrame = try e2eeSession.sealTokenAuth(
      deviceToken: offer.deviceToken, clientCapabilities: capabilities)
    try await wsTask.send(.string(authFrame))

    // 4. Receive sealed e2ee_authenticated v2 reply.
    let authReplyMsg = try await wsTask.receive()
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

    guard task === wsTask, !Task.isCancelled else { throw CancellationError() }
    self.e2ee = e2eeSession
    updateState(.connected)
    Self.logger.info("E2EE v2 WebSocket session established")
    startReceiveLoop(wsTask: wsTask)
    startHeartbeatLoop(wsTask: wsTask)
  }

  public func disconnect(failureReason: String? = nil) {
    receiveLoopTask?.cancel()
    receiveLoopTask = nil
    heartbeatTask?.cancel()
    heartbeatTask = nil
    awaitingPong = false
    sendChain?.cancel()
    sendChain = nil
    task?.cancel(with: .normalClosure, reason: nil)
    task = nil
    session?.invalidateAndCancel()
    session = nil
    e2ee = nil

    let pending = pendingCalls
    pendingCalls.removeAll()
    for (_, call) in pending {
      call.timeoutTask.cancel()
      call.continuation.resume(throwing: OrcaRpcError.closed)
    }
    for id in terminalRequests {
      streamHandlers[id]?(.init(id: id, ok: false, errorCode: "connection_closed"))
    }
    streamHandlers.removeAll()
    terminalRequests.removeAll()
    terminalStreams.removeAll()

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
    guard state == .connected, let wsTask = task, e2ee != nil else {
      throw OrcaRpcError.closed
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
    let clampedTimeout = timeoutSeconds.isFinite ? min(300, max(timeoutSeconds, 0.25)) : 15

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
        enqueueFireAndForgetSend(plaintext: jsonText, wsTask: wsTask, pendingID: requestId) {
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
    guard state == .connected, let wsTask = task, e2ee != nil else {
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
    streamHandlers[requestId] = onFrame
    if method == "terminal.subscribe" { terminalRequests.insert(requestId) }
    do {
      try await enqueueEncryptedSend(plaintext: jsonText, wsTask: wsTask)
    } catch {
      cancelLocalStream(requestId: requestId)
      throw error
    }
    return requestId
  }

  public func cancelLocalStream(requestId: String) {
    streamHandlers.removeValue(forKey: requestId)
    terminalRequests.remove(requestId)
    terminalStreams = terminalStreams.filter { $0.value != requestId }
  }

  public func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) async throws {
    guard terminalStreams[frame.streamID] == requestID else { throw OrcaRpcError.closed }
    try await sendBinary(frame.encoded, streamID: frame.streamID, requestID: requestID)
  }

  public func sendAuxiliaryBinary(_ data: Data) async throws {
    guard otherBinary != nil, data.first != 0x74 else { throw OrcaRpcError.invalidResponse }
    try await sendBinary(data, streamID: nil, requestID: nil)
  }

  private func sendBinary(_ data: Data, streamID: UInt32?, requestID: String?) async throws {
    guard state == .connected, let wsTask = task, !Task.isCancelled else { throw OrcaRpcError.closed }
    let previous = sendChain
    let send = Task<Void, any Error> { [weak self] in
      await previous?.value
      guard let self, !Task.isCancelled else { throw CancellationError() }
      let frame = try await self.sealBinary(data, task: wsTask, streamID: streamID, requestID: requestID)
      try await self.write(.data(frame), to: wsTask)
    }
    sendChain = Task { _ = try? await send.value }
    try await withTaskCancellationHandler {
      try await send.value
    } onCancel: {
      send.cancel()
    }
  }

  private func sealBinary(
    _ data: Data, task socket: URLSessionWebSocketTask, streamID: UInt32?, requestID: String?
  ) throws -> Data {
    guard task === socket, var session = e2ee, !Task.isCancelled else { throw OrcaRpcError.closed }
    if let streamID, terminalStreams[streamID] != requestID { throw OrcaRpcError.closed }
    let frame = try session.seal(data, payloadKind: .binary)
    e2ee = session
    return frame
  }

  // MARK: - Strictly Ordered E2EE Outbound Queue

  private func sealNextTextFrame(
    _ plaintext: String, socket: URLSessionWebSocketTask, pendingID: String? = nil
  ) throws -> String {
    if let pendingID, pendingCalls[pendingID] == nil { throw CancellationError() }
    guard task === socket, var currentE2EE = e2ee else { throw OrcaRpcError.closed }
    let sealed = try currentE2EE.sealText(plaintext)
    self.e2ee = currentE2EE
    return sealed
  }

  /// Once an ordered encrypted frame has been sealed, a failed or timed-out
  /// write retires the whole connection. The next message must use a fresh session.
  private func write(_ message: URLSessionWebSocketTask.Message, to socket: URLSessionWebSocketTask)
    async throws
  {
    guard socket === task else { throw OrcaRpcError.closed }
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

  private func failCurrent(_ socket: URLSessionWebSocketTask, reason: String) {
    guard task === socket else { return }
    disconnect(failureReason: reason)
  }

  private func enqueueEncryptedSend(
    plaintext: String,
    wsTask: URLSessionWebSocketTask
  ) async throws {
    let previous = sendChain
    let sendTask = Task<Void, any Error> { [weak self] in
      await previous?.value
      guard !Task.isCancelled, let self else { throw OrcaRpcError.closed }
      let sealed = try await self.sealNextTextFrame(plaintext, socket: wsTask)
      try await self.write(.string(sealed), to: wsTask)
    }
    sendChain = Task { _ = try? await sendTask.value }
    try await sendTask.value
  }

  private func enqueueFireAndForgetSend(
    plaintext: String,
    wsTask: URLSessionWebSocketTask,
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
        let sealed = try await self.sealNextTextFrame(plaintext, socket: wsTask, pendingID: pendingID)
        try await self.write(.string(sealed), to: wsTask)
      } catch {
        await onError(error)
      }
    }
  }

  // MARK: - Internals

  private func failPendingCall(id: String, error: any Error) {
    if let pending = pendingCalls.removeValue(forKey: id) {
      pending.timeoutTask.cancel()
      pending.continuation.resume(throwing: error)
    }
  }

  private func updateState(_ next: OrcaRpcTransportState) {
    state = next
    let handler = stateHandler
    handler?(next)
  }

  private func startHeartbeatLoop(wsTask: URLSessionWebSocketTask) {
    heartbeatTask?.cancel()
    heartbeatTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(15)) } catch { break }
        guard !Task.isCancelled, await self?.sendHeartbeat(wsTask) == true else { break }
      }
    }
  }

  private func sendHeartbeat(_ socket: URLSessionWebSocketTask) -> Bool {
    guard task === socket else { return false }
    if awaitingPong {
      failCurrent(socket, reason: "Heartbeat timed out")
      return false
    }
    awaitingPong = true
    socket.sendPing { [weak self] error in
      let failed = error != nil
      Task { await self?.receivePong(socket, failed: failed) }
    }
    return true
  }

  private func receivePong(_ socket: URLSessionWebSocketTask, failed: Bool) {
    guard task === socket else { return }
    if failed { failCurrent(socket, reason: "Heartbeat failed") } else { awaitingPong = false }
  }

  private func startReceiveLoop(wsTask: URLSessionWebSocketTask) {
    receiveLoopTask?.cancel()
    receiveLoopTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          let message = try await wsTask.receive()
          guard let self, !Task.isCancelled else { break }
          try await self.receive(message, on: wsTask)
        } catch {
          if !Task.isCancelled {
            Self.logger.warning("WebSocket receive loop ended")
            await self?.failCurrent(wsTask, reason: "WebSocket closed")
          }
          break
        }
      }
    }
  }

  private func receive(_ message: URLSessionWebSocketTask.Message, on socket: URLSessionWebSocketTask) throws
  {
    guard task === socket, !Task.isCancelled else { return }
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
      let id = terminalStreams[frame.streamID], let observer = streamHandlers[id]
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
      if terminalRequests.contains(id), type == "subscribed",
        let value = frame.result?["streamId"]?.intValue, let stream = UInt32(exactly: value)
      {
        guard terminalStreams[stream] == nil || terminalStreams[stream] == id else {
          throw OrcaRpcError.invalidResponse
        }
        terminalStreams[stream] = id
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
