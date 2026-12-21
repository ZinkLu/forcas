import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

final class ComposerFocusTests: XCTestCase {
  func testRequestIsClaimedOnceWhileFreshAndWritable() {
    let issued = ContinuousClock.now
    let request = ChatFocusRequest(id: 3, issued: issued)
    func decide(
      _ request: ChatFocusRequest?, handled: Int? = nil, writable: Bool = true, prompt: Bool = false,
      after delay: Duration = .zero
    ) -> ComposerFocus {
      ComposerFocus.decide(
        request, handled: handled, writable: writable, promptOwnsFocus: prompt, now: issued + delay)
    }
    XCTAssertEqual(decide(nil), .idle)
    XCTAssertEqual(decide(request), .claim)
    XCTAssertEqual(decide(request, handled: 3), .idle)
    XCTAssertEqual(decide(request, handled: 2), .claim)
    // A chat that is still loading, or can't be written to, holds the request without the keyboard.
    XCTAssertEqual(decide(request, writable: false), .wait)
    // A question that waits for an answer keeps the keyboard, even in a writable chat.
    XCTAssertEqual(decide(request, prompt: true), .decline)
    XCTAssertEqual(decide(request, writable: false, prompt: true), .decline)
    // A composer that becomes ready late leaves the keyboard where the user put it.
    XCTAssertEqual(decide(request, after: .milliseconds(1999)), .claim)
    XCTAssertEqual(decide(request, after: ChatFocusRequest.lifetime), .decline)
    XCTAssertEqual(decide(request, writable: false, after: .seconds(3)), .decline)
  }

  func testOnlyAnAnswerableQuestionOwnsTheKeyboard() throws {
    let options = try item([
      "kind": "question",
      "questions": [["id": "q", "question": "Pick", "options": [["id": "a", "label": "A"]]]]
    ])
    let text = try item([
      "kind": "question", "question": "Why?", "freeTextQuestionId": "why",
      "freeTextInput": ["multiline": true]
    ])
    XCTAssertEqual(text.detail.questions.count, 1)
    let answered = try item([
      "kind": "question",
      "questions": [["id": "q", "question": "Pick", "options": [["id": "a", "label": "A"]]]],
      "resolution": ["state": "resolved", "answers": [["questionId": "q", "optionIds": ["a"]]]]
    ])
    let malformed = try item([
      "kind": "question",
      "questions": [
        ["id": "q", "question": "Pick", "options": [["id": "x", "label": "A"], ["id": "x", "label": "B"]]]
      ]
    ])
    let approval = try item([
      "kind": "approval", "title": "Run tests",
      "options": [["id": "once", "label": "OK", "intent": "allow_once"]]
    ])
    let message = try item([
      "kind": "message", "role": "assistant", "blocks": [["type": "text", "text": "Hi"]]
    ])
    XCTAssertTrue(ChatPrompt.ownsFocus(ChatRow(item: options, actionable: true)))
    XCTAssertTrue(ChatPrompt.ownsFocus(ChatRow(item: text, actionable: true)))
    // A question the user can't answer here, or has answered, leaves the keyboard to the composer.
    XCTAssertFalse(ChatPrompt.ownsFocus(ChatRow(item: options)))
    XCTAssertFalse(ChatPrompt.ownsFocus(ChatRow(item: answered, actionable: true)))
    XCTAssertFalse(ChatPrompt.ownsFocus(ChatRow(item: malformed, actionable: true)))
    // Approval buttons have no keyboard of their own.
    XCTAssertFalse(ChatPrompt.ownsFocus(ChatRow(item: approval, actionable: true)))
    XCTAssertFalse(ChatPrompt.ownsFocus(ChatRow(item: message, actionable: true)))
  }

  @MainActor
  func testComposerNeverTakesTheKeyboardFromAnotherField() throws {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let root = NSView(frame: .init(x: 0, y: 0, width: 400, height: 200))
    window.contentView = root
    let handle = ComposerEditorHandle()
    XCTAssertEqual(handle.claimFocus(), .unavailable)
    let composer = ComposerTextView(frame: .init(x: 0, y: 0, width: 200, height: 40))
    handle.view = composer
    XCTAssertEqual(handle.claimFocus(), .unavailable)
    root.addSubview(composer)
    composer.isEditable = false
    XCTAssertEqual(handle.claimFocus(), .unavailable)
    composer.isEditable = true
    // A question's answer, a search field or any other text view keeps the keyboard.
    let other = NSTextView(frame: .init(x: 0, y: 60, width: 200, height: 40))
    root.addSubview(other)
    XCTAssertTrue(window.makeFirstResponder(other))
    XCTAssertEqual(handle.claimFocus(), .declined)
    XCTAssertTrue(window.firstResponder === other)
    window.makeFirstResponder(nil)
    XCTAssertEqual(handle.claimFocus(), .taken)
    XCTAssertTrue(window.firstResponder === composer)
    XCTAssertEqual(handle.claimFocus(), .taken)
    // The previous chat's composer, still in the window on its way out, gives the keyboard up.
    let leaving = ComposerTextView(frame: .init(x: 0, y: 120, width: 200, height: 40))
    root.addSubview(leaving)
    XCTAssertTrue(window.makeFirstResponder(leaving))
    XCTAssertEqual(handle.claimFocus(), .taken)
    XCTAssertTrue(window.firstResponder === composer)
  }

  @MainActor
  func testComposerActsOnEachRequestOnce() async throws {
    _ = NSApplication.shared
    var handled: [Int] = []
    var actions = ChatComposerActions()
    actions.focusHandled = { handled.append($0.id) }
    var writable = ChatComposerState()
    writable.canSend = true
    writable.focusRequest = ChatFocusRequest(id: 1)

    let fresh = try mount(
      ChatComposer(text: .constant(""), state: writable, actions: actions, promptOwnsFocus: false))
    defer { fresh.window.close() }
    try await settle { handled == [1] }
    XCTAssertEqual(handled, [1])
    XCTAssertTrue(fresh.window.firstResponder === fresh.editor)

    // A question waiting for an answer keeps the keyboard. The request retires untouched.
    writable.focusRequest = ChatFocusRequest(id: 2)
    let prompted = try mount(
      ChatComposer(text: .constant(""), state: writable, actions: actions, promptOwnsFocus: true))
    defer { prompted.window.close() }
    try await settle { handled == [1, 2] }
    XCTAssertEqual(handled, [1, 2])
    XCTAssertFalse(prompted.window.firstResponder === prompted.editor)

    // A history-only chat waits for the request to lapse and never takes the keyboard.
    var readOnly = ChatComposerState()
    readOnly.editable = false
    readOnly.focusRequest = ChatFocusRequest(id: 3, issued: .now - .milliseconds(1600))
    let history = try mount(
      ChatComposer(text: .constant(""), state: readOnly, actions: actions, promptOwnsFocus: false))
    defer { history.window.close() }
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertEqual(handled, [1, 2])
    try await settle { handled == [1, 2, 3] }
    XCTAssertEqual(handled, [1, 2, 3])
    XCTAssertFalse(history.window.firstResponder === history.editor)
  }

  private func item(_ body: JSONValue) throws -> OrcaChatItem {
    try XCTUnwrap(OrcaChatItem.parse(["itemId": "item-1", "body": body, "sequence": 1]))
  }

  @MainActor
  private func mount(_ composer: ChatComposer) throws -> (window: NSWindow, editor: ComposerTextView) {
    let host = NSHostingView(rootView: composer.frame(width: 584, height: 240, alignment: .bottom))
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 584, height: 240), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    return (window, try XCTUnwrap(editor(in: host)))
  }

  @MainActor
  private func editor(in view: NSView) -> ComposerTextView? {
    if let text = view as? ComposerTextView { return text }
    for child in view.subviews {
      if let field = editor(in: child) { return field }
    }
    return nil
  }

  @MainActor
  private func settle(_ done: () -> Bool) async throws {
    for _ in 0..<100 {
      if done() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
