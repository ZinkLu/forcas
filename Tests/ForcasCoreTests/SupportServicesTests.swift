import ForcasCore
import Foundation
import XCTest

final class SupportServicesTests: XCTestCase {
  func testReconnectBackoffProgressionCapResetAndJitterBounds() {
    var backoff = ReconnectBackoff(
      baseDelaySeconds: 1.0,
      maxDelaySeconds: 15.0,
      multiplier: 2.0,
      jitterFraction: 0.2
    )

    // With midpoint randomUnit=0.5, jitter scale is 1.0 -> exact exponential progression.
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 1.0, accuracy: 0.001)
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 2.0, accuracy: 0.001)
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 4.0, accuracy: 0.001)
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 8.0, accuracy: 0.001)
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 15.0, accuracy: 0.001)
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 15.0, accuracy: 0.001)
    XCTAssertEqual(backoff.attempt, 6)

    // Symmetric jitter bounds at cap (15s +/- 20%).
    XCTAssertEqual(backoff.nextDelaySeconds { 0.0 }, 12.0, accuracy: 0.001)
    XCTAssertEqual(backoff.nextDelaySeconds { 1.0 }, 18.0, accuracy: 0.001)

    backoff.reset()
    XCTAssertEqual(backoff.attempt, 0)
    XCTAssertEqual(backoff.nextDelaySeconds { 0.5 }, 1.0, accuracy: 0.001)
  }

  func testDiagnosticLogBufferEvictsOldestBeyondCapacityAndExportsReport() {
    let buffer = DiagnosticLogBuffer(capacity: 3)
    for idx in 1...5 {
      buffer.append(DiagnosticLogEntry(level: .info, category: "test", message: "msg-\(idx)"))
    }

    let entries = buffer.snapshot()
    XCTAssertEqual(entries.map(\.message), ["msg-3", "msg-4", "msg-5"])

    let report = buffer.exportReport(connectionSummary: "Local Orca")
    XCTAssertTrue(report.contains("Forcas Diagnostics Report"))
    XCTAssertTrue(report.contains("Connection: Local Orca"))
    XCTAssertTrue(report.contains("msg-5"))
    XCTAssertFalse(report.contains("msg-1"))
  }
}
