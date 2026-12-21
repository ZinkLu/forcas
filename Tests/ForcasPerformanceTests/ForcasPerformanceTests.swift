import Foundation
import XCTest

@testable import ForcasChatUI
@testable import ForcasCore
@testable import OrcaProtocol

final class ForcasPerformanceTests: XCTestCase {
  private static var metrics: [any XCTMetric] {
    [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()]
  }

  // MARK: - Synthetic Fixtures

  private static func syntheticHistoryJSON(itemCount: Int, targetBytes: Int) -> Data {
    var items: [JSONValue] = []
    items.reserveCapacity(itemCount)
    let baseProse =
      "Reviewed the session timeline, verified tool call pairing, checked approval prompt locks, "
      + "and confirmed incremental Markdown block rendering with inline `code` and links."
    let paddedItems = max(1, itemCount / 2)
    let paddingPerItem = max(0, (targetBytes - itemCount * 280) / paddedItems)
    let extra =
      paddingPerItem > 0
      ? String(repeating: "swift concurrency performance audit ", count: max(1, paddingPerItem / 36))
      : ""

    for index in 0..<itemCount {
      let id = "item-\(index)"
      let seq = Int64(index + 1)
      let observed = Int64(1_700_000_000_000 + index * 1000)
      let body: JSONValue
      switch index % 4 {
      case 0:
        body = [
          "kind": "message",
          "role": "user",
          "blocks": [["type": "text", "text": .string("Question #\(index): \(baseProse)")]]
        ]
      case 1:
        body = [
          "kind": "tool-call",
          "name": "Read",
          "state": "completed",
          "callId": .string("call-\(index)"),
          "input": ["file_path": .string("Sources/ForcasCore/Store/Item\(index).swift")],
          "output": .string("Read 180 lines. \(extra)"),
          "durationMs": 42,
          "exitCode": 0
        ]
      case 2:
        body = [
          "kind": "message",
          "role": "reasoning",
          "state": "completed",
          "blocks": [["type": "text", "text": .string("Inspecting state transitions for step \(index).")]]
        ]
      default:
        body = [
          "kind": "message",
          "role": "assistant",
          "blocks": [
            [
              "type": "text",
              "text": .string(
                "## Step \(index)\n\n\(baseProse) \(extra)\n\n```swift\nlet value = \(index)\n```")
            ]
          ]
        ]
      }
      items.append([
        "itemId": .string(id),
        "sequence": .int(seq),
        "revision": 2,
        "observedAt": .int(observed),
        "body": body
      ])
    }

    let page: JSONValue = [
      "sessionId": "perf-session",
      "epoch": "epoch-1",
      "fence": 7,
      "working": true,
      "hasOlder": true,
      "hasNewer": false,
      "liveCursor": ["epoch": "epoch-1", "sequence": .int(Int64(itemCount))],
      "actionablePromptIds": [],
      "window": ["oldest": ["epoch": "epoch-1", "sequence": 1]],
      "items": .array(items)
    ]
    return (try? page.encodeToData()) ?? Data()
  }

  private static func syntheticChatItems(count: Int) -> [OrcaChatItem] {
    var items: [OrcaChatItem] = []
    items.reserveCapacity(count)
    for index in 0..<count {
      let kind: OrcaChatItemKind
      switch index % 4 {
      case 0:
        kind = .userMessage(text: "User request #\(index) covering chat state and performance.")
      case 1:
        kind = .toolCall(
          name: "Read", state: "completed", inputSummary: "Sources/File\(index).swift",
          outputPreview: "ok")
      case 2:
        kind = .reasoning(text: "Evaluating step \(index) before editing.", isStreaming: false)
      default:
        kind = .assistantMessage(
          text: "Completed step \(index) with verified test coverage and no regressions.",
          isStreaming: false)
      }
      items.append(
        OrcaChatItem(
          itemId: "row-\(index)",
          sequence: index + 1,
          revision: 1,
          observedAt: Double(1_700_000_000_000 + index * 500),
          kind: kind
        ))
    }
    return items
  }

  private static func syntheticMarkdown(targetBytes: Int) -> String {
    let section = """
      ## Performance Section

      This paragraph includes **bold text**, *italic emphasis*, `inline_symbol()`, and a [reference](https://example.org/docs).

      > [!NOTE]
      > Ensure caches are bounded and deterministic across reloads.

      | Metric | Before | After |
      | :--- | ---: | ---: |
      | Decode | 11.4 ms | 0.6 ms |
      | Present | 3.2 ms | 0.2 ms |

      ```swift
      public struct SampleState: Equatable, Sendable {
        public let count: Int
        public let label: String
        public func next() -> Self {
          // Increment counter safely
          Self(count: count + 1, label: label)
        }
      }
      ```

      - First checklist item with `code`
      - Second checklist item with **emphasis**

      """
    var result = ""
    result.reserveCapacity(targetBytes + section.utf8.count)
    while result.utf8.count < targetBytes {
      result.append(section)
    }
    return result
  }

  private static func syntheticSwiftCode(targetBytes: Int) -> String {
    let snippet = """
      // Compute token ranges for Swift syntax highlighting benchmark
      public struct BenchmarkNode: Equatable, Sendable {
        public let identifier: String
        public let revision: Int
        public func transform(_ input: String) -> String {
          guard !input.isEmpty else { return "empty" }
          let count = 42
          if revision > count { return input }
          return "\\(identifier):\\(revision)"
        }
      }

      """
    var result = ""
    result.reserveCapacity(targetBytes + snippet.utf8.count)
    while result.utf8.count < targetBytes {
      result.append(snippet)
    }
    return String(result.utf8.prefix(targetBytes)) ?? result
  }

  // MARK: - OrcaProtocol Benchmarks

  func testJSONValueDecode36KB() throws {
    let payload = Self.syntheticHistoryJSON(itemCount: 60, targetBytes: 36 * 1024)
    XCTAssertGreaterThan(payload.count, 30_000)
    measure(metrics: Self.metrics) {
      for _ in 0..<20 {
        _ = try? JSONValue.decode(from: payload)
      }
    }
  }

  func testJSONValueDecode145KB() throws {
    let payload = Self.syntheticHistoryJSON(itemCount: 60, targetBytes: 145 * 1024)
    XCTAssertGreaterThan(payload.count, 130_000)
    measure(metrics: Self.metrics) {
      for _ in 0..<10 {
        _ = try? JSONValue.decode(from: payload)
      }
    }
  }

  func testJSONValueDecode580KB() throws {
    let payload = Self.syntheticHistoryJSON(itemCount: 240, targetBytes: 580 * 1024)
    XCTAssertGreaterThan(payload.count, 500_000)
    measure(metrics: Self.metrics) {
      for _ in 0..<5 {
        _ = try? JSONValue.decode(from: payload)
      }
    }
  }

  func testOrcaHistoryPageParse60Items() throws {
    let raw = try JSONValue.decode(from: Self.syntheticHistoryJSON(itemCount: 60, targetBytes: 36 * 1024))
    measure(metrics: Self.metrics) {
      for _ in 0..<20 {
        let page = OrcaHistoryPage.parse(raw, fallbackFence: 1)
        _ = BotStatusReducer.sortChatItems(page.items)
      }
    }
  }

  func testOrcaHistoryPageParse240Items() throws {
    let raw = try JSONValue.decode(from: Self.syntheticHistoryJSON(itemCount: 240, targetBytes: 145 * 1024))
    measure(metrics: Self.metrics) {
      for _ in 0..<10 {
        let page = OrcaHistoryPage.parse(raw, fallbackFence: 1)
        _ = BotStatusReducer.sortChatItems(page.items)
      }
    }
  }

  func testNaClSecretBox1MBSealAndOpen() {
    let key = Data(repeating: 0x42, count: NaClSecretBox.keyLength)
    let nonce = Data(repeating: 0x24, count: NaClSecretBox.nonceLength)
    let plaintext = Data((0..<(1024 * 1024)).map { UInt8($0 & 0xff) })
    measure(metrics: Self.metrics) {
      let sealed = NaClSecretBox.seal(message: plaintext, nonce: nonce, key: key)
      let opened = NaClSecretBox.open(box: sealed, nonce: nonce, key: key)
      XCTAssertEqual(opened?.count, plaintext.count)
    }
  }

  // MARK: - ForcasCore Benchmarks

  func testChatPresentationRows60() {
    let items = Self.syntheticChatItems(count: 60)
    measure(metrics: Self.metrics) {
      for _ in 0..<50 {
        _ = ChatPresentation.rows(items, working: true, bot: true)
      }
    }
  }

  func testChatPresentationRows300() {
    let items = Self.syntheticChatItems(count: 300)
    measure(metrics: Self.metrics) {
      for _ in 0..<20 {
        _ = ChatPresentation.rows(items, working: true, bot: true)
      }
    }
  }

  func testChatPresentationRows1000() {
    let items = Self.syntheticChatItems(count: 1000)
    measure(metrics: Self.metrics) {
      for _ in 0..<5 {
        _ = ChatPresentation.rows(items, working: true, bot: true)
      }
    }
  }

  func testMergeChatBatchTailAppend() {
    let existing = Self.syntheticChatItems(count: 300)
    let updated = OrcaChatItem(
      itemId: "row-299",
      sequence: 300,
      revision: 2,
      observedAt: 1_700_000_200_000,
      kind: .assistantMessage(text: "Streaming update appended at the tail.", isStreaming: true)
    )
    measure(metrics: Self.metrics) {
      for _ in 0..<500 {
        _ = BotStatusReducer.mergeChatBatch(
          existing: existing, addedOrUpdated: [updated], removedItemIds: [])
      }
    }
  }

  @MainActor
  func testInstallChatPageUnchangedPolling() throws {
    let raw = try JSONValue.decode(from: Self.syntheticHistoryJSON(itemCount: 60, targetBytes: 36 * 1024))
    let page = OrcaHistoryPage.parse(raw, fallbackFence: 1)
    let items = BotStatusReducer.sortChatItems(page.items)
    let store = ForcasStore()
    store.activeSessionId = "perf-session"
    store.installChatPage(raw, items: items, polling: false)
    measure(metrics: Self.metrics) {
      for _ in 0..<50 {
        store.installChatPage(raw, items: items, polling: true)
      }
    }
  }

  // MARK: - ForcasChatUI Benchmarks

  func testChatMarkdownParse4KB() {
    let source = Self.syntheticMarkdown(targetBytes: 4 * 1024)
    measure(metrics: Self.metrics) {
      for _ in 0..<50 {
        _ = ChatMarkdown.parse(source, assistant: true, streaming: false)
      }
    }
  }

  func testChatMarkdownParse64KB() {
    let source = Self.syntheticMarkdown(targetBytes: 64 * 1024)
    measure(metrics: Self.metrics) {
      for _ in 0..<10 {
        _ = ChatMarkdown.parse(source, assistant: true, streaming: false)
      }
    }
  }

  func testCodeColorsHighlighted64KB() {
    let code = Self.syntheticSwiftCode(targetBytes: 64 * 1024)
    let glass = Glass(.dark)
    measure(metrics: Self.metrics) {
      for _ in 0..<5 {
        _ = CodeColors.highlighted(code, language: "swift", glass: glass)
      }
    }
  }

  @MainActor
  func testVisualFrameSandboxMermaid() {
    let chart = """
      flowchart TD
        A[Start] --> B{Cached?}
        B -->|Yes| C[Return Image]
        B -->|No| D[Render Offscreen]
        D --> C
      """
    // Prime script load once so the sandbox benchmark measures repeated escaping/framing cost.
    let html = ChatDocumentHTML.diagram(chart, dark: true)
    measure(metrics: Self.metrics) {
      _ = VisualFrame.sandbox(html)
    }
  }

  func testTerminalScreenVisibleText() throws {
    var payload = Data()
    for line in 1...40 {
      payload.append(
        Data(
          "\u{1B}[32m[\(String(format: "%02d", line))]\u{1B}[0m Building ForcasCore target with Swift 6 strict concurrency...\r\n"
            .utf8))
    }
    let screen = try TerminalScreen.decode(payload, viewport: .init(columns: 120, rows: 40))
    measure(metrics: Self.metrics) {
      for _ in 0..<500 {
        _ = screen.visibleText
      }
    }
  }
}
