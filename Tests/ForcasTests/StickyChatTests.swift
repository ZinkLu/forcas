import AppKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

@MainActor
final class StickyChatTests: XCTestCase {
  func testLiveCanvasClearsMultilineComposerQueueAndNewMessagesAfterResize() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.bots)
    let session = ui.store.session
    session.connectionStatus = .liveUnix(runtimeId: "fixture")
    session.activeSessionId = RenderExamples.chat.session
    session.chatReady = true
    session.chatItems = (1...12).map { index in
      OrcaChatItem(
        itemId: "message-\(index)", sequence: index,
        kind: .assistantMessage(text: "Message \(index)\n\nA second paragraph.", isStreaming: false))
    }
    ui.store.didLeaveNotch(inPanel: true)
    let pool = CanvasPagePool()
    let host = NSHostingView(
      rootView: StickyChat(ui: ui, store: ui.store, session: session)
        .environment(\.canvasPagePool, pool)
        .environment(\.allowsRuntimeRequests, false))
    host.sizingOptions = []
    // Keep the real page mounted in an occluded panel. WebKit can suspend its animation clock here.
    let window = IslandPanel(rect: CGRect(origin: .zero, size: DockMetrics.panelSize))
    window.contentView = host
    host.frame = CGRect(origin: .zero, size: DockMetrics.panelSize)
    defer {
      window.contentView = nil
      pool.evictAll()
      window.close()
      ui.store.stop()
    }
    host.layoutSubtreeIfNeeded()
    let view = try XCTUnwrap(pool.stackView.activeWebView as? WKWebView)
    for _ in 0..<200 where view.alphaValue == 0 { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(view.alphaValue, 1)
    func checkTail(_ label: String) async throws {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(650))
      host.layoutSubtreeIfNeeded()
      XCTAssertTrue(pool.stackView.activeWebView === view)
      XCTAssertEqual(view.bounds.width, host.bounds.width - CompanionColumnSizing.rail)
      XCTAssertEqual(view.bounds.height, host.bounds.height)
      let result = try await view.evaluateJavaScript(
        """
        (() => {
          const box = document.querySelector('#scroll');
          const stream = document.querySelector('#stream');
          return [parseFloat(getComputedStyle(stream).getPropertyValue('--canvas-inset-bottom')),
            parseFloat(getComputedStyle(stream).paddingBottom),
            innerHeight - stream.lastElementChild.getBoundingClientRect().bottom,
            box.scrollWidth - box.clientWidth, box.scrollHeight - box.clientHeight - box.scrollTop];
        })()
        """)
      let values = try XCTUnwrap(result as? [Double])
      XCTAssertEqual(values[0], (ui.dock.height + 12).rounded(), accuracy: 1, label)
      XCTAssertEqual(values[1], values[0], accuracy: 1, label)
      XCTAssertEqual(values[2], values[0], accuracy: 1, label)
      XCTAssertEqual(values[3], 0, label)
      XCTAssertEqual(values[4], 0, accuracy: 1, label)
    }

    try await checkTail("Opening")
    let initial = ui.dock.height
    session.activeDraft.text = "one\ntwo\nthree\nfour\nfive"
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    window.setContentSize(DockMetrics.panelMinimum)
    try await checkTail("Growing during resize")
    XCTAssertGreaterThan(ui.dock.height, initial)
    let multiline = ui.dock.height
    let queued = try XCTUnwrap(
      OrcaQueueCard([
        "messageId": "queue", "position": 1, "state": "waiting",
        "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Queued"]]]
      ]))
    session.activeDraft.queue.acknowledge(queued, versionAtSend: session.activeDraft.queue.version)
    try await checkTail("Queue")
    XCTAssertGreaterThan(ui.dock.height, multiline)
    // Observe the batches that actually reach WebKit, including any extra inset-only flushes.
    _ = try await view.evaluateJavaScript(
      """
      window.batches = [];
      const apply = window.forcas.apply;
      window.forcas.apply = batch => {
        window.batches.push(batch.ops.map(op => op.op === "upsert" ? op.row.id : op.op));
        apply(batch);
      };
      document.querySelector("#scroll").scrollTop = 0;
      document.querySelector("#scroll").dispatchEvent(new Event("scroll"));
      """)
    session.chatItems.append(.init(itemId: "new", sequence: 13, kind: .userMessage(text: "New message")))
    session.activeDraft.localSendID = UUID()
    try await checkTail("New message")
    let last = try await view.evaluateJavaScript(
      "document.querySelector('#stream').lastElementChild.innerText")
    XCTAssertTrue(try XCTUnwrap(last as? String).contains("New message"))
    session.chatItems.append(
      .init(itemId: "reply", sequence: 14, kind: .assistantMessage(text: "Streaming", isStreaming: true)))
    try await checkTail("Streaming reply")
    let batches = try await view.evaluateJavaScript("window.batches")
    let operations = try XCTUnwrap(batches as? [[String]])
    XCTAssertEqual(operations.filter { $0.contains("latest") }.count, 1)
    XCTAssertTrue(operations.contains { $0.contains("new") && $0.contains("latest") })
    XCTAssertTrue(operations.contains { $0.contains("reply") && !$0.contains("latest") })
  }
}
