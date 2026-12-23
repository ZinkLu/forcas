import AppKit
import CryptoKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import ForcasChatUI

final class ChatStreamPolishTests: XCTestCase {
  private func item(_ body: JSONValue, id: String = "row", observed: Int64 = 1000) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse(["itemId": .string(id), "sequence": 1, "body": body, "observedAt": .int(observed)]))
  }

  func testForkNoticesAvoidDuplicatePrefixes() {
    let source = OrcaChatCard("forkedFrom", ["sessionId": "chat-1"])
    XCTAssertEqual(ChatCardContent(source, fallback: "Forked from Testing").forkLabel, "Forked from Testing")
    XCTAssertEqual(ChatCardContent(source).forkLabel, "Forked from another chat")
  }

  func testBotControlsArePresentationOnly() {
    for raw in ["NO_REPLY", " \nNO_REPLY\n", "**NO_REPLY.**", "\u{60}NO_REPLY\u{60}!"] {
      let row = ChatRow(
        item: .init(itemId: "a", sequence: 1, kind: .assistantMessage(text: raw, isStreaming: false)))
      XCTAssertNil(BotAnswers.project(row, streamingItem: nil))
      XCTAssertEqual(row.item.kind, .assistantMessage(text: raw, isStreaming: false))
    }
    for raw in ["XNO_REPLY", "NO_REPLY followed by prose", "NO_REPLYX", "~~~\nNO_REPLY\n~~~"] {
      XCTAssertEqual(BotAnswers.words(raw, streaming: false), raw)
    }
    XCTAssertEqual(BotAnswers.words("NO_REPLY NO_REPLY", streaming: false), "NO_REPLY")
    XCTAssertEqual(BotAnswers.words("Done.\n\nNO_REPLY", streaming: false), "Done.")
    XCTAssertEqual(BotAnswers.words("Done. **NO_R", streaming: true), "Done.")
    XCTAssertEqual(BotAnswers.words("NO_R", streaming: false), "NO_R")
    let human = ChatRow(item: .init(itemId: "h", sequence: 1, kind: .userMessage(text: "NO_REPLY")))
    XCTAssertEqual(BotAnswers.project(human, streamingItem: nil), human)
  }

  func testInkKeepsOverlappingAppendsAndSkipsCorrectionsAndCatchup() throws {
    let time = ContinuousClock.now
    let initial = InkLedger().projected("Old", append: nil, now: time)
    XCTAssertTrue(initial.chunks.isEmpty)
    let one = initial.projected("Old👩‍💻", append: .init(count: 1, arrived: time), now: time)
    let later = time.advanced(by: .milliseconds(36))
    let two = one.projected("Old👩‍💻好", append: .init(count: 1, arrived: later), now: later)
    XCTAssertEqual(two.chunks.map(\.range), [3..<4, 4..<5])
    XCTAssertGreaterThan(two.chunks[0].progress(at: later), two.chunks[1].progress(at: later))
    XCTAssertEqual(two.chunks[0].progress(at: time.advanced(by: .milliseconds(180))), 1)
    let replacement = two.projected("New", append: .init(count: 1, arrived: later), now: later)
    XCTAssertTrue(replacement.chunks.isEmpty)
    XCTAssertTrue(two.projected("Old👩‍💻好!", append: nil, now: later).chunks.isEmpty)
    let old = initial.projected(
      "Old!", append: .init(count: 1, arrived: time), now: time.advanced(by: .seconds(1)))
    XCTAssertTrue(old.chunks.isEmpty)
  }

  /// A long batch comes in a few parts, spread over the time until the next one. No character is left out.
  func testABatchOfInkIsCutIntoAFewEvenParts() throws {
    let time = ContinuousClock.now
    let empty = InkLedger().projected("", append: nil, now: time)
    func parts(_ count: Int) -> [InkLedger.Chunk] {
      let text = String(repeating: "a", count: count)
      return empty.projected(text, append: .init(count: count, arrived: time), now: time).chunks
    }
    XCTAssertEqual(parts(8).map(\.range), [0..<8])
    XCTAssertEqual(parts(9).map(\.range), [0..<4, 4..<9])
    let long = parts(600)
    XCTAssertEqual(long.count, 6)
    XCTAssertEqual(long.first?.range.lowerBound, 0)
    XCTAssertEqual(long.last?.range.upperBound, 600)
    XCTAssertEqual(long.map(\.range.count), Array(repeating: 100, count: 6))
    XCTAssertEqual(try XCTUnwrap(long.first).arrived, time)
    XCTAssertEqual(try XCTUnwrap(long.last).arrived, time.advanced(by: .milliseconds(50)))
    XCTAssertEqual(try XCTUnwrap(long.last).progress(at: time), 0)
  }

  func testScrollUpBeatsGrowthAndOnlyReturningToTheBottomResumes() {
    var anchor = TranscriptAnchor()
    func frame(_ y: CGFloat, _ h: CGFloat) -> CGRect { .init(x: 0, y: y, width: 584, height: h) }
    XCTAssertFalse(anchor.observe(frame(-200, 600), height: 400, interacting: false))
    XCTAssertTrue(anchor.observe(frame(-200, 710), height: 400, interacting: false))
    XCTAssertFalse(anchor.observe(frame(-310, 710), height: 400, interacting: false))
    XCTAssertFalse(anchor.observe(frame(-305, 710), height: 400, interacting: true))
    XCTAssertFalse(anchor.observe(frame(-305, 900), height: 400, interacting: false))
    XCTAssertFalse(anchor.following)
    XCTAssertFalse(anchor.observe(frame(-500, 900), height: 400, interacting: true))
    XCTAssertTrue(anchor.following)
  }

  func testToolsAndGuttersUseReportedMetadata() throws {
    let calls = try tools()
    let summary = ToolRun(calls, working: false)
    XCTAssertEqual(summary.title, "Read 1 file · Ran 1 command · 1 search")
    XCTAssertEqual(summary.status, "exit 0 · 0.9s")
    let failed = try item(["kind": "tool-call", "name": "Bash", "exitCode": 7, "state": "completed"])
    let failure = ToolRun([failed] + calls, working: false)
    XCTAssertTrue(failure.failed)
    XCTAssertFalse(failure.succeeded)
    XCTAssertEqual(failure.status, "exit 7 · 0.9s")
    XCTAssertNil(ToolDetail(calls[1], for: calls[0]))
    let parsed = PatchLines("--- a/a\n+++ b/a\n@@ -10,2 +12,3 @@\n one\n-two\n+third\n++++new\n")
    XCTAssertEqual(parsed.added, 2)
    XCTAssertEqual(parsed.deleted, 1)
    XCTAssertEqual(parsed.lines.compactMap(\.number), [12, 11, 13, 14])
  }

  func testGroupedImagesAndMailDontCrossRows() throws {
    let thought = try reasoning()
    let tool = try tools()[0]
    let image = OrcaChatImage(path: "/viewed.png", origin: .viewed)
    let sections = ChatRow.sections([.init(item: thought, actions: [thought, tool], images: [image])])
    XCTAssertEqual(sections.map(\.images), [[], [image]])
    let mail = try messages()
    XCTAssertEqual(ChatRow.sections(mail.map { ChatRow(item: $0) }).first?.actions.count, 2)
    let message = try item([
      "kind": "message", "role": "user",
      "blocks": [
        ["type": "image-ref", "path": "one.png"], ["type": "image-ref", "path": "two.png"],
        ["type": "text", "text": "Compare"]
      ]
    ])
    let gallery = ChatRow.sections(message.fragments.map { ChatRow(item: $0) })
    XCTAssertEqual(gallery.count, 1)
    XCTAssertEqual(gallery.first?.images.count, 2)
    XCTAssertEqual(gallery.first?.item.kind, .userMessage(text: "Compare"))
  }

  func testLiveWorkerRevisionsExcludeBackgroundAndSettledChildren() throws {
    let roster = try item([
      "kind": "message", "role": "assistant",
      "blocks": [
        [
          "type": "subagent-group",
          "agents": [
            ["id": "a", "label": "A", "state": "working"], ["id": "b", "label": "B", "state": "working"]
          ]
        ], ["type": "background-task", "taskId": "c", "label": "C", "state": "running"]
      ]
    ])
    let update = try item([
      "kind": "message", "role": "assistant",
      "blocks": [
        ["type": "subagent", "id": "a", "label": "A", "state": "stopped"],
        ["type": "subagent", "id": "b", "label": "B", "state": "working", "tokens": 214]
      ]
    ])
    let workers = ChatWorker.active(in: [roster, update])
    XCTAssertEqual(workers.map(\.name), ["B"])
    XCTAssertEqual(workers.first?.tokens, 214)
  }

  @MainActor
  func testCalloutsMathCodeAndLinkBoundaries() {
    let markdown = "> [!TIP]\n> One\n> Two\n\n$$\nx^2\n$$\n\n~~~html\n<b>hello</b>\n~~~"
    XCTAssertEqual(
      ChatMarkdown.parse(markdown),
      [.callout("TIP", "One\nTwo"), .math("x^2"), .code(language: "html", text: "<b>hello</b>")])
    XCTAssertEqual(MathFragments.parse("Result $x^2$."), [.words("Result "), .formula("x^2"), .words(".")])
    XCTAssertNil(MathFragments.parse("From $5 to $10"))
    XCTAssertNil(MathFragments.parse("\u{60}$code$\u{60}"))
    XCTAssertEqual(
      LinkPeek.destinations("[Doc](https://example.org) [file](file:///x)"), ["https://example.org"])
    let text = "let file = \"Tests.swift\" // 1"
    let styled = CodeColors.highlighted(text, language: "swift", glass: Glass(.light))
    XCTAssertEqual(String(styled.characters), text)
    XCTAssertGreaterThan(styled.runs.count, 3)
    XCTAssertEqual(ChatDocumentHTML.escaped("</script>&"), "&lt;/script&gt;&amp;")
  }

  @MainActor
  func testOfflineMathAndMermaidGenerateMathMLAndSVG() async throws {
    _ = NSApplication.shared
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 584, height: 280), configuration: configuration)
    let policy = VisualFrame.Policy()
    view.navigationDelegate = policy
    defer { withExtendedLifetime(policy) {} }
    let examples = [
      (ChatDocumentHTML.math([.formula("\\frac{1}{2}")], display: true, dark: false), "math mfrac"),
      (ChatDocumentHTML.diagram("flowchart LR\nA[Read] --> B[Run]", dark: true), "#chart svg .node")
    ]
    for (html, selector) in examples {
      // Probe the rendered child from inside the same opaque frame as production.
      let probe = """
        <script>
        const poll = setInterval(() => {
          if (!document.querySelector('\(selector)')) return;
          clearInterval(poll);
          const box = document.createElement('div');
          box.style = 'width:60px;height:60px;overflow:auto';
          box.innerHTML = '<div style="width:180px;height:180px"></div>';
          document.body.appendChild(box);
          box.scrollTo(20, 20);
          const scrollable = box.scrollLeft === 20 && box.scrollTop === 20;
          const full = box.clientWidth === 60 && box.clientHeight === 60;
          parent.postMessage(scrollable && full ? 'rendered' : 'scroll failed','*');
        }, 40);
        </script>
        """
      let check = "<script>onmessage=e=>{if(e.origin==='null')document.title=e.data}</script>"
      view.loadHTMLString(VisualFrame.sandbox(html + probe) + check, baseURL: nil)
      var rendered = false
      for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(40))
        let answer = try? await view.evaluateJavaScript(
          "document.title === 'rendered' && document.readyState === 'complete'")
        if answer as? Bool == true {
          rendered = true
          break
        }
      }
      XCTAssertTrue(rendered, selector)
    }
  }

  func testBundledRenderScriptsMatchManifestDigests() throws {
    let targetBundle: Bundle?
    if let appPath = ProcessInfo.processInfo.environment["FORCAS_VERIFY_APP"] {
      targetBundle = try XCTUnwrap(Bundle(url: URL(fileURLWithPath: appPath)))
    } else {
      targetBundle = nil
    }
    let checks: [(name: String, full: String, upstream: String)] = [
      ("katex.min", ChatRenderScripts.katexBundledSHA256, ChatRenderScripts.katexUpstreamSHA256),
      ("mermaid.min", ChatRenderScripts.mermaidBundledSHA256, ChatRenderScripts.mermaidUpstreamSHA256)
    ]
    let marker = Data("\n*/\n".utf8)
    for item in checks {
      let url = try XCTUnwrap(ChatRenderScripts.resourceURL(item.name, in: targetBundle), item.name)
      let data = try Data(contentsOf: url)
      let fullHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      XCTAssertEqual(fullHash, item.full, item.name)
      let range = try XCTUnwrap(data.range(of: marker), "Missing license header in \(item.name)")
      let body = data[range.upperBound...]
      let upstreamHash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
      XCTAssertEqual(upstreamHash, item.upstream, item.name)
    }
  }

  @MainActor
  func testSharedVisualRendererSnapshotsLightDarkCacheAndRecovery() async throws {
    let renderer = ChatVisualRenderer.shared
    renderer.clearCache()
    renderer.tearDownHost()
    let initialCreations = renderer.hostCreationCount

    func inspectPixels(_ image: CGImage) throws -> (cornerLuminance: Double, hasContrastingInk: Bool) {
      let rep = NSBitmapImageRep(cgImage: image)
      let corner = try XCTUnwrap(rep.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
      let cornerLum =
        0.2126 * Double(corner.redComponent) + 0.7152 * Double(corner.greenComponent)
        + 0.0722 * Double(corner.blueComponent)
      var contrasting = false
      let stepX = max(1, rep.pixelsWide / 80)
      let stepY = max(1, rep.pixelsHigh / 40)
      outer: for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
        for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
          guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          let lum =
            0.2126 * Double(pixel.redComponent) + 0.7152 * Double(pixel.greenComponent)
            + 0.0722 * Double(pixel.blueComponent)
          if abs(lum - cornerLum) > 0.12 {
            contrasting = true
            break outer
          }
        }
      }
      return (cornerLum, contrasting)
    }

    let mathLight = VisualSnapshotKey(
      kind: .math(fragments: [.formula("\\frac{a^2 + b^2}{c}")], display: true), dark: false, width: 480)
    let mathDark = VisualSnapshotKey(
      kind: .math(fragments: [.formula("\\frac{a^2 + b^2}{c}")], display: true), dark: true, width: 480)
    let chartLight = VisualSnapshotKey(
      kind: .diagram("flowchart LR\nA[Read] --> B[Verify]"), dark: false, width: 480)
    let chartDark = VisualSnapshotKey(
      kind: .diagram("flowchart LR\nA[Read] --> B[Verify]"), dark: true, width: 480)

    let mlRaw = await renderer.render(mathLight)
    let mdRaw = await renderer.render(mathDark)
    let clRaw = await renderer.render(chartLight)
    let cdRaw = await renderer.render(chartDark)
    let ml = try XCTUnwrap(mlRaw)
    let md = try XCTUnwrap(mdRaw)
    let cl = try XCTUnwrap(clRaw)
    let cd = try XCTUnwrap(cdRaw)

    // All four renders share a single headless WebView host.
    XCTAssertEqual(renderer.hostCreationCount, initialCreations + 1)

    // Verify real light vs dark appearance and non-blank ink/SVG pixels.
    let mlStats = try inspectPixels(ml.image)
    let mdStats = try inspectPixels(md.image)
    let clStats = try inspectPixels(cl.image)
    let cdStats = try inspectPixels(cd.image)
    XCTAssertGreaterThan(mlStats.cornerLuminance, 0.85)
    XCTAssertTrue(mlStats.hasContrastingInk, "Light math snapshot must contain visible ink")
    XCTAssertLessThan(mdStats.cornerLuminance, 0.20)
    XCTAssertTrue(mdStats.hasContrastingInk, "Dark math snapshot must contain visible ink")
    XCTAssertGreaterThan(clStats.cornerLuminance, 0.85)
    XCTAssertTrue(clStats.hasContrastingInk, "Light Mermaid snapshot must contain visible SVG")
    XCTAssertLessThan(cdStats.cornerLuminance, 0.20)
    XCTAssertTrue(cdStats.hasContrastingInk, "Dark Mermaid snapshot must contain visible SVG")

    // Scroll reuse hits the cache synchronously without invoking the host again.
    XCTAssertNotNil(renderer.cachedSnapshot(for: chartDark))
    XCTAssertNotNil(renderer.cachedSnapshot(for: mathLight))

    // Teardown (simulating idle reclaim or WebContent termination) recovers cleanly on next render.
    renderer.tearDownHost()
    XCTAssertFalse(renderer.hasActiveHost)
    let afterRecovery = VisualSnapshotKey(
      kind: .diagram("flowchart TD\nX[Recover] --> Y[OK]"), dark: true, width: 480)
    let recoveredRaw = await renderer.render(afterRecovery)
    let recovered = try XCTUnwrap(recoveredRaw)
    XCTAssertTrue(renderer.hasActiveHost)
    XCTAssertEqual(renderer.hostCreationCount, initialCreations + 2)
    let recoveredStats = try inspectPixels(recovered.image)
    XCTAssertLessThan(recoveredStats.cornerLuminance, 0.20)
    XCTAssertTrue(recoveredStats.hasContrastingInk)
  }

  private func reasoning(live: Bool = false) throws -> OrcaChatItem {
    try item(
      [
        "kind": "message", "role": "reasoning", "state": live ? "running" : "completed", "completedAt": 2400,
        "blocks": [
          [
            "type": "text",
            "text":
              "先核对 AgentJournalItemBody 与 NativeChatBlock 协议联合类型，再把工具分组、审批门禁、ask_question 步进卡、队列与上下文环逐一映射到轻伴侣窗。"
          ]
        ]
      ], id: "thinking")
  }
  private func tools() throws -> [OrcaChatItem] {
    try [
      item(
        [
          "kind": "tool-call", "name": "Read", "state": "completed",
          "input": ["file_path": "src/shared/native-chat/native-chat-types.ts"], "output": "420 lines"
        ], id: "r"),
      item(
        [
          "kind": "tool-call", "name": "Bash", "state": "completed",
          "input": ["command": "swift test --filter NotchMorphTests"], "exitCode": 0, "durationMs": 900,
          "output": "8 passed"
        ], id: "b"),
      item(
        [
          "kind": "tool-call", "name": "Search", "state": "completed",
          "input": ["pattern": "NativeChatBlock"], "output": "4 matches"
        ], id: "s")
    ]
  }
  private func messages() throws -> [OrcaChatItem] {
    try ["Tests passed", "worker_done · madtom 完成 orca-repo Chat UI 协议盘点"].enumerated().map { i, message in
      try item(
        [
          "kind": "message", "role": "user", "from": ["kind": "agent", "senders": [["name": "madtom"]]],
          "blocks": [["type": "text", "text": .string(message)]]
        ], id: "m\(i)")
    }
  }
}

extension ChatStreamPolishTests {
  @MainActor
  func testRenderTranscriptSurfaces() async throws {
    guard let folder = ProcessInfo.processInfo.environment["FORCAS_CHAT_STREAM_RENDER_DIR"] else { return }
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    for scheme in [ColorScheme.light, .dark] {
      let callbacks = ChatCallbacks()
      let prompt = ChatRow(
        item: .init(
          itemId: "user", sequence: 1,
          kind: .userMessage(
            text:
              "@Forcas/CompanionWindow.swift $elyx\n把灵动岛精简成最新 Bot + 最新 Agent + 待确认/完成数，并把 Orca 全部 Chat UI 协议卡片补齐到原型里。"
          )))
      let thought = try reasoning()
      let run = try tools()
      let turn = ChatTurnIndicator(
        working: true, activity: "Syncing Chat UI cards…",
        start: Date().addingTimeInterval(-18), workers: "1 worker · madtom", tokens: 14_200)
      let diff = """
        - islandLayout = .singleBadge(agentSummary)
        + islandLayout = .indicator(bot: latestBot, agent: latestAgent, badge: priorityCount)
        + terminalView.attachAutomatically(mode: .interactivePTY)
        + displayLink.add(to: .main, forMode: .common)
        """
      try await capture("chat-main", scheme: scheme, in: directory) {
        ChatMessage(row: prompt)
        ThinkingStrip(actions: [thought], working: true, expanded: true)
        ExecutionCard(actions: run, callbacks: callbacks, working: true, disclosure: true)
        ChatDiff(path: "Sources/Companion/NotchDynamicIsland.swift", patch: diff, callbacks: callbacks)
        LiveStrip(turn: turn)
      }

      let question = try item([
        "kind": "question",
        "questions": [
          [
            "id": "blur", "question": "失焦（点击伴侣窗外部）时，Forcas 默认应该采用哪种收拢行为？",
            "skippable": true, "freeTextQuestionId": "blur",
            "options": [
              ["id": "auto", "label": "自动缩回灵动岛（推荐）", "description": "点击窗外即丝滑缩回灵动岛/胶囊，可用 ⌘P 临时钉住窗口"],
              ["id": "stay", "label": "保持展开，仅按 ⌥Space 手动收拢", "description": "适合边盯终端输出边切回编辑器对照操作"]
            ]
          ],
          [
            "id": "dock", "question": "Docking",
            "options": [["id": "left", "label": "Left"], ["id": "right", "label": "Right"]]
          ]
        ], "resolution": ["state": "pending"]
      ])
      var stepper = QuestionStepper(question.detail.questions)
      stepper.select("auto")
      let tasks = try XCTUnwrap(
        OrcaTaskList(
          name: "update_plan",
          input: [
            "plan": [
              ["step": "Read transcript", "status": "completed"],
              ["step": "Check cards", "status": "completed"],
              ["step": "Apply changes", "status": "completed"],
              ["step": "Sync Orca Chat UI protocol cards", "status": "in_progress"],
              ["step": "Run tests", "status": "pending"]
            ]
          ]))
      try await capture("question-stepper", scheme: scheme, in: directory, spacing: 12) {
        ChatMessage(
          row: ChatRow(
            item: .init(
              itemId: "ask", sequence: 1,
              kind: .userMessage(
                text: "开始写 Phase 0 之前，把几个窗口默认行为参数让我用选项拍个板。"))))
        Questions(
          row: ChatRow(item: question, actionable: true), callbacks: callbacks, submitting: .constant(false),
          initial: stepper)
        ChatTasks(list: tasks, docked: true).padding(.top, 44)
      }

      let approval = try item([
        "kind": "approval", "title": "Run shell command on lab-1",
        "detail":
          "git checkout main && git merge --ff-only feat/story-table-glass\npnpm run preview --host 127.0.0.1 --port 4187",
        "options": [
          ["id": "deny", "label": "No", "intent": "reject_once"],
          ["id": "always", "label": "Always", "intent": "allow_always"],
          ["id": "once", "label": "Once", "intent": "allow_once"]
        ], "resolution": ["state": "pending"]
      ])
      try await capture("approval-gate", scheme: scheme, in: directory) {
        ChatMessage(row: ChatRow(item: approval, actionable: true))
      }
      let sample = """
        ## Run results

        | Suite | Passed | Skipped |
        | :--- | ---: | ---: |
        | Protocol | 48 | 0 |
        | Core | 104 | 2 |

        > [!NOTE]
        > Two tests require a paired host.

        ~~~swift
        let selection = model.next(after: last)
        if selection != nil { return true }
        ~~~
        """
      let mail = try messages()
      try await capture("markdown-protocol", scheme: scheme, in: directory, spacing: 12) {
        ChatMarkdownView(text: sample, assistant: true, streaming: false, callbacks: callbacks)
        ChatNotice(text: "Context compacted · 38k tokens freed", annotation: .notice(.compacted))
        ChatMessage(row: ChatRow(item: mail[1], actions: mail), callbacks: callbacks)
        ProtocolCard(
          card: .init(
            .init(
              "threadGoal",
              ["goal": ["objective": "Phase 0 spring morph & protocol tests", "status": "active"]])),
          callbacks: callbacks)
        ProtocolCard(
          card: .init(.init("usageLimit", ["text": "Auto-continue scheduled"])), callbacks: callbacks)
      }

      let active = try reasoning(live: true)
      try await capture(
        "streaming-motion", scheme: scheme, in: directory, spacing: 12, settle: .milliseconds(24)
      ) {
        ChatMarkdownView(
          text: "已将所有分割线压低至低饱和半透明灰，并把左侧栏折叠为 56px 极简图标轨；\n全屏订阅用量聚合在统一入口，可按需 Pin 到浮窗顶部",
          assistant: true, streaming: true, callbacks: callbacks, append: .init(count: 12))
        ThinkingStrip(actions: [active], working: true)
        ThinkingStrip(actions: [thought], working: false)
        ExecutionCard(actions: run, callbacks: callbacks, working: false)
        ExecutionCard(actions: run, callbacks: callbacks, working: true, disclosure: true)
        LiveStrip(turn: turn)
      }
    }
  }

  @MainActor
  func capture<Content: View>(
    _ name: String, scheme: ColorScheme, in directory: URL, spacing: CGFloat = 8,
    settle: Duration = .milliseconds(80), @ViewBuilder _ content: () -> Content
  ) async throws {
    let root = VStack(alignment: .leading, spacing: spacing, content: content).frame(width: 584)
      .padding(16).background(Glass(scheme).sheet).environment(\.colorScheme, scheme)
      .environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: root)
    let size = CGSize(width: 616, height: ceil(host.fittingSize.height))
    host.sizingOptions = []
    let bounds = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = scheme == .dark ? .black : .white
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: settle)
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2,
        pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    host.cacheDisplay(in: bounds, to: bitmap)
    let encoded = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(encoded.count, 2048)
    let file = name + (scheme == .dark ? "-dark.png" : "-light.png")
    try encoded.write(to: directory.appendingPathComponent(file), options: .atomic)
  }
}

extension ChatStreamPolishTests {
  @MainActor
  func testNumberAndReturnKeysSendOrderedAnswers() async throws {
    try await checkKeys(escaping: false)
  }

  @MainActor
  func testEscapeLeavesDecisionVisibleWithoutSubmitting() async throws {
    try await checkKeys(escaping: true)
  }

  @MainActor
  private func checkKeys(escaping: Bool) async throws {
    _ = NSApplication.shared
    let request = try item([
      "kind": "question",
      "questions": [
        [
          "id": "first", "question": "First?",
          "options": [["id": "a", "label": "A"], ["id": "b", "label": "B"]]
        ],
        [
          "id": "second", "question": "Second?",
          "options": [["id": "c", "label": "C"], ["id": "d", "label": "D"]]
        ]
      ]
    ])
    var received: [OrcaQuestionAnswer] = []
    var callbacks = ChatCallbacks()
    callbacks.answer = { _, answers in received = answers }
    let view = ChatMessage(row: .init(item: request, actionable: true), callbacks: callbacks)
      .environment(\.controlActiveState, .key)
    let bounds = CGRect(x: 0, y: 0, width: 584, height: 310)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: bounds, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    let openHeight = host.fittingSize.height
    let keys = escaping ? [("2", 19), ("\u{1B}", 53)] : [("2", 19), ("\r", 36), ("1", 18), ("\r", 36)]
    for (key, code) in keys {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
          characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: UInt16(code)))
      window.sendEvent(event)
      try await Task.sleep(for: .milliseconds(60))
    }
    if escaping {
      try await Task.sleep(for: .milliseconds(320))
      host.layoutSubtreeIfNeeded()
      XCTAssertEqual(host.fittingSize.height, openHeight, accuracy: 1)
      XCTAssertTrue(received.isEmpty)
    } else {
      XCTAssertEqual(received.map(\.optionIDs), [["b"], ["c"]])
    }
    XCTAssertFalse(window.isVisible)
  }
}
