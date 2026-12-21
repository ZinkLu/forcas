import Foundation

public enum OrcaRpcError: Error, LocalizedError, Equatable, Sendable {
  case socketCreationFailed(Int32)
  case invalidSocketPath
  case connectFailed(Int32)
  case writeFailed(Int32)
  case readFailed(Int32)
  case closed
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
    case .invalidResponse:
      return "Invalid JSON-RPC response from Orca"
    case .timeout:
      return "Orca RPC request timed out"
    case .rpcError(let code, let message, _):
      return "[\(code)] \(message)"
    }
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
