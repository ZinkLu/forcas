import Foundation

/// A typed agent-session refusal from Orca. RPC errors carry it as `error.data.refusal`, and
/// turn outcomes carry it as `refusal` beside `ok: false`. The top-level RPC code is usually the
/// generic `runtime_error`, so the exact situation and its listed reason are kept here.
/// Clients must never infer them from prose.
public struct OrcaRefusal: Equatable, Sendable {
  public let code: String
  public let reason: String?

  public init(code: String, reason: String? = nil) {
    self.code = code
    self.reason = reason
  }

  /// Reads a refusal object: `{ code, details: { reason } }`.
  public init?(_ refusal: JSONValue?) {
    guard let code = refusal?["code"]?.stringValue, !code.isEmpty else { return nil }
    self.code = code
    reason = refusal?["details"]?["reason"]?.stringValue?.nonEmpty
  }

  /// Reads an RPC `error` object. Hosts that predate typed refusals return nil.
  public init?(error: JSONValue?) {
    self.init(error?["data"]?["refusal"])
  }
}

extension OrcaRpcError {
  /// Reads an answer that carries `ok: false` and the refusal inside. Without a reason, nobody knows what
  /// the host did.
  public static func refused(_ reply: JSONValue) -> OrcaRpcError {
    guard reply["ok"]?.boolValue == false, let refusal = reply["refusal"] ?? reply["error"],
      let message = refusal.nonemptyString("message")
    else { return .invalidResponse }
    return .rpcError(
      code: refusal["code"]?.stringValue ?? "refused", message: message, refusal: OrcaRefusal(refusal))
  }

  /// The situation behind a failed call: the typed refusal code when present, otherwise the
  /// RPC code. A `runtime_error` from older hosts names its refusal code in the message.
  public var situation: String? {
    guard case .rpcError(let code, let message, let refusal) = self else { return nil }
    if let refusal { return refusal.code }
    return code == "runtime_error" && !message.isEmpty ? message : code
  }

  public var refusal: OrcaRefusal? {
    guard case .rpcError(_, _, let refusal) = self else { return nil }
    return refusal
  }
}
