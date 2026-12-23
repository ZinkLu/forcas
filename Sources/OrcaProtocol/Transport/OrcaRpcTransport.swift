import Foundation

public enum OrcaRpcError: Error, LocalizedError, Equatable, Sendable {
  case socketCreationFailed(Int32)
  case invalidSocketPath
  case connectFailed(Int32)
  case writeFailed(Int32)
  case readFailed(Int32)
  case closed
  /// The connection was missing or ended before the whole request was out, so the host never ran it.
  case notSent
  case invalidResponse
  case timeout
  /// `refusal` keeps Orca's typed agent-session refusal from the error's `data`.
  case rpcError(code: String, message: String, refusal: OrcaRefusal? = nil)

  public var errorDescription: String? {
    switch self {
    case .socketCreationFailed(let code):
      return "Unix socket creation failed (errno \(code))"
    case .invalidSocketPath:
      return "Unix socket path exceeds sockaddr_un limit"
    case .connectFailed(let code):
      return "Failed to connect to Orca socket (errno \(code))"
    case .writeFailed(let code):
      return "Socket write failed (errno \(code))"
    case .readFailed(let code):
      return "Socket read failed (errno \(code))"
    case .closed:
      return "Orca connection closed"
    case .notSent:
      return "This host isn’t connected"
    case .invalidResponse:
      return "Invalid JSON-RPC response from Orca"
    case .timeout:
      return "Orca RPC request timed out"
    case .rpcError(let code, let message, _):
      return "[\(code)] \(message)"
    }
  }

  /// What the host wrote for people, without its code. Creating something mostly fails with
  /// `runtime_error`, and only this text says why. Some errors carry a bare code here, which says nothing.
  public var hostMessage: String? {
    guard case .rpcError(_, let message, _) = self else { return nil }
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let isCode =
      text.contains("_") && text.unicodeScalars.allSatisfy { "a"..."z" ~= $0 || "0"..."9" ~= $0 || $0 == "_" }
    return text.isEmpty || isCode ? nil : text
  }

  /// The request may have reached the host, and its result never came back. Repeating it could run it twice.
  public var leavesOutcomeUnknown: Bool {
    switch self {
    case .closed, .timeout, .readFailed, .writeFailed, .invalidResponse: true
    case .socketCreationFailed, .invalidSocketPath, .connectFailed, .notSent, .rpcError: false
    }
  }

  /// The request never reached the host, so sending it again can’t run it twice. An answer from the
  /// host is no such proof: it may have failed after the work was done.
  public var neverLeft: Bool {
    switch self {
    case .notSent, .socketCreationFailed, .invalidSocketPath, .connectFailed: true
    case .closed, .timeout, .readFailed, .writeFailed, .invalidResponse, .rpcError: false
    }
  }

  public var code: String? {
    guard case .rpcError(let code, _, _) = self else { return nil }
    return code
  }
}

/// Waiting limits for one request, shared by both clients.
public enum OrcaRpcTimeout {
  /// A clone or a new worktree may keep the host busy for ten minutes. The rest is room for its reply.
  public static let longest: TimeInterval = 900
  public static let clone: TimeInterval = 600
  public static let createWorktree: TimeInterval = 600
  public static let launch: TimeInterval = 90
  public static let addProject: TimeInterval = 15

  static func clamped(_ seconds: TimeInterval, least: TimeInterval, fallback: TimeInterval) -> TimeInterval {
    seconds.isFinite ? min(longest, max(seconds, least)) : fallback
  }
}

public struct OrcaRpcStreamFrame: Equatable, Sendable {
  public let id: String
  public let ok: Bool
  public let result: JSONValue?
  public let errorCode: String?
  public let errorMessage: String?
  public let refusal: OrcaRefusal?
  public let terminal: TerminalFrame?

  public init(
    id: String,
    ok: Bool,
    result: JSONValue? = nil,
    errorCode: String? = nil,
    errorMessage: String? = nil,
    refusal: OrcaRefusal? = nil,
    terminal: TerminalFrame? = nil
  ) {
    self.id = id
    self.ok = ok
    self.result = result
    self.errorCode = errorCode
    self.errorMessage = errorMessage
    self.refusal = refusal
    self.terminal = terminal
  }
}

public enum OrcaRpcTransportState: Equatable, Sendable {
  case disconnected
  case connecting
  case connected
  case failed(String)
}

public protocol OrcaUnaryRpcTransport: Sendable {
  func call(
    method: String,
    params: [String: JSONValue]?,
    timeoutSeconds: TimeInterval
  ) async throws -> JSONValue
}

public extension OrcaUnaryRpcTransport {
  func call(
    method: String,
    params: [String: JSONValue]? = nil,
    timeoutSeconds: TimeInterval = 12
  ) async throws -> JSONValue {
    try await call(method: method, params: params, timeoutSeconds: timeoutSeconds)
  }
}

public protocol OrcaStreamingRpcTransport: OrcaUnaryRpcTransport {
  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) async
  func connect() async throws
  func disconnect(failureReason: String?) async
  @discardableResult
  func subscribe(
    method: String,
    params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) async throws -> String
  func cancelLocalStream(requestId: String) async
}

public extension OrcaStreamingRpcTransport {
  func disconnect() async {
    await disconnect(failureReason: nil)
  }

  @discardableResult
  func subscribe(
    method: String,
    params: [String: JSONValue]? = nil,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) async throws -> String {
    try await subscribe(method: method, params: params, onFrame: onFrame)
  }
}
