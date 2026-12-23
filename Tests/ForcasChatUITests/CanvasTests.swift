import AppKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import ForcasChatUI

@MainActor
final class CanvasTests: XCTestCase {
  private let path = "/Users/someone/work/Sources/App.swift"

  private func item(_ id: String, _ body: JSONValue, at time: Double = 1000) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse(["itemId": .string(id), "body": body, "sequence": 1, "observedAt": .double(time)]))
  }

  private func message(_ id: String, _ text: String, role: String = "assistant") throws -> OrcaChatItem {
    try item(
      id,
      ["kind": "message", "role": .string(role), "blocks": [["type": "text", "text": .string(text)]]])
  }

  private func approval() throws -> OrcaChatItem {
    try item(
      "ask",
      [
        "kind": "approval", "title": "Run it?", "resolution": ["state": "pending"],
        "options": [
          ["id": "yes", "label": "Allow", "intent": "allow_once"],
          ["id": "no", "label": "Deny", "intent": "reject_once"]
        ]
      ])
  }

  private func source(
    _ items: [OrcaChatItem], working: Bool = false, actionable: Bool = false,
    callbacks: ChatCallbacks = .init(), queue: [OrcaQueueCard] = [], queueActions: QueueActions = .init()
  ) -> CanvasProjection.Source {
    let parts = items.flatMap(\.fragments)
    return .init(
      segments: ActivitySegment.segments(parts, working: working),
      rows: parts.map { ChatRow(item: $0, actionable: actionable) }, turn: .init(working: working),
      heads: [:], queue: .init(queue, transcript: true), queueActions: queueActions, callbacks: callbacks)
  }

  /// A waiting message goes out in one way only: into the turn, or as the next one.
  func testWaitingMailOffersOneWayToSendIt() throws {
    let mail = try AgentFixtures.queued("mail")
    var actions = QueueActions()
    actions.sendable = { _ in true }
    actions.editable = { _ in true }
    actions.removable = { _ in true }
    func labels(working: Bool) -> [String] {
      let projection = CanvasProjection(source([], working: working, queue: [mail], queueActions: actions))
      let buttons = projection.rows.first { $0.fields["queue"] != nil }?.fields["queue"]
      return (buttons?.arrayValue ?? []).compactMap { $0["label"]?.stringValue }
    }
    XCTAssertEqual(labels(working: true), ["Steer", "Edit", "Delete"])
    XCTAssertEqual(labels(working: false), ["Send", "Edit", "Delete"])
    actions.resume = {}
    XCTAssertEqual(labels(working: false), ["Send", "Resume", "Edit", "Delete"])
    actions = QueueActions()
    XCTAssertEqual(labels(working: true), [], "Nothing to do here is no reason to leave for Orca")
  }

  // MARK: - Differences

  /// The page's side of the protocol, as far as the order of the rows goes.
  private func apply(_ ops: [JSONValue], to rows: [JSONValue]) throws -> [JSONValue] {
    var rows = rows
    func place(_ id: String) -> Int? { rows.firstIndex { $0["id"]?.stringValue == id } }
    for op in ops {
      switch op["op"]?.stringValue {
      case "remove":
        let id = try XCTUnwrap(op["id"]?.stringValue)
        let index = try XCTUnwrap(place(id))
        rows.remove(at: index)
      case "prepend":
        let older = try XCTUnwrap(op["rows"]?.arrayValue)
        rows.insert(contentsOf: older, at: 0)
      case "upsert":
        let row = try XCTUnwrap(op["row"])
        let before = try XCTUnwrap(op["after"]?.stringValue)
        let id = try XCTUnwrap(row["id"]?.stringValue)
        if let index = place(id) {
          rows[index] = row
        } else {
          var index = 0
          if !before.isEmpty { index = try XCTUnwrap(place(before)) + 1 }
          rows.insert(row, at: index)
        }
      default: XCTFail("unexpected operation")
      }
    }
    return rows
  }

  func testDifferencesTurnTheOldRowsIntoTheNewOnes() throws {
    var random = SystemRandomNumberGenerator()
    func rows() -> [CanvasRow] {
      let ids = ["a", "b", "c", "d", "e", "f"].shuffled(using: &random)
      let count = Int.random(in: 0...ids.count, using: &random)
      return ids.prefix(count).map { id in
        let text = Bool.random(using: &random) ? "one" : "two"
        return CanvasRow(id, "notice", ["text": .string(text)])
      }
    }
    for _ in 0..<500 {
      let old = rows()
      let new = rows()
      let ops = CanvasDiff.ops(from: old, to: new, older: false, now: 0)
      let result = try apply(ops, to: old.map { $0.json(now: 0) })
      XCTAssertEqual(result, new.map { $0.json(now: 0) })
      XCTAssertTrue(CanvasDiff.ops(from: new, to: new, older: false, now: 0).isEmpty)
    }
  }

  func testAGrowingAnswerSendsOnlyItsNewTextAndCountsLikeJavaScript() {
    let old = CanvasRow("a", "answer", ["markdown": "Hi 👩‍💻", "streaming": true])
    let new = CanvasRow("a", "answer", ["markdown": "Hi 👩‍💻 there", "streaming": true])
    XCTAssertEqual(
      CanvasDiff.ops(from: [old], to: [new], older: false, now: 0),
      [["op": "append", "id": "a", "base": 8, "text": " there"]])
    let done = CanvasRow("a", "answer", ["markdown": "Hi 👩‍💻 there"])
    XCTAssertEqual(
      CanvasDiff.ops(from: [new], to: [done], older: false, now: 0).first?["op"], "upsert")
  }

  // MARK: - What the page may ask for

  func testOnlyKnownAndWellFormedActionsPass() {
    XCTAssertEqual(
      CanvasAction(["action": "decide", "itemId": "a", "optionId": "yes"]),
      .decide(item: "a", option: "yes"))
    XCTAssertNil(CanvasAction(["action": "decide", "itemId": "a"]))
    XCTAssertNil(CanvasAction(["action": "run", "itemId": "a"]))
    XCTAssertNil(CanvasAction("decide"))
    XCTAssertNotNil(CanvasAction(["action": "openLink", "url": "https://example.com/a"]))
    let refused = [
      "file:///etc/passwd", "javascript:alert(1)", "data:text/html,a", "forcas://pair", "https://"
    ]
    for url in refused {
      XCTAssertNil(CanvasAction(["action": "openLink", "url": .string(url)]), url)
    }
    XCTAssertNil(CanvasAction(["action": "openPreview", "file": "../a.html", "title": "A"]))
    XCTAssertEqual(
      CanvasAction(["action": "openDiagram", "text": "graph TD; A-->B"]), .openDiagram("graph TD; A-->B"))
    XCTAssertNil(CanvasAction(["action": "openDiagram"]))
    XCTAssertNil(CanvasAction(["action": "openDiagram", "text": ""]))
    let long = String(repeating: "a", count: 49_153)
    XCTAssertNil(CanvasAction(["action": "openDiagram", "text": .string(long)]))
    let picks: JSONValue = [["picks": [0, 2], "reply": "Own words"]]
    XCTAssertEqual(
      CanvasAction(["action": "answerQuestion", "itemId": "q", "answers": picks]),
      .answerQuestion(item: "q", answers: [.init(picks: [0, 2], reply: "Own words")]))
    let bad: [JSONValue] = [
      [], [["picks": [-1]]], [["picks": [1, 1]]], [["picks": ["0"]]], [["reply": "a"]], "a"
    ]
    for answers in bad {
      XCTAssertNil(CanvasAction(["action": "answerQuestion", "itemId": "q", "answers": answers]))
    }
  }

  // MARK: - Rows

  func testAnAnswerIsSplitAroundItsPagesAndHidesAnUnfinishedOne() {
    let page = "::orca-visual{file=\"plot.html\" title=\"Plot\"}"
    XCTAssertEqual(
      CanvasAnswer.parts("One\n\(page)\nTwo", streaming: false, limit: 8),
      [.words("One"), .visual(file: "plot.html", title: "Plot"), .words("Two")])
    XCTAssertEqual(
      CanvasAnswer.parts("One\n::orca-vis", streaming: true, limit: 8), [.words("One")])
    let code = "```\n\(page)\n```"
    XCTAssertEqual(CanvasAnswer.parts(code, streaming: false, limit: 8), [.words(code)])
  }

  func testPathsAndHostNamesStayOutOfThePage() throws {
    var opened: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.openFile = { opened.append($0) }
    let items = [
      try message("u", "Fix it", role: "user"),
      try item(
        "r",
        ["kind": "tool-call", "name": "Read", "input": ["file_path": .string(path)], "state": "completed"]),
      try item("d", ["kind": "diff", "path": .string(path), "patch": ["head": "@@ -1 +1 @@\n-a\n+b"]]),
      try message("a", "Done.")
    ]
    let projection = CanvasProjection(source(items, callbacks: callbacks))
    XCTAssertEqual(projection.rows.first?.kind, "user")
    XCTAssertTrue(projection.rows.contains { $0.kind == "stack" })
    XCTAssertTrue(projection.rows.contains { $0.kind == "answer" })
    XCTAssertEqual(Set(projection.rows.map(\.id)).count, projection.rows.count)
    let text = try JSONValue.array(projection.rows.map { $0.json(now: 0) }).encodeToString()
      .replacingOccurrences(of: "\\/", with: "/")
    XCTAssertFalse(text.contains("/Users/someone"))
    XCTAssertTrue(projection.files.values.contains(path))
  }

  func testAPromptLocksWhileItsAnswerIsOnItsWayAndCanBeRetried() throws {
    let ask = try approval()
    func row(_ state: CanvasProjection.Attempt.State?, canAnswer: Bool) -> CanvasRow? {
      var callbacks = ChatCallbacks()
      callbacks.canAnswer = { _ in canAnswer }
      var memory = CanvasProjection.Memory()
      if let state { memory.attempts["ask"] = .init(item: ask, state: state) }
      // The row still says that it can be answered.
      return CanvasProjection(source([ask], actionable: true, callbacks: callbacks), memory).rows.first
    }
    XCTAssertEqual(row(nil, canAnswer: true)?.fields["phase"], "open")
    XCTAssertEqual(row(nil, canAnswer: false)?.fields["phase"], "host")
    XCTAssertEqual(row(.sending, canAnswer: true)?.fields["phase"], "submitting")
    XCTAssertEqual(row(.sent, canAnswer: false)?.fields["phase"], "submitting")
    XCTAssertEqual(row(.overdue, canAnswer: false)?.fields["phase"], "host")
    XCTAssertEqual(row(.sent, canAnswer: true)?.kind, "attention")
  }

  // MARK: - The real page

  func testThePageIsBundledAndLoadsNothingFromOutside() throws {
    let page = try XCTUnwrap(CanvasPage.url)
    let folder = page.deletingLastPathComponent()
    for name in ["index.html", "chat.js", "chat.css", "code.js", "Licenses.txt"] {
      let size = try folder.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize
      XCTAssertGreaterThan(size ?? 0, 0, name)
    }
    XCTAssertTrue(try String(contentsOf: page, encoding: .utf8).contains("Content-Security-Policy"))
  }

  func testTheBridgeDrawsRowsInATransparentPageAndTakesClicks() async throws {
    _ = NSApplication.shared
    var decided: [String] = []
    var opened: [PreviewContent] = []
    var menus: [Bool] = []
    var close: (@MainActor () -> Void)?
    var callbacks = ChatCallbacks()
    callbacks.decide = { _, option in decided.append(option.id) }
    callbacks.openContent = { opened.append($0) }
    callbacks.menuChanged = {
      close = $0
      menus.append($0 != nil)
    }
    let screen = CanvasScreen()
    let bridge = CanvasBridge(screen: screen)
    let view = bridge.makeView()
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      bridge.dismantle(view)
      window.close()
    }
    let items = [
      try message("u", "Say hello", role: "user"), try message("a", "Hello **there**"), try approval()
    ]
    func show(dark: Bool, _ items: [OrcaChatItem]) {
      bridge.show(
        .init(
          session: "one", isLoaded: true, source: source(items, actionable: true, callbacks: callbacks),
          look: .init(isDark: dark), visuals: .init(), details: .init()))
    }
    func read(_ script: String) async throws -> String {
      try await view.evaluateJavaScript(script) as? String ?? ""
    }
    show(dark: true, items)
    for _ in 0..<500 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(bridge.isPainted)
    XCTAssertEqual(view.alphaValue, 1)
    let text = try await read("document.body.innerText")
    XCTAssertTrue(text.contains("Hello there"))
    XCTAssertTrue(text.contains("Say hello"))
    let paint = try await read("getComputedStyle(document.body).backgroundColor")
    XCTAssertEqual(paint, "rgba(0, 0, 0, 0)")

    show(dark: true, items + [try message("b", "A second answer")])
    for _ in 0..<200 {
      if try await read("document.body.innerText").contains("A second answer") { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    let next = try await read("document.body.innerText")
    XCTAssertTrue(next.contains("A second answer"))

    bridge.receive(.decide(item: "ask", option: "unknown"))
    bridge.receive(.decide(item: "ask", option: "yes"))
    bridge.receive(.decide(item: "ask", option: "yes"))
    for _ in 0..<100 where decided.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(decided, ["yes"], "the card locks with the first click")

    bridge.receive(.openDiagram("graph TD; A-->B"))
    XCTAssertEqual(opened, [.diagram("graph TD; A-->B")])

    bridge.receive(.latest(true))
    XCTAssertTrue(screen.isAway)
    bridge.receive(.menu(true))
    XCTAssertNotNil(close)
    bridge.receive(.menu(false))
    XCTAssertEqual(menus, [true, false])
  }
}
