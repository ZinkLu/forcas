import XCTest

@testable import OrcaProtocol

final class HostCapabilityTests: XCTestCase {
  func testFeaturesComeFromOneStatus() {
    let host = OrcaHostCapabilities(status: [
      "machineName": "lab-1", "appVersion": "1.9.0",
      "capabilities": ["bots.items.v1", "agent.launch.v2", "files.upload.staged.v1", "unknown.v9"]
    ])
    XCTAssertTrue(host.has(.botItems))
    XCTAssertTrue(host.has(.agentLaunch))
    XCTAssertFalse(host.has(.launchSurface))
    XCTAssertEqual(
      host.missing([.stagedUploads, .createBot, .botItems, .agentHistory]), [.createBot, .agentHistory])
    XCTAssertEqual(host.machineName, "lab-1")
    XCTAssertEqual(host.appVersion, "1.9.0")
  }

  func testAProbeOrAnOldHostHasNoFeatures() {
    let host = OrcaHostCapabilities(status: ["runtimeId": "r", "graphStatus": "ready"])
    XCTAssertEqual(host.missing(OrcaHostCapabilities.Feature.allCases), OrcaHostCapabilities.Feature.allCases)
    XCTAssertEqual(host.chat, OrcaModelCapabilities(status: [:]))
  }

  // MARK: - Waiting and failing

  func testLongWorkMayTakeTenMinutesInBothClients() {
    func wait(_ seconds: TimeInterval) -> TimeInterval {
      OrcaRpcTimeout.clamped(seconds, least: 1, fallback: 15)
    }
    XCTAssertGreaterThanOrEqual(OrcaRpcTimeout.longest, 600)
    XCTAssertEqual(wait(OrcaRpcTimeout.clone), 600)
    XCTAssertEqual(wait(OrcaRpcTimeout.createWorktree), 600)
    XCTAssertEqual(wait(0), 1)
    XCTAssertEqual(wait(100_000), OrcaRpcTimeout.longest)
    XCTAssertEqual(wait(.infinity), 15)
    XCTAssertEqual(wait(.nan), 15)
  }

  func testAHostsOwnWordsAreShownWithoutItsCode() {
    let refused = OrcaRpcError.rpcError(
      code: "runtime_error", message: " fatal: repository not found \n")
    XCTAssertEqual(refused.hostMessage, "fatal: repository not found")
    XCTAssertEqual(refused.code, "runtime_error")
    XCTAssertFalse(refused.leavesOutcomeUnknown, "the host answered")
    XCTAssertNil(OrcaRpcError.rpcError(code: "x", message: "  ").hostMessage)
    XCTAssertNil(OrcaRpcError.timeout.hostMessage)
    XCTAssertNil(
      OrcaRpcError.rpcError(code: "runtime_error", message: "structured_agent_session_unsupported")
        .hostMessage,
      "a code is no sentence")
    XCTAssertEqual(OrcaRpcError.rpcError(code: "x", message: "timeout").hostMessage, "timeout")
  }

  func testARefusalInsideAnAnswerKeepsItsReason() {
    let refused = OrcaRpcError.refused([
      "ok": false, "refusal": ["code": "agent_session_conflict", "message": "Codex is signed out."]
    ])
    XCTAssertEqual(refused.hostMessage, "Codex is signed out.")
    XCTAssertEqual(refused.situation, "agent_session_conflict")
    XCTAssertFalse(refused.leavesOutcomeUnknown)
    for unclear: JSONValue in [["ok": false], ["ok": true, "value": [:]], [:], nil] {
      XCTAssertEqual(OrcaRpcError.refused(unclear), .invalidResponse, "\(unclear)")
    }
  }

  func testTheRuntimeIDTellsARestartedHostApart() {
    XCTAssertEqual(OrcaHostCapabilities(status: ["runtimeId": "a"]).runtimeID, "a")
    XCTAssertNil(OrcaHostCapabilities(status: [:]).runtimeID)
  }

  func testOnlyALostReplyLeavesTheOutcomeOpen() {
    for error in [OrcaRpcError.closed, .timeout, .readFailed(0), .writeFailed(0), .invalidResponse] {
      XCTAssertTrue(error.leavesOutcomeUnknown, "\(error)")
      XCTAssertFalse(error.neverLeft, "\(error)")
    }
    for error in [OrcaRpcError.notSent, .connectFailed(0), .invalidSocketPath, .socketCreationFailed(0)] {
      XCTAssertFalse(error.leavesOutcomeUnknown, "\(error)")
      XCTAssertTrue(error.neverLeft, "\(error)")
    }
    // The host answered. That may have been after it had done the work.
    XCTAssertFalse(OrcaRpcError.rpcError(code: "runtime_error", message: "").neverLeft)
  }
}
