import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

// MARK: - Test Doubles

private final class InMemoryCredentialStore: CredentialStoring {
  private let storage: OSAllocatedUnfairLock<OrcaPairingOffer?>

  init(initial: OrcaPairingOffer? = nil) {
    self.storage = OSAllocatedUnfairLock(initialState: initial)
  }

  func loadPairingOffer() -> OrcaPairingOffer? {
    storage.withLock { $0 }
  }

  func savePairingOffer(_ offer: OrcaPairingOffer) throws {
    storage.withLock { $0 = offer }
  }

  func clearPairingOffer() {
    storage.withLock { $0 = nil }
  }
}

struct StubRuntimeDiscoverer: LocalRuntimeDiscovering {
  let runtime: DiscoveredLocalRuntime?

  func discoverLocal() -> DiscoveredLocalRuntime? {
    runtime
  }
}

actor MockUnixTransport: OrcaUnaryRpcTransport {
  struct RecordedCall: Sendable {
    let method: String
    let params: [String: JSONValue]?
  }

  var calls: [RecordedCall] = []
  var handlers: [String: @Sendable ([String: JSONValue]?) throws -> JSONValue] = [:]

  func on(_ method: String, handler: @escaping @Sendable ([String: JSONValue]?) throws -> JSONValue) {
    handlers[method] = handler
  }

  func call(
    method: String,
    params: [String: JSONValue]?,
    timeoutSeconds: TimeInterval
  ) async throws -> JSONValue {
    calls.append(RecordedCall(method: method, params: params))
    if let handler = handlers[method] {
      return try handler(params)
    }
    return .object([:])
  }
}

actor MockWebSocketTransport: OrcaTerminalTransport {
  struct RecordedCall: Sendable {
    let method: String
    let params: [String: JSONValue]?
  }

  var shouldFailConnect = false
  var isConnected = false
  private var delays: [String: Duration] = [:]
  private var methodDelays: [String: Duration] = [:]
  private var pending: [String: AsyncStream<JSONValue>] = [:]

  /// Release a single response after later requests have completed, without racing a timer.
  func holdNextReply(to method: String) -> AsyncStream<JSONValue>.Continuation {
    let (stream, reply) = AsyncStream<JSONValue>.makeStream()
    pending[method] = stream
    return reply
  }

  func setDelay(method: String, duration: Duration) {
    methodDelays[method] = duration
  }

  func setDelay(sessionID: String, duration: Duration) {
    delays[sessionID] = duration
  }
  var calls: [RecordedCall] = []
  var subscribedMethods: [String] = []
  var subscriptions: [RecordedCall] = []
  var cancelledHistory: [String] = []
  var handlers: [String: @Sendable ([String: JSONValue]?) throws -> JSONValue] = [:]
  private var streamHandlersByMethod:
    [String: (id: String, handler: @Sendable (OrcaRpcStreamFrame) -> Void)] = [:]
  private var stateHandler: (@Sendable (OrcaRpcTransportState) -> Void)?

  func setFailConnect(_ shouldFail: Bool) {
    shouldFailConnect = shouldFail
  }

  private(set) var connects = 0
  private var holdsConnect = false
  private var held: [CheckedContinuation<Void, Never>] = []
  private var failsAfterStatus = false

  /// A held attempt neither succeeds nor fails, and ignores cancellation and `disconnect`.
  func setHoldConnect(_ hold: Bool) { holdsConnect = hold }

  func releaseHeldConnects() {
    for attempt in held { attempt.resume() }
    held = []
  }

  /// The next status answer is the last thing this socket delivers.
  func failAfterStatus() { failsAfterStatus = true }

  func on(_ method: String, handler: @escaping @Sendable ([String: JSONValue]?) throws -> JSONValue) {
    handlers[method] = handler
  }

  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {
    stateHandler = handler
  }

  func connect() async throws {
    connects += 1
    if holdsConnect { await withCheckedContinuation { held.append($0) } }
    if shouldFailConnect {
      stateHandler?(.failed("mock connect failed"))
      throw OrcaRpcError.closed
    }
    isConnected = true
    stateHandler?(.connected)
  }

  func disconnect(failureReason: String?) async {
    isConnected = false
    if let failureReason {
      stateHandler?(.failed(failureReason))
    } else {
      stateHandler?(.disconnected)
    }
  }

  func call(
    method: String,
    params: [String: JSONValue]?,
    timeoutSeconds: TimeInterval
  ) async throws -> JSONValue {
    calls.append(RecordedCall(method: method, params: params))
    if let stream = pending.removeValue(forKey: method) {
      var replies = stream.makeAsyncIterator()
      guard let reply = await replies.next() else { throw CancellationError() }
      return reply
    }
    if let delay = methodDelays[method] { try await Task.sleep(for: delay) }
    if let id = params?["sessionId"]?.stringValue, let delay = delays[id] {
      do { try await Task.sleep(for: delay) } catch {
        if method == "agentSession.history" { cancelledHistory.append(id) }
        throw error
      }
    }
    if failsAfterStatus, method == "status.get" {
      failsAfterStatus = false
      stateHandler?(.failed("closed after its last answer"))
    }
    if let handler = handlers[method] {
      return try handler(params)
    }
    return .object([:])
  }

  func subscribe(
    method: String,
    params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) async throws -> String {
    let id = "stream-\(method)-\(subscribedMethods.count + 1)"
    subscribedMethods.append(method)
    subscriptions.append(.init(method: method, params: params))
    streamHandlersByMethod[method] = (id, onFrame)
    return id
  }

  func cancelLocalStream(requestId: String) async {
    streamHandlersByMethod = streamHandlersByMethod.filter { $0.value.id != requestId }
  }

  func emit(method: String, result: JSONValue) {
    guard let entry = streamHandlersByMethod[method] else { return }
    entry.handler(OrcaRpcStreamFrame(id: entry.id, ok: true, result: result))
  }

  func emitTerminal(_ opcode: TerminalFrame.Opcode, _ text: String = "") {
    guard let entry = streamHandlersByMethod["terminal.subscribe"] else { return }
    entry.handler(
      .init(id: entry.id, ok: true, terminal: .init(opcode: opcode, streamID: 2, payload: Data(text.utf8))))
  }

  private(set) var writes: [TerminalFrame] = []
  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) { writes.append(frame) }

  func refuse(method: String, code: String) {
    guard let entry = streamHandlersByMethod[method] else { return }
    entry.handler(OrcaRpcStreamFrame(id: entry.id, ok: false, errorCode: code))
  }

  /// Ends a live stream the way Orca does, with a final `end` frame.
  func finish(method: String) {
    guard let entry = streamHandlersByMethod[method] else { return }
    entry.handler(OrcaRpcStreamFrame(id: entry.id, ok: true, result: ["type": "end"]))
  }
}

private final class MockTransportFactory: OrcaTransportCreating {
  let unix: MockUnixTransport
  let ws: MockWebSocketTransport

  init(unix: MockUnixTransport, ws: MockWebSocketTransport) {
    self.unix = unix
    self.ws = ws
  }

  func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport {
    unix
  }

  func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    ws
  }
}

actor MockServeProcessManager: ServeProcessManaging {
  var launchCount = 0
  var terminateCount = 0
  let errorToThrow: (any Error)?

  init(failure: (any Error)? = nil) { errorToThrow = failure }

  func launchAndAwaitReadiness(
    discoverer: any LocalRuntimeDiscovering,
    maxWaitSeconds: TimeInterval
  ) async throws {
    launchCount += 1
    if let errorToThrow { throw errorToThrow }
  }

  func terminateOwnedProcess() async {
    terminateCount += 1
  }
}

// MARK: - Tests

@MainActor
final class ForcasStoreTests: XCTestCase {
  private let sampleOffer = OrcaPairingOffer(
    v: 2,
    endpoint: "ws://127.0.0.1:6768",
    deviceToken: "tok_test",
    publicKeyB64: Data(repeating: 1, count: 32).base64EncodedString()
  )

  private let sampleBotsResponse: JSONValue = [
    "bots": [
      [
        "id": "bot-idle",
        "name": "Iris",
        "agent": "antigravity",
        "folderWorkspaceId": "ws-iris",
        "chatSessionId": "sess-iris",
        "sidebarOrder": 0
      ],
      [
        "id": "bot-work",
        "name": "Nova",
        "agent": "claude",
        "folderWorkspaceId": "ws-nova",
        "chatSessionId": "sess-nova",
        "sidebarOrder": 1
      ],
      [
        "id": "bot-attn",
        "name": "Atlas",
        "agent": "codex",
        "folderWorkspaceId": "ws-atlas",
        "chatSessionId": "sess-atlas",
        "sidebarOrder": 2
      ]
    ],
    "needsYou": [
      "bot-attn": 1
    ]
  ]

  func testStopOnlyReleasesTheClientAndLeavesSharedOrcaRunning() async {
    let manager = MockServeProcessManager()
    let ws = MockWebSocketTransport()
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: manager)
    await store.connectBestAvailable()
    XCTAssertNotNil(store.wsClient)
    store.stop()
    await Task.yield()
    let terminated = await manager.terminateCount
    XCTAssertEqual(terminated, 0)
    XCTAssertNil(store.wsClient)
    XCTAssertFalse(store.terminal.controlling)
  }

  func testConnectsViaSavedPairingSubscribesAndProcessesLiveStatusStream() async {
    let creds = InMemoryCredentialStore(initial: sampleOffer)
    let unix = MockUnixTransport()
    let ws = MockWebSocketTransport()
    let botsPayload = sampleBotsResponse
    await ws.on("bots.list") { _ in botsPayload }

    let store = ForcasStore(
      credentialStore: creds,
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager()
    )

    await store.connectBestAvailable()

    XCTAssertEqual(store.connectionStatus, .liveWebSocket(endpoint: "ws://127.0.0.1:6768"))
    XCTAssertEqual(store.bots.count, 3)

    let subscribed = await ws.subscribedMethods
    XCTAssertTrue(subscribed.contains("agentSession.subscribeStatus"))
    XCTAssertTrue(subscribed.contains("runtime.clientEvents.subscribe"))

    // Push live status snapshot: Nova is working, Iris is idle; Atlas has needsYou=1 so ranks #1.
    await ws.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "snapshot",
        "sessions": [
          [
            "sessionId": "sess-nova",
            "workspaceId": "ws-nova",
            "agent": "claude",
            "status": "working",
            "toolName": "bash",
            "toolInput": "swift test",
            "updatedAt": 2000.0
          ]
        ]
      ]
    )
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(20))

    XCTAssertEqual(store.botRows.map(\.bot.id), ["bot-attn", "bot-work", "bot-idle"])
    XCTAssertEqual(store.botRows[0].status, .attention)
    XCTAssertEqual(store.botRows[1].status, .working)
    XCTAssertEqual(store.botRows[1].subtitle, "Running a command")
    XCTAssertEqual(store.botRows[2].status, .idle)

    // Remove Nova's active session via live stream.
    await ws.emit(
      method: "agentSession.subscribeStatus",
      result: ["type": "removed", "sessionIds": ["sess-nova"]]
    )
    try? await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(store.workingRows.count, 0)

    store.stop()
  }

  func testCompletionFeedUsesEdgesOnlyAndFallsBackAfterEnd() async throws {
    let ws = MockWebSocketTransport()
    let bots = sampleBotsResponse
    await ws.on("bots.list") { _ in bots }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager()
    )
    defer { store.stop() }
    await store.connectBestAvailable()
    let feed = "agentSession.subscribeTurnCompletions"
    let subscribed = await ws.subscribedMethods
    XCTAssertEqual(subscribed.filter { $0 == feed }.count, 1)
    XCTAssertTrue(store.usesCompletionFeed)
    func state(_ name: String, _ time: Int64) async {
      await ws.emit(
        method: "agentSession.subscribeStatus",
        result: [
          "type": "status",
          "session": [
            "sessionId": "sess-nova", "workspaceId": "ws-nova", "updatedAt": .int(time),
            "status": .string(name)
          ]
        ])
    }
    func completed(_ bot: String, _ time: Int64) async {
      await ws.emit(
        method: feed,
        result: [
          "type": "completion",
          "completion": [
            "outcome": "success", "turnId": "t1", "sessionId": .string("sess-\(bot)"),
            "scope": ["executionHostId": "local", "workspaceId": .string("ws-\(bot)")],
            "completedAt": .int(time)
          ]
        ])
    }
    await state("working", 1)
    await state("idle", 2)
    await state("working", 1)
    try await Task.sleep(for: .milliseconds(55))
    XCTAssertEqual(store.sessionStatuses["sess-nova"]?.status, .idle)
    XCTAssertEqual(store.completions.event, 0)
    await completed("iris", 3)
    await completed("nova", 4)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(store.completions.ids, ["bot-work", "bot-idle"])
    XCTAssertEqual(store.completions.event, 1)
    await completed("iris", 5)
    await store.refreshBots()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(store.completions.event, 1)
    XCTAssertEqual(store.avatarRows.first?.id, "bot-work")
    XCTAssertNil(store.activeSessionId)
    await ws.emit(method: feed, result: ["type": "end"])
    await state("working", 6)
    await state("idle", 7)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertFalse(store.usesCompletionFeed)
    XCTAssertEqual(store.completions.event, 2)
  }

  func testFallsBackToLocalUnixWhenSavedPairingFails() async {
    let creds = InMemoryCredentialStore(initial: sampleOffer)
    let unix = MockUnixTransport()
    let ws = MockWebSocketTransport()
    await ws.setFailConnect(true)
    await unix.on("status.get") { _ in ["ok": true] }
    let botsPayload = sampleBotsResponse
    await unix.on("bots.list") { _ in botsPayload }

    let meta = OrcaRuntimeMetadata(
      runtimeId: "rt-local-123",
      pid: Int(ProcessInfo.processInfo.processIdentifier),
      transports: [OrcaRuntimeTransportMeta(kind: "unix", endpoint: "/tmp/fake.sock")],
      authToken: "tok",
      startedAt: 1000
    )
    let discovered = DiscoveredLocalRuntime(
      metadata: meta,
      userDataPath: URL(fileURLWithPath: "/tmp")
    )

    let store = ForcasStore(
      credentialStore: creds,
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: discovered),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager()
    )

    await store.connectBestAvailable()
    XCTAssertEqual(store.connectionStatus, .liveUnix(runtimeId: "rt-local-123"))
    XCTAssertEqual(store.bots.count, 3)

    store.stop()
  }

  func testFollowUpsAreBoundToTurnAndAwaitRealQueueOrDispatchEvidence() async throws {
    let ws = MockWebSocketTransport()
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager())
    let page: JSONValue = [
      "sessionId": "s", "fence": 3, "items": [], "working": true, "actionablePromptIds": [],
      "latestTurn": ["itemId": "t", "turn": ["turnId": "turn", "userItemId": "u", "state": "running"]]
    ]
    await ws.on("status.get") { _ in
      ["capabilities": ["agent-session.structured.registered-agents.v1", "agent-session.queued-messages.v2"]]
    }
    await ws.on("agentSession.agents") { _ in
      ["agents": [["agent": "codex", "capabilities": ["steering": "inject"]]]]
    }
    await ws.on("bots.list") { _ in
      [
        "bots": [
          ["id": "b", "name": "Build", "agent": "codex", "folderWorkspaceId": "w", "chatSessionId": "s"]
        ], "needsYou": [:]
      ]
    }
    await ws.on("bots.chat.open") { _ in ["sessionId": "s"] }
    await ws.on("bots.chatTree") { _ in
      [
        "chats": [
          ["id": "s", "title": "Home", "agent": "codex", "lastActivityAt": 1, "home": true, "closed": false]
        ]
      ]
    }
    await ws.on("agentSession.history") { _ in ["page": page] }
    await ws.on("agentSession.send") { request in
      let id = request?["envelope"]?["clientOperationId"] ?? .null
      if request?["delivery"] == "queue-if-active" {
        return [
          "ok": true,
          "value": ["clientMessageId": id, "queued": ["messageId": id, "position": 1, "state": "waiting"]]
        ]
      }
      return [
        "ok": true,
        "value": [
          "clientMessageId": id, "submission": ["clientMessageId": id, "dispatchState": "accepted"]
        ]
      ]
    }
    await store.connectBestAvailable()
    defer { store.stop() }
    let bot = try XCTUnwrap(store.bots.first)
    await store.openBotChat(bot)
    let draft = store.activeDraft
    await store.loadFollowUps(for: draft)
    XCTAssertFalse(store.canEditModel)
    XCTAssertTrue(store.canSubmit(.steer))
    XCTAssertTrue(store.canSubmit(.queue))
    draft.text = "this turn"
    await store.submit(draft, delivery: .steer)
    XCTAssertTrue(draft.text.isEmpty)
    draft.text = "next turn"
    XCTAssertEqual(store.replyActions.primary, .queue)
    await store.submit(draft)
    let sends = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertEqual(sends.count, 2)
    XCTAssertNil(sends.first?.params?["delivery"])
    XCTAssertNil(sends.first?.params?["selection"])
    XCTAssertEqual(sends.last?.params?["delivery"], "queue-if-active")
    XCTAssertEqual(draft.queue.cards.map(\.text), ["next turn"])
    draft.text = "must remain"
    draft.queue.publish(["queuedMessages": [], "queuePause": ["reason": "stopped"]], submissions: .null)
    await store.submit(draft)
    await store.submit(draft, delivery: .steer)
    XCTAssertEqual(draft.text, "must remain")
    XCTAssertFalse(store.canSubmitDraft)
    draft.queue.publish(["queuedMessages": .null], submissions: .null)
    draft.stopping = true
    await store.submit(draft)
    draft.stopping = false
    let afterBlocked = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertEqual(afterBlocked.count, 2)
    XCTAssertEqual(store.chatItems.map(\.kind), [.userMessage(text: "this turn")])
    XCTAssertTrue(store.submissionProblems.isEmpty)
    await ws.on("agentSession.send") { _ in ["ok": true, "value": ["clientMessageId": "other"]] }
    draft.text = "keep this"
    await store.submit(draft, delivery: .queue)
    XCTAssertEqual(draft.text, "keep this")
    XCTAssertNotNil(draft.deliveryWarning)
    XCTAssertFalse(store.canSubmit(.steer))
    draft.acknowledgeDeliveryWarning()
    // An Agent that compacts turns a steer down. Once the turn is another one, Orca decides what it means.
    await ws.on("agentSession.history") { _ in
      [
        "page": [
          "sessionId": "s", "fence": 3, "working": true,
          "activity": ["text": "Compacting the conversation"]
        ]
      ]
    }
    await store.submit(draft, delivery: .steer)
    let held = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertEqual(held.count, 3)
    XCTAssertEqual(draft.text, "keep this")
    XCTAssertEqual(store.lastErrorMessage, ChatConfigurationError.compacting.localizedDescription)
    await ws.on("agentSession.history") { _ in
      [
        "page": [
          "sessionId": "s", "fence": 3, "working": true,
          "latestTurn": ["turn": ["turnId": "different", "userItemId": "u", "state": "running"]]
        ]
      ]
    }
    await store.submit(draft, delivery: .steer)
    let after = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertEqual(after.count, 4)
    XCTAssertEqual(draft.text, "keep this")
  }

  func testOpenChatSendMessageFingerprintRollbackAndBatchMerge() async throws {
    let creds = InMemoryCredentialStore(initial: sampleOffer)
    let unix = MockUnixTransport()
    let ws = MockWebSocketTransport()

    await ws.on("bots.list") { _ in
      [
        "bots": [
          [
            "id": "b1",
            "name": "Nova",
            "agent": "claude",
            "folderWorkspaceId": "ws-1",
            "chatSessionId": "sess-1"
          ]
        ],
        "needsYou": [:]
      ]
    }
    await ws.on("bots.chat.open") { _ in ["sessionId": "sess-1"] }
    await ws.on("bots.chatTree") { _ in
      [
        "chats": [
          ["id": "sess-1", "title": "Home Chat", "lastActivityAt": 1000.0, "home": true, "closed": false]
        ]
      ]
    }
    await ws.on("agentSession.history") { _ in
      [
        "page": [
          "sessionId": "sess-1",
          "fence": 4,
          "hasOlder": false,
          "items": [
            [
              "itemId": "m-1",
              "sequence": 1,
              "body": [
                "kind": "message",
                "role": "assistant",
                "blocks": [["type": "text", "text": "Ready!"]]
              ]
            ]
          ]
        ]
      ]
    }

    let store = ForcasStore(
      credentialStore: creds,
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager()
    )
    await store.connectBestAvailable()
    let bot = try XCTUnwrap(store.bots.first)
    await store.openBotChat(bot)

    XCTAssertEqual(store.activeSessionId, "sess-1")
    XCTAssertEqual(store.chatItems.count, 1)

    // Accepted sends must carry the operation id. An empty RPC response
    // now means uncertain delivery and deliberately blocks automatic retries.
    await ws.on("agentSession.send") { params in
      let id = params?["envelope"]?["clientOperationId"] ?? .null
      return [
        "ok": true,
        "value": [
          "clientMessageId": id, "submission": ["clientMessageId": id, "dispatchState": "accepted"]
        ]
      ]
    }
    // Send "hello" and verify canonical SHA-256 fingerprint & expectedRuntimeFence == 4.
    await store.sendMessage("hello")
    let recordedCalls = await ws.calls
    let sendCall = try XCTUnwrap(recordedCalls.first(where: { $0.method == "agentSession.send" }))
    let envelope = try XCTUnwrap(sendCall.params?["envelope"])
    XCTAssertEqual(envelope["sessionId"]?.stringValue, "sess-1")
    XCTAssertEqual(envelope["expectedRuntimeFence"]?.intValue, 4)
    XCTAssertEqual(
      envelope["payloadFingerprint"]?.stringValue,
      "99a1f2903094fecf2f71b84c9b505d6088775ab0918a8c993dfad7432aae8af6"
    )

    // A real session uses orca:<operationId> for the journal echo without a removal delta.
    let optimisticId = try XCTUnwrap(store.chatItems.last?.itemId)
    let operation = try XCTUnwrap(envelope["clientOperationId"]?.stringValue)
    XCTAssertEqual(optimisticId, "orca:\(operation)")
    await ws.emit(
      method: "agentSession.subscribe",
      result: [
        "type": "batch",
        "batch": [
          "items": [
            [
              "itemId": .string("orca:\(operation)"), "revision": 2, "sequence": 2,
              "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "hello"]]]
            ]
          ]
        ]
      ])
    try await Task.sleep(for: .milliseconds(25))
    XCTAssertEqual(store.chatItems.count, 2)
    XCTAssertEqual(store.chatItems.last?.revision, 2)
    await ws.emit(
      method: "agentSession.subscribe",
      result: [
        "type": "batch",
        "fence": 5,
        "working": false,
        "batch": [
          "removedItemIds": [.string(optimisticId)],
          "items": [
            [
              "itemId": "m-2",
              "sequence": 2,
              "body": [
                "kind": "message",
                "role": "user",
                "blocks": [["type": "text", "text": "hello"]]
              ]
            ]
          ]
        ]
      ]
    )
    try? await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(store.chatItems.map(\.itemId), ["m-1", "m-2"])

    // Neither bare RPC error proves non-delivery. Remove local echoes and require explicit acknowledgement.
    await ws.on("agentSession.send") { _ in
      throw OrcaRpcError.rpcError(code: "fence_mismatch", message: "Stale fence")
    }
    await store.sendMessage("will fail")
    XCTAssertEqual(store.chatItems.map(\.id), ["m-1", "m-2"])
    XCTAssertTrue(store.submissionProblems.isEmpty)
    XCTAssertFalse(store.canSubmitDraft)
    store.activeDraft.acknowledgeDeliveryWarning()

    await ws.on("agentSession.send") { _ in
      ["ok": false, "error": ["code": "refused", "message": "Not accepted"]]
    }
    store.activeDraft.text = "host refusal"
    await store.submit(store.activeDraft)
    XCTAssertEqual(store.activeDraft.text, "host refusal")
    XCTAssertEqual(store.chatItems.map(\.id), ["m-1", "m-2"])
    XCTAssertTrue(store.submissionProblems.isEmpty)
    store.activeDraft.acknowledgeDeliveryWarning()

    // Verify respondToPrompt sends exact approval fingerprint method & revision.
    let approvalItem = OrcaChatItem(
      itemId: "appr-9",
      sequence: 3,
      revision: 2,
      kind: .approval(
        title: "Push branch",
        detail: "git push",
        options: [OrcaPromptOption(id: "allow_once", label: "Allow", intent: "allow_once")],
        resolutionState: "pending",
        selectedOptionId: nil
      )
    )
    let approve = OrcaPromptOption(id: "allow_once", label: "Allow", intent: "allow_once")
    await store.respondToPrompt(item: approvalItem, option: approve, isApproval: true)
    let staleCalls = await ws.calls
    XCTAssertFalse(staleCalls.contains { $0.method == "agentSession.respondToApproval" })
    store.chatItems.append(approvalItem)
    await store.respondToPrompt(
      item: approvalItem,
      option: OrcaPromptOption(id: "allow_once", label: "Allow", intent: "allow_once"),
      isApproval: true
    )
    let afterApprovalCalls = await ws.calls
    let apprCall = try XCTUnwrap(
      afterApprovalCalls.first(where: { $0.method == "agentSession.respondToApproval" })
    )
    let expectedApprovalFp = CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.respondTo:approval",
      sessionId: "sess-1",
      fields: [
        "itemId": .string("appr-9"),
        "expectedRevision": .int(2),
        "optionId": .string("allow_once")
      ]
    )
    XCTAssertEqual(apprCall.params?["envelope"]?["payloadFingerprint"]?.stringValue, expectedApprovalFp)
    XCTAssertEqual(apprCall.params?["expectedRevision"]?.intValue, 2)

    // Verify stopActiveTurn sends agentSession.cancel with canonical fingerprint.
    await store.stopActiveTurn()
    let afterCancelCalls = await ws.calls
    let cancelCall = try XCTUnwrap(
      afterCancelCalls.first(where: { $0.method == "agentSession.cancel" })
    )
    let expectedCancelFp = CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.cancel",
      sessionId: "sess-1",
      fields: [:]
    )
    XCTAssertEqual(cancelCall.params?["envelope"]?["payloadFingerprint"]?.stringValue, expectedCancelFp)

    store.stop()
  }

  func testHandleIncomingForcasPairURLPersistsToCredentialStore() async throws {
    let creds = InMemoryCredentialStore()
    let unix = MockUnixTransport()
    let ws = MockWebSocketTransport()
    let store = ForcasStore(
      credentialStore: creds,
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager()
    )

    let encodedOffer = try JSONEncoder().encode(sampleOffer)
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    let url = try XCTUnwrap(URL(string: "forcas://pair?code=\(encodedOffer)"))

    let handled = await store.handleIncomingURL(url)
    XCTAssertTrue(handled)
    XCTAssertEqual(store.connectionStatus, .liveWebSocket(endpoint: sampleOffer.endpoint))
    XCTAssertEqual(creds.loadPairingOffer(), sampleOffer)

    store.stop()
  }

  func testUpgradeLocalToLiveStreamCreatesOfferAndSavesCredential() async throws {
    let creds = InMemoryCredentialStore()
    let unix = MockUnixTransport()
    let ws = MockWebSocketTransport()

    let encodedOffer = try JSONEncoder().encode(sampleOffer)
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    let pairUrl = "orca://pair?code=\(encodedOffer)"

    await unix.on("status.get") { _ in ["ok": true] }
    await unix.on("bots.list") { _ in ["bots": [], "needsYou": [:]] }
    await unix.on("pairing.createOffer") { _ in
      ["available": true, "pairingUrl": .string(pairUrl)]
    }

    let meta = OrcaRuntimeMetadata(
      runtimeId: "rt-1",
      pid: Int(ProcessInfo.processInfo.processIdentifier),
      transports: [OrcaRuntimeTransportMeta(kind: "unix", endpoint: "/tmp/fake.sock")],
      authToken: "tok",
      startedAt: 1000
    )
    let store = ForcasStore(
      credentialStore: creds,
      runtimeDiscoverer: StubRuntimeDiscoverer(
        runtime: DiscoveredLocalRuntime(metadata: meta, userDataPath: URL(fileURLWithPath: "/tmp"))
      ),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager()
    )

    await store.connectBestAvailable()
    XCTAssertEqual(store.connectionStatus, .liveUnix(runtimeId: "rt-1"))

    await store.upgradeLocalToLiveStream()
    XCTAssertEqual(store.connectionStatus, .liveWebSocket(endpoint: sampleOffer.endpoint))
    XCTAssertEqual(creds.loadPairingOffer(), sampleOffer)

    store.stop()
  }

  func testPortEventsUseOnlyMatchingLocalRuntimeAndReleaseWithInspector() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ForcasEvents-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(#"{"sshTargets":[{"id":"s"}]}"#.utf8).write(to: root.appendingPathComponent("orca-data.json"))
    try Data(#"{"environments":[{"id":"p","name":"Paired"}]}"#.utf8)
      .write(to: root.appendingPathComponent("orca-environments.json"))
    let local = DiscoveredLocalRuntime(
      metadata: .init(
        runtimeId: "rt", pid: Int(ProcessInfo.processInfo.processIdentifier),
        transports: [.init(kind: "unix", endpoint: root.appendingPathComponent("test.sock").path)],
        authToken: "test", startedAt: 0),
      userDataPath: root)
    let ws = MockWebSocketTransport()
    let unix = MockUnixTransport()
    await ws.on("status.get") { _ in ["runtimeId": "rt"] }
    await ws.on("bots.list") { _ in ["bots": []] }
    await unix.on("ssh.listTargetSummaries") { _ in ["targets": [["id": "s", "connected": false]]] }
    await unix.on("mobileRelay.hosts.list") { _ in ["hosts": []] }
    await ws.on("mobileRelay.hosts.list") { _ in
      ["hosts": [["hostId": "runtime:p", "health": "available"], ["hostId": "ssh:p", "health": "error"]]]
    }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: local),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager())
    defer { store.stop() }
    await store.connectBestAvailable()
    let events = "runtime.clientEvents.subscribe"
    let observer = Task { await store.ports.observe() }
    defer { observer.cancel() }
    func status(_ id: String) -> PortServer.Connection? {
      store.ports.snapshot?.servers.first(where: { $0.id == id })?.connection
    }
    func waitForChange(to state: PortServer.Connection, on id: String) async throws {
      // The periodic refresh is two seconds. A one-second deadline tests the event path.
      for _ in 0..<50 where status(id) != state { try await Task.sleep(for: .milliseconds(20)) }
      XCTAssertEqual(status(id), state)
    }
    try await waitForChange(to: .online, on: "environment:p")
    XCTAssertEqual(status("ssh:s"), .offline)
    await unix.on("ssh.listTargetSummaries") { _ in
      ["targets": [["id": "s", "connectionStatus": "reconnecting"]]]
    }
    for _ in 0..<20 {
      await ws.emit(method: events, result: ["type": "sshStateChanged"])
    }
    try await waitForChange(to: .reconnecting, on: "ssh:s")
    let reads = await unix.calls.filter { $0.method == "ssh.listTargetSummaries" }.count
    XCTAssertEqual(reads, 2)
    await ws.on("mobileRelay.hosts.list") { _ in ["hosts": [["hostId": "runtime:p", "health": "blocked"]]] }
    await ws.emit(method: events, result: ["type": "relayHostsChanged"])
    try await waitForChange(to: .blocked, on: "environment:p")
    await ws.on("mobileRelay.hosts.list") { _ in throw OrcaRpcError.closed }
    await ws.emit(method: events, result: ["type": "ready", "snapshot": ["sshStates": []]])
    try await waitForChange(to: .failed, on: "environment:p")
    XCTAssertEqual(status("ssh:s"), .reconnecting)
    observer.cancel()
    await observer.value
    let before = await ws.calls.filter { $0.method == "mobileRelay.hosts.list" }.count
    await ws.emit(method: events, result: ["type": "relayHostsChanged"])
    try await Task.sleep(for: .milliseconds(150))
    let hidden = await ws.calls.filter { $0.method == "mobileRelay.hosts.list" }.count
    XCTAssertEqual(before, hidden)

    // A saved pairing may switch to another runtime. Its catalog must not leak into this Mac.
    await ws.on("status.get") { _ in ["runtimeId": "elsewhere"] }
    await ws.on("mobileRelay.hosts.list") { _ in ["hosts": [["hostId": "runtime:p", "health": "available"]]] }
    await store.connectBestAvailable()
    await store.ports.refresh()
    XCTAssertEqual(status("environment:p"), .unknown)
    let after = await ws.calls.filter { $0.method == "mobileRelay.hosts.list" }.count
    XCTAssertEqual(before, after)
    let fallback = await unix.calls.filter { $0.method == "mobileRelay.hosts.list" }.count
    XCTAssertEqual(fallback, 1)
  }

  func testDroppedLiveWebSocketAndFailedRetryCannotShadowUnixPolling() async throws {
    let unix = MockUnixTransport()
    let ws = MockWebSocketTransport()
    let local = DiscoveredLocalRuntime(
      metadata: .init(
        runtimeId: "rt", pid: 1, transports: [.init(kind: "unix", endpoint: "/tmp/mock.sock")],
        authToken: "test", startedAt: 0),
      userDataPath: FileManager.default.temporaryDirectory
    )
    await ws.on("bots.list") { _ in ["bots": [["id": "remote", "name": "Old"]]] }
    await unix.on("bots.list") { _ in ["bots": [["id": "local", "name": "New"]]] }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: local),
      transportFactory: MockTransportFactory(unix: unix, ws: ws),
      serveManager: MockServeProcessManager(),
      reconnectBackoff: .init(baseDelaySeconds: 0.1, jitterFraction: 0)
    )
    defer { store.stop() }
    await store.connectBestAvailable()
    XCTAssertEqual(store.bots.first?.id, "remote")
    await ws.setFailConnect(true)
    await ws.disconnect(failureReason: "network dropped")
    // The Unix connection goes live before the first asynchronous bots.list reply.
    for _ in 0..<60
    where store.connectionStatus != .liveUnix(runtimeId: "rt") || store.bots.first?.id != "local" {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(store.connectionStatus, .liveUnix(runtimeId: "rt"))
    XCTAssertNil(store.wsClient)
    XCTAssertEqual(store.bots.first?.id, "local")
    await unix.on("bots.list") { _ in ["bots": [["id": "poll", "name": "Polled"]]] }
    for _ in 0..<90 where store.bots.first?.id != "poll" {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertEqual(store.bots.first?.id, "poll")
    let calls = await ws.calls
    XCTAssertEqual(calls.filter { $0.method == "bots.list" }.count, 1)
  }

  func testPendingChatListsDoNotStealTerminalOrClearItsBinding() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("bots.list") { _ in ["bots": [["id": "b", "name": "Bot", "chatSessionId": "home"]]] }
    await ws.on("bots.chatTree") { _ in ["chats": [["id": "home", "home": true]]] }
    await ws.on("project.list") { _ in ["projects": [["id": "p", "sourceRepoIds": ["r"]]]] }
    await ws.on("worktree.ps") { _ in
      ["worktrees": [["worktreeId": "tree", "hostId": "local", "repoId": "r"]]]
    }
    await ws.on("session.tabs.list") { _ in
      ["worktree": "tree", "tabs": [["type": "agent-session", "sessionId": "first"]]]
    }
    await ws.on("terminal.list") { _ in
      [
        "terminals": [
          [
            "handle": "h", "executionHostId": "local", "worktreeId": "tree", "ptyId": "pty",
            "connected": true
          ]
        ]
      ]
    }
    for method in ["bots.chatTree", "session.tabs.list"] {
      await ws.setDelay(method: method, duration: .milliseconds(160))
    }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager()
    )
    defer { store.stop() }
    await store.connectBestAvailable()
    let bot = try XCTUnwrap(store.bots.first)
    await store.reloadWorkspaces()
    let project = try XCTUnwrap(store.navigation.catalog?.projects.first)
    let tree = try XCTUnwrap(project.workspaces.first)
    await store.openProject(project, worktree: tree)
    XCTAssertNil(store.activeSessionId)
    XCTAssertNil(store.navigation.terminalTab)
    let terminal = try XCTUnwrap(store.navigation.currentTabs.first(where: \.isTerminal))
    let botRequest = Task { await store.openBotChat(bot) }
    for _ in 0..<40 where store.selectedBotId == nil { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertNil(store.activeSessionId)
    let treeRequest = Task { await store.loadProjectTabs(tree) }
    await store.selectTab(terminal, in: tree, project: project)
    let binding = Task { await store.observeTerminals() }
    defer { binding.cancel() }
    for _ in 0..<40 where store.terminal.terminals.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertEqual(store.terminal.terminals.map(\.id), ["h"])
    await botRequest.value
    _ = await treeRequest.value
    XCTAssertEqual(store.navigation.surface, .terminal)
    XCTAssertEqual(store.terminal.terminals.map(\.id), ["h"])
    XCTAssertNil(store.activeSessionId)
    XCTAssertTrue(store.chatItems.isEmpty)
    XCTAssertFalse(store.canSubmitDraft)
    let chat = try XCTUnwrap(store.navigation.currentTabs.first { $0.chat?.id == "first" })
    await store.selectTab(chat, in: tree, project: project)
    XCTAssertEqual(store.activeSessionId, "first")
    XCTAssertEqual(store.navigation.surface, .gui)
    XCTAssertTrue(store.terminal.terminals.isEmpty)
  }

  func testDelayedHistoryAfterSwitchCannotReplaceContentOrSubscribeTwice() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("bots.list") { _ in ["bots": [["id": "b", "name": "Bot", "chatSessionId": "slow"]]] }
    await ws.on("bots.chatTree") { _ in ["chats": [["id": "slow", "home": true], ["id": "fast"]]] }
    await ws.on("agentSession.history") { params in
      let key = params?["sessionId"] ?? "unknown"
      return [
        "page": [
          "sessionId": key, "fence": 3,
          "items": [
            [
              "itemId": key, "sequence": 1,
              "body": ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": key]]]
            ]
          ]
        ]
      ]
    }
    await ws.setDelay(sessionID: "slow", duration: .milliseconds(120))
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager()
    )
    defer { store.stop() }
    await store.connectBestAvailable()
    let bot = try XCTUnwrap(store.bots.first)
    let pending = Task { await store.openBotChat(bot) }
    for _ in 0..<20 where store.activeSessionId != "slow" { try await Task.sleep(for: .milliseconds(2)) }
    await store.switchChat(sessionId: "fast")
    await pending.value
    XCTAssertEqual(store.activeSessionId, "fast")
    XCTAssertEqual(store.chatItems.map(\.id), ["fast"])
    let subscriptions = await ws.subscribedMethods
    XCTAssertEqual(subscriptions.filter { $0 == "agentSession.subscribe" }.count, 1)
    let original = store.activeDraft
    original.text = "Unsent message"
    XCTAssertFalse(store.outline.toggle(.bot(bot.id)))
    await store.refreshBots()
    XCTAssertFalse(store.outline.expanded.contains(.bot(bot.id)))
    XCTAssertTrue(store.outline.toggle(.bot(bot.id)))
    await store.refreshChild(.bot(bot.id))
    XCTAssertEqual(store.activeDraft.text, "Unsent message")
    store.closeChatView()
    XCTAssertNil(store.activeSessionId)
    XCTAssertTrue(store.chatItems.isEmpty)
    XCTAssertTrue(store.activeDraft.text.isEmpty)
    await store.submit(original)
    let calls = await ws.calls
    XCTAssertFalse(calls.contains { $0.method == "agentSession.send" })
    await store.openBotChat(bot)
    XCTAssertEqual(store.activeSessionId, "fast")
    XCTAssertEqual(store.activeDraft.text, "Unsent message")
    let otherOffer = OrcaPairingOffer(
      endpoint: "ws://127.0.0.1:6769",
      deviceToken: "tok_other",
      publicKeyB64: Data(repeating: 9, count: 32).base64EncodedString()
    )
    let otherJSON = try JSONEncoder().encode(otherOffer)
    let otherCode = otherJSON.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    await store.connectWithPairingURL("forcas://pair?code=\(otherCode)")
    store.activeSessionId = "fast"
    XCTAssertTrue(store.activeDraft.text.isEmpty)
  }

  func testDeriveStatusFromUnixHistoryItemsPrioritizesApprovalThenRunningThenIdle() {
    let idleItems = [
      OrcaChatItem(itemId: "1", sequence: 1, kind: .assistantMessage(text: "Done", isStreaming: false))
    ]
    let idle = BotStatusReducer.deriveStatusFromItems(
      sessionId: "s",
      workspaceId: "w",
      agent: "claude",
      items: idleItems
    )
    XCTAssertEqual(idle.status, .idle)
    XCTAssertEqual(idle.lastAssistantMessage, "Done")

    let workingItems =
      idleItems + [
        OrcaChatItem(
          itemId: "2",
          sequence: 2,
          kind: .toolCall(name: "bash", state: "running", inputSummary: "make check", outputPreview: nil)
        )
      ]
    let working = BotStatusReducer.deriveStatusFromItems(
      sessionId: "s",
      workspaceId: "w",
      agent: "claude",
      items: workingItems
    )
    XCTAssertEqual(working.status, .working)
    XCTAssertEqual(working.toolName, "bash")

    let approvalItems =
      workingItems + [
        OrcaChatItem(
          itemId: "3",
          sequence: 3,
          kind: .approval(
            title: "git push",
            detail: nil,
            options: [],
            resolutionState: "pending",
            selectedOptionId: nil
          )
        )
      ]
    let attention = BotStatusReducer.deriveStatusFromItems(
      sessionId: "s",
      workspaceId: "w",
      agent: "claude",
      items: approvalItems
    )
    XCTAssertEqual(attention.status, .attention)
    XCTAssertEqual(attention.awaitsApprovalTool, "git push")
  }
}

private struct RoutedFactory: OrcaTransportCreating {
  let unix: MockUnixTransport
  let first: MockWebSocketTransport
  let second: MockWebSocketTransport
  func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport { unix }
  func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    offer.endpoint.hasSuffix(":6768") ? first : second
  }
}

extension ForcasStoreTests {
  private func preparePeer(_ ws: MockWebSocketTransport, marker: String, paused: Bool = false) async {
    await ws.on("status.get") { _ in
      ["runtimeId": .string(marker), "capabilities": ["agent-session.send-selection.v1"]]
    }
    await ws.on("bots.list") { _ in
      [
        "bots": [
          [
            "id": "same", "name": "Same", "agent": "test", "paused": .bool(paused),
            "folderWorkspaceId": "shared", "chatSessionId": "sid"
          ]
        ]
      ]
    }
    await ws.on("bots.chatTree") { _ in
      ["chats": [["id": "sid", "title": "Shared"], ["id": "other", "title": "Second"]]]
    }
    await ws.on("project.list") { _ in ["projects": [["id": "p", "displayName": "Shared"]]] }
    await ws.on("worktree.ps") { _ in
      [
        "worktrees": [
          [
            "worktreeId": "main", "displayName": "main", "hostId": "local", "projectId": "p",
            "path": "/Users/shared/Docs"
          ]
        ]
      ]
    }
    await ws.on("session.tabs.list") { _ in
      [
        "worktree": "main", "hostId": "local",
        "tabs": [
          ["type": "agent-session", "sessionId": "sid", "agent": "test", "title": "Shared"]
        ]
      ]
    }
    await ws.on("agentSession.history") { params in
      [
        "page": [
          "sessionId": params?["sessionId"] ?? "sid", "working": false, "fence": 3,
          "items": [
            [
              "itemId": "one", "sequence": 1, "revision": 1,
              "body": [
                "kind": "message", "role": "assistant",
                "blocks": [["type": "text", "text": .string(marker)]]
              ]
            ]
          ]
        ]
      ]
    }
    await ws.on("agentSession.options") { params in
      [
        "sessionId": params?["sessionId"] ?? "sid", "current": ["model": "initial"],
        "models": [["id": "initial"], ["id": .string(marker), "efforts": [["value": "persistent"]]]]
      ]
    }
    await ws.on("agentSession.send") { params in
      [
        "ok": true,
        "value": [
          "submission": [
            "dispatchState": "accepted",
            "clientMessageId": params?["envelope"]?["clientOperationId"] ?? "missing",
            "options": params?["selection"] ?? [:]
          ]
        ]
      ]
    }
  }

  private func peerRoot(_ factory: RoutedFactory) -> ForcasStore {
    let local = DiscoveredLocalRuntime(
      metadata: .init(
        runtimeId: "local-rt", pid: 1,
        transports: [.init(kind: "unix", endpoint: "/tmp/unused-forcas-mock.sock")],
        authToken: "test-only", startedAt: 0), userDataPath: FileManager.default.temporaryDirectory)
    return ForcasStore(
      credentialStore: SessionCredentials(), runtimeDiscoverer: StubRuntimeDiscoverer(runtime: local),
      transportFactory: factory, serveManager: MockServeProcessManager())
  }

  private func paired(_ root: ForcasStore) async throws -> (WorkspaceSource, WorkspaceSource) {
    let second = OrcaPairingOffer(
      endpoint: "ws://127.0.0.1:6769", deviceToken: "fixture",
      publicKeyB64: Data(repeating: 2, count: 32).base64EncodedString())
    root.directory.install(
      .init(
        records: [
          .init(id: "one", name: "Studio", offer: sampleOffer),
          .init(id: "two", name: "Studio", offer: second)
        ], partial: false))
    for _ in 0..<160
    where root.directory.additional.contains(where: {
      !$0.session.connectionStatus.isConnected || $0.session.navigation.catalog == nil
    }) {
      try await Task.sleep(for: .milliseconds(5))
    }
    let firstHost = try XCTUnwrap(root.directory.additional.first)
    let secondHost = try XCTUnwrap(root.directory.additional.last)
    XCTAssertFalse(firstHost.session === secondHost.session)
    XCTAssertNotEqual(firstHost.label, secondHost.label)
    return (firstHost, secondHost)
  }

  func testMergedProjectDisclosuresRemainIndependentAndSidebarRestoresLastSource() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    for (ws, name) in [(factory.first, "east"), (factory.second, "west")] {
      await preparePeer(ws, marker: name)
      await ws.on("project.list") { _ in
        [
          "projects": [
            ["id": "git:server/shared", "displayName": "Shared", "sourceRepoIds": ["repo"]],
            ["id": "repo:same", "displayName": "Same"]
          ]
        ]
      }
      await ws.on("worktree.ps") { _ in
        [
          "worktrees": [
            ["worktreeId": "main", "displayName": "main", "repoId": "repo", "hostId": "local"],
            ["worktreeId": "bot", "workspaceKind": "folder-workspace", "hostId": "local"]
          ]
        ]
      }
      await ws.on("terminal.list") { _ in ["terminals": []] }
      await ws.on("agent.list") { _ in ["agents": []] }
    }
    let root = peerRoot(factory)
    defer { root.stop() }
    let (a, b) = try await paired(root)
    let directory = root.directory
    XCTAssertEqual(directory.allBots.count, 2)
    XCTAssertEqual(directory.projects.count, 3)
    let group = try XCTUnwrap(directory.projects.first { $0.title == "Shared" })
    XCTAssertEqual(group.trees.map(\.title), ["main", "main"])
    XCTAssertNotEqual(group.trees.first?.id, group.trees.last?.id)
    XCTAssertEqual(group.labels, [a.label, b.label])
    XCTAssertEqual(directory.projects.filter { $0.title == "Same" }.count, 2)
    let bot = try XCTUnwrap(a.session.bots.first)
    await directory.open(bot, on: a)
    XCTAssertEqual(a.session.activeSessionId, "sid")
    let draft = a.session.activeDraft
    draft.text = "east only"
    draft.readingOffset = 120
    let calls = await factory.first.calls.filter { $0.method == "bots.chatTree" }.count
    XCTAssertGreaterThan(calls, 0)
    await directory.open(bot, on: a)
    let afterReveal = await factory.first.calls.filter { $0.method == "bots.chatTree" }.count
    XCTAssertEqual(calls, afterReveal)
    XCTAssertTrue(draft === a.session.activeDraft)
    XCTAssertFalse(a.session.outline.toggle(.bot(bot.id)))
    let east = group.trees[0]
    let west = group.trees[1]
    let node = WorkspaceOutline.Node.worktree(east.workspace.id)
    XCTAssertTrue(a.session.outline.toggle(node))
    XCTAssertTrue(b.session.outline.toggle(node))
    await factory.first.setDelay(method: "session.tabs.list", duration: .milliseconds(125))
    let pending = Task { await a.session.refreshChild(node) }
    try await Task.sleep(for: .milliseconds(25))
    XCTAssertFalse(a.session.outline.toggle(node))
    await b.session.refreshChild(node)
    await pending.value
    XCTAssertNil(a.session.outline.tabs[east.workspace.id])
    XCTAssertEqual(a.session.activeSessionId, "sid")
    let tab = try XCTUnwrap(b.session.outline.tabs[west.workspace.id]?.first)
    await directory.open(tab, in: west)
    XCTAssertEqual(directory.selectedID, b.id)
    XCTAssertEqual(b.session.activeSessionId, "sid")
    XCTAssertTrue(b.session.activeDraft.text.isEmpty)
    b.session.activeDraft.text = "west only"
    await b.session.reloadWorkspaces()
    await b.session.refreshChildren(.projects)
    XCTAssertTrue(b.session.outline.expanded.contains(node))
    XCTAssertFalse(a.session.outline.expanded.contains(node))
    XCTAssertEqual(b.session.activeSessionId, "sid")
    await directory.open(bot, on: a, selecting: "sid")
    XCTAssertEqual(directory.selectedID, a.id)
    XCTAssertEqual(a.session.activeSessionId, "sid")
    XCTAssertFalse(a.session.outline.expanded.contains(.bot(bot.id)))
    XCTAssertEqual(a.session.activeDraft.text, "east only")
    XCTAssertEqual(a.session.activeDraft.readingOffset, 120)
    await directory.open(tab, in: west)
    XCTAssertEqual(directory.selectedID, b.id)
    XCTAssertEqual(b.session.activeDraft.text, "west only")
    XCTAssertTrue(b.session.outline.expanded.contains(node))
    XCTAssertFalse(a.session.outline.expanded.contains(node))
    await directory.showTabs(in: east)
    XCTAssertEqual(directory.selectedID, a.id)
    XCTAssertTrue(a.session.outline.expanded.contains(node))
    XCTAssertEqual(a.session.navigation.worktreeID, east.workspace.id)
    XCTAssertNil(a.session.activeSessionId)
    XCTAssertNil(a.session.navigation.terminalTab)
  }

  func testMatchingIDsNeverShareDraftOrRouteMutationsAcrossPairedHosts() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await preparePeer(factory.first, marker: "east")
    await preparePeer(factory.second, marker: "west")
    let root = peerRoot(factory)
    defer { root.stop() }
    let (a, b) = try await paired(root)
    let da = a.session
    let db = b.session
    let projectA = try XCTUnwrap(da.navigation.catalog?.projects.first)
    let projectB = try XCTUnwrap(db.navigation.catalog?.projects.first)
    let treeA = try XCTUnwrap(projectA.workspaces.first)
    let treeB = try XCTUnwrap(projectB.workspaces.first)
    await root.directory.open(projectA, worktree: treeA, on: a)
    XCTAssertNil(da.activeSessionId)
    let east = try XCTUnwrap(da.navigation.currentTabs.first)
    let rowA = try XCTUnwrap(root.directory.projects.flatMap(\.trees).first { $0.source.id == a.id })
    await root.directory.open(east, in: rowA)
    XCTAssertNotNil(da.focusedWorkspace)
    XCTAssertNil(da.fileScope?.localRoot)
    XCTAssertEqual(da.activeSessionId, "sid")
    let draft = da.activeDraft
    draft.text = "only east"
    await da.loadModels(for: draft)
    await da.choose(.init(model: "east", effort: "persistent"), for: draft)
    XCTAssertTrue(da.canSubmitDraft)
    await factory.first.setDelay(method: "agentSession.options", duration: .milliseconds(100))
    let pending = Task { await da.submit(draft) }
    for _ in 0..<80 where !draft.submitting { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertTrue(draft.submitting)
    await root.directory.open(projectB, worktree: treeB, on: b)
    let west = try XCTUnwrap(db.navigation.currentTabs.first)
    let rowB = try XCTUnwrap(root.directory.projects.flatMap(\.trees).first { $0.source.id == b.id })
    await root.directory.open(west, in: rowB)
    await pending.value
    XCTAssertFalse(da.canSubmitDraft)
    XCTAssertEqual(db.activeSessionId, "sid")
    XCTAssertTrue(db.activeDraft !== draft)
    XCTAssertTrue(db.activeDraft.text.isEmpty)
    XCTAssertNil(db.activeDraft.models.choice)
    XCTAssertEqual(db.chatItems.first?.kind, .assistantMessage(text: "west", isStreaming: false))
    await db.loadModels(for: db.activeDraft)
    XCTAssertNil(db.activeDraft.models.catalog?.model("east"))
    let choice = OrcaChatSelection(model: "west", effort: "persistent")
    await db.choose(choice, for: db.activeDraft)
    db.activeDraft.text = "only west"
    await db.submit(db.activeDraft)
    XCTAssertEqual(db.activeDraft.models.accepted, choice)
    await db.stopActiveTurn()
    let option = OrcaPromptOption(id: "deny", label: "Deny", intent: "reject_once")
    let prompt = OrcaChatItem(
      itemId: "prompt", sequence: 4,
      kind: .approval(
        title: "Synthetic", detail: nil, options: [option], resolutionState: "pending", selectedOptionId: nil)
    )
    db.chatItems.append(prompt)
    await db.respondToPrompt(item: prompt, option: option, isApproval: true)
    await da.stopActiveTurn()
    await da.respondToPrompt(item: prompt, option: option, isApproval: true)
    let callsA = await factory.first.calls
    let callsB = await factory.second.calls
    let unix = await factory.unix.calls
    let mutations = ["agentSession.send", "agentSession.cancel", "agentSession.respondToApproval"]
    XCTAssertFalse(callsA.contains { mutations.contains($0.method) })
    XCTAssertTrue(unix.isEmpty)
    XCTAssertEqual(callsB.map(\.method).filter(mutations.contains), mutations)
    let sent = try XCTUnwrap(callsB.first { $0.method == "agentSession.send" }?.params)
    XCTAssertEqual(sent["selection"], .object(choice.options))
    XCTAssertEqual(sent["body"]?["blocks"]?.arrayValue?.first?["text"], "only west")
    XCTAssertEqual(sent["envelope"]?["sessionId"], "sid")
    await root.directory.open(east, in: rowA)
    XCTAssertEqual(root.directory.projects.count, 2)
    XCTAssertEqual(root.directory.projects.flatMap(\.trees).count, 2)
    XCTAssertTrue(da.activeDraft === draft)
    XCTAssertEqual(da.activeDraft.text, "only east")
    XCTAssertEqual(da.activeDraft.models.choice?.model, "east")
    XCTAssertEqual(da.chatItems.first?.kind, .assistantMessage(text: "east", isStreaming: false))
    XCTAssertEqual(root.directory.sources.count, 3)
    XCTAssertTrue(root.directory.active?.session === da)
  }

  func testBotCreationSelectsOnFirstSendAndProtectsReusedDraft() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    let ws = factory.first
    await preparePeer(ws, marker: "east")
    await preparePeer(factory.second, marker: "west")
    await ws.on("bots.agentChoices") { _ in
      [
        "newChatAgents": [["agent": "ready"], ["agent": "removed"], ["agent": "ready"]],
        "unavailable": ["removed": "not-installed"], "defaultAgent": "ready"
      ]
    }
    await ws.on("agentSession.modelCatalog") { params in
      ["agent": params?["agent"] ?? "", "models": [["id": "east", "efforts": [["value": "persistent"]]]]]
    }
    await ws.on("bots.session.start") { _ in ["sessionId": "fresh"] }
    await ws.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "working": false, "fence": 3, "items": []]]
    }
    let root = peerRoot(factory)
    defer { root.stop() }
    let (host, _) = try await paired(root)
    let session = host.session
    await root.directory.open(try XCTUnwrap(session.bots.first), on: host)
    let initial = session.activeDraft
    initial.text = "keep the old page"
    let pick = OrcaChatSelection(model: "east", effort: "persistent")

    func create(_ message: String = "") async throws {
      session.beginChatCreation()
      let form = try XCTUnwrap(session.creation)
      await session.loadAgents(for: form)
      XCTAssertEqual(form.agents, ["ready"])
      XCTAssertEqual(form.agent, "ready")
      form.firstMessage = message
      await session.choose(pick, for: form)
      XCTAssertEqual(form.models.choice, pick)
      XCTAssertTrue(form.ready)
      await session.createChat(form)
    }

    try await create("send only here")
    XCTAssertEqual(session.activeSessionId, "fresh")
    XCTAssertTrue(session.activeDraft !== initial)
    XCTAssertEqual(session.activeDraft.models.choice, pick)
    XCTAssertEqual(session.activeDraft.models.current, "initial")
    XCTAssertNil(session.activeDraft.models.accepted)
    let before = await ws.calls
    let start = try XCTUnwrap(before.first { $0.method == "bots.session.start" }?.params)
    XCTAssertEqual(start, ["botId": "same", "agent": "ready"])
    XCTAssertFalse(before.contains { $0.method == "agentSession.send" || $0.method == "bots.update" })
    XCTAssertEqual(session.activeDraft.text, "send only here")
    let refused = await ws.holdNextReply(to: "agentSession.send")
    refused.yield(["ok": false, "refusal": ["code": "invalid_argument"]])
    refused.finish()
    await session.submit(session.activeDraft)
    XCTAssertEqual(session.activeDraft.text, "send only here")
    XCTAssertTrue(session.activeDraft.submissions.echoes.isEmpty)
    XCTAssertTrue(session.canSubmitDraft)
    await session.submit(session.activeDraft)
    XCTAssertNil(session.lastErrorMessage)
    XCTAssertEqual(session.activeDraft.models.accepted, pick)
    let sends = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertEqual(sends.count, 2)
    XCTAssertEqual(sends.first?.params?["selection"], .object(pick.options))
    XCTAssertEqual(sends.first?.params?["envelope"]?["sessionId"], "fresh")
    XCTAssertEqual(initial.text, "keep the old page")
    await ws.on("bots.session.start") { _ in ["sessionId": "sid"] }
    try await create()
    XCTAssertEqual(session.activeSessionId, "sid")
    XCTAssertTrue(session.activeDraft === initial)
    XCTAssertNil(initial.models.choice)
    XCTAssertEqual(initial.text, "keep the old page")
    XCTAssertEqual(session.lastErrorMessage, ChatConfigurationError.reused.localizedDescription)
    XCTAssertEqual(session.activeBotChats.filter { $0.id == "sid" }.count, 1)
    let calls = await ws.calls
    let other = await factory.second.calls
    let local = await factory.unix.calls
    XCTAssertFalse(other.contains { ["agentSession.send", "bots.session.start"].contains($0.method) })
    XCTAssertTrue(local.isEmpty)
    XCTAssertEqual(calls.filter { $0.method == "agentSession.send" }.count, 2)
    XCTAssertFalse(calls.contains { ["bots.update", "agentSession.create"].contains($0.method) })
  }

  func testARefusedChatSaysWhyAndOnlyALostAnswerIsUncertain() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    let ws = factory.first
    await preparePeer(ws, marker: "east")
    await preparePeer(factory.second, marker: "west")
    await ws.on("bots.agentChoices") { _ in ["newChatAgents": [["agent": "test"]]] }
    let root = peerRoot(factory)
    defer { root.stop() }
    let (host, _) = try await paired(root)
    let session = host.session
    await root.directory.open(try XCTUnwrap(session.bots.first), on: host)
    session.beginChatCreation()
    let form = try XCTUnwrap(session.creation)
    await session.loadAgents(for: form)
    XCTAssertTrue(form.ready)
    let unclear = "Couldn’t confirm creation. Refresh the sidebar before retrying."
    let cases: [(OrcaRpcError, String)] = [
      (.rpcError(code: "runtime_error", message: "Test is signed out."), "Test is signed out."),
      (.rpcError(code: "runtime_error", message: "agent_missing"), "Orca didn’t start the chat."),
      (.rpcError(code: "agent_session_operation_unknown", message: "Nobody knows."), unclear),
      (.timeout, unclear), (.closed, unclear)
    ]
    for (error, words) in cases {
      form.firstMessage += "x"
      XCTAssertNil(form.error)
      let original = form.firstMessage
      await ws.on("bots.session.start") { _ in throw error }
      await session.createChat(form)
      XCTAssertEqual(form.error, words)
      XCTAssertEqual(form.firstMessage, original)
      XCTAssertTrue(session.creation === form)
      XCTAssertFalse(form.busy)
    }
  }

  func testDeniedOrWithdrawnAgentListingCannotCreateFromOldSelection() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    let ws = factory.first
    await preparePeer(ws, marker: "east")
    await preparePeer(factory.second, marker: "west")
    let root = peerRoot(factory)
    defer { root.stop() }
    let (host, _) = try await paired(root)
    let session = host.session
    await root.directory.open(try XCTUnwrap(session.bots.first), on: host)
    session.activeDraft.text = "still here"
    session.beginChatCreation()
    let form = try XCTUnwrap(session.creation)
    await ws.on("bots.agentChoices") { _ in ["agents": ["test", "different"]] }
    await ws.on("agentSession.modelCatalog") { _ in ["models": [["id": "east"]]] }
    await session.loadAgents(for: form)
    XCTAssertEqual(form.agents, ["test"])
    XCTAssertFalse(form.useAgentArgument)
    let choice = OrcaChatSelection(model: "east")
    await session.choose(choice, for: form)
    XCTAssertTrue(form.ready)
    await ws.on("bots.agentChoices") { _ in
      throw OrcaRpcError.rpcError(code: "permission_denied", message: "private")
    }
    await session.loadAgents(for: form)
    XCTAssertFalse(form.ready)
    XCTAssertEqual(form.error, "Orca denied access to chat agents.")
    XCTAssertTrue(form.agents.isEmpty)
    await session.createChat(form)
    await ws.on("bots.agentChoices") { _ in
      [
        "newChatAgents": [["agent": "test", "unavailable": "too-old"], ["agent": "off"], ["agent": "other"]],
        "unavailable": ["off": "off"]
      ]
    }
    await session.loadAgents(for: form)
    XCTAssertEqual(form.agents, ["other"])
    XCTAssertEqual(form.models.choice, choice)
    XCTAssertFalse(form.ready)
    await session.createChat(form)
    XCTAssertEqual(session.activeDraft.text, "still here")
    let calls = await ws.calls
    XCTAssertFalse(calls.contains { $0.method == "bots.session.start" })
    session.cancelCreation()
    XCTAssertNil(session.creation)
  }

  func testPausedHostNeverMutatesAndPairedFailureCannotUseUnix() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await preparePeer(factory.first, marker: "east", paused: true)
    await preparePeer(factory.second, marker: "west")
    let root = peerRoot(factory)
    defer { root.stop() }
    let (a, b) = try await paired(root)
    let session = a.session
    let key = try XCTUnwrap(session.remoteIdentity)
    let pairedSnapshot = PortSnapshot.merge(
      [
        .init(
          id: "east", name: "Studio", kind: .environment, connection: .unknown, entries: [], identity: key),
        .init(
          id: "other", name: "Studio", kind: .environment, connection: .unknown, entries: [],
          identity: Data([9])),
        .init(id: "ssh", name: "Studio", kind: .ssh, connection: .unknown, entries: [], identity: key)
      ], listeners: [], issues: [])
    XCTAssertEqual(root.directory.connectedHostIDs(in: pairedSnapshot), ["east"])
    await root.directory.open(try XCTUnwrap(session.bots.first), on: a)
    XCTAssertNotNil(session.readOnlyReason)
    XCTAssertTrue(session.chatReady)
    session.activeDraft.text = "preserve"
    await session.loadModels(for: session.activeDraft)
    await session.submit(session.activeDraft)
    await session.stopActiveTurn()
    session.beginChatCreation()
    await session.startNewChatForSelectedBot()
    XCTAssertNil(session.creation)
    XCTAssertFalse(session.canStartChat)
    XCTAssertEqual(session.activeDraft.text, "preserve")
    let calls = await factory.first.calls.map(\.method)
    XCTAssertFalse(
      calls.contains {
        [
          "agentSession.options", "agentSession.send", "agentSession.cancel",
          "bots.session.start", "bots.chat.open", "agentSession.create"
        ].contains($0)
      })
    await factory.first.setFailConnect(true)
    await factory.first.disconnect(failureReason: "synthetic")
    for _ in 0..<80 where session.connectionStatus.isConnected { try await Task.sleep(for: .milliseconds(2)) }
    await session.connectBestAvailable()
    XCTAssertFalse(session.connectionStatus.isConnected)
    XCTAssertFalse(session.runtimeIsLocal)
    XCTAssertNil(session.transport)
    XCTAssertEqual(root.directory.connectedHostIDs(in: pairedSnapshot), [])
    XCTAssertTrue(b.session.connectionStatus.isConnected)
    XCTAssertEqual(b.session.navigation.catalog?.projects.count, 1)
    let local = await factory.unix.calls
    XCTAssertTrue(local.isEmpty)
    await factory.first.setFailConnect(false)
    await session.connectBestAvailable()
    XCTAssertTrue(session.chatReady)
    XCTAssertEqual(session.activeDraft.text, "preserve")
    XCTAssertFalse(session.canSubmitDraft)
    root.directory.install(.init(records: [], partial: false))
    XCTAssertNil(session.transport)
    XCTAssertEqual(root.directory.sources.count, 1)
    XCTAssertFalse(root.directory.activate(a))
  }

  func testStaleEffortPermissionAndBusyModelPreflightKeepDraft() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await preparePeer(factory.first, marker: "east")
    await preparePeer(factory.second, marker: "west")
    let root = peerRoot(factory)
    defer { root.stop() }
    let (host, _) = try await paired(root)
    let session = host.session
    let ws = factory.first
    await root.directory.open(try XCTUnwrap(session.bots.first), on: host)
    let draft = session.activeDraft
    draft.text = "held"
    let pick = OrcaChatSelection(model: "east", effort: "persistent")
    await session.loadModels(for: draft)
    await session.choose(pick, for: draft)
    await ws.on("agentSession.options") { _ in
      ["models": [["id": "east", "efforts": [["value": "low"]]]]]
    }
    await session.submit(draft)
    XCTAssertEqual(draft.text, "held")
    XCTAssertEqual(draft.models.choice, pick)
    XCTAssertTrue(draft.models.invalid)
    XCTAssertFalse(session.canSubmitDraft)
    await ws.on("agentSession.options") { _ in
      throw OrcaRpcError.rpcError(code: "permission_denied", message: "never show this")
    }
    await session.loadModels(for: draft, refresh: true)
    XCTAssertEqual(draft.models.error, ChatConfigurationError.permission.localizedDescription)
    await preparePeer(ws, marker: "east")
    await session.loadModels(for: draft)
    XCTAssertTrue(session.canSubmitDraft)
    await ws.on("agentSession.history") { _ in ["page": ["sessionId": "sid", "fence": 3, "working": true]] }
    await session.submit(draft)
    XCTAssertEqual(draft.text, "held")
    XCTAssertEqual(session.lastErrorMessage, ChatConfigurationError.busy.localizedDescription)
    XCTAssertNil(draft.models.error)
    let attempts = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertTrue(attempts.isEmpty)
    await session.choose(nil, for: draft)
    XCTAssertNil(draft.models.choice)
    XCTAssertEqual(draft.text, "held")
  }

  func testPermissionLossBlocksStaleDraftAndRetryRestoresExactlyItsChat() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await preparePeer(factory.first, marker: "east")
    await preparePeer(factory.second, marker: "west")
    let root = peerRoot(factory)
    defer { root.stop() }
    let (a, b) = try await paired(root)
    let store = a.session
    await root.directory.open(try XCTUnwrap(store.bots.first), on: a)
    let draft = store.activeDraft
    draft.text = "hold while unavailable"
    let sid = try XCTUnwrap(store.activeSessionId)
    let original = store.chatItems
    XCTAssertTrue(store.canSubmitDraft)
    await factory.first.on("agentSession.history") { _ in
      throw OrcaRpcError.rpcError(code: "permission_denied", message: "test")
    }
    await store.reloadActiveChatHistory(sessionId: sid)
    XCTAssertFalse(store.chatReady)
    XCTAssertFalse(store.canSubmitDraft)
    XCTAssertNotNil(store.historyProblem)
    XCTAssertEqual(store.chatItems, original)
    await store.submit(draft)
    await store.stopActiveTurn()
    let denied = await factory.first.calls.map(\.method)
    XCTAssertTrue(Set(denied).isDisjoint(with: ["agent.read", "agentSession.send", "agentSession.cancel"]))
    await root.directory.open(try XCTUnwrap(b.session.bots.first), on: b)
    await store.retryHistory(for: draft)
    let inactive = await factory.first.calls.map(\.method)
    XCTAssertEqual(
      denied.filter { $0 == "agentSession.history" }.count,
      inactive.filter { $0 == "agentSession.history" }.count)
    await root.directory.open(try XCTUnwrap(store.bots.first), on: a, selecting: "sid")
    XCTAssertNotNil(store.historyProblem)
    await preparePeer(factory.first, marker: "east")
    await store.retryHistory(for: draft)
    XCTAssertTrue(store.chatReady)
    XCTAssertNil(store.historyProblem)
    XCTAssertTrue(store.canSubmitDraft)
    XCTAssertTrue(store.activeDraft === draft)
    XCTAssertEqual(draft.text, "hold while unavailable")
    XCTAssertEqual(store.chatItems, original)
  }

  func testNestedExecutionHostNeverReusesUnqualifiedLocalSessionIDs() async throws {
    let ws = MockWebSocketTransport()
    await preparePeer(ws, marker: "collision")
    await ws.on("bots.list") { _ in
      ["bots": [["id": "same", "name": "Other", "hostId": "ssh:elsewhere", "chatSessionId": "sid"]]]
    }
    await ws.on("worktree.ps") { _ in
      let rows: [JSONValue] = ["local", "ssh:elsewhere"].map { host in
        [
          "hostId": .string(host), "worktreeId": "reused", "projectId": "p", "displayName": "main",
          "agents": [["orcaSessionId": "sid", "address": "orca_session_id:sid"]]
        ]
      }
      return ["worktrees": .array(rows)]
    }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager())
    defer { store.stop() }
    await store.connectBestAvailable()
    await store.openBotChat(try XCTUnwrap(store.bots.first))
    XCTAssertNotNil(store.workspaceRestriction)
    XCTAssertNil(store.activeSessionId)
    await store.reloadWorkspaces()
    let project = try XCTUnwrap(store.navigation.catalog?.projects.first)
    XCTAssertEqual(project.workspaces.count, 2)
    for tree in project.workspaces {
      await store.openProject(project, worktree: tree)
      guard store.workspaceRestriction != nil else { return XCTFail("Conflicting workspace must be blocked") }
      XCTAssertTrue(store.navigation.projectChats.isEmpty)
      await store.switchChat(sessionId: "sid")
      XCTAssertNil(store.activeSessionId)
      XCTAssertFalse(store.canStartChat)
      XCTAssertFalse(store.canSubmitDraft)
      await store.observeTerminals()
      XCTAssertNil(store.navigation.terminalTab)
    }
    let methods = await ws.calls.map(\.method)
    let unsafe = [
      "bots.chatTree", "agent.list", "session.tabs.list", "terminal.list",
      "agentSession.history", "agentSession.options", "agentSession.send"
    ]
    XCTAssertTrue(Set(methods).isDisjoint(with: unsafe))
  }

  func testRegistryDeduplicatesPublicIdentityAndRejectsUnrelatedSSHOrBrokenTunnels() throws {
    let encoded = Data(repeating: 3, count: 32).base64EncodedString()
    let endpoint: JSONValue = [
      "id": "second", "kind": "websocket", "endpoint": "ws://127.0.0.1:1697",
      "deviceToken": "only-fixture", "publicKeyB64": .string(encoded)
    ]
    let wrong: JSONValue = [
      "id": "first", "kind": "websocket", "endpoint": "ws://other.invalid:1697",
      "deviceToken": "only-fixture", "publicKeyB64": .string(encoded)
    ]
    let records = try RegisteredRuntimeList.parse([
      "environments": [
        [
          "id": "a", "name": "Host", "connectionDependency": "ssh-tunnel", "preferredEndpointId": "second",
          "endpoints": [wrong, endpoint]
        ],
        ["id": "also-a", "name": "Duplicate", "endpoints": [endpoint]],
        ["id": "b", "name": "Broken", "connectionDependency": "ssh-tunnel", "endpoints": [wrong]],
        ["id": "c", "name": "VM", "source": "ephemeral-vm", "endpoints": [endpoint]],
        ["id": "a", "name": "other", "endpoints": [wrong]]
      ], "sshTargets": [["id": "ordinary", "host": "bare.invalid"]]
    ])
    XCTAssertTrue(records.partial)
    XCTAssertEqual(records.records.map(\.name), ["Host", "Broken"])
    XCTAssertEqual(records.records.first?.offer?.endpoint, "ws://127.0.0.1:1697")
    XCTAssertNil(records.records.last?.offer)
    XCTAssertThrowsError(try RegisteredRuntimeList.parse(["hosts": []]))
  }
}

extension ForcasStoreTests {
  private func prepareCompanionPeer(_ ws: MockWebSocketTransport, marker: String) async {
    await preparePeer(ws, marker: marker)
    await ws.on("session.tabs.list") { _ in
      [
        "worktree": "main", "hostId": "local",
        "tabs": [
          [
            "id": "surface", "type": "agent-session", "sessionId": "sid", "agent": "codex",
            "title": .string("Review " + marker)
          ]
        ]
      ]
    }
    await ws.on("session.tabs.close") { _ in ["closed": true] }
    await ws.on("terminal.list") { _ in ["terminals": []] }
  }

  func testCompanionCloseRetainsOnlyOwningBranchAndAPinEndsWithTheApp() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await prepareCompanionPeer(factory.first, marker: "east")
    await prepareCompanionPeer(factory.second, marker: "west")
    let root = peerRoot(factory)
    defer { root.stop() }
    let (east, west) = try await paired(root)
    let prefs = TestPreferences()
    let app = CompanionStore(primary: root, preferences: prefs)
    app.rebuild()
    let key = OrcaWorkspace.Key(host: "local", worktree: "main")
    let branch = CompanionTarget.worktree(source: east.id, key: key, tab: nil)
    let row = CompanionTarget.worktree(source: east.id, key: key, tab: .chat("sid"))
    let other = CompanionTarget.worktree(source: west.id, key: key, tab: .chat("sid"))
    await app.loadChildren(branch)
    await app.loadChildren(other)
    XCTAssertNotNil(app.snapshot.row(row))
    XCTAssertNotNil(app.snapshot.row(other))
    await app.select(row)
    XCTAssertTrue(app.session === east.session)
    XCTAssertEqual(app.session.activeSessionId, "sid")
    XCTAssertTrue(app.quickJump("review").contains { $0.id == .show(row) })
    let closed = await app.close(row)
    XCTAssertTrue(closed)
    XCTAssertEqual(app.retainedContext, branch)
    XCTAssertNil(app.snapshot.row(row))
    XCTAssertNotNil(app.snapshot.row(other))
    app.rebuild()
    XCTAssertNotNil(app.snapshot.parent(branch))
    await app.select(other)
    XCTAssertNil(app.snapshot.parent(branch)?.branches.first { $0.id == branch }, "an empty group goes")
    XCTAssertTrue(app.session === west.session)
    let restored = CompanionStore(primary: root, preferences: prefs)
    restored.rebuild()
    XCTAssertNil(prefs.lists["companion.pins"])
    XCTAssertNil(restored.snapshot.parent(branch))
    XCTAssertTrue(restored.quickJump("main").contains { $0.id == .show(branch) })
    let eastRequests = await factory.first.calls.filter { $0.method == "session.tabs.close" }
    let westRequests = await factory.second.calls.filter { $0.method == "session.tabs.close" }
    XCTAssertEqual(eastRequests.count, 1)
    XCTAssertEqual(eastRequests.first?.params?["tabId"], "surface")
    XCTAssertEqual(eastRequests.first?.params?["reason"], "user")
    XCTAssertTrue(westRequests.isEmpty)
  }

  func testCompanionNumbersShortBranchLabelsAndKeepsRawBases() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    store.navigation.catalog = WorkspaceCatalog(
      projects: ["projects": [["id": "p", "displayName": "Project"]]],
      processes: [
        "worktrees": [
          ["worktreeId": "a", "projectId": "p", "hostId": "local", "branch": "refs/heads/main"],
          ["worktreeId": "b", "projectId": "p", "hostId": "local", "branch": "main"],
          [
            "worktreeId": "c", "projectId": "p", "hostId": "local", "branch": "refs/heads/dev",
            "displayName": "Workspace"
          ]
        ]
      ])
    let app = CompanionStore(primary: store, preferences: TestPreferences())
    app.rebuild()
    let group = try XCTUnwrap(app.snapshot.projects.first)
    let branches = try XCTUnwrap(app.catalogBranches[group.id])
    XCTAssertEqual(branches.map(\.title), ["main (1)", "main (2)", "Workspace"])
    XCTAssertEqual(branches.compactMap(\.baseBranch?.ref), ["refs/heads/main", "main", "refs/heads/dev"])
    XCTAssertTrue(app.quickJump("Workspace").contains { $0.title == "Project · Workspace" })
    XCTAssertFalse(app.quickJump("refs/heads").contains { $0.title.contains("refs/heads/") })
  }

  func testTerminalReincarnationDiscardsOldProcessLabelAndAlias() async throws {
    let unix = MockUnixTransport()
    let store = peerRoot(
      .init(unix: unix, first: MockWebSocketTransport(), second: MockWebSocketTransport()))
    await unix.on("bots.list") { _ in ["bots": []] }
    await store.connectBestAvailable()
    defer { store.stop() }
    let app = CompanionStore(primary: store, preferences: TestPreferences())
    let source = try XCTUnwrap(app.source)
    let original: JSONValue = [
      "handle": "tty", "executionHostId": "local", "worktreeId": "global-floating-terminal",
      "connected": true, "ptyId": "pty", "incarnationId": "first", "worktreePath": "/tmp/scratch"
    ]
    let terminal = try XCTUnwrap(OrcaTerminal(original))
    let key = app.terminalKey(terminal, source: source.id)
    app.inventories[source.id] = [terminal]
    app.commandInfo[key] = TerminalForeground(
      ["process": ["foregroundProcess": "swift", "runningWork": "running"]], terminal: terminal)
    app.rebuild()
    XCTAssertEqual(app.snapshot.terminals.flatMap(\.rows).first?.title, "swift")

    // On a direct SSH wild terminal, local `/usr/bin/ssh` transport inspection and local worktreePath are
    // ignored in favor of remote signals while the alias owns the row.
    app.commandInfo[key] = TerminalForeground(
      ["process": ["foregroundProcess": "ssh"]], terminal: terminal)
    app.sshSessions[key] = "example"
    app.directAliases = [.init(alias: "example")]
    app.rebuild()
    XCTAssertEqual(app.snapshot.terminals.first?.id, .host("alias:example"))
    XCTAssertEqual(app.snapshot.terminals.flatMap(\.rows).first?.title, "example")
    XCTAssertEqual(app.snapshot.terminals.flatMap(\.rows).first?.icon, .asset("terminal"))
    var values = try XCTUnwrap(original.objectValue)
    values["incarnationId"] = "next"
    let next = JSONValue.object(values)
    await unix.on("terminal.list") { _ in ["terminals": [next]] }
    await app.refreshTerminals(on: source)
    XCTAssertNil(app.commandInfo[key])
    XCTAssertNil(app.sshSessions[key])
    XCTAssertEqual(app.snapshot.terminals.first?.id, .host(source.id))
    XCTAssertEqual(app.snapshot.terminals.flatMap(\.rows).first?.title, "scratch")
  }

  private func sshCompanion(_ unix: MockUnixTransport, _ live: MockWebSocketTransport) async throws
    -> CompanionStore
  {
    let store = peerRoot(.init(unix: unix, first: live, second: MockWebSocketTransport()))
    let shell: JSONValue = [
      "handle": "tty", "executionHostId": "local", "worktreeId": "global-floating-terminal",
      "connected": true, "writable": true, "ptyId": "pty", "incarnationId": "i"
    ]
    let answers: [String: JSONValue] = [
      "status.get": ["runtimeId": "local-rt"], "bots.list": ["bots": []],
      "project.list": ["projects": [["id": "p", "displayName": "App"]]],
      "worktree.ps": [
        "worktrees": [["worktreeId": "far", "hostId": "ssh:box", "projectId": "p", "displayName": "main"]]
      ],
      "ssh.listTargetSummaries": ["targets": [["id": "box", "label": "Box", "connected": true]]],
      "terminal.list": ["terminals": []]
    ]
    for (method, answer) in answers {
      await unix.on(method) { _ in answer }
      await live.on(method) { _ in answer }
    }
    await live.on("terminal.list") { _ in ["terminals": [shell]] }
    await live.on("terminal.create") { _ in ["terminal": shell] }
    let code = try JSONEncoder().encode(sampleOffer).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    await unix.on("pairing.createOffer") { _ in
      ["available": true, "pairingUrl": .string("orca://pair?code=" + code)]
    }
    await store.connectBestAvailable()
    await store.reloadWorkspaces()
    let app = CompanionStore(primary: store, preferences: TestPreferences())
    let source = try XCTUnwrap(app.source)
    await app.refreshTerminals(on: source, includeHosts: true)
    return app
  }

  func testATerminalOnAnSSHHostTakesThisMacsAliasAndNeverAWorktree() async throws {
    let unix = MockUnixTransport()
    let live = MockWebSocketTransport()
    let app = try await sshCompanion(unix, live)
    defer { app.stop() }
    app.prepareSSHControl = { _ in nil }
    let source = try XCTUnwrap(app.source)
    let host = source.id + "|ssh:box"
    XCTAssertTrue(app.hosts.contains { $0.id == host })
    XCTAssertNotNil(app.tree(source.id, .init(host: "ssh:box", worktree: "far")))

    // Without an alias of its own this Mac can't reach it, and nobody asked for the worktree.
    for aliases in [[], [SSHHost(alias: "other")]] {
      app.aliases = aliases
      app.error = nil
      await app.createTerminal(in: .host(host))
      XCTAssertEqual(
        app.error, "Add this host to ~/.ssh/config, or open a terminal in one of its worktrees")
      XCTAssertNil(app.selection)
    }
    let early = await unix.calls.map(\.method) + live.calls.map(\.method)
    XCTAssertFalse(early.contains("terminal.create"))

    await unix.on("ssh.listEditableTargets") { _ in
      ["targets": [["id": "box", "configHost": "box", "host": "box.example", "port": 22, "username": "me"]]]
    }
    app.aliases = [SSHHost(alias: "box", hostname: "box.example", user: "me")]
    await app.createTerminal(in: .host(host))
    XCTAssertNil(app.error)
    XCTAssertEqual(app.selection, .terminal(host: "alias:box", handle: "tty"))
    let made = await live.calls.filter { $0.method == "terminal.create" }
    XCTAssertEqual(made.map { $0.params?["worktree"] }, ["id:global-floating-terminal"])
    XCTAssertEqual(made.map { $0.params?["command"] }, ["exec /usr/bin/ssh -- box"])
    XCTAssertNil(made.first?.params?["title"])
  }

  func testExecSSHUpdatesBothSidebarFieldsThroughTheSelectedTerminalStream() async throws {
    let live = MockWebSocketTransport()
    let app = try await sshCompanion(MockUnixTransport(), live)
    defer { app.stop() }
    app.prepareSSHControl = { _ in TerminalSSHControl() }
    let result = OSAllocatedUnfairLock<SSHForeground?>(initialState: nil)
    app.readSSHForeground = { _ in result.withLock { $0 } }
    app.aliases = [SSHHost(alias: "box")]
    app.rebuild()
    await app.createTerminal(in: .host("alias:box"))
    let target = CompanionTarget.terminal(host: "alias:box", handle: "tty")
    XCTAssertEqual(app.selection, target)
    let session = app.session.terminal
    let binding = Task { await app.observeSelection() }
    defer { binding.cancel() }
    try await until { await live.subscribedMethods.contains("terminal.subscribe") }
    await live.emit(method: "terminal.subscribe", result: ["type": "subscribed", "streamId": 2])
    await live.emitTerminal(.snapshotStart, #"{"rows":24,"cols":80,"cwd":"/Users/mac/local"}"#)
    await live.emitTerminal(.snapshotEnd)
    try await until { session.canControl }
    func expect(_ icon: String, _ label: String) async throws {
      try await until { app.selected?.icon == .asset(icon) && app.selected?.title == label }
      XCTAssertEqual(app.snapshot.row(target)?.activity, icon == "terminal" ? .idle : .working)
    }
    // No remote shell integration. The local shell's C has no corresponding D.
    await live.emitTerminal(.output, "\u{1b}]7;file://localhost/Users/mac/local\u{7}\u{1b}]133;C\u{7}")
    try await until { session.liveState.phase == .running }
    try await expect("terminal", "box")
    await live.emitTerminal(.output, "\u{1b}]0;vim main.py\u{7}")
    try await expect("pencil", "vim")
    await app.refreshTerminals()
    try await expect("pencil", "vim")
    await live.emitTerminal(.outputSpan, #"{"data":"\u001b]2;docker compose up\u0007","rawLength":22}"#)
    try await expect("docker", "docker")
    await live.emitTerminal(.output, "\u{1b}]2;me@box: ~/work\u{7}")
    try await expect("terminal", "work")

    // Stock shells can leave that prompt title unchanged throughout multiple commands.
    session.updateViewport(.init(columns: 80, rows: 24))
    session.setControl(true)
    func remote(_ program: String) {
      result.withLock { $0 = SSHForeground(Data("forcas-tty\t\(program)\t/srv/work\n".utf8)) }
    }
    remote("python3")
    session.input(.key(.init(.enter)))
    try await expect("python", "python3")
    remote("htop")
    await app.refreshTerminals()
    try await expect("activity", "htop")
    remote("bash")
    session.type("\u{3}")
    try await expect("terminal", "work")
    let inputs = await live.writes.filter { $0.opcode == .input }
    XCTAssertEqual(inputs.map(\.payload), [Data([13]), Data([3])])
    let calls = await live.calls
    XCTAssertFalse(calls.contains { $0.method == "terminal.inspectProcess" })
    let tty = try XCTUnwrap(app.terminalSelection)
    app.forgetTerminal(tty, on: try XCTUnwrap(app.source))
    XCTAssertTrue(app.sshMonitors.isEmpty)
  }

  func testCompanionCreatedTerminalStaysOnSelectedServerAndRetainsLastHost() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await prepareCompanionPeer(factory.first, marker: "east")
    await prepareCompanionPeer(factory.second, marker: "west")
    let terminal: JSONValue = [
      "handle": "same-tty", "tabId": "tab", "leafId": "l", "executionHostId": "local",
      "worktreeId": "global-floating-terminal", "incarnationId": "live", "ptyId": "pty",
      "connected": true, "writable": true, "worktreePath": "/tmp/Fixture"
    ]
    await factory.second.on("terminal.create") { _ in ["terminal": terminal] }
    await factory.second.on("terminal.list") { _ in ["terminals": [terminal]] }
    await factory.second.on("terminal.inspectProcess") { _ in
      ["process": ["foregroundProcess": "swift", "runningWork": "running"]]
    }
    await factory.second.on("terminal.close") { _ in ["close": ["closed": true]] }
    let root = peerRoot(factory)
    defer { root.stop() }
    let (east, west) = try await paired(root)
    let app = CompanionStore(primary: root, preferences: TestPreferences())
    app.rebuild()
    let host = CompanionTarget.host(west.id)
    let tab = CompanionTarget.terminal(host: west.id, handle: "same-tty")
    await app.createTerminal(in: host)
    XCTAssertNil(app.error)
    XCTAssertEqual(app.selection, tab)
    XCTAssertTrue(app.session === west.session)
    XCTAssertEqual(app.terminalSelection?.incarnation, "live")
    XCTAssertEqual(app.selected?.activity, .idle)
    XCTAssertEqual(app.selected?.title, "Fixture")
    await app.refreshTerminals(on: west)
    XCTAssertEqual(app.selected?.activity, .working)
    XCTAssertEqual(app.selected?.icon, .asset("swift"))
    XCTAssertEqual(app.selected?.title, "swift")
    XCTAssertTrue(app.quickJump("swift").contains { $0.id == .show(tab) })
    let closed = await app.close(tab)
    XCTAssertTrue(closed)
    XCTAssertNil(app.terminalSelection)
    XCTAssertEqual(app.snapshot.terminals.map(\.id), [host])
    XCTAssertEqual(app.retainedContext, host)
    app.rebuild()
    XCTAssertEqual(app.retainedContext, host)
    app.setMinimal(true)
    XCTAssertTrue(app.snapshot.terminals.isEmpty)
    XCTAssertNil(app.retainedContext)
    XCTAssertNil(app.selection)
    XCTAssertTrue(app.hosts.contains { $0.id == east.id })
    let mutations = ["terminal.create", "terminal.close"]
    let eastCalls = await factory.first.calls.map(\.method).filter { mutations.contains($0) }
    let westCalls = await factory.second.calls.map(\.method).filter { mutations.contains($0) }
    XCTAssertTrue(eastCalls.isEmpty)
    XCTAssertEqual(westCalls, mutations)
  }

  func testCompanionDelayedCloseCannotReclaimANewerSelection() async throws {
    let factory = RoutedFactory(
      unix: MockUnixTransport(), first: MockWebSocketTransport(), second: MockWebSocketTransport())
    await prepareCompanionPeer(factory.first, marker: "east")
    await prepareCompanionPeer(factory.second, marker: "west")
    await factory.first.setDelay(method: "session.tabs.close", duration: .milliseconds(120))
    let root = peerRoot(factory)
    defer { root.stop() }
    let (east, west) = try await paired(root)
    let app = CompanionStore(primary: root, preferences: TestPreferences())
    app.rebuild()
    let key = OrcaWorkspace.Key(host: "local", worktree: "main")
    let old = CompanionTarget.worktree(source: east.id, key: key, tab: .chat("sid"))
    let current = CompanionTarget.worktree(source: west.id, key: key, tab: .chat("sid"))
    await app.loadChildren(old)
    await app.loadChildren(current)
    await app.select(old)
    let end = Task { await app.close(old) }
    for _ in 0..<50 {
      if await factory.first.calls.contains(where: { $0.method == "session.tabs.close" }) { break }
      try await Task.sleep(for: .milliseconds(1))
    }
    await app.select(current)
    let didClose = await end.value
    XCTAssertTrue(didClose)
    XCTAssertNil(app.retention.retained)
    XCTAssertEqual(app.selection, current)
    XCTAssertTrue(app.session === west.session)
    XCTAssertEqual(app.session.activeSessionId, "sid")
    XCTAssertNil(app.snapshot.row(old))
    XCTAssertNotNil(app.snapshot.row(current))
  }
}

extension ForcasStoreTests {
  func testCompanionUnixActivityWhileFoldedTracksOnlyStructuredChats() async throws {
    let unix = MockUnixTransport()
    let factory = RoutedFactory(
      unix: unix, first: MockWebSocketTransport(), second: MockWebSocketTransport())
    let root = peerRoot(factory)
    defer { root.stop() }
    await unix.on("status.get") { _ in ["ok": true] }
    await unix.on("bots.list") { _ in ["bots": []] }
    await unix.on("project.list") { _ in ["projects": [["id": "p", "displayName": "App"]]] }
    await unix.on("worktree.ps") { _ in
      ["worktrees": [["worktreeId": "w", "hostId": "local", "projectId": "p", "branch": "main"]]]
    }
    await unix.on("terminal.list") { _ in ["terminals": []] }
    await unix.on("session.tabs.list") { _ in
      [
        "worktree": "w", "hostId": "local",
        "tabs": [
          ["id": "surface", "type": "agent-session", "sessionId": "chat", "title": "Build", "agent": "codex"]
        ]
      ]
    }
    await unix.on("agentSession.history") { _ in
      ["page": ["sessionId": "chat", "items": [], "working": false, "fence": 1]]
    }
    await root.connectBestAvailable()
    await root.reloadWorkspaces()
    let app = CompanionStore(primary: root, preferences: TestPreferences())
    app.setVisible(false)
    app.rebuild()
    XCTAssertTrue(app.snapshot.indicator.isIdle)
    let key = OrcaWorkspace.Key(host: "local", worktree: "w")
    let target = CompanionTarget.worktree(source: "primary", key: key, tab: .chat("chat"))
    func poll(_ state: String, _ stamp: Int64) async {
      await unix.on("agent.list") { _ in
        [
          "agents": [
            [
              "kind": "chat", "orcaSessionId": "chat", "worktreeId": "w", "title": "Build",
              "state": .string(state), "agent": "codex", "updatedAt": .int(stamp)
            ],
            [
              "kind": "terminal", "orcaSessionId": "tty", "worktreeId": "w", "title": "Shell",
              "state": "blocked", "agent": "claude", "updatedAt": 999
            ]
          ]
        ]
      }
      await root.pollUnixTick()
      app.rebuild()
    }
    await poll("working", 10)
    XCTAssertEqual(app.snapshot.indicator.agent?.id, target)
    XCTAssertEqual(app.snapshot.indicator.agent?.activity, .working)
    XCTAssertEqual(app.snapshot.indicator.agent?.title, "Build")
    XCTAssertNil(root.sessionStatuses["tty"])
    XCTAssertEqual(app.snapshot.indicator.waitingCount, 0)
    await poll("waiting", 20)
    XCTAssertEqual(app.snapshot.indicator.next(after: nil), target)
    XCTAssertEqual(app.snapshot.indicator.agent?.activity, .needsYou)
    XCTAssertEqual(app.snapshot.indicator.waitingCount, 1)
    await poll("working", 30)
    await poll("done", 40)
    XCTAssertEqual(app.snapshot.indicator.waitingCount, 0)
    XCTAssertEqual(app.snapshot.indicator.finished, [target])
    XCTAssertEqual(app.snapshot.indicator.agent?.activity, .unread)
    let historyBefore = await unix.calls.filter { $0.method == "agentSession.history" }
    XCTAssertTrue(historyBefore.isEmpty)
    app.setVisible(true)
    await app.select(target)
    XCTAssertEqual(root.activeSessionId, "chat")
    XCTAssertEqual(app.selection, target)
    XCTAssertTrue(app.snapshot.indicator.finished.isEmpty)
    XCTAssertEqual(app.snapshot.row(target)?.activity, .idle)
  }
}

extension ForcasStoreTests {
  private func eventually(_ condition: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
      guard ContinuousClock.now < end else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func sidebar(_ ws: MockWebSocketTransport) async -> CompanionStore {
    await prepareCompanionPeer(ws, marker: "runtime")
    await ws.on("bots.chatTree") { _ in
      [
        "botId": "same",
        "chats": [
          [
            "chatId": "sid", "origin": "home", "title": "Home", "live": "idle", "unread": true,
            "turnDone": ["at": 5]
          ],
          ["chatId": "other", "title": "Second", "live": "working", "lastActiveAt": 8],
          ["chatId": "closed", "title": "Closed", "closed": true, "live": "needs-you"],
          ["chatId": "untabbed", "title": "Gone", "tab": false, "live": "working"]
        ]
      ]
    }
    await ws.on("accounts.list") { _ in ["rateLimits": [:]] }
    await ws.on("terminal.list") { _ in
      [
        "terminals": [
          [
            "handle": "tty", "ptyId": "a", "worktreeId": "main", "executionHostId": "local",
            "connected": true, "worktreePath": "/tmp/Fixture"
          ],
          [
            "handle": "retired", "ptyId": "b", "worktreeId": "main", "executionHostId": "local",
            "connected": true, "exitCode": 0
          ],
          [
            "handle": "shell", "ptyId": "c", "worktreeId": "global-floating-terminal",
            "executionHostId": "local", "connected": true, "worktreePath": "/tmp"
          ]
        ]
      ]
    }
    let root = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager())
    return CompanionStore(primary: root, preferences: TestPreferences())
  }

  func testCompanionBootstrapAndQuickJumpOnlyUseIndexesAndCachedQuota() async throws {
    let ws = MockWebSocketTransport()
    let app = await sidebar(ws)
    defer { app.stop() }
    app.start()
    try await eventually {
      guard app.snapshot.bots.first?.entries.count == 2, app.snapshot.terminals.first?.rows.count == 1,
        app.primary.navigation.catalog != nil
      else { return false }
      return await ws.calls.contains { $0.method == "accounts.list" }
    }
    await app.prefetchAll()
    let bot = try XCTUnwrap(app.snapshot.bots.first)
    XCTAssertEqual(bot.main?.activity, .unread)
    XCTAssertEqual(bot.rows.map(\.activity), [.working])
    XCTAssertEqual(bot.header.activity, .working)
    XCTAssertEqual(app.primary.workingRows.first?.activeSessionId, "other")
    XCTAssertEqual(app.snapshot.terminals.first?.rows.first?.activity, .idle)
    XCTAssertNil(app.selection)
    XCTAssertNil(app.primary.activeSessionId)
    XCTAssertNil(app.primary.terminal.selection)
    XCTAssertFalse(app.quickJump("second").isEmpty)
    let index = await ws.calls
    let methods = Set(index.map(\.method))
    let subscriptions = await ws.subscribedMethods
    XCTAssertTrue(methods.isSuperset(of: ["bots.list", "bots.chatTree", "worktree.ps", "terminal.list"]))
    XCTAssertTrue(
      methods.isDisjoint(with: [
        "agent.list", "session.tabs.list", "agentSession.history",
        "agentSession.options", "terminal.inspectProcess", "workspacePorts.scan", "bots.chats"
      ]))
    XCTAssertFalse(methods.contains { $0.hasPrefix("files.") || $0.hasPrefix("git.") })
    XCTAssertTrue(
      Set(subscriptions).isDisjoint(with: [
        "agentSession.subscribe", "terminal.subscribe"
      ]))
    XCTAssertEqual(index.filter { $0.method == "accounts.list" }.map(\.params), [["refreshUsage": false]])
    await app.subscriptions.refresh(app.directory)
    await app.subscriptions.refresh(app.directory)
    let quota = await ws.calls.filter { $0.method == "accounts.list" }
    XCTAssertEqual(quota.compactMap { $0.params?["refreshStaleUsage"] }, [true])
    XCTAssertEqual(quota.map { $0.params?["refreshUsage"] }, [false, false])
    try await eventually { await ws.subscribedMethods.contains("accounts.subscribe") }
  }

  func testSelectionBoundsHistoryForwardsCursorAndCancelsPagingWhenSwitching() async throws {
    let ws = MockWebSocketTransport()
    let app = await sidebar(ws)
    let root = app.primary
    defer { app.stop() }
    await ws.on("agentSession.history") { params in
      let earlier = params?["direction"] == "before"
      let head: JSONValue = earlier ? 1 : 61
      let item: JSONValue = earlier ? "older" : "tail"
      return [
        "page": [
          "epoch": "e", "sessionId": params?["sessionId"] ?? "sid", "working": false,
          "window": ["oldest": ["epoch": "e", "sequence": head]], "hasOlder": .bool(!earlier),
          "liveCursor": ["epoch": "e", "sequence": 99],
          "items": [
            [
              "itemId": item, "sequence": head,
              "body": [
                "kind": "message", "role": "assistant",
                "blocks": [["type": "text", "text": item]]
              ]
            ]
          ]
        ]
      ]
    }
    app.start()
    try await eventually { app.snapshot.bots.first?.entries.count == 2 }
    let home = CompanionTarget.bot(source: "primary", bot: "same", chat: "sid")
    let second = CompanionTarget.bot(source: "primary", bot: "same", chat: "other")
    await app.select(home)
    XCTAssertEqual(app.selected?.activity, .idle)
    let draft = root.activeDraft
    draft.text = "Keep this draft"
    XCTAssertTrue(root.canLoadEarlier)
    let loaded = await root.loadEarlier(for: draft)
    XCTAssertTrue(loaded)
    XCTAssertEqual(root.chatItems.map(\.id), ["older", "tail"])
    XCTAssertFalse(root.canLoadEarlier)
    let history = await ws.calls.filter { $0.method == "agentSession.history" }
    XCTAssertEqual(history.map { $0.params?["direction"] }, ["tail", "before"])
    XCTAssertEqual(history.map { $0.params?["limit"] }, [60, 60])
    XCTAssertEqual(history.last?.params?["cursor"], ["epoch": "e", "sequence": 61])
    let stream = await ws.subscriptions.filter { $0.method == "agentSession.subscribe" }
    XCTAssertEqual(stream.map { $0.params?["cursor"] }, [["epoch": "e", "sequence": 99]])
    await app.select(second)
    try await eventually {
      await ws.calls.contains { $0.method == "agentSession.unsubscribe" && $0.params?["sessionId"] == "sid" }
    }
    await ws.setDelay(sessionID: "other", duration: .seconds(10))
    let paging = Task { await root.loadEarlier(for: root.activeDraft) }
    try await eventually {
      await ws.calls.contains { $0.params?["direction"] == "before" && $0.params?["sessionId"] == "other" }
    }
    await app.select(home)
    let inserted = await paging.value
    XCTAssertFalse(inserted)
    let cancelled = await ws.cancelledHistory
    XCTAssertEqual(cancelled, ["other"])
    XCTAssertTrue(root.activeDraft === draft)
    XCTAssertEqual(root.activeDraft.text, "Keep this draft")
    XCTAssertEqual(root.chatItems.map(\.id), ["tail"])
    let slow = Task { await app.select(second) }
    try await eventually {
      await ws.calls.filter { $0.params?["direction"] == "tail" && $0.params?["sessionId"] == "other" }.count
        == 2
    }
    await app.select(home)
    await slow.value
    let cancelledAgain = await ws.cancelledHistory
    XCTAssertEqual(cancelledAgain, ["other", "other"])
    XCTAssertEqual(app.selection, home)
    XCTAssertTrue(root.activeDraft === draft)
    XCTAssertEqual(root.chatItems.map(\.id), ["tail"])
  }

  func testStatusAndMembershipPatchesPreserveDraftUntilAuthoritativeClose() async throws {
    let ws = MockWebSocketTransport()
    let app = await sidebar(ws)
    defer { app.stop() }
    app.start()
    try await eventually {
      guard app.snapshot.bots.first?.entries.count == 2 else { return false }
      return await ws.subscribedMethods.contains("runtime.clientEvents.subscribe")
    }
    let home = CompanionTarget.bot(source: "primary", bot: "same", chat: "sid")
    let second = CompanionTarget.bot(source: "primary", bot: "same", chat: "other")
    await app.select(home)
    let draft = app.session.activeDraft
    draft.text = "Unsent"
    await ws.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "snapshot",
        "sessions": [
          ["sessionId": "closed", "workspaceId": "shared", "status": "working", "updatedAt": 500],
          ["sessionId": "other", "workspaceId": "shared", "status": "attention", "updatedAt": 12],
          ["sessionId": "sid", "workspaceId": "shared", "status": "idle", "updatedAt": 20]
        ]
      ])
    try await eventually { app.snapshot.row(second)?.activity == .needsYou }
    XCTAssertEqual(app.snapshot.bots.first?.entries.count, 2)
    XCTAssertEqual(app.selected?.activity, .idle)
    await ws.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "status",
        "session":
          [
            "sessionId": "other", "workspaceId": "shared", "status": "idle", "updatedAt": 30,
            "turnOutcome": "success"
          ]
      ])
    try await eventually { app.snapshot.row(second)?.activity == .unread }
    await ws.on("bots.chatTree") { _ in throw OrcaRpcError.timeout }
    await app.primary.refreshBots()
    XCTAssertEqual(app.selection, home)
    XCTAssertTrue(app.session.activeDraft === draft)
    XCTAssertEqual(draft.text, "Unsent")
    await ws.on("bots.chatTree") { _ in
      [
        "chats": [
          ["chatId": "sid", "closedAt": 30, "live": "working"],
          ["chatId": "other", "lastActiveAt": 31, "live": "idle"]
        ]
      ]
    }
    await ws.emit(
      method: "runtime.clientEvents.subscribe", result: ["type": "botsChanged", "botIds": ["same"]])
    try await eventually { app.selection == nil && app.snapshot.row(home) == nil }
    XCTAssertNil(app.primary.activeSessionId)
    XCTAssertEqual(draft.text, "Unsent")
    XCTAssertEqual(app.snapshot.bots.first?.rows.count, 1)
    XCTAssertEqual(app.snapshot.bots.first?.header.activity, .unread)
  }
}

extension ForcasStoreTests {
  func testActiveProjectTabsAndFilePreviewReturnDoNotResetDraftOrReadOtherFolders() async throws {
    let ws = MockWebSocketTransport()
    let app = await sidebar(ws)
    defer { app.stop() }
    await ws.on("worktree.ps") { _ in
      [
        "worktrees": [
          [
            "worktreeId": "main", "hostId": "local", "projectId": "p", "path": "/project",
            "agents": [["orcaSessionId": "sid", "address": "orca_session_id:sid", "state": "done"]]
          ],
          ["worktreeId": "inactive", "hostId": "local", "projectId": "p"]
        ]
      ]
    }
    await ws.on("files.readDir") { params in
      if params?["relativePath"] == "" {
        return ["entries": [["name": "Sources", "isDirectory": true], ["name": "A", "isDirectory": false]]]
      }
      return ["entries": [["name": "B", "isDirectory": false]]]
    }
    await ws.on("git.status") { _ in
      [
        "entries": [
          ["path": "A", "status": "added"], ["path": "Sources/B", "status": "modified"]
        ]
      ]
    }
    await ws.on("files.stat") { _ in ["size": 0, "mtime": 1, "isDirectory": false] }
    app.start()
    try await eventually { app.snapshot.projects.first?.leaves.contains { $0.id.session == "sid" } == true }
    let tree = OrcaWorkspace.Key(host: "local", worktree: "main")
    let tab = CompanionTarget.worktree(source: "primary", key: tree, tab: .chat("sid"))
    await app.select(tab)
    try await eventually { await ws.subscribedMethods.contains("session.tabs.subscribe") }
    let draft = app.session.activeDraft
    draft.text = "Retained"
    let cold = await ws.calls
    XCTAssertFalse(cold.contains { $0.method.hasPrefix("files.") || $0.method.hasPrefix("git.") })
    XCTAssertEqual(cold.filter { $0.method == "session.tabs.list" }.map { $0.params?["worktree"] }, ["main"])
    await app.toggleFiles()
    XCTAssertEqual(app.windowMode, .withFileDrawer)
    XCTAssertEqual(app.files.status, ["A": "A", "Sources/B": "M"])
    let opened = await ws.calls
    XCTAssertEqual(opened.filter { $0.method == "files.readDir" }.map { $0.params?["relativePath"] }, [""])
    XCTAssertFalse(opened.contains { $0.method == "files.stat" || $0.method == "files.readChunk" })
    let folder = try XCTUnwrap(app.files.visibleFiles.first { $0.isDirectory })
    await app.files.select(folder)
    let child = try XCTUnwrap(app.files.visibleFiles.first { $0.name == "B" })
    await app.files.select(folder)
    await app.files.refresh()
    let rescanned = await ws.calls.filter { $0.method == "files.readDir" }
    XCTAssertEqual(rescanned.map { $0.params?["relativePath"] }, ["", "Sources", ""])
    await app.files.select(try XCTUnwrap(app.files.visibleFiles.first { $0.name == "A" }))
    XCTAssertEqual(app.previewReturn, tab)
    XCTAssertNil(app.detailTarget)
    XCTAssertTrue(app.session.workspaceSuspended)
    await app.files.select(child)
    XCTAssertEqual(app.previewReturn, tab)
    XCTAssertTrue(app.session.activeDraft === draft)
    try await eventually { await ws.calls.contains { $0.method == "session.tabs.unsubscribe" } }
    app.files.dirty = true
    app.dismissPreview()
    XCTAssertNotNil(app.files.document)
    app.files.dirty = false
    app.dismissPreview()
    try await eventually { app.session.chatReady && app.detailTarget == tab }
    XCTAssertNil(app.previewReturn)
    XCTAssertTrue(app.session.activeDraft === draft)
    XCTAssertEqual(draft.text, "Retained")
    try await eventually { await ws.subscribedMethods.filter { $0 == "session.tabs.subscribe" }.count == 2 }
    await ws.emit(
      method: "session.tabs.subscribe",
      result: [
        "type": "updated", "worktree": "main", "agentSessionsUnverifiable": true, "tabs": []
      ])
    await Task.yield()
    XCTAssertEqual(app.selection, tab)
    await ws.emit(
      method: "session.tabs.subscribe",
      result: [
        "type": "updated", "worktree": "main", "hostId": "local", "tabs": []
      ])
    try await eventually { app.selection == nil }
    app.rebuild()
    XCTAssertNil(app.snapshot.row(tab))
    XCTAssertNil(app.session.activeSessionId)
    XCTAssertEqual(draft.text, "Retained")
  }

  func testRapidProjectSwitchCancelsTabVerificationBeforeHistoryAndIgnoresStaleCounts() async throws {
    let ws = MockWebSocketTransport()
    let app = await sidebar(ws)
    defer { app.stop() }
    app.start()
    try await eventually {
      guard app.snapshot.bots.first?.entries.count == 2, app.primary.navigation.catalog != nil else {
        return false
      }
      return await ws.subscribedMethods.contains("runtime.clientEvents.subscribe")
    }
    await ws.setDelay(method: "session.tabs.list", duration: .seconds(8))
    let project = CompanionTarget.worktree(
      source: "primary", key: .init(host: "local", worktree: "main"), tab: .chat("sid"))
    let home = CompanionTarget.bot(source: "primary", bot: "same", chat: "sid")
    let selecting = Task { await app.select(project) }
    try await eventually { await ws.calls.contains { $0.method == "session.tabs.list" } }
    await app.select(home)
    await selecting.value
    XCTAssertEqual(app.selection, home)
    let calls = await ws.calls.filter { $0.method == "agentSession.history" }
    XCTAssertEqual(calls.count, 1)
    await ws.emit(
      method: "runtime.clientEvents.subscribe",
      result: [
        "type": "botsChanged", "botIds": [],
        "needsYou": ["counts": ["same": 2], "at": 50]
      ])
    try await eventually { app.primary.needsYouCounts["same"] == 2 }
    await ws.emit(
      method: "runtime.clientEvents.subscribe",
      result: [
        "type": "botsChanged", "botIds": [],
        "needsYou": ["counts": [:], "at": 40]
      ])
    await ws.emit(
      method: "runtime.clientEvents.subscribe",
      result: [
        "type": "botsChanged", "botIds": [],
        "needsYou": ["counts": ["same": 1], "at": 45]
      ])
    try await eventually { await ws.calls.filter { $0.method == "bots.list" }.count >= 2 }
    XCTAssertEqual(app.primary.needsYouCounts["same"], 2)
    let treeRequests = await ws.calls.filter { $0.method == "bots.chatTree" }
    XCTAssertEqual(treeRequests.count, 1)
    app.setVisible(false)
    try await eventually { await ws.calls.contains { $0.method == "agentSession.unsubscribe" } }
    XCTAssertNil(app.detailTarget)
    XCTAssertEqual(app.selection, home)
  }

  func testArtworkCacheIsScopedAndIgnoresUnrequestedRepoIDs() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ws = MockWebSocketTransport()
    let png = Data([137, 80, 78, 71, 13, 10, 26, 10, 1])
    let image = "data:image/png;base64," + png.base64EncodedString()
    await ws.on("bots.avatar.read") { _ in ["png": .string(png.base64EncodedString())] }
    await ws.on("sidebarInputs.repoIcons") { _ in
      [
        "icons": [
          ["id": "icon", "dataUrl": .string(image)], ["id": "wrong", "dataUrl": .string(image)]
        ]
      ]
    }
    func avatar(_ version: Int64) throws -> OrcaBot {
      try XCTUnwrap(
        OrcaBot.parse([
          "id": "b", "name": "Bot", "avatar": "upload:1",
          "avatarRevisionEpoch": "epoch", "avatarRevision": .int(version)
        ]))
    }
    for _ in 0..<2 {
      let loader = SidebarArtwork(cache: .init(directory: folder))
      let data = await loader.bot(try avatar(1), scope: "east", client: ws)
      let icons = await loader.projects(["icon"], scope: "east", client: ws)
      XCTAssertEqual(data, png)
      XCTAssertEqual(icons, ["icon": .image(image)])
    }
    let loader = SidebarArtwork(cache: .init(directory: folder))
    _ = await loader.bot(try avatar(2), scope: "east", client: ws)
    _ = await loader.bot(try avatar(1), scope: "west", client: ws)
    let calls = await ws.calls
    XCTAssertEqual(calls.filter { $0.method == "bots.avatar.read" }.count, 3)
    XCTAssertEqual(calls.filter { $0.method == "sidebarInputs.repoIcons" }.count, 1)
  }

  func testLegacyMailListMustBeIntersectedWithLiveFolderTabs() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("bots.chatTree") { _ in throw OrcaRpcError.rpcError(code: "method_not_found", message: "") }
    await ws.on("bots.chats") { _ in ["chats": [["id": "former"], ["id": "new"]]] }
    await ws.on("session.tabs.list") { _ in
      [
        "worktree": "folder:b",
        "tabs": [["type": "agent-session", "sessionId": "new"]]
      ]
    }
    let bot = OrcaBot(id: "b", name: "Bot", agent: "test", folderWorkspaceId: "b")
    let rows = try await OrcaSidebarIndex.readBotChats(bot, on: ws)
    XCTAssertEqual(rows.map(\.id), ["new"])
    await ws.on("session.tabs.list") { _ in ["worktree": "another", "tabs": []] }
    do {
      _ = try await OrcaSidebarIndex.readBotChats(bot, on: ws)
      XCTFail("An unverified registry cannot reopen a mail recipient")
    } catch OrcaRpcError.invalidResponse {}
  }
}

extension ForcasStoreTests {
  private func auditSession(_ ws: MockWebSocketTransport) async throws -> ForcasStore {
    await ws.on("bots.list") { _ in
      [
        "bots": [
          ["id": "b", "name": "Bot", "agent": "codex", "folderWorkspaceId": "w", "chatSessionId": "root"]
        ], "needsYou": [:]
      ]
    }
    await ws.on("bots.chatTree") { _ in
      [
        "chats": [
          [
            "chatId": "root", "liveSessionId": "live", "unseen": true, "agent": "codex", "home": true,
            "closed": false, "tab": true
          ]
        ]
      ]
    }
    await ws.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "live", "fence": 7, "working": false, "items": []]]
    }
    await ws.on("status.get") { _ in
      [
        "capabilities": [
          "agent-session.prompt-cancel.v1", "agent-session.structured.registered-agents.v1",
          "agent-session.queued-messages.v2", "agent-session.queued-message-reorder.v1",
          "agentSession.create.fork.v1"
        ]
      ]
    }
    await ws.on("agentSession.agents") { _ in
      ["agents": [["agent": "codex", "capabilities": ["steering": "inject", "fork": "tip"]]]]
    }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager())
    await store.connectBestAvailable()
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "live")
    await store.loadFollowUps(for: store.activeDraft)
    XCTAssertEqual(store.activeSessionId, "live")
    return store
  }

  private func auditApproval(_ subject: JSONValue, revision: Int = 2) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": "approve", "revision": .int(Int64(revision)),
        "body": [
          "kind": "approval", "personOnly": true, "subject": subject,
          "options": [["id": "open", "label": "Open"], ["id": "decline", "label": "Decline"]],
          "resolution": ["state": "pending"]
        ]
      ]))
  }

  func testAuditURLHumanOpenLocksBeforeOpenerAndRPCAndDeclineNeverOpens() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("agentSession.respondToApproval") { p in
      [
        "ok": true,
        "value": ["itemId": p?["itemId"] ?? .null, "revision": 4, "resolution": ["state": "resolved"]]
      ]
    }
    await ws.setDelay(method: "agentSession.respondToApproval", duration: .milliseconds(25))
    let store = try await auditSession(ws)
    defer { store.stop() }
    let item = try auditApproval(["kind": "url", "url": "https://example.com/path"])
    store.chatItems = [item]
    store.liveTurn.prompts = ["approve"]
    XCTAssertTrue(store.canAnswer(item))
    guard case .approval(_, _, let choices, _, _) = item.kind else { return XCTFail("Missing approval") }
    let open = try XCTUnwrap(choices.first { $0.id == "open" })
    let decline = try XCTUnwrap(choices.first { $0.id == "decline" })
    await store.respondToPrompt(item: item, option: open, isApproval: true, open: { _ in false })
    XCTAssertTrue(store.canAnswer(item))
    let task = Task {
      await store.respondToPrompt(
        item: item, option: open, isApproval: true,
        open: { url in
          XCTAssertEqual(url.host, "example.com")
          XCTAssertFalse(store.canAnswer(item))
          return true
        })
    }
    for _ in 0..<50 where store.canAnswer(item) { await Task.yield() }
    await store.respondToPrompt(item: item, option: decline, isApproval: true)
    await task.value
    XCTAssertFalse(store.canAnswer(item))
    let invalid = try auditApproval(["kind": "url", "url": "file:///tmp/file"], revision: 3)
    store.chatItems = [invalid]
    XCTAssertTrue(store.canAnswer(invalid))
    await store.respondToPrompt(
      item: invalid, option: open, isApproval: true,
      open: { _ in
        XCTFail("Invalid URL")
        return true
      })
    await store.respondToPrompt(
      item: invalid, option: decline, isApproval: true,
      open: { _ in
        XCTFail("Decline")
        return true
      })
    let calls = await ws.calls.filter { $0.method == "agentSession.respondToApproval" }
    XCTAssertEqual(calls.compactMap { $0.params?["optionId"]?.stringValue }, ["open", "decline"])
  }

  func testAuditNewerApprovalAllowsComposerAndCancelTargetsOnlyExactRevision() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("agentSession.cancel") { _ in ["ok": true, "value": ["cancelled": true]] }
    let store = try await auditSession(ws)
    defer { store.stop() }
    let future = try auditApproval(["kind": "future"])
    store.chatItems = [future]
    store.liveTurn.prompts = ["approve"]
    XCTAssertFalse(store.waitingForAction)
    XCTAssertFalse(store.canAnswer(future))
    store.liveTurn.prompts = ["approve", "different"]
    XCTAssertTrue(store.waitingForAction)
    store.liveTurn.prompts = ["approve"]
    let exact = try auditApproval(["kind": "url", "url": "https://example.com"], revision: 3)
    store.chatItems = [exact]
    XCTAssertTrue(store.waitingForAction)
    await store.cancelPrompt(future)
    await store.cancelPrompt(exact)
    await store.cancelPrompt(exact)
    let calls = await ws.calls.filter { $0.method == "agentSession.cancel" }
    XCTAssertEqual(calls.count, 1)
    let request = try XCTUnwrap(calls.first?.params)
    XCTAssertEqual(request["prompt"], ["itemId": "approve", "expectedRevision": 3])
    XCTAssertNil(request["turnId"])
    XCTAssertEqual(request["envelope"]?["sessionId"], "live")
  }

  func testAuditSuccessorImageSourceAndFocusOnlySeenUseDifferentIDs() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("bots.chats.seen") { _ in [:] }
    let store = try await auditSession(ws)
    defer { store.stop() }
    XCTAssertEqual(store.chatImageSource?.scope.session, "live")
    await store.markViewedBotChat(session: "live", focused: false)
    await store.markViewedBotChat(session: "root", focused: true)
    let before = await ws.calls.filter { $0.method == "bots.chats.seen" }
    XCTAssertTrue(before.isEmpty)
    await store.markViewedBotChat(session: "live", focused: true)
    let calls = await ws.calls.filter { $0.method == "bots.chats.seen" }
    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls.first?.params?["sessionIds"], ["root"])
  }

  func testAuditClearAndForkNeverBecomeOrdinarySends() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("agentSession.conversationCommand") { _ in
      ["ok": true, "value": ["command": "clear", "state": "completed"]]
    }
    await ws.on("agentSession.create") { p in
      ["ok": true, "value": ["sessionId": p?["envelope"]?["sessionId"] ?? .null]]
    }
    let store = try await auditSession(ws)
    defer { store.stop() }
    let draft = store.activeDraft
    draft.models.epoch = store.connectionID
    draft.models.catalog = OrcaModelCatalog(["conversationCommands": ["clear"], "forkSupport": "supported"])
    draft.text = "/clear"
    await store.submit(draft)
    XCTAssertEqual(draft.text, "")
    store.chatItems = [
      try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": "answer",
          "body": ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": "Answer"]]]
        ]))
    ]
    draft.text = "/fork"
    await store.submit(draft)
    XCTAssertEqual(draft.text, "", draft.actionError ?? "")
    let calls = await ws.calls
    XCTAssertFalse(calls.contains { $0.method == "agentSession.send" })
    XCTAssertEqual(
      calls.first { $0.method == "agentSession.conversationCommand" }?.params?["command"], "clear")
    XCTAssertEqual(
      calls.first { $0.method == "agentSession.create" }?.params?["forkFrom"],
      ["sessionId": "live", "throughItemId": "answer"])
  }

  func testAuditMovingAndSteeringQueuedHeadPreserveDraft() async throws {
    let ws = MockWebSocketTransport()
    await ws.on("agentSession.queuedMessageMove") { _ in
      ["ok": true, "value": ["messageId": "b", "status": "moved"]]
    }
    await ws.on("agentSession.queuedMessageSend") { _ in
      [
        "ok": true,
        "value": [
          "clientMessageId": "c",
          "submission": ["queuedMessageId": "a", "clientMessageId": "c", "dispatchState": "accepted"]
        ]
      ]
    }
    let store = try await auditSession(ws)
    defer { store.stop() }
    let draft = store.activeDraft
    let body: JSONValue = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": "queued"]]
    ]
    let publication: JSONValue = [
      "queuedMessages": [
        ["messageId": "a", "position": 0, "state": "waiting", "body": body],
        ["messageId": "b", "position": 1, "state": "waiting", "body": body]
      ]
    ]
    draft.text = "keep"
    draft.queue.publish(publication, submissions: .null)
    let first = try XCTUnwrap(draft.queue.cards.first)
    let last = try XCTUnwrap(draft.queue.cards.last)
    await store.moveQueued(last, relativeTo: first, after: false, in: draft)
    store.liveTurn.working = true
    draft.queue.publish(publication, submissions: .null)
    await store.steerHead(in: draft)
    let calls = await ws.calls
    XCTAssertEqual(
      calls.first { $0.method == "agentSession.queuedMessageMove" }?.params?["beforeMessageId"], "a")
    XCTAssertEqual(calls.first { $0.method == "agentSession.queuedMessageSend" }?.params?["messageId"], "a")
    XCTAssertEqual(draft.text, "keep")
  }
}

extension ForcasStoreTests {
  func testAuditSuccessorRedirectsOnlyTheSelectedBotRoot() async throws {
    let ws = MockWebSocketTransport()
    let app = await sidebar(ws)
    defer { app.stop() }
    await ws.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? .null, "items": [], "working": false, "fence": 2]]
    }
    app.start()
    try await eventually { app.snapshot.bots.first?.entries.count == 2 }
    await app.select(.bot(source: "primary", bot: "same", chat: "sid"))
    let store = app.session
    XCTAssertEqual(store.activeSessionId, "sid")
    await ws.on("bots.chatTree") { _ in
      [
        "botId": "same",
        "chats": [
          ["chatId": "sid", "origin": "home", "liveSessionId": "live", "live": "idle"],
          ["chatId": "other", "liveSessionId": "different", "live": "idle"]
        ]
      ]
    }
    await store.loadBotChats(try XCTUnwrap(store.selectedBot), replacing: true)
    app.reconcileRoute()
    XCTAssertEqual(store.activeSessionId, "live")
    XCTAssertEqual(app.detailTarget, .bot(source: "primary", bot: "same", chat: "live"))
    XCTAssertEqual(store.chatImageSource?.scope.session, "live")
    let reads = await ws.calls.filter { $0.method == "agentSession.history" }
    XCTAssertFalse(reads.contains { $0.params?["sessionId"] == "different" })
    store.chatRedirects.send(("sid", "stale"))
    XCTAssertEqual(app.selection?.session, "live")
  }
}

extension ForcasStoreTests {
  func testAuditUnknownPublicationBeforeSendReplyNeverTriggersRetry() async throws {
    let ws = MockWebSocketTransport()
    let store = try await auditSession(ws)
    defer { store.stop() }
    await ws.setDelay(method: "agentSession.send", duration: .milliseconds(100))
    await ws.on("agentSession.send") { params in
      let id = params?["envelope"]?["clientOperationId"] ?? .null
      return [
        "ok": true,
        "value": [
          "clientMessageId": id, "submission": ["clientMessageId": id, "dispatchState": "accepted"]
        ]
      ]
    }
    let draft = store.activeDraft
    draft.text = "Only once"
    let request = Task { await store.submit(draft) }
    try await eventually { draft.lastOperation != nil }
    let id = try XCTUnwrap(draft.lastOperation)
    store.stageBatch(
      [:],
      batch: [
        "submissions": [
          [
            "clientMessageId": .string(id), "dispatchState": "unknown",
            "reason": "durable_send_submission_missing"
          ]
        ]
      ])
    XCTAssertEqual(store.submissionProblems["orca:" + id], "Delivery unconfirmed")
    XCTAssertEqual(draft.text, "Only once")
    await request.value
    XCTAssertEqual(draft.text, "")
    XCTAssertNil(draft.deliveryWarning)
    XCTAssertNil(store.submissionProblems["orca:" + id])
    let sends = await ws.calls.filter { $0.method == "agentSession.send" }
    XCTAssertEqual(sends.count, 1)
  }
}

// MARK: - Pi sessions and structured history recovery

extension ForcasStoreTests {
  private func piStore(_ ws: MockWebSocketTransport) async -> ForcasStore {
    await preparePeer(ws, marker: "pi")
    await ws.on("bots.list") { _ in
      [
        "bots": [
          ["id": "same", "name": "Pi", "agent": "pi", "folderWorkspaceId": "shared", "chatSessionId": "sid"]
        ]
      ]
    }
    await ws.on("agent.read") { _ in
      [
        "orcaSessionId": "sid", "kind": "chat", "agent": "pi", "source": "chat",
        "entries": [["kind": "message", "role": "assistant", "text": "From the transcript"]]
      ]
    }
    let store = ForcasStore(
      credentialStore: InMemoryCredentialStore(initial: sampleOffer),
      runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: MockTransportFactory(unix: MockUnixTransport(), ws: ws),
      serveManager: MockServeProcessManager())
    store.liveRetry = ChatLiveRetry(base: .zero)
    await store.connectBestAvailable()
    return store
  }

  private func restoreStructuredHistory(_ ws: MockWebSocketTransport) async {
    await ws.on("agentSession.history") { _ in
      [
        "page": [
          "sessionId": "sid", "working": false, "fence": 3,
          "items": [
            [
              "itemId": "one", "sequence": 1, "revision": 1,
              "body": [
                "kind": "message", "role": "assistant", "blocks": [["type": "text", "text": "Back"]]
              ]
            ]
          ]
        ]
      ]
    }
  }

  private func subscribeCount(_ ws: MockWebSocketTransport) async -> Int {
    await ws.subscribedMethods.filter { $0 == "agentSession.subscribe" }.count
  }

  func testInteractiveChannelAdvertisesPiDialogsAndEveryRenderedAudience() {
    let advertised = OrcaClientCapabilities.interactive
    XCTAssertEqual(Set(advertised).count, advertised.count)
    for required in [
      "agent-session.structured.v1", "agent-session.structured.pi-dialogs.v1",
      "agent-session.structured.registered-agents.v1", "agent-session.structured.claude.v1",
      "agent-session.structured.client-launch-mode.v1", OrcaRequestMarker.capability,
      "agent-session.background-task-stop.v1", "agent-session.background-task-row-stop.v1",
      "agent-session.background-task-child-views.v1", "orchestration.person-approvals.v1",
      "agent-session.commands-on-request.v1", "aiVault.chat-rows.v1", "bots.item-waiting.v1",
      "bots.persistent-needs-you.v1", "agent.launch.v2"
    ] {
      XCTAssertTrue(advertised.contains(required), required)
    }
    // Orca would send what no view draws yet.
    for early in [
      "items.wait-ended.v1", "bots.item-reassign.v1", "accounts.usage-updates.v1",
      "agent.launch.unstarted-tab.v1", "agent.launch.prompt-unconfirmed.v1"
    ] {
      XCTAssertFalse(advertised.contains(early), early)
    }
    XCTAssertTrue(LiveOrcaTransportFactory().makeWebSocketClient(offer: sampleOffer) is WebSocketRpcClient)
  }

  func testPiChatReadsStructuredHistoryAndStaysWritable() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertEqual(store.activeSessionId, "sid")
    XCTAssertTrue(store.chatReady)
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertNil(store.readOnlyReason)
    XCTAssertNil(store.historyProblem)
    XCTAssertTrue(store.allowsChatActions)
    let methods = await ws.calls.map(\.method)
    XCTAssertFalse(methods.contains("agent.read"))
    let streams = await subscribeCount(ws)
    XCTAssertEqual(streams, 1)
  }

  func testMissingClientCapabilityIsAVisibleProblemNeverHistoryOnly() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    let refused = OrcaRpcError.rpcError(
      code: "runtime_error", message: "structured_agent_session_unsupported",
      refusal: OrcaRefusal(code: "structured_agent_session_unsupported", reason: "clientCapabilityMissing"))
    await ws.on("agentSession.history") { _ in throw refused }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertEqual(store.historyProblem, "This chat needs a newer Forcas.")
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertFalse(store.chatReady)
    XCTAssertFalse(store.allowsChatActions)
    let methods = await ws.calls.map(\.method)
    XCTAssertFalse(methods.contains("agent.read"))
  }

  func testRuntimeErrorNeverPinsHistoryOnlyAndRecoversWritableLiveChat() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    let flaky = OrcaRpcError.rpcError(code: "runtime_error", message: "Error: database is locked")
    await ws.on("agentSession.history") { _ in throw flaky }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertEqual(store.historyProblem, "Couldn’t load this chat.")
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertNil(store.readOnlyReason)
    let opened = await subscribeCount(ws)
    XCTAssertEqual(opened, 1)

    // The stream ends while the host recovers. Structured history and the live stream return.
    await restoreStructuredHistory(ws)
    await ws.finish(method: "agentSession.subscribe")
    try await eventually { store.historyProblem == nil && store.chatReady }
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertTrue(store.allowsChatActions)
    try await eventually { await self.subscribeCount(ws) == 2 }
    try await Task.sleep(for: .milliseconds(50))

    // With the live stream healthy, one failed read no longer locks the composer.
    await ws.on("agentSession.history") { _ in throw flaky }
    await store.reloadActiveChatHistory(sessionId: "sid")
    XCTAssertNil(store.historyProblem)
    XCTAssertTrue(store.chatReady)
    let methods = await ws.calls.map(\.method)
    XCTAssertFalse(methods.contains("agent.read"))
  }

  func testHostWithoutStructuredHistoryUsesReadOnlyTranscriptOnly() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    await ws.on("agentSession.history") { _ in
      throw OrcaRpcError.rpcError(code: "method_not_found", message: "Unknown method")
    }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertTrue(store.transcriptOnly)
    XCTAssertEqual(store.readOnlyReason, "History only · Open in Orca to reply")
    XCTAssertNil(store.historyProblem)
    XCTAssertTrue(store.chatReady)
    XCTAssertFalse(store.allowsChatActions)
    XCTAssertEqual(
      store.chatItems.map(\.kind), [.assistantMessage(text: "From the transcript", isStreaming: false)])
    // The same connection never probes a method its host lacks again.
    await store.reloadActiveChatHistory(sessionId: "sid")
    let probes = await ws.calls.filter { $0.method == "agentSession.history" }
    XCTAssertEqual(probes.count, 1)
    let reads = await ws.calls.filter { $0.method == "agent.read" }
    XCTAssertGreaterThanOrEqual(reads.count, 2)
    XCTAssertEqual(reads.first?.params?["id"], "orca_session_id:sid")
    let streams = await subscribeCount(ws)
    XCTAssertEqual(streams, 0)
    XCTAssertTrue(store.canRetryHistory)
    let draft = store.activeDraft
    draft.text = "Keep my notes"
    await restoreStructuredHistory(ws)
    await store.retryHistory(for: draft)
    XCTAssertTrue(store.chatGate.editable)
    XCTAssertTrue(store.canSubmitDraft)
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertFalse(store.canRetryHistory)
    XCTAssertEqual(store.chatItems.map(\.id), ["one"])
    XCTAssertEqual(store.activeDraft.text, "Keep my notes")
    let retried = await subscribeCount(ws)
    XCTAssertEqual(retried, 1)
  }

  func testMissingHistoryMethodDoesNotPoisonAnotherChatOnSameConnection() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    await ws.on("agentSession.history") { params in
      if params?["sessionId"] == "sid" {
        throw OrcaRpcError.rpcError(code: "method_not_found", message: "Unknown method")
      }
      return ["page": ["sessionId": "other", "fence": 2, "items": [], "working": false]]
    }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertTrue(store.transcriptOnly)
    await store.switchChat(sessionId: "other")
    XCTAssertTrue(store.chatReady)
    XCTAssertTrue(store.chatGate.editable)
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertNil(store.historyProblem)
  }

  func testBotStatusRetryRecoversWithoutBypassingPausedBot() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    let draft = store.activeDraft
    draft.text = "Keep it"
    await ws.on("bots.list") { _ in throw OrcaRpcError.timeout }
    await store.refreshBots()
    XCTAssertEqual(store.readOnlyReason, "Bot status unavailable · History only")
    XCTAssertTrue(store.canRetryHistory)
    XCTAssertFalse(store.chatGate.editable)
    await preparePeer(ws, marker: "pi")
    await store.retryHistory(for: draft)
    XCTAssertTrue(store.canSubmitDraft)
    XCTAssertFalse(store.canRetryHistory)
    await ws.on("bots.list") { _ in throw OrcaRpcError.timeout }
    await store.refreshBots()
    await preparePeer(ws, marker: "pi", paused: true)
    await store.retryHistory(for: draft)
    XCTAssertEqual(store.readOnlyReason, "Paused bot · History only")
    XCTAssertFalse(store.canRetryHistory)
    XCTAssertFalse(store.chatGate.editable)
    XCTAssertFalse(store.canSubmitDraft)
    XCTAssertEqual(store.activeDraft.text, "Keep it")
    let writes = await ws.calls.filter { $0.method == "agentSession.send" || $0.method == "bots.update" }
    XCTAssertTrue(writes.isEmpty)
  }

  func testChatGateLogsOnlyScopedIdentityAndKnownRefusalFields() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    let privateText = "/private/chat/never-log"
    store.activeSessionId = privateText
    store.activeDraft.text = privateText
    store.historyProblem = privateText
    let gate = try XCTUnwrap(store.chatGateLogMessage)
    store.logChatGate()
    store.logChatFailure(
      .history,
      OrcaRpcError.rpcError(
        code: "runtime_error", message: privateText,
        refusal: .init(code: "structured_agent_session_unsupported", reason: "clientCapabilityMissing")))
    let historyLog = try XCTUnwrap(store.chat.lastChatFailure)
    for _ in 0..<2 {
      store.logChatFailure(
        .subscribe,
        OrcaRpcError.rpcError(
          code: "runtime_error", message: privateText,
          refusal: .init(code: privateText, reason: privateText))
      )
    }
    let subscribeLog = try XCTUnwrap(store.chat.lastChatFailure)
    let logs = [gate, historyLog, subscribeLog]
    XCTAssertTrue(logs.allSatisfy { $0.contains(store.connectionID.uuidString) })
    let record = logs.joined()
    for item in [
      "session=", "transport=pairedWS", "historyProblem=true", "readOnlyReason=none",
      "transcriptOnly=false", "editable=true", "refusal=structured_agent_session_unsupported",
      "reason=clientCapabilityMissing", "refusal=unknown reason=unknown"
    ] { XCTAssertTrue(record.contains(item), item) }
    XCTAssertFalse(record.contains(privateText))
    XCTAssertFalse(record.contains("127.0.0.1"))
  }

  func testBotChildUsesHostScopedLiveTabWhenFirstStatusSnapshotIsEmpty() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    await ws.on("bots.list") { _ in
      ["bots": [["id": "same", "name": "Bot", "folderWorkspaceId": "shared", "agent": "codex"]]]
    }
    await store.refreshBots()
    await ws.on("bots.chatTree") { _ in
      ["chats": [["id": "root", "liveSessionId": "next"], ["id": "other"], ["id": "third"]]]
    }
    await ws.on("session.tabs.list") { params in
      guard params?["worktree"] == "folder:shared" else { throw OrcaRpcError.invalidResponse }
      return [
        "worktree": "folder:shared", "hostId": "local",
        "tabs": [
          ["type": "agent-session", "sessionId": "root", "agent": "codex"],
          ["type": "agent-session", "sessionId": "next", "agent": "ignored", "closed": true],
          ["type": "agent-session", "sessionId": "next", "agent": "antigravity"],
          ["type": "agent-session", "sessionId": "other", "agent": "opencode2"],
          ["type": "agent-session", "sessionId": "third", "agent": "pi"]
        ]
      ]
    }
    let bot = try XCTUnwrap(store.bots.first)
    await store.openBotChat(bot, selecting: "next")
    for (session, agent) in [("next", "antigravity"), ("other", "opencode2"), ("third", "pi")] {
      if store.activeSessionId != session { await store.switchChat(sessionId: session) }
      store.sessionStatuses = [:]
      XCTAssertNil(store.followUpAgent)
      await store.prepareComposer(store.activeDraft)
      XCTAssertEqual(store.followUpAgent, agent)
      XCTAssertEqual(store.activeDraft.followUpAgent, agent)
    }
    await ws.on("session.tabs.list") { _ in
      [
        "worktree": "folder:shared", "hostId": "ssh:other",
        "tabs": [["type": "agent-session", "sessionId": "next", "agent": "wrong"]]
      ]
    }
    await store.switchChat(sessionId: "next")
    await store.resolveBotTabAgent()
    XCTAssertNil(store.followUpAgent)
  }

  func testDisabledChatHostRegainsWritabilityWhenStructuredHistoryReturns() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    let disabled = OrcaRpcError.rpcError(
      code: "runtime_error", message: "structured_agent_session_unsupported",
      refusal: OrcaRefusal(code: "structured_agent_session_unsupported", reason: "hostDisabled"))
    await ws.on("agentSession.history") { _ in throw disabled }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertTrue(store.transcriptOnly)
    XCTAssertEqual(store.readOnlyReason, "History only · Open in Orca to reply")
    XCTAssertFalse(store.allowsChatActions)
    await restoreStructuredHistory(ws)
    try await eventually { !store.transcriptOnly && store.chatReady }
    XCTAssertNil(store.readOnlyReason)
    XCTAssertNil(store.historyProblem)
    XCTAssertTrue(store.allowsChatActions)
    XCTAssertEqual(store.chatItems.map(\.id), ["one"])
    try await eventually { await self.subscribeCount(ws) == 1 }
  }

  func testDisabledHostRefusingItsTranscriptNamesTheHostNotAccess() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    let disabled = OrcaRpcError.rpcError(
      code: "runtime_error", message: "structured_agent_session_unsupported",
      refusal: OrcaRefusal(code: "structured_agent_session_unsupported", reason: "hostDisabled"))
    await ws.on("agentSession.history") { _ in throw disabled }
    await ws.on("agent.read") { _ in throw disabled }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    XCTAssertEqual(store.historyProblem, "Chat isn’t available on this host right now.")
    XCTAssertFalse(store.transcriptOnly)
    XCTAssertFalse(store.chatReady)
  }

  func testPiDialogAnswersReachTheHostAsItExpects() async throws {
    let ws = MockWebSocketTransport()
    for method in ["agentSession.respondToQuestion", "agentSession.respondToApproval"] {
      await ws.on(method) { p in
        [
          "ok": true,
          "value": ["itemId": p?["itemId"] ?? .null, "revision": 1, "resolution": ["state": "resolved"]]
        ]
      }
    }
    let store = try await auditSession(ws)
    defer { store.stop() }
    func prompt(_ id: String, _ body: JSONValue) throws -> OrcaChatItem {
      let item = try XCTUnwrap(OrcaChatItem.parse(["itemId": .string(id), "revision": 1, "body": body]))
      XCTAssertNotEqual(item.annotation, .needsOrca, id)
      store.chatItems = [item]
      store.liveTurn.prompts = [id]
      XCTAssertTrue(store.canAnswer(item), id)
      return item
    }
    let pending: JSONValue = ["state": "pending", "selectedOptionId": .null]
    let input = try prompt(
      "input",
      [
        "kind": "question", "question": "Branch name", "options": [], "freeTextQuestionId": "7",
        "freeTextInput": ["allowEmpty": true, "placeholder": "main"], "resolution": pending
      ])
    await store.answer(input, answers: [.init(questionID: "7", other: "feature/pi dialogs")])
    let select = try prompt(
      "select",
      [
        "kind": "question", "question": "Model\n\nFor the next turn",
        "options": [["id": "option-0", "label": "fast"], ["id": "option-1", "label": "Empty value"]],
        "resolution": pending
      ])
    XCTAssertEqual(select.detail.questions.map(\.id), ["q1"])
    await store.answer(select, answers: [.init(questionID: "q1", optionIDs: ["option-1"])])
    let confirm = try prompt(
      "confirm",
      [
        "kind": "approval", "title": "Deploy?", "detail": "Pushes main",
        "options": [
          ["id": "yes", "label": "Yes", "intent": "allow_once"],
          ["id": "no", "label": "No", "intent": "reject_once"]
        ],
        "resolution": pending
      ])
    let yes = OrcaPromptOption(id: "yes", label: "Yes", intent: "allow_once")
    await store.respondToPrompt(item: confirm, option: yes, isApproval: true)

    let calls = await ws.calls
    let answers = calls.filter { $0.method == "agentSession.respondToQuestion" }.compactMap(\.params)
    XCTAssertEqual(answers.map { $0["itemId"] }, ["input", "select"])
    // Older hosts take a packed answer: the free-text question id, then the percent-encoded text.
    XCTAssertEqual(answers.first?["optionId"], "7:feature%2Fpi%20dialogs")
    XCTAssertEqual(answers.last?["optionId"], "option-1")
    let approvals = calls.filter { $0.method == "agentSession.respondToApproval" }.compactMap(\.params)
    XCTAssertEqual(approvals.map { $0["optionId"] }, ["yes"])
    XCTAssertEqual(ForcasStore.legacyAnswer([.init(questionID: "8", other: "")], grouped: false), "8:")
  }
}

// MARK: - Context usage on a live stream

extension ForcasStoreTests {
  func testContextUsageFollowsTheSubscribedStreamAndItsSuccessor() async throws {
    let ws = MockWebSocketTransport()
    let store = await piStore(ws)
    defer { store.stop() }
    await restoreStructuredHistory(ws)
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    try await eventually { await self.subscribeCount(ws) == 1 }
    let draft = store.activeDraft
    let stream = "agentSession.subscribe"
    let cursor: JSONValue = ["epoch": "e", "sequence": 9]
    func count(_ tokens: Int64, at time: Int64) -> JSONValue {
      [
        "used": [
          "kind": "report", "usedTokens": .int(tokens), "windowTokens": 200_000,
          "percentage": .int(tokens / 2000), "categories": [], "capturedAt": .int(time)
        ]
      ]
    }
    func push(_ usage: JSONValue) -> JSONValue {
      [
        "type": "batch", "sessionId": "sid", "contextUsage": usage,
        "batch": ["cursor": cursor, "items": [], "removedItemIds": [], "submissions": []]
      ]
    }
    let turn: JSONValue = [
      "kind": "turn", "turnId": "1", "state": "running", "contextUsage": count(84000, at: 10)
    ]
    await ws.emit(
      method: stream,
      result: [
        "type": "snapshot", "sessionId": "sid",
        "page": [
          "sessionId": "sid", "epoch": "e", "liveCursor": cursor, "working": true, "items": [],
          "actionablePromptIds": [], "latestTurn": ["itemId": "turn", "observedAt": 1, "turn": turn]
        ]
      ])
    try await eventually { draft.contextUsage?.tokens == 84000 }
    await ws.emit(method: stream, result: push(count(110_000, at: 20)))
    try await eventually { draft.contextUsage?.tokens == 110_000 }

    // Only the host can say whether a push from the last stream still holds.
    await ws.finish(method: stream)
    try await eventually { await self.subscribeCount(ws) == 2 }
    try await eventually { draft.contextUsage?.tokens == 84000 }
    await ws.emit(method: stream, result: push(count(112_000, at: 30)))
    try await eventually { draft.contextUsage?.tokens == 112_000 }
    XCTAssertTrue(store.activeDraft === draft)
  }
}

// MARK: - Naming the Agent of every send

extension ForcasStoreTests {
  private static let switching: JSONValue = [
    "capabilities": [
      "agent-session.switch-provider.v2", "agent-session.staged-target-selection.v1",
      "agent-session.send-selection.v1", "agent-session.structured.registered-agents.v1",
      "agent-session.queued-messages.v2"
    ]
  ]

  /// A Codex chat whose tab still says `test`, so a wrong source for the Agent shows up at once.
  private func codexChat(
    _ ws: MockWebSocketTransport, host: JSONValue, working: Bool = false, status: Bool = true
  ) async throws -> ForcasStore {
    let store = await piStore(ws)
    await ws.on("status.get") { _ in host }
    await ws.on("agentSession.agents") { _ in
      ["agents": [["agent": "codex", "capabilities": ["steering": "inject"]]]]
    }
    await ws.on("agentSession.history") { params in
      [
        "page": [
          "sessionId": params?["sessionId"] ?? "sid", "working": .bool(working), "fence": 3, "items": [],
          "actionablePromptIds": [],
          "latestTurn": ["itemId": "t", "turn": ["turnId": "turn", "userItemId": "u", "state": "running"]]
        ]
      ]
    }
    if status {
      await ws.emit(
        method: "agentSession.subscribeStatus",
        result: [
          "type": "snapshot",
          "sessions": [
            [
              "sessionId": "sid", "workspaceId": "shared", "agent": "codex",
              "status": .string(working ? "working" : "idle"), "updatedAt": 10,
              "stagedTargetSelection": ["agent": "claude", "changedBy": ["at": 1, "via": "composer"]]
            ]
          ]
        ])
      try await eventually { store.sessionStatuses["sid"]?.publishedAgent == "codex" }
    }
    await store.openBotChat(try XCTUnwrap(store.bots.first), selecting: "sid")
    await store.loadFollowUps(for: store.activeDraft)
    return store
  }

  private func sends(_ ws: MockWebSocketTransport) async -> [[String: JSONValue]] {
    await ws.calls.filter { $0.method == "agentSession.send" }.compactMap(\.params)
  }

  func testMessageQueueAndSteerStayWithTheChatsAgentDespiteAnotherStagedPick() async throws {
    for delivery in [OrcaChatDelivery.message, .queue, .steer] {
      let ws = MockWebSocketTransport()
      let store = try await codexChat(ws, host: Self.switching, working: delivery != .message)
      defer { store.stop() }
      let draft = store.activeDraft
      draft.text = "Hi"
      XCTAssertTrue(store.canSubmit(delivery), "\(delivery)")
      await store.submit(draft, delivery: delivery)
      let sent = await sends(ws)
      XCTAssertEqual(sent.count, 1, "\(delivery)")
      var fields = try XCTUnwrap(sent.first)
      XCTAssertEqual(fields["targetSelection"], ["agent": "codex"], "\(delivery)")
      XCTAssertNil(fields["optionsAgent"])
      XCTAssertEqual(fields["delivery"], delivery == .queue ? "queue-if-active" : nil)
      let envelope = fields.removeValue(forKey: "envelope")
      XCTAssertEqual(
        envelope?["payloadFingerprint"]?.stringValue,
        CanonicalFingerprint.payloadFingerprint(
          method: "agentSession.send", sessionId: "sid", fields: fields))
      XCTAssertNotNil(fields["targetSelection"], "The hash has to cover the Agent")
    }
  }

  func testAModelChoiceIsSentWithTheAgentItBelongsTo() async throws {
    let ws = MockWebSocketTransport()
    let store = try await codexChat(ws, host: Self.switching)
    defer { store.stop() }
    let draft = store.activeDraft
    await store.loadModels(for: draft)
    await store.choose(.init(model: "pi", effort: "persistent"), for: draft)
    draft.text = "Hi"
    await store.submit(draft)
    let sent = await sends(ws)
    XCTAssertEqual(sent.first?["selection"], ["model": "pi", "effort": "persistent"])
    XCTAssertEqual(sent.first?["optionsAgent"], "codex")
    XCTAssertEqual(sent.first?["targetSelection"], ["agent": "codex"])
  }

  func testOlderHostsAndChatsWithoutAStatusGetNeitherField() async throws {
    let older: JSONValue = ["capabilities": ["agent-session.send-selection.v1"]]
    for (host, status) in [(older, true), (Self.switching, false)] {
      let ws = MockWebSocketTransport()
      let store = try await codexChat(ws, host: host, status: status)
      defer { store.stop() }
      store.activeDraft.text = "Hi"
      await store.submit(store.activeDraft)
      let sent = await sends(ws)
      XCTAssertEqual(sent.count, 1)
      XCTAssertNil(sent.first?["targetSelection"])
      XCTAssertNil(sent.first?["optionsAgent"])
    }
  }

  func testNothingIsSentWhileTheHostsAbilitiesAreUnknown() async throws {
    let ws = MockWebSocketTransport()
    let store = try await codexChat(ws, host: Self.switching)
    defer { store.stop() }
    // A new connection has not said yet whether it can name an Agent.
    store.connectionID = UUID()
    await ws.on("status.get") { _ in throw OrcaRpcError.timeout }
    store.activeDraft.text = "Keep me"
    await store.submit(store.activeDraft)
    let sent = await sends(ws)
    XCTAssertTrue(sent.isEmpty)
    XCTAssertEqual(store.activeDraft.text, "Keep me")
    XCTAssertNotNil(store.lastErrorMessage)
    XCTAssertFalse(store.isSendingMessage)
  }
}
