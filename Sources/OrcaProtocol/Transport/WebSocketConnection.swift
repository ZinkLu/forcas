import Foundation
import OSLog

/// One WebSocket whose pending calls always finish.
///
/// `URLSession` can finish a cancelled task without resuming the call that waits on it. A Mac that slept
/// through two handshakes lost both of its paired hosts that way: `connect()` never returned, so nobody
/// arranged the next attempt. `retire` therefore ends every waiting call itself.
final class WebSocketConnection: Sendable {
  typealias Message = URLSessionWebSocketTask.Message
  typealias CloseCode = URLSessionWebSocketTask.CloseCode

  /// The socket underneath. None of these handlers is trusted to be called.
  struct Wire: Sendable {
    let send: @Sendable (Message, @escaping @Sendable ((any Error)?) -> Void) -> Void
    let receive: @Sendable (@escaping @Sendable (Result<Message, any Error>) -> Void) -> Void
    let ping: @Sendable (@escaping @Sendable ((any Error)?) -> Void) -> Void
    let close: @Sendable (CloseCode) -> Void
  }

  private enum Waiter {
    case send(CheckedContinuation<Void, any Error>)
    case receive(CheckedContinuation<Message, any Error>)
    case pong(@Sendable (_ failed: Bool) -> Void)

    func fail(_ error: any Error) {
      switch self {
      case .send(let continuation): continuation.resume(throwing: error)
      case .receive(let continuation): continuation.resume(throwing: error)
      case .pong(let handler): handler(true)
      }
    }
  }

  private struct State {
    var failure: (any Error)?
    var serial: UInt64 = 0
    var waiting: [UInt64: Waiter] = [:]
  }

  private let wire: Wire
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(_ wire: Wire) { self.wire = wire }

  convenience init(url: URL) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.waitsForConnectivity = false
    let session = URLSession(configuration: configuration)
    let task = session.webSocketTask(with: url)
    task.maximumMessageSize = 16 * 1024 * 1024
    task.resume()
    self.init(
      Wire(
        send: { task.send($0, completionHandler: $1) },
        receive: { task.receive(completionHandler: $0) },
        ping: { task.sendPing(pongReceiveHandler: $0) },
        close: { code in
          task.cancel(with: code, reason: nil)
          session.invalidateAndCancel()
        }))
  }

  deinit { retire(OrcaRpcError.closed) }

  func send(_ message: Message) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      guard let ticket = park(.send(continuation)) else { return }
      wire.send(message) { [weak self] error in
        guard case .send(let continuation)? = self?.claim(ticket) else { return }
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  func receive() async throws -> Message {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Message, any Error>) in
      guard let ticket = park(.receive(continuation)) else { return }
      wire.receive { [weak self] result in
        guard case .receive(let continuation)? = self?.claim(ticket) else { return }
        continuation.resume(with: result)
      }
    }
  }

  func ping(_ handler: @escaping @Sendable (_ failed: Bool) -> Void) {
    guard let ticket = park(.pong(handler)) else { return }
    wire.ping { [weak self] error in
      guard case .pong(let handler)? = self?.claim(ticket) else { return }
      handler(error != nil)
    }
  }

  /// Close the socket and end every call on it, including calls made later. Only the first reason counts.
  func retire(_ error: any Error, code: CloseCode = .normalClosure) {
    let pending = state.withLock { state -> [Waiter]? in
      guard state.failure == nil else { return nil }
      state.failure = error
      defer { state.waiting = [:] }
      return Array(state.waiting.values)
    }
    guard let pending else { return }
    wire.close(code)
    for waiter in pending { waiter.fail(error) }
  }

  /// A retired socket has no completion left to wait for, so its callers fail at once.
  private func park(_ waiter: Waiter) -> UInt64? {
    let entry = state.withLock { state -> Result<UInt64, any Error> in
      if let failure = state.failure { return .failure(failure) }
      state.serial += 1
      state.waiting[state.serial] = waiter
      return .success(state.serial)
    }
    switch entry {
    case .success(let ticket): return ticket
    case .failure(let error):
      waiter.fail(error)
      return nil
    }
  }

  /// A report and `retire` can race. Whoever removes the waiter ends its call. The socket keeps only the
  /// ticket, so a report that never comes keeps nothing alive.
  private func claim(_ ticket: UInt64) -> Waiter? {
    state.withLock { $0.waiting.removeValue(forKey: ticket) }
  }
}
