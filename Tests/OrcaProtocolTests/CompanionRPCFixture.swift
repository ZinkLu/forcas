import Foundation
import OrcaProtocol

actor CompanionRPCFixture: OrcaUnaryRpcTransport {
  struct Call: Sendable {
    let method: String
    let params: [String: JSONValue]
    let timeout: TimeInterval
  }
  private(set) var calls: [Call] = []
  private var answers: [String: [JSONValue]]
  private var refusals: [String: String] = [:]
  init(_ answers: [String: [JSONValue]]) { self.answers = answers }
  /// Every call of `method` fails with this code, as a host answers one it does not know.
  func refuse(_ method: String, code: String) { refusals[method] = code }
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    calls.append(.init(method: method, params: params ?? [:], timeout: timeoutSeconds))
    if let code = refusals[method] { throw OrcaRpcError.rpcError(code: code, message: code) }
    guard answers[method]?.isEmpty == false, let next = answers[method]?.removeFirst() else {
      throw OrcaRpcError.invalidResponse
    }
    return next
  }
}
