import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

/// The chat of the small panel at the notch.
@MainActor
final class CompactChatTests: XCTestCase {
  private func item(_ id: String, _ body: JSONValue) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse(["itemId": .string(id), "body": body, "sequence": 1, "observedAt": 1000]))
  }

  private func message(_ id: String, _ text: String, role: String = "assistant") throws -> OrcaChatItem {
    try item(
      id, ["kind": "message", "role": .string(role), "blocks": [["type": "text", "text": .string(text)]]])
  }

  private func tool(_ id: String, _ name: String, _ state: String) throws -> OrcaChatItem {
    try item(id, ["kind": "tool-call", "name": .string(name), "state": .string(state)])
  }

  private func conversation() throws -> [OrcaChatItem] {
    try [
      message("ask", "Check it", role: "user"), tool("a", "Read", "completed"),
      tool("b", "Bash", "failed"), message("answer", "Done.")
    ].flatMap(\.fragments)
  }

  // MARK: - Strips

  func testStepsFoldIntoOneRowInTheOrderOfTheChatPage() throws {
    let items = try conversation()
    let segments = ActivitySegment.segments(items, working: false)
    let rows = items.map { ChatRow(item: $0) }
    let list = ActivityRows(segments, rows: rows, turn: .init(), heads: [:], callbacks: .init())
    XCTAssertEqual(list.rows.map(\.id), ["ask", "stack:a", "answer"])
    XCTAssertEqual(list.stacks["stack:a"]?.steps.map(\.kind), [.read, .run])
    let page = CanvasProjection(
      .init(
        segments: segments, rows: rows, turn: .init(), heads: [:], queue: .init([], transcript: true),
        queueActions: .init(), callbacks: .init()))
    XCTAssertEqual(page.rows.map(\.id), list.rows.map(\.id))
  }

  func testWorkIsAnnouncedOnce() throws {
    let turn = ChatTurnIndicator(working: true)
    let running = ActivitySegment.segments([try tool("a", "Read", "running")], working: true)
    XCTAssertTrue(ActivityRows.showsWork(running, turn: turn))
    let idle = ActivitySegment.segments([try tool("a", "Read", "completed")], working: true)
    XCTAssertFalse(ActivityRows.showsWork(idle, turn: turn))
    XCTAssertFalse(ActivityRows.showsWork(running, turn: .init()))
    XCTAssertFalse(ActivityRows.showsWork([], turn: turn))
  }

  func testEveryStepHasAnIconAndItsMovingPartsExist() throws {
    for kind in ActivityStep.Kind.allCases {
      let name = StepMotion.icon(kind)
      let shapes = try XCTUnwrap(DesignGlyph.shapes[name], name)
      XCTAssertTrue(StepMotion.parts(kind).joined().allSatisfy(shapes.indices.contains), name)
      XCTAssertNotNil(DesignIcon.image(name))
      for part in StepMotion.parts(kind) { XCTAssertNotNil(DesignIcon.image(name, parts: part)) }
    }
  }

  func testMotionStaysWithinTheNumbersOfTheDesign() {
    for step in 0..<400 {
      let time = Double(step) * 0.02
      for kind in ActivityStep.Kind.allCases {
        XCTAssertTrue((0.35...1).contains(StepMotion.wash(kind, at: time)))
        for part in StepMotion.parts(kind).indices {
          let pose = StepMotion.pose(kind, part: part, at: time)
          XCTAssertTrue((0...1).contains(pose.opacity), kind.rawValue)
          XCTAssertLessThanOrEqual(abs(pose.degrees), 9)
          XCTAssertLessThanOrEqual(abs(pose.offset.width), 1.01)
          XCTAssertLessThanOrEqual(abs(pose.offset.height), 1.26)
          XCTAssertLessThanOrEqual(pose.scale.width, 1)
        }
      }
    }
    XCTAssertEqual(StepMotion.pose(.edit, part: 0, at: 0).degrees, -5, accuracy: 0.001)
    XCTAssertEqual(StepMotion.pose(.edit, part: 0, at: 0.9).degrees, 4, accuracy: 0.001)
    XCTAssertEqual(StepMotion.wash(.web, at: 1.5), 0.35, accuracy: 0.001)
    XCTAssertEqual(StepMotion.wash(.read, at: 1.5), 1)
  }

  func testAStripIsOneLineUntilItIsOpened() throws {
    let segments = ActivitySegment.segments(try conversation(), working: false)
    guard case .stack(let stack)? = segments.dropFirst().first else { return XCTFail("No strip") }
    func height(_ open: Bool) -> CGFloat {
      let view = ActivityStrip(stack: stack, callbacks: .init())
        .environment(\.chatDisclosures, .constant([DisclosureKey.strip(stack.id): open])).frame(width: 352)
      return NSHostingView(rootView: view).fittingSize.height
    }
    XCTAssertEqual(height(false), 28)
    // The strip, 4 points and two steps of 28.
    XCTAssertEqual(height(true), 88)
  }

  // MARK: - Approvals of Workers

  func testWorkersThatWaitShareOneLine() throws {
    let mira = try WorkerFixtures.approval("a")
    let atlas = try WorkerFixtures.approval("b", name: "Atlas")
    let noah = try WorkerFixtures.approval("c", name: "Noah")
    XCTAssertEqual(CompactApprovals.title([mira]), "Mira · 1 approval")
    XCTAssertEqual(CompactApprovals.title([mira, mira]), "Mira · 2 approvals")
    XCTAssertEqual(CompactApprovals.title([mira, atlas]), "Mira and Atlas · 2 approvals")
    XCTAssertEqual(CompactApprovals.title([mira, atlas, noah]), "Mira and 2 others · 3 approvals")
  }

  // MARK: - Composer

  private func mount(_ composer: QuickComposer) throws -> (window: NSWindow, editor: ComposerTextView) {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: composer.frame(width: 360))
    host.frame = CGRect(x: 0, y: 0, width: 360, height: 120)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    return (window, try XCTUnwrap(editor(in: host)))
  }

  private func editor(in view: NSView) -> ComposerTextView? {
    if let text = view as? ComposerTextView { return text }
    for child in view.subviews {
      if let found = editor(in: child) { return found }
    }
    return nil
  }

  private func press(
    _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in editor: ComposerTextView
  ) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
    editor.keyDown(with: event)
  }

  func testReturnSendsOrSteersAndCommandReturnQueues() async throws {
    var idle = ChatComposerState()
    idle.canSend = true
    var steering = ChatComposerState()
    steering.working = true
    steering.canSteer = true
    steering.offersSteer = true
    steering.canQueue = true
    var queueing = steering
    queueing.offersSteer = false
    let cases: [(ChatComposerState, [OrcaChatDelivery])] = [
      (idle, [.message, .message]), (steering, [.steer, .queue]), (queueing, [.queue, .queue])
    ]
    for (state, expected) in cases {
      var sent: [OrcaChatDelivery] = []
      var folds = 0
      let mounted = try mount(
        QuickComposer(
          text: .constant("Compare them"), state: state, send: { sent.append($0) }, escape: { folds += 1 }))
      defer { mounted.window.close() }
      try press(36, in: mounted.editor)
      try press(36, .command, in: mounted.editor)
      for _ in 0..<100 where sent.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertEqual(sent, expected)
      XCTAssertEqual(folds, 0)
      try press(53, in: mounted.editor)
      XCTAssertEqual(folds, 1)
    }
  }

  func testAnEmptyDraftIsNeverSent() async throws {
    var state = ChatComposerState()
    state.canSend = true
    var sent = 0
    let mounted = try mount(
      QuickComposer(text: .constant("  \n"), state: state, send: { _ in sent += 1 }, escape: {}))
    defer { mounted.window.close() }
    try press(36, in: mounted.editor)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(sent, 0)
  }

  func testTheComposerIsOneLineOfFortyPoints() {
    func height(_ text: String) -> CGFloat {
      let view = QuickComposer(
        text: .constant(text), state: .init(), send: { _ in }, escape: {}
      ).frame(width: 360)
      return NSHostingView(rootView: view).fittingSize.height
    }
    XCTAssertEqual(height(""), 40)
  }
}
