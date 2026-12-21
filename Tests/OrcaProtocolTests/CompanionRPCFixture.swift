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
  init(_ answers: [String: [JSONValue]]) { self.answers = answers }
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    calls.append(.init(method: method, params: params ?? [:], timeout: timeoutSeconds))
    guard answers[method]?.isEmpty == false, let next = answers[method]?.removeFirst() else {
      throw OrcaRpcError.invalidResponse
    }
    return next
  }
}
