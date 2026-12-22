import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

final class ContextRingTests: XCTestCase {
  /// A live push changes no message, so nothing but the reading itself can redraw the composer.
  @MainActor
  func testAMountedChatRedrawsItsRingOnALivePush() async throws {
    _ = NSApplication.shared
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init())
    let ui = CompanionUI(store: store)
    let session = store.primary
    session.activeSessionId = "s-context"
    let cursor: JSONValue = ["epoch": "e", "sequence": 2]
    func count(_ percent: Int64, at time: Int64) -> JSONValue {
      ["used": ["kind": "percentage", "percentage": .int(percent), "capturedAt": .int(time)]]
    }
    func push(_ usage: JSONValue) {
      session.handleChatStreamFrame(
        [
          "type": "batch", "contextUsage": usage,
          "batch": ["cursor": cursor, "items": [], "removedItemIds": [], "submissions": []]
        ], expectedSessionId: "s-context")
    }
    let turn: JSONValue = [
      "kind": "turn", "turnId": "1", "state": "completed", "contextUsage": count(42, at: 1)
    ]
    session.installChatPage(
      [
        "sessionId": "s-context", "epoch": "e", "working": false, "actionablePromptIds": [],
        "liveCursor": cursor, "latestTurn": ["itemId": "turn", "turn": turn]
      ],
      items: [
        OrcaChatItem(itemId: "m", sequence: 2, kind: .assistantMessage(text: "Done.", isStreaming: false))
      ], polling: false)

    let bounds = CGRect(x: 0, y: 0, width: 640, height: 320)
    let host = NSHostingView(
      rootView: SessionChat(ui: ui, session: session, draft: session.activeDraft)
        .frame(width: bounds.width, height: bounds.height)
        .environment(\.allowsRuntimeRequests, false)
        .environment(\.colorScheme, .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds

    // In the composer's toolbar, only a ring at 90 percent or more is red.
    func red() throws -> Int {
      host.layoutSubtreeIfNeeded()
      let area = CGRect(x: 0, y: host.isFlipped ? bounds.height - 60 : 0, width: bounds.width, height: 60)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
      host.cacheDisplay(in: area, to: bitmap)
      var pixels = 0
      for x in 0..<bitmap.pixelsWide {
        for y in 0..<bitmap.pixelsHigh {
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
          if color.redComponent > 0.7, max(color.greenComponent, color.blueComponent) < 0.45 { pixels += 1 }
        }
      }
      return pixels
    }
    func turnsRed(_ expected: Bool) async throws -> Bool {
      for _ in 0..<30 {
        if (try red() > 20) == expected { return true }
        try await Task.sleep(for: .milliseconds(50))
      }
      return false
    }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(try red(), 0)
    push(count(96, at: 2))
    let full = try await turnsRed(true)
    XCTAssertTrue(full, "A live push must reach the ring")
    push(nil)
    let retracted = try await turnsRed(false)
    XCTAssertTrue(retracted, "A push the host takes back must leave the ring")
  }
}
