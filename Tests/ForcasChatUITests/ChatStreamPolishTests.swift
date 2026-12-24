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

  func testToolDetailRejectsUnrelatedCalls() throws {
    let calls = try tools()
    XCTAssertNil(ToolDetail(calls[1], for: calls[0]))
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
  func testCalloutsMathCodeAndEscaping() {
    let markdown = "> [!TIP]\n> One\n> Two\n\n$$\nx^2\n$$\n\n~~~html\n<b>hello</b>\n~~~"
    XCTAssertEqual(
      ChatMarkdown.parse(markdown),
      [.callout("TIP", "One\nTwo"), .math("x^2"), .code(language: "html", text: "<b>hello</b>")])
    XCTAssertEqual(ChatDocumentHTML.escaped("</script>&"), "&lt;/script&gt;&amp;")
  }

  @MainActor
  func testOfflineMermaidGeneratesSVG() async throws {
    _ = NSApplication.shared
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 584, height: 280), configuration: configuration)
    let policy = VisualFrame.Policy()
    view.navigationDelegate = policy
    defer { withExtendedLifetime(policy) {} }
    let examples = [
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

    let chartLight = VisualSnapshotKey(
      kind: .diagram("flowchart LR\nA[Read] --> B[Verify]"), dark: false, width: 480)
    let chartDark = VisualSnapshotKey(
      kind: .diagram("flowchart LR\nA[Read] --> B[Verify]"), dark: true, width: 480)

    let clRaw = await renderer.render(chartLight)
    let cdRaw = await renderer.render(chartDark)
    let cl = try XCTUnwrap(clRaw)
    let cd = try XCTUnwrap(cdRaw)

    // Both renders share a single headless WebView host.
    XCTAssertEqual(renderer.hostCreationCount, initialCreations + 1)

    // Verify real light vs dark appearance and non-blank ink/SVG pixels.
    let clStats = try inspectPixels(cl.image)
    let cdStats = try inspectPixels(cd.image)
    XCTAssertGreaterThan(clStats.cornerLuminance, 0.85)
    XCTAssertTrue(clStats.hasContrastingInk, "Light Mermaid snapshot must contain visible SVG")
    XCTAssertLessThan(cdStats.cornerLuminance, 0.20)
    XCTAssertTrue(cdStats.hasContrastingInk, "Dark Mermaid snapshot must contain visible SVG")

    // Scroll reuse hits the cache synchronously without invoking the host again.
    XCTAssertNotNil(renderer.cachedSnapshot(for: chartDark))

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
