import AppKit
import Foundation
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

final class ChatTranscriptAuditTests: XCTestCase {
  func testDirectiveLimitAcrossFragmentsAndAssistantCopy() {
    let visual = #"::orca-visual{file="plot.html"}"#
    let hook = #"::orca-webhook{hook="wh_0123456789ABCDEF"}"#
    let idea = #"::orca-idea{text="Review the delta"}"#
    let seven = Array(repeating: visual, count: 7).joined(separator: "\n")
    let input = seven + "\n" + hook + "\n" + hook
    XCTAssertEqual(ChatMarkdown.mountedCount(input), 8)
    XCTAssertEqual(ChatMarkdown.parse(input).last, .prose(hook))
    let items = [seven, hook + "\n" + hook].enumerated().map { offset, source in
      ChatRow(
        item: .init(
          itemId: String(offset), sequence: 2, kind: .assistantMessage(text: source, isStreaming: false),
          origin: "same"))
    }
    XCTAssertEqual(ChatRow.sections(items).map(\.directiveLimit), [8, 1])
    XCTAssertEqual(ChatMarkdown.parse(idea), [.list("•", "Review the delta")])
    let fenced = "```\n" + hook + "\n" + idea + "\n```"
    XCTAssertEqual(ChatMarkdown.parse(fenced), [.code(language: "", text: hook + "\n" + idea)])
    XCTAssertEqual(
      ChatMarkdown.copyText("  Hi\n\n" + input + "\n\n" + fenced + "\n" + idea),
      "  Hi\n\n" + fenced + "\n" + idea)
    XCTAssertEqual(
      ChatMarkdown.copyText("    " + visual + "\r\n" + hook + "\r\nKeep"), "    " + visual + "\nKeep")
    XCTAssertEqual(ChatMarkdown.parse(visual, assistant: false), [.prose(visual)])
  }

  func testStoppedToolsNeverClaimSuccessOrFailure() throws {
    for state in ["cancelled", "interrupted", "stopped"] {
      let item = try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": "call",
          "body": ["kind": "tool-call", "name": "Bash", "state": .string(state), "exitCode": 130]
        ]))
      let run = ToolRun([item], working: false)
      XCTAssertTrue(run.stopped)
      XCTAssertFalse(run.failed)
      XCTAssertFalse(run.succeeded)
      XCTAssertTrue(ExecutionSummary([item]).title.contains("stopped"))
    }
  }

  func testDisclosureKeysAreStableAndSeparatedByKind() {
    XCTAssertEqual(DisclosureKey.reasoning("m"), "reasoning:m")
    XCTAssertEqual(DisclosureKey.run("m"), "run:m")
    XCTAssertEqual(DisclosureKey.user("m"), "user-message:m")
    let live = OrcaChatItem(
      itemId: "m", sequence: 1, revision: 1, kind: .reasoning(text: "x", isStreaming: true))
    let settled = OrcaChatItem(
      itemId: "m", sequence: 1, revision: 2, kind: .reasoning(text: "xy", isStreaming: false))
    let saved = [DisclosureKey.reasoning(live.id): true]
    XCTAssertEqual(saved[DisclosureKey.reasoning(settled.id)], true)
    XCTAssertNil(saved[DisclosureKey.run(settled.id)])
  }

  func testDelayedFirstTailSnapsUntilMeasuredAtBottomWithoutPrefetch() {
    var anchor = TranscriptAnchor()
    func measure(_ offset: CGFloat, height: CGFloat) -> Bool {
      anchor.observe(.init(x: 0, y: offset, width: 500, height: height), height: 400, interacting: false)
    }
    XCTAssertFalse(anchor.positioned)
    XCTAssertTrue(measure(0, height: 2_000))
    XCTAssertFalse(anchor.positioned)
    XCTAssertFalse(anchor.nearTop)
    XCTAssertTrue(measure(-1_600, height: 2_125))
    XCTAssertFalse(anchor.positioned)
    XCTAssertFalse(measure(-1_721, height: 2_125))
    XCTAssertTrue(anchor.positioned)
    XCTAssertFalse(anchor.nearTop)
    XCTAssertNil(TranscriptAnchor.snap.animation)
    XCTAssertTrue(TranscriptAnchor.snap.disablesAnimations)
    for height: CGFloat in [0, 200, 400] {
      var short = TranscriptAnchor()
      XCTAssertFalse(
        short.observe(CGRect(x: 0, y: 0, width: 500, height: height), height: 400, interacting: false))
      XCTAssertTrue(short.positioned)
    }
  }

  @MainActor
  private func scrollViews(_ node: NSView) -> [NSScrollView] {
    if let scroll = node as? NSScrollView { return [scroll] }
    return node.subviews.flatMap { scrollViews($0) }
  }

  @MainActor
  func testLongCodeLineScrollsHorizontallyWithoutScrollers() throws {
    _ = NSApplication.shared
    let code = "~~~swift\n" + String(repeating: "value ", count: 64) + "\n~~~"
    let view = ChatMarkdownView(text: code, assistant: true, streaming: false, callbacks: .init())
    let host = NSHostingView(rootView: view.frame(width: 300, height: 120))
    host.sizingOptions = []
    host.frame = CGRect(x: 0, y: 0, width: 300, height: 120)
    let window = NSWindow(
      contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(scrollViews(host).first)
    XCTAssertFalse(scroll.hasHorizontalScroller)
    XCTAssertFalse(scroll.hasVerticalScroller)
    let document = try XCTUnwrap(scroll.documentView)
    XCTAssertGreaterThan(document.bounds.width, scroll.contentSize.width)
    scroll.contentView.scroll(to: CGPoint(x: 40, y: 0))
    XCTAssertEqual(scroll.documentVisibleRect.minX, 40, accuracy: 0.5)
  }

  @MainActor
  func testConversationInstallsDelayedTailAndSwitchesHostsAtBottomWithSameEditor() async throws {
    _ = NSApplication.shared
    let bounds = CGRect(x: 0, y: 0, width: 550, height: 440)
    var prefetches = 0
    func conversation(_ key: String, _ count: Int) -> some View {
      let rows = (0..<count).map { index in
        ChatRow(
          item: .init(
            itemId: String(index), sequence: index,
            kind: .assistantMessage(text: "Message \(index)", isStreaming: false)))
      }
      var callbacks = ChatCallbacks()
      callbacks.earlier = { prefetches += 1 }
      return Conversation(
        rows: rows, callbacks: callbacks, text: .constant("Draft"), composer: .init(),
        transcriptID: key, tailReady: count > 0
      ) { EmptyView() }.frame(width: bounds.width, height: bounds.height)
    }
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: conversation("local/same", 0))
    host.sizingOptions = []
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    let editor = try XCTUnwrap(scrollViews(host).first { $0.documentView is ComposerTextView })
    XCTAssertFalse(editor.hasVerticalScroller)
    XCTAssertFalse(editor.hasHorizontalScroller)
    for (key, count) in [("local/same", 32), ("paired/same", 48)] {
      host.rootView = conversation(key, count)
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      host.layoutSubtreeIfNeeded()
      let views = scrollViews(host)
      XCTAssertTrue(views.contains { $0 === editor })
      let transcript = try XCTUnwrap(views.first { $0 !== editor })
      XCTAssertFalse(transcript.hasVerticalScroller)
      XCTAssertFalse(transcript.hasHorizontalScroller)
      let document = try XCTUnwrap(transcript.documentView)
      XCTAssertGreaterThan(document.bounds.height, transcript.contentSize.height)
      // The bar overlays the NSScrollView. Measure its unobscured tail.
      XCTAssertEqual(
        transcript.documentVisibleRect.maxY - transcript.contentInsets.bottom,
        document.bounds.maxY, accuracy: 4)
      XCTAssertEqual(prefetches, 0)
      XCTAssertFalse(window.isVisible)
    }
  }

  @MainActor
  func testStreamingAndComposerGrowthCoalesceIntoOneUnanimatedSnap() {
    var anchor = TranscriptAnchor()
    let reader = TranscriptReader()
    var corrections: [Int] = []
    func sample(_ height: CGFloat, _ viewport: CGFloat, _ index: Int) {
      let rect = CGRect(x: 0, y: -600, width: 500, height: height)
      if anchor.observe(rect, height: viewport, interacting: false) {
        reader.scheduleSnap { corrections.append(index) }
      }
    }
    sample(1_000, 400, 0)
    sample(1_018, 400, 1)
    sample(1_036, 400, 2)
    sample(1_036, 382, 3)
    XCTAssertTrue(anchor.needsSnap)
    XCTAssertNil(TranscriptAnchor.snap.animation)
    XCTAssertTrue(TranscriptAnchor.snap.disablesAnimations)
    reader.applySnap()
    XCTAssertEqual(corrections, [3])
    sample(1_054, 382, 4)
    reader.cancelSnap()
    reader.applySnap()
    XCTAssertEqual(corrections, [3])
  }

  /// New text pulls the view down smoothly. The first placement and a new size do it at once.
  @MainActor
  func testOnlyNewContentGlides() {
    var anchor = TranscriptAnchor()
    func sample(_ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ viewport: CGFloat) -> Bool {
      anchor.observe(
        .init(x: 0, y: y, width: width, height: height), height: viewport, interacting: false)
    }
    XCTAssertTrue(sample(0, 384, 900, 300))
    XCTAssertFalse(anchor.glides)
    XCTAssertFalse(sample(-600, 384, 900, 300))
    XCTAssertTrue(sample(-600, 384, 940, 300))
    XCTAssertTrue(anchor.glides)
    XCTAssertTrue(sample(-600, 384, 940, 280))
    XCTAssertFalse(anchor.glides)
    XCTAssertTrue(sample(-600, 420, 980, 280))
    XCTAssertFalse(anchor.glides)
    anchor.release()
    XCTAssertFalse(sample(-600, 420, 1_200, 280))
    XCTAssertFalse(anchor.following)
  }

  @MainActor
  func testAGlideSlowsDownAndNeverFallsMoreThanAPageBehind() {
    var y: CGFloat = 0
    var steps: [CGFloat] = []
    for _ in 0..<120 where y < 100 {
      let next = TranscriptReader.step(from: y, to: 100, page: 300, elapsed: 1.0 / 60)
      steps.append(next - y)
      y = next
    }
    XCTAssertEqual(y, 100)
    XCTAssertGreaterThan(steps.count, 10)
    let smooth = Array(steps.dropLast())
    XCTAssertEqual(smooth, smooth.sorted(by: >))
    XCTAssertEqual(
      TranscriptReader.step(from: 0, to: 100, page: 300, elapsed: 0.04), 39.35, accuracy: 0.01)
    XCTAssertEqual(TranscriptReader.step(from: 0, to: 2_000, page: 300, elapsed: 0.001), 1_700)
    // A frame that comes late never jumps.
    XCTAssertEqual(
      TranscriptReader.step(from: 0, to: 100, page: 300, elapsed: 5),
      TranscriptReader.step(from: 0, to: 100, page: 300, elapsed: 0.05))
  }

  func testUpwardIntentWinsDuringFirstPlacementAndSimultaneousResize() {
    for (height, viewport): (CGFloat, CGFloat) in [(1_018, 400), (1_000, 382), (1_018, 382)] {
      var anchor = TranscriptAnchor()
      func measure(_ offset: CGFloat, _ total: CGFloat, _ visible: CGFloat, _ interacting: Bool) -> Bool {
        anchor.observe(
          .init(x: 0, y: offset, width: 500, height: total), height: visible, interacting: interacting)
      }
      XCTAssertFalse(measure(-600, 1_000, 400, false))
      XCTAssertFalse(measure(-570, height, viewport, true))
      XCTAssertFalse(anchor.following)
      XCTAssertFalse(measure(-570, height + 18, viewport, false))
      XCTAssertFalse(anchor.needsSnap)
    }
    var opening = TranscriptAnchor()
    XCTAssertTrue(
      opening.observe(.init(x: 0, y: 0, width: 500, height: 800), height: 400, interacting: false))
    opening.beginReading()
    XCTAssertTrue(opening.positioned)
    XCTAssertFalse(opening.needsSnap)
    XCTAssertFalse(opening.nearTop)
  }

  func testTopTriggerOnlyAfterReaderMotionAndStickyThresholds() {
    var state = TranscriptAnchor()
    func move(_ y: CGFloat, reader: Bool) {
      _ = state.observe(.init(x: 0, y: y, width: 400, height: 1100), height: 400, interacting: reader)
    }
    move(0, reader: false)
    XCTAssertFalse(state.nearTop)
    move(-700, reader: false)
    move(-696, reader: true)
    XCTAssertTrue(state.following)
    move(-652, reader: true)
    XCTAssertFalse(state.jump)
    move(-651, reader: true)
    XCTAssertTrue(state.jump)
    XCTAssertFalse(state.nearTop)
    move(-600, reader: true)
    XCTAssertTrue(state.nearTop)
    move(-700, reader: false)
    XCTAssertFalse(state.following)
    move(-680, reader: true)
    move(-696, reader: true)
    XCTAssertTrue(state.following)
    XCTAssertFalse(state.jump)
  }
}
