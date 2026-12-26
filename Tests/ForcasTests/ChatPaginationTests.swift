import AppKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

@MainActor
final class ChatPaginationTests: XCTestCase {
  private struct Host: OrcaUnaryRpcTransport {
    func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
      -> JSONValue
    {
      if method == "orchestration.partyLocation" {
        let id: JSONValue = params?["address"] == "dispatch:one" ? "one" : "two"
        return ["location": ["kind": "chat", "sessionId": id, "worktreeId": "w"]]
      }
      guard method == "agentSession.history", let id = params?["sessionId"]?.stringValue else {
        throw OrcaRpcError.invalidResponse
      }
      let range: ClosedRange<Int>
      if params?["direction"] == "before" {
        guard params?["cursor"]?["epoch"] == .string(id),
          let end = params?["cursor"]?["sequence"]?.intValue, end > 1
        else { throw OrcaRpcError.invalidResponse }
        range = (end - 1)...(end - 1)
      } else {
        range = 3...11
      }
      let items = range.map { index -> JSONValue in
        let name = JSONValue.string("\(id)-\(index)")
        if id == "parent-chat", index == 4 {
          return [
            "itemId": name, "sequence": 4,
            "body": [
              "kind": "agent-start", "dispatchId": "one", "task": "Review",
              "worker": ["name": "One", "relation": "worker", "party": ["address": "dispatch:one"]]
            ]
          ]
        }
        return [
          "itemId": name, "sequence": .int(Int64(index)),
          "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": name]]]
        ]
      }
      return [
        "page": [
          "sessionId": .string(id), "epoch": .string(id), "items": .array(items),
          "window": ["oldest": ["epoch": .string(id), "sequence": .int(Int64(range.lowerBound))]],
          "hasOlder": .bool(range.lowerBound > 1)
        ]
      ]
    }
  }

  func testOpenWorkerButtonLoadsEarlierRowsOnUpwardScrollAndRestoresThemOnReturn() async throws {
    _ = NSApplication.shared
    let store = CompanionStore(
      preferences: WindowPreferences(), preview: .init(), mode: .projects,
      selected: .worktree(
        source: "primary", key: .init(host: "local", worktree: "w"), tab: .chat("parent-chat")))
    let ui = CompanionUI(store: store)
    let session = store.primary
    session.connection.unixClient = Host()
    session.connectionStatus = .liveUnix(runtimeId: "fixture")
    session.activeSessionId = "parent-chat"
    await session.reloadActiveChatHistory(sessionId: "parent-chat")
    session.beginWorkerObservation(visit: UUID(), for: session.activeDraft)
    let pool = CanvasPagePool()
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 360)
    let host = NSHostingView(
      rootView: SessionSurface(ui: ui, store: store, session: session)
        .frame(width: bounds.width, height: bounds.height)
        .environment(\.canvasPagePool, pool)
        .environment(\.allowsRuntimeRequests, false))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = bounds
    defer {
      window.contentView = nil
      pool.evictAll()
      window.close()
      store.stop()
    }
    func showing(_ id: String) async throws -> WKWebView {
      for _ in 0..<250 {
        host.layoutSubtreeIfNeeded()
        if session.chatReady, session.activeSessionId == store.shownSession,
          let view = pool.stackView.activeWebView as? WKWebView, view.alphaValue == 1,
          try await view.evaluateJavaScript("!!document.querySelector('[data-id=\"\(id)\"]')") as? Bool
            == true
        {
          return view
        }
        try await Task.sleep(for: .milliseconds(20))
      }
      throw OrcaRpcError.timeout
    }
    func scrollUp(_ view: WKWebView) async throws {
      let distance =
        try await view.evaluateJavaScript(
          """
          (() => {
            const box = document.querySelector('#scroll');
            const before = box.scrollTop;
            box.scrollTop = 0;
            box.dispatchEvent(new Event('scroll'));
            return before;
          })()
          """) as? Double
      XCTAssertGreaterThan(try XCTUnwrap(distance), 0)
    }
    let parent = try await showing("parent-chat-3")
    try await scrollUp(parent)
    _ = try await showing("parent-chat-2")
    _ = try await parent.evaluateJavaScript(
      #"document.querySelector('button[aria-label="Open Worker"]').click()"#)
    let worker = try await showing("one-3")
    XCTAssertFalse(worker === parent)
    XCTAssertEqual(store.selection?.session, "parent-chat")
    try await scrollUp(worker)
    _ = try await showing("one-2")
    XCTAssertNotNil(session.activeDraft.readingOffset)
    ui.openWorker(try XCTUnwrap(WorkerLink(dispatch: "two")), source: "primary")
    _ = try await showing("two-3")
    ui.openWorker(try XCTUnwrap(WorkerLink(dispatch: "one")), source: "primary")
    let returned = try await showing("one-2")
    XCTAssertTrue(returned === worker)
    XCTAssertEqual(session.chatItems.first?.id, "one-2")
    try await scrollUp(returned)
    _ = try await showing("one-1")
    XCTAssertEqual(session.chatItems.map(\.id), (1...11).map { "one-\($0)" })
    XCTAssertFalse(session.canLoadEarlier)
  }
}
