import Foundation
import OSLog

/// One `URLSession` socket whose pending calls always finish.
///
/// Cancelling a `URLSessionWebSocketTask` does not promise that a `send` or `receive` already waiting on
/// it completes. A loopback listener whose SSH tunnel died during sleep still accepts the connection and
/// never answers the upgrade, so an attempt caught there could wait forever. `retire` resumes every
/// waiter itself, and no caller outlives its socket.
final class WebSocketConnection: Sendable {
  typealias Message = URLSessionWebSocketTask.Message

  private enum Waiter {
    case send(CheckedContinuation<Void, any Error>)
    case receive(CheckedContinuation<Message, any Error>)

    func fail(_ error: any Error) {
      switch self {
      case .send(let continuation): continuation.resume(throwing: error)
      case .receive(let continuation): continuation.resume(throwing: error)
      }
    }
  }

  private struct State {
    var failure: (any Error)?
    var serial: UInt64 = 0
    var waiting: [UInt64: Waiter] = [:]
  }

  private let session: URLSession
  private let task: URLSessionWebSocketTask
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(url: URL) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.waitsForConnectivity = false
    session = URLSession(configuration: configuration)
    task = session.webSocketTask(with: url)
    task.maximumMessageSize = 16 * 1024 * 1024
    task.resume()
  }

  deinit { session.invalidateAndCancel() }

  func send(_ message: Message) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      guard let ticket = park(.send(continuation)) else { return }
      task.send(message) { [weak self] error in
        guard let self, claim(ticket) else { return }
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  func receive() async throws -> Message {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Message, any Error>) in
      guard let ticket = park(.receive(continuation)) else { return }
      task.receive { [weak self] result in
        guard let self, claim(ticket) else { return }
        continuation.resume(with: result)
      }
    }
  }

  func ping(_ handler: @escaping @Sendable (_ failed: Bool) -> Void) {
    task.sendPing { handler($0 != nil) }
  }

  /// Close the socket and end every call on it, including calls made later. Only the first reason counts.
  func retire(_ error: any Error, code: URLSessionWebSocketTask.CloseCode = .normalClosure) {
    let pending = state.withLock { state -> [Waiter]? in
      guard state.failure == nil else { return nil }
      state.failure = error
      defer { state.waiting = [:] }
      return Array(state.waiting.values)
    }
    guard let pending else { return }
    task.cancel(with: code, reason: nil)
    session.invalidateAndCancel()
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

  /// Completion and `retire` can race. Whoever removes the ticket resumes the caller.
  private func claim(_ ticket: UInt64) -> Bool {
    state.withLock { $0.waiting.removeValue(forKey: ticket) != nil }
  }
}
