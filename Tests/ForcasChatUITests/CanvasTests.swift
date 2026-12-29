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

  func testQuestionBridgeAccepts64AnswersWithoutChangingItemLimit() throws {
    for count in [4, 5, 8, 9, 64, 65] {
      let picks = JSONValue.array(Array(repeating: ["picks": [0]], count: count))
      let action = CanvasAction(["action": "answerQuestion", "itemId": "q", "answers": picks])
      XCTAssertEqual(action != nil, count <= 64)
      let item = CanvasAction(["action": "answerItem", "uid": "u", "questionId": "q", "answers": picks])
      XCTAssertEqual(item != nil, count <= 8)
    }
    XCTAssertEqual(BotItemQuestion.mostDecisions, 5)
    let asks: [JSONValue] = (0..<65).map { i in
      ["id": .string("q" + String(i)), "question": "Pick", "options": [["id": "a", "label": "A"]]]
    }
    let group = try item("group", ["kind": "question", "questions": .array(asks)])
    let row = try XCTUnwrap(CanvasProjection(source([group])).rows.first)
    XCTAssertEqual(row.fields["phase"], "host")
    XCTAssertEqual(row.fields["note"], "Answer in Orca.")
  }

  func testWorkflowLimitReplacesDoneOnlyOnWorkflowCards() throws {
    func card(_ kind: String, count: Int64?) throws -> CanvasRow {
      let task: JSONValue = [
        "type": "background-task", "kind": .string(kind), "state": "done", "taskId": "w", "label": "Review",
        "usageLimitedAgents": count.map(JSONValue.int) ?? .null, "usageLimitTurnItemId": "turn"
      ]
      let row = try item("task", ["kind": "message", "role": "assistant", "blocks": [task]])
      return try XCTUnwrap(CanvasProjection(source([row])).rows.first)
    }
    let shown = try card("workflow", count: 1)
    XCTAssertEqual(shown.fields["state"]?["label"], "Usage Limit")
    XCTAssertEqual(shown.fields["state"]?["mark"], "failed")
    XCTAssertEqual(shown.fields["lines"], ["1 agent stopped at the usage limit."])
    XCTAssertEqual(try card("command", count: 2).fields["state"]?["label"], "Done")
    XCTAssertEqual(try card("workflow", count: nil).fields["state"]?["label"], "Done")
    XCTAssertEqual(try card("workflow", count: 0).fields["state"]?["label"], "Done")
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
      "javascript:alert(1)", "data:text/html,a", "forcas://pair", "https://", "#part", "file://", "a:b",
      "a\nb"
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
    XCTAssertEqual(
      CanvasAction(["action": "asset", "key": "long", "kind": "mermaid", "text": .string(long)]),
      .asset(key: "long", kind: .mermaid, text: nil, width: 640))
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

  /// Agents link files in many ways. The store decides later which of them may be shown.
  func testALinkToAFileIsAPathAndNeverAnAddress() {
    let paths = [
      "Sources/A.swift": "Sources/A.swift", "Sources/A.swift:12": "Sources/A.swift:12",
      "A.swift:12:3": "A.swift:12:3", "./docs/a%20b.md": "./docs/a b.md", "docs/a.md#part": "docs/a.md",
      "/srv/a.md": "/srv/a.md", "file:///srv/a.md": "/srv/a.md", "file://localhost/srv/a.md": "/srv/a.md",
      "C:/work/a.md": "C:/work/a.md", "C:\\work\\a.md": "C:\\work\\a.md"
    ]
    for (link, path) in paths {
      XCTAssertEqual(CanvasAction(["action": "openLink", "url": .string(link)]), .openPath(path), link)
    }
  }

  // MARK: - Rows

  func testWritingBecomesAFullTextStepWithoutADisclosureOrDuplicateAnswer() throws {
    let start = try [message("thought", "Checking", role: "reasoning"), message("one", "First")]
    let words = "Second\n\n**More**"
    let live = OrcaChatItem(
      itemId: "two", sequence: 2, kind: .assistantMessage(text: words, isStreaming: true))
    let writing = CanvasProjection(source(start + [live], working: true)).rows
    XCTAssertEqual(writing.map(\.id), ["stack:thought", "one", "two"])
    let marker = try XCTUnwrap(writing.first?.fields["steps"]?.arrayValue?.last)
    XCTAssertEqual(marker["id"], "two")
    XCTAssertEqual(marker["state"], "running")
    XCTAssertNil(marker["body"])
    XCTAssertEqual(writing.last?.fields["markdown"], .string(words))

    let read = try item("read", ["kind": "tool-call", "name": "Read", "state": "completed"])
    let settled = CanvasProjection(source(start + [try message("two", words), read])).rows
    XCTAssertEqual(settled.map(\.id), ["stack:thought"])
    let steps = try XCTUnwrap(settled.first?.fields["steps"]?.arrayValue)
    XCTAssertEqual(steps.map { $0["kind"] }, ["thought", "text", "text", "read"])
    XCTAssertEqual(steps.compactMap { $0["body"]?["text"] }, ["First", .string(words)])
    let ops = CanvasDiff.ops(from: writing, to: settled, older: false, now: 0)
    XCTAssertEqual(try apply(ops, to: writing.map { $0.json(now: 0) }), settled.map { $0.json(now: 0) })
  }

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
    for name in ["index.html", "chat.js", "chat.css", "code.js", "find.js", "Licenses.txt"] {
      let size = try folder.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize
      XCTAssertGreaterThan(size ?? 0, 0, name)
    }
    XCTAssertTrue(try String(contentsOf: page, encoding: .utf8).contains("Content-Security-Policy"))
  }

  func testConsecutiveAssistantMessagesStayVisibleBetweenCollapsedSteps() async throws {
    let items = try [
      message("lead", "First answer"), message("next", "Second answer"),
      item("read", ["kind": "tool-call", "name": "Read", "state": "completed"]),
      message("one", "First **note**\n\nAnother paragraph"), message("two", "Second note"),
      message("thought", "Hidden reasoning", role: "reasoning"), message("three", "Third note"),
      item("run", ["kind": "tool-call", "name": "Bash", "state": "completed"]),
      message("end", "Final answer")
    ]
    _ = NSApplication.shared
    let bridge = CanvasBridge(screen: CanvasScreen())
    let view = bridge.makeView()
    let window = window(around: view)
    defer {
      bridge.dismantle(view)
      window.close()
    }
    bridge.show(
      .init(
        session: "one", isLoaded: true, source: source(items), look: .init(), visuals: .init(),
        details: .init()))
    for _ in 0..<500 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(bridge.isPainted)
    let visible = try await view.evaluateJavaScript("document.querySelector('#stream').innerText") as? String
    XCTAssertEqual(
      visible?.split(whereSeparator: \.isNewline),
      [
        "First answer", "Second answer", "First note", "Another paragraph", "Second note", "Third note",
        "Final answer"
      ])
  }

  func testFindAcrossFormattedMessagesTracksNewRowsAndClearsWhenParked() async throws {
    _ = NSApplication.shared
    let bridge = CanvasBridge(screen: CanvasScreen())
    let view = bridge.makeView()
    let window = window(around: view)
    defer {
      bridge.dismantle(view)
      window.close()
    }
    let find = PaneFind()
    bridge.findPage.bind(find)
    find.open()
    find.query = "hello there"
    func show(_ items: [OrcaChatItem]) {
      bridge.show(
        .init(
          session: "one", isLoaded: true, source: source(items), look: .init(), visuals: .init(),
          details: .init()))
    }
    func wait(_ position: Int, _ count: Int) async throws {
      for _ in 0..<150 where find.count != count || find.position != position {
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTAssertEqual([find.position, find.count], [position, count])
    }
    let items = [
      try message("u", "Hello there", role: "user"), try message("a", "Hello **there**")
    ]
    show(items)
    try await wait(1, 2)
    find.step(backwards: true)
    try await wait(2, 2)
    show(items + [try message("b", "HELLO there")])
    try await wait(2, 3)
    let marked =
      try await view.evaluateJavaScript(
        """
        [CSS.highlights.get('forcas-match')?.size, CSS.highlights.get('forcas-current')?.size,
         document.querySelectorAll('#stream mark').length]
        """, in: nil, contentWorld: .defaultClient) as? [Int]
    XCTAssertEqual(marked, [3, 1, 0])
    bridge.setBackgrounded(true)
    let cleared =
      try await view.evaluateJavaScript(
        "CSS.highlights.size", in: nil, contentWorld: .defaultClient) as? Int
    XCTAssertEqual(cleared, 0)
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

  /// The system WebKit can keep the old grid row height after resize even when newer browsers reflow.
  func testNeedsYouRowsFollowWrappedTextInTheSameWebView() async throws {
    _ = NSApplication.shared
    let bridge = CanvasBridge(screen: CanvasScreen())
    let view = bridge.makeView()
    let window = window(around: view)
    defer {
      bridge.dismantle(view)
      window.close()
    }
    let note = try item(
      "note",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n1",
        "entries": [
          [
            "uid": "u1", "number": 295, "status": "needs_you", "event": "commented",
            "title": "动态长局三项定向改进与同分叉对照（道具出处/检定 + 简报/NPC 边界 + Persona 引导/改写策略）",
            "question": ["id": "e41", "text": "Which branch?"]
          ]
        ]
      ])
    var callbacks = ChatCallbacks()
    callbacks.answerItem = { _, _, _ in }
    callbacks.botQuestion = { _ in
      BotItemQuestionState([
        "uid": "u1", "status": "needs_you", "lastEventId": "e41", "waitingAsk": "e41",
        "question": [
          "eventId": "e41",
          "decisions": [
            [
              "question": "Which branch?",
              "replies": [
                [
                  "label": "我去 GitHub 处理完审批或规则并合并后再通知你",
                  "detail": "合并进主线后由你归档实验记录并删除工作树", "recommended": true
                ], ["label": "Wait"]
              ]
            ]
          ]
        ]
      ])
    }
    bridge.show(
      .init(
        session: "one", isLoaded: true, source: source([note], callbacks: callbacks),
        look: .init(), visuals: .init(), details: .init()))
    for width in [640, 520, 300, 260] {
      window.setContentSize(.init(width: width, height: 480))
      let script = """
        (() => {
          if (innerWidth !== \(width) || !document.querySelector("form label em")) return [];
          const box = selector => document.querySelector(selector).getBoundingClientRect();
          return [box("form p").top - box("header b").bottom,
            box("label + label").top - box("label > span").bottom];
        })()
        """
      var gaps: [Double] = []
      for _ in 0..<150 where gaps.isEmpty {
        try await Task.sleep(for: .milliseconds(20))
        gaps = try await view.evaluateJavaScript(script) as? [Double] ?? []
      }
      XCTAssertEqual(gaps.count, 2, "Expected a rendered form at \(width) pt")
      XCTAssertTrue(gaps.allSatisfy { $0 >= 4 }, "Overlapping rows at \(width) pt: \(gaps)")
    }
  }

  private func window(around view: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    return window
  }

  func testInlineMermaidUsesTheRealCanvasAndKeepsInvalidSource() async throws {
    _ = NSApplication.shared
    let bridge = CanvasBridge(screen: CanvasScreen())
    let view = bridge.makeView()
    let window = self.window(around: view)
    window.alphaValue = 0
    window.orderFrontRegardless()
    defer {
      bridge.dismantle(view)
      window.close()
    }
    let chart = "flowchart LR\nA[Read] --> B[Verify]"
    let items = [try message("a", "```mermaid\n\(chart)\n```\n\n```mermaid\nnonsense\n```")]
    let visuals = VisualPresenter()
    var lastImage = ""
    for dark in [false, true] {
      bridge.show(
        .init(
          session: "one", isLoaded: true, source: source(items),
          look: .init(isDark: dark), visuals: visuals, details: .init()))
      if !dark {
        // Park after mounting but before the diagram's 500 ms debounce expires.
        for _ in 0..<200 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(10)) }
        bridge.setBackgrounded(true)
        try await Task.sleep(for: .milliseconds(800))
        bridge.setBackgrounded(false)
      }
      let script = """
        (() => {
          const image = document.querySelector('button[title="Open in Window"] img');
          return image?.naturalWidth && image.width > 0 && image.height > 0 ? image.src : '';
        })()
        """
      var result = ""
      for _ in 0..<200 {
        try await Task.sleep(for: .milliseconds(25))
        result = try await view.evaluateJavaScript(script) as? String ?? ""
        if !result.isEmpty, result != lastImage { break }
      }
      XCTAssertTrue(result.hasPrefix("data:image/png;base64,"))
      XCTAssertTrue(result != lastImage, "The theme change must request a fresh diagram")
      lastImage = result
      _ = try await view.evaluateJavaScript(
        "document.querySelector('button[title=\"Open in Window\"]')?.click()")
      for _ in 0..<100 where visuals.popup == nil { try await Task.sleep(for: .milliseconds(10)) }
      let content = await visuals.popup?.load()
      XCTAssertEqual(content, .diagram(chart))
      visuals.dismiss()
    }
    let code = try await view.evaluateJavaScript("document.querySelector('pre code')?.textContent")
    XCTAssertEqual(code as? String, "nonsense")
  }

  /// Every link of a message can be reached with the pointer, and its click arrives in Swift.
  func testLinksInThePageAreHitAndOpen() async throws {
    _ = NSApplication.shared
    var links: [String] = []
    var paths: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.openURL = { links.append($0.absoluteString) }
    callbacks.openPath = { paths.append($0) }
    let bridge = CanvasBridge(screen: CanvasScreen())
    let view = bridge.makeView()
    let window = self.window(around: view)
    defer {
      bridge.dismantle(view)
      window.close()
    }
    window.alphaValue = 0
    window.orderFrontRegardless()
    XCTAssertTrue(view.acceptsFirstMouse(for: nil), "the first click must not only wake the window")
    let items = [
      try message("u", "Look at https://example.com/user", role: "user"),
      try message(
        "a", "[web](https://example.com/a) [near](Sources/A.swift:12) [file](file:///srv/work/a.md)")
    ]
    bridge.show(
      .init(
        session: "one", isLoaded: true, source: source(items, callbacks: callbacks),
        look: .init(isDark: false), visuals: .init(), details: .init()))
    for _ in 0..<500 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(bridge.isPainted)
    let script = """
      JSON.stringify([...document.querySelectorAll('[data-id] a')].map(a => {
        const r = a.getClientRects()[0], x = r.x + r.width / 2, y = r.y + r.height / 2;
        const hit = document.elementFromPoint(x, y);
        if (a.href) a.click(); // A scripted web click must never reach the host.
        return [a.contains(hit), getComputedStyle(a).cursor, x, y];
      }))
      """
    let answer = try await view.evaluateJavaScript(script) as? String
    let found = try JSONValue.decode(from: try XCTUnwrap(answer)).arrayValue ?? []
    XCTAssertEqual(found.count, 4)
    for link in found {
      let place = try XCTUnwrap(link.arrayValue)
      XCTAssertEqual(place[0], true, "something lies over the link")
      XCTAssertEqual(place[1], "pointer")
      let (x, y) = (try XCTUnwrap(place[2].doubleValue), try XCTUnwrap(place[3].doubleValue))
      let point = NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y)
      let native = view.hitTest(view.convert(point, to: view.superview))
      XCTAssertTrue(native?.isDescendant(of: view) == true, "the click must reach the page")
      for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: kind, location: NSPoint(x: x, y: view.bounds.height - y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0))
        window.sendEvent(event)
      }
    }
    for _ in 0..<200 where links.count + paths.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(links, ["https://example.com/user", "https://example.com/a"])
    XCTAssertEqual(paths, ["Sources/A.swift:12", "/srv/work/a.md"])
  }

  /// The page asks for each picture once. It often does so before the chat is connected.
  func testAPictureThatWasAskedForTooEarlyArrivesLater() async throws {
    _ = NSApplication.shared
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    var asked: [OrcaChatImage] = []
    var opened: [PreviewContent] = []
    var callbacks = ChatCallbacks()
    callbacks.canLoadImages = false
    callbacks.loadImage = { image in
      asked.append(image)
      return png
    }
    callbacks.openContent = { opened.append($0) }
    let bridge = CanvasBridge(screen: CanvasScreen())
    let view = bridge.makeView()
    let window = self.window(around: view)
    defer {
      bridge.dismantle(view)
      window.close()
    }
    let items = [try message("a", "![Plot](shots/plot.png)")]
    func show() {
      bridge.show(
        .init(
          session: "one", isLoaded: true, source: source(items, callbacks: callbacks),
          look: .init(isDark: false), visuals: .init(), details: .init()))
    }
    show()
    for _ in 0..<500 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
    // The page asks when a picture comes near. In a window that is not on screen it may never do so.
    let key = "named:shots/plot.png"
    bridge.receive(.asset(key: key, kind: .image, text: "shots/plot.png", width: 0))
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(asked, [])

    callbacks.canLoadImages = true
    show()
    var width = 0
    for _ in 0..<200 where width == 0 {
      try await Task.sleep(for: .milliseconds(20))
      width = try await view.evaluateJavaScript("document.images[0]?.naturalWidth ?? 0") as? Int ?? 0
    }
    XCTAssertEqual(width, 40)
    let image = OrcaChatImage(path: "shots/plot.png")
    XCTAssertEqual(Set(asked), [image])
    bridge.receive(.openImage(key))
    XCTAssertEqual(opened, [.pictures([image], 0)])
  }

  #if DEBUG
    func testDevCanvasURLValidationAcceptsLoopbackOnly() throws {
      XCTAssertEqual(
        CanvasPage.validatedDevURL(from: "http://127.0.0.1:5173")?.absoluteString,
        "http://127.0.0.1:5173/")
      XCTAssertEqual(
        CanvasPage.validatedDevURL(from: "  http://127.0.0.1:5173/  ")?.absoluteString,
        "http://127.0.0.1:5173/")
      XCTAssertEqual(
        CanvasPage.validatedDevURL(from: "http://LOCALHOST:5174/index.html")?.absoluteString,
        "http://LOCALHOST:5174/index.html")

      let rejected: [String?] = [
        nil, "", "   ", "https://127.0.0.1:5173", "https://localhost:5173",
        "http://127.0.0.1", "http://localhost", "http://127.0.0.1:0", "http://127.0.0.1:65536",
        "http://0.0.0.0:5173", "http://192.168.1.20:5173", "http://example.com:5173",
        "http://127.0.0.1.evil.test:5173", "http://user@127.0.0.1:5173",
        "http://user:pass@localhost:5173", "file:///tmp/index.html", "javascript:alert(1)",
        "ws://127.0.0.1:5173", "http://127.0.0.1:5173/?foo=bar", "http://127.0.0.1:5173/#hash",
        "http://127.0.0.1:5173/\n"
      ]
      for raw in rejected {
        XCTAssertNil(CanvasPage.validatedDevURL(from: raw), "Should reject \(String(describing: raw))")
      }

      let target = try XCTUnwrap(CanvasPage.validatedDevURL(from: "http://127.0.0.1:5173"))
      XCTAssertTrue(CanvasPage.matchesDevOrigin(URL(string: "http://127.0.0.1:5173/"), target: target))
      XCTAssertTrue(
        CanvasPage.matchesDevOrigin(URL(string: "http://127.0.0.1:5173/index.html?t=1"), target: target))
      XCTAssertFalse(CanvasPage.matchesDevOrigin(URL(string: "http://127.0.0.1:5174/"), target: target))
      XCTAssertFalse(CanvasPage.matchesDevOrigin(URL(string: "http://localhost:5173/"), target: target))
      XCTAssertFalse(CanvasPage.matchesDevOrigin(URL(string: "https://127.0.0.1:5173/"), target: target))
      XCTAssertFalse(CanvasPage.matchesDevOrigin(URL(string: "http://example.com:5173/"), target: target))

      // Invalid URL passed to CanvasBridge falls back cleanly to bundled page.
      let fallback = CanvasBridge(screen: CanvasScreen(), devURL: URL(string: "https://evil.example:5173"))
      XCTAssertNil(fallback.activeDevURL)
    }

    func testDevReadyHandshakeReplaysFullStateAfterReload() async throws {
      _ = NSApplication.shared
      XCTAssertEqual(CanvasAction(["action": "ready"]), .ready)

      let bridge = CanvasBridge(screen: CanvasScreen(), devURL: nil)
      let view = bridge.makeView()
      let window = self.window(around: view)
      defer {
        bridge.dismantle(view)
        window.close()
      }

      let items = [
        try message("u1", "Before reload", role: "user"),
        try item(
          "a1",
          [
            "kind": "message", "role": "assistant", "streaming": true,
            "blocks": [["type": "text", "text": "Streaming reply stays intact"]]
          ])
      ]
      bridge.show(
        .init(
          session: "dev-session", isLoaded: true, source: source(items, working: true),
          look: .init(isDark: true, hasContrast: true, isSolid: true, isPaused: false),
          visuals: .init(), details: .init()))

      for _ in 0..<500 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
      XCTAssertTrue(bridge.isPainted)

      // Simulate a Vite HMR full-reload wiping DOM rows and theme flags before sending `ready`.
      _ = try await view.evaluateJavaScript(
        """
        document.documentElement.dataset.theme = 'light';
        document.documentElement.dataset.contrast = '';
        document.documentElement.dataset.material = '';
        window.forcas.apply({ session: 'wiped', rev: 0, ops: [{ op: 'reset', rows: [] }] });
        """)
      let clearedText = try await view.evaluateJavaScript("document.body.innerText") as? String ?? ""
      XCTAssertFalse(clearedText.contains("Before reload"))

      bridge.receive(.ready)
      for _ in 0..<500 where !bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
      XCTAssertTrue(bridge.isPainted)

      let replayedText = try await view.evaluateJavaScript("document.body.innerText") as? String ?? ""
      XCTAssertTrue(replayedText.contains("Before reload"))
      XCTAssertTrue(replayedText.contains("Streaming reply stays intact"))
      let theme = try await view.evaluateJavaScript("document.documentElement.dataset.theme") as? String
      let contrast = try await view.evaluateJavaScript("document.documentElement.dataset.contrast") as? String
      let material = try await view.evaluateJavaScript("document.documentElement.dataset.material") as? String
      XCTAssertEqual(theme, "dark")
      XCTAssertEqual(contrast, "more")
      XCTAssertEqual(material, "solid")
    }
  #endif
}
