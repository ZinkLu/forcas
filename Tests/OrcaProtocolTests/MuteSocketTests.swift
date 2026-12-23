import Foundation
import XCTest
import os

@testable import OrcaProtocol

/// A socket that takes every call and never reports back, not even once it is closed. It keeps the
/// handlers, as a `URLSessionWebSocketTask` does while they wait.
private final class MuteSocket: Sendable {
  private struct State {
    var sends: [@Sendable ((any Error)?) -> Void] = []
    var receives: [@Sendable (Result<WebSocketConnection.Message, any Error>) -> Void] = []
    var pings: [@Sendable ((any Error)?) -> Void] = []
    var closes: [WebSocketConnection.CloseCode] = []

    var calls: Int { sends.count + receives.count + pings.count }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var closes: [WebSocketConnection.CloseCode] { state.withLock { $0.closes } }

  func open() -> WebSocketConnection {
    WebSocketConnection(
      .init(
        send: { [state] _, report in state.withLock { $0.sends.append(report) } },
        receive: { [state] report in state.withLock { $0.receives.append(report) } },
        ping: { [state] report in state.withLock { $0.pings.append(report) } },
        close: { [state] code in state.withLock { $0.closes.append(code) } }))
  }

  func waitForCalls(_ count: Int = 1) async throws {
    let end = ContinuousClock.now + .seconds(3)
    while state.withLock({ $0.calls }) < count {
      guard ContinuousClock.now < end else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  /// Every report after all, too late to count.
  func reportLate() {
    let late = state.withLock { $0 }
    for report in late.sends { report(nil) }
    for report in late.receives { report(.success(.string("late"))) }
    for report in late.pings { report(nil) }
  }
}

/// What a Mac did after it slept through a handshake: the socket was closed and its calls stayed open, so
/// the attempt never returned and nobody asked the paired host again. An attempt must end without it.
final class MuteSocketTests: XCTestCase {
  private let offer = OrcaPairingOffer(
    endpoint: "ws://127.0.0.1:1", deviceToken: "fixture",
    publicKeyB64: NaClSecretBox.generateKeyPair().publicKey.base64EncodedString())

  func testTheDeadlineEndsAnAttemptThatIsNeverReported() async throws {
    let mute = MuteSocket()
    let client = WebSocketRpcClient(
      offer: offer, handshakeTimeout: .milliseconds(100), openSocket: { _ in mute.open() })
    let error = try await failure(of: WatchedAttempt(client))
    XCTAssertEqual(error as? OrcaRpcError, .timeout)
    XCTAssertEqual(mute.closes, [.goingAway])
    guard case .failed = await client.state else {
      return XCTFail("A finished attempt must not report that it is still connecting")
    }
  }

  func testCancellingEndsAnAttemptThatIsNeverReported() async throws {
    let mute = MuteSocket()
    let attempt = WatchedAttempt(WebSocketRpcClient(offer: offer, openSocket: { _ in mute.open() }))
    try await mute.waitForCalls()
    attempt.cancel()
    let error = try await failure(of: attempt)
    XCTAssertTrue(error is CancellationError)
  }

  func testDisconnectingEndsAnAttemptThatIsNeverReported() async throws {
    let mute = MuteSocket()
    let client = WebSocketRpcClient(offer: offer, openSocket: { _ in mute.open() })
    let attempt = WatchedAttempt(client)
    try await mute.waitForCalls()
    await client.disconnect(failureReason: nil)
    let error = try await failure(of: attempt)
    XCTAssertEqual(error as? OrcaRpcError, .closed)
  }

  func testRetiringEndsEveryCallOnceAndLaterCallsAtOnce() async throws {
    let mute = MuteSocket()
    let socket = mute.open()
    let send = WatchedAttempt { try await socket.send(.string("hello")) }
    let receive = WatchedAttempt { _ = try await socket.receive() }
    let pongs = OSAllocatedUnfairLock(initialState: [Bool]())
    socket.ping { failed in pongs.withLock { $0.append(failed) } }
    try await mute.waitForCalls(3)

    socket.retire(OrcaRpcError.timeout)
    socket.retire(OrcaRpcError.closed)
    mute.reportLate()
    let later = WatchedAttempt { try await socket.send(.string("later")) }
    socket.ping { failed in pongs.withLock { $0.append(failed) } }

    for call in [send, receive, later] {
      let error = try await failure(of: call)
      XCTAssertEqual(error as? OrcaRpcError, .timeout, "The first reason counts")
    }
    XCTAssertEqual(pongs.withLock { $0 }, [true, true])
    XCTAssertEqual(mute.closes, [.normalClosure])
  }

  /// A heartbeat refers to its own socket. An unanswered one must not keep a lost socket in memory.
  func testARetiredSocketIsReleasedWhileItsPongIsOutstanding() {
    let mute = MuteSocket()
    weak var released: WebSocketConnection?
    do {
      let socket = mute.open()
      released = socket
      socket.ping { _ in socket.retire(OrcaRpcError.closed) }
      socket.retire(OrcaRpcError.closed)
    }
    withExtendedLifetime(mute) { XCTAssertNil(released) }
  }

  /// The fixture never answers a ping, like a server behind a tunnel that died quietly.
  func testAConnectionWhosePingsGoUnansweredIsGivenUp() async throws {
    let host = try LoopbackHost()
    defer { host.stop() }
    let client = WebSocketRpcClient(
      offer: host.offer, heartbeat: .milliseconds(100), openSocket: { WebSocketConnection(url: $0) })
    try await client.connect()
    let end = ContinuousClock.now + .seconds(3)
    while await client.state == .connected, ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(10))
    }
    let state = await client.state
    XCTAssertEqual(state, .failed("Heartbeat timed out"))
  }

  /// On a slow line the answer to a ping waits behind everything else that the host sends.
  func testAHostThatKeepsSendingOutlivesUnansweredPings() async throws {
    let host = try LoopbackHost()
    defer { host.stop() }
    let client = WebSocketRpcClient(
      offer: host.offer, heartbeat: .milliseconds(200), openSocket: { WebSocketConnection(url: $0) })
    try await client.connect()
    let end = ContinuousClock.now + .milliseconds(1_200)
    while ContinuousClock.now < end {
      _ = try await client.call(method: "status.get")
      try await Task.sleep(for: .milliseconds(50))
    }
    let state = await client.state
    XCTAssertEqual(state, .connected)
    await client.disconnect(failureReason: nil)
  }

  func testOnlyARequestThatWasOnItsWayHasAnUnknownEnd() async throws {
    let host = try LoopbackHost()
    defer { host.stop() }
    let isStuck = OSAllocatedUnfairLock(initialState: false)
    let client = WebSocketRpcClient(offer: host.offer, openSocket: { Self.line(to: $0, isStuck: isStuck) })
    let early = WatchedAttempt { _ = try await client.call(method: "test.early") }
    let unconnected = try await failure(of: early)
    XCTAssertEqual(unconnected as? OrcaRpcError, .notSent)

    try await client.connect()
    isStuck.withLock { $0 = true }
    let first = WatchedAttempt { _ = try await client.call(method: "test.first") }
    try await Task.sleep(for: .milliseconds(100))
    let second = WatchedAttempt { _ = try await client.call(method: "test.second") }
    try await Task.sleep(for: .milliseconds(100))
    await client.disconnect(failureReason: nil)
    let lost = try await failure(of: first)
    let waiting = try await failure(of: second)
    XCTAssertEqual(lost as? OrcaRpcError, .closed)
    XCTAssertEqual(waiting as? OrcaRpcError, .notSent, "It stood behind the first one")
  }

  /// A real socket. Once it is stuck, a frame that goes in is never reported.
  private static func line(to url: URL, isStuck: OSAllocatedUnfairLock<Bool>) -> WebSocketConnection {
    let socket = WebSocketConnection(url: url)
    return WebSocketConnection(
      .init(
        send: { message, report in
          guard case .string(let frame) = message, !isStuck.withLock({ $0 }) else { return }
          Task {
            do {
              try await socket.send(.string(frame))
              report(nil)
            } catch { report(error) }
          }
        },
        receive: { report in
          Task {
            do {
              let message = try await socket.receive()
              report(.success(message))
            } catch { report(.failure(error)) }
          }
        },
        ping: { _ in },
        close: { socket.retire(OrcaRpcError.closed, code: $0) }))
  }

  private func failure(of attempt: WatchedAttempt) async throws -> (any Error)? {
    switch try await attempt.outcome() {
    case .failure(let error): return error
    case .success: XCTFail("A mute socket cannot succeed")
    case nil: XCTFail("The call outlived its socket")
    }
    return nil
  }
}
