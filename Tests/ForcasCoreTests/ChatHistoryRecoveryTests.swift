import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class ChatHistoryRecoveryTests: XCTestCase {
  private func refused(_ code: String, reason: String? = nil) -> OrcaRpcError {
    .rpcError(code: "runtime_error", message: code, refusal: OrcaRefusal(code: code, reason: reason))
  }

  func testOnlyHostsWithoutStructuredHistoryReadTheTranscript() {
    let legacy: [any Error] = [
      OrcaRpcError.rpcError(code: "method_not_found", message: "Unknown method"),
      refused("structured_agent_session_unsupported", reason: "hostDisabled"),
      refused("structured_agent_session_unsupported", reason: "hostUnsupported"),
      // Hosts that predate typed refusals name the refusal code in the message.
      OrcaRpcError.rpcError(code: "runtime_error", message: "structured_agent_session_unsupported")
    ]
    for error in legacy {
      XCTAssertTrue(ChatHistoryFailure(error).readsTranscript, "\(error)")
    }
    let structured: [any Error] = [
      refused("structured_agent_session_unsupported", reason: "clientCapabilityMissing"),
      refused("structured_agent_session_unsupported", reason: "futureRefusal"),
      refused("agent_session_journal_unreadable", reason: "journalUnavailable"),
      OrcaRpcError.rpcError(code: "runtime_error", message: "Error: database is locked"),
      OrcaRpcError.rpcError(code: "permission_denied", message: "private"),
      OrcaRpcError.timeout, OrcaRpcError.closed, CancellationError()
    ]
    for error in structured {
      XCTAssertFalse(ChatHistoryFailure(error).readsTranscript, "\(error)")
    }
  }

  func testFailuresKeepTheirTypedReasonAndRetryOnlyWhenTheyCanClear() {
    let capability = ChatHistoryFailure(
      refused("structured_agent_session_unsupported", reason: "clientCapabilityMissing"))
    XCTAssertEqual(capability, .unsupportedClient)
    XCTAssertFalse(capability.retries)
    XCTAssertEqual(capability.problem, "This chat needs a newer Forcas.")

    let corrupt = ChatHistoryFailure(refused("agent_session_journal_unreadable", reason: "journalCorrupt"))
    XCTAssertEqual(corrupt, .journal(reason: "journalCorrupt"))
    XCTAssertFalse(corrupt.retries)
    XCTAssertEqual(corrupt.problem, "This chat’s history is damaged.")

    let full = ChatHistoryFailure(refused("agent_session_journal_unreadable", reason: "journalStorageFull"))
    XCTAssertTrue(full.retries)
    XCTAssertEqual(full.problem, "The host’s disk is full. Free space, then retry.")

    let unreadable = ChatHistoryFailure(refused("agent_session_journal_unreadable"))
    XCTAssertEqual(unreadable, .journal(reason: "journalUnavailable"))
    XCTAssertTrue(unreadable.retries)

    let denied = ChatHistoryFailure(OrcaRpcError.rpcError(code: "forbidden", message: "no"))
    XCTAssertEqual(denied, .denied)
    XCTAssertFalse(denied.retries)
    XCTAssertEqual(denied.problem, "Couldn’t load this chat. Check access in Orca.")

    let transient = ChatHistoryFailure(OrcaRpcError.rpcError(code: "runtime_error", message: "boom"))
    XCTAssertEqual(transient, .transient)
    XCTAssertTrue(transient.retries)
    XCTAssertEqual(transient.problem, "Couldn’t load this chat.")

    XCTAssertEqual(
      ChatHistoryFailure(refused("structured_agent_session_unsupported", reason: "hostUnsupported")).problem,
      "This chat can’t run on its host.")
    XCTAssertEqual(
      ChatHistoryFailure(refused("structured_agent_session_unsupported", reason: "hostDisabled")).problem,
      "Chat isn’t available on this host right now.")
  }

  func testLiveRetryBacksOffAndResetsAfterAHealthyStream() {
    let start = ContinuousClock.now
    var retry = ChatLiveRetry()
    XCTAssertTrue(retry.due(at: start))
    retry.failed(at: start)
    XCTAssertFalse(retry.due(at: start + .seconds(2)))
    XCTAssertTrue(retry.due(at: start + .seconds(3)))
    retry.failed(at: start)
    XCTAssertFalse(retry.due(at: start + .seconds(5)))
    XCTAssertTrue(retry.due(at: start + .seconds(6)))
    for _ in 0..<10 { retry.failed(at: start) }
    XCTAssertEqual(retry.failures, 12)
    XCTAssertFalse(retry.due(at: start + .seconds(59)))
    XCTAssertTrue(retry.due(at: start + .seconds(60)))
    retry.succeeded()
    XCTAssertEqual(retry.failures, 0)
    XCTAssertTrue(retry.due(at: start))
    var immediate = ChatLiveRetry(base: .zero)
    immediate.failed(at: start)
    XCTAssertTrue(immediate.due(at: start))
  }
}
