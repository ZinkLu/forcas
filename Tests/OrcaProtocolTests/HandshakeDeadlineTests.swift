import Foundation
import OrcaProtocol
import XCTest

final class HandshakeDeadlineTests: XCTestCase {
  /// The deadline counts time asleep, so after a sleep it fires before URLSession's own timeout.
  func testTheDeadlineAloneEndsAnAttemptOnASilentHost() async throws {
    for silence in [LoopbackHost.Silence.upgrade, .hello] {
      let host = try LoopbackHost(silentAt: silence)
      defer { host.stop() }
      let client = WebSocketRpcClient(offer: host.offer, handshakeTimeout: .milliseconds(400))
      guard case .failure(let error)? = try await WatchedAttempt(client).outcome() else {
        XCTFail("The attempt outlived its deadline")
        continue
      }
      XCTAssertEqual(error as? OrcaRpcError, .timeout)
      guard case .failed = await client.state else {
        XCTFail("A finished attempt must not report that it is still connecting")
        continue
      }
    }
  }
}
