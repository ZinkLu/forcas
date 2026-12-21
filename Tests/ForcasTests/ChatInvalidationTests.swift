import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

final class ChatInvalidationTests: XCTestCase {
  @MainActor
  func testTypingInComposerDoesNotInvalidateMountedTranscript() async throws {
    _ = NSApplication.shared
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init())
    let ui = CompanionUI(store: store)
    let session = store.primary
    session.activeSessionId = "s-typing"
    let items = (0..<24).map { index in
      OrcaChatItem(
        itemId: "m-\(index)",
        sequence: index + 1,
        revision: 1,
        kind: index.isMultiple(of: 2)
          ? .userMessage(text: "User message #\(index)")
          : .assistantMessage(text: "Assistant reply #\(index) with `code`.", isStreaming: false)
      )
    }
    session.installChatPage(
      ["sessionId": "s-typing", "epoch": "e1", "working": false, "actionablePromptIds": []],
      items: items, polling: false)
    let draft = session.activeDraft

    let bounds = CGRect(x: 0, y: 0, width: 640, height: 520)
    let root = SessionChat(ui: ui, session: session, draft: draft)
      .frame(width: bounds.width, height: bounds.height)
      .environment(\.allowsRuntimeRequests, false)
      .environment(\.colorScheme, .dark)
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()

    // Confirm transcript mounted before typing.
    XCTAssertGreaterThan(ChatTranscriptMetrics.transcriptBodies, 0)
    ChatTranscriptMetrics.reset()

    // Simulate 30 keystrokes updating @Observable ChatDraft.text.
    let typed = "Testing keystroke isolation on a long chat!"
    for ch in typed {
      draft.text.append(ch)
      host.layoutSubtreeIfNeeded()
      await Task.yield()
    }
    try await Task.sleep(for: .milliseconds(50))
    host.layoutSubtreeIfNeeded()

    XCTAssertEqual(draft.text, typed)
    XCTAssertEqual(
      ChatTranscriptMetrics.transcriptBodies, 0,
      "Keystrokes on ChatDraft.text must not invalidate ChatTranscript")
    XCTAssertEqual(
      ChatTranscriptMetrics.messageBodies, 0,
      "Keystrokes on ChatDraft.text must not re-evaluate ChatMessage rows")
  }

  @MainActor
  func testCursorLocationMovesDoNotPublishWorkspaceExplorerChanges() {
    let explorer = WorkspaceExplorer()
    var explorerPublications = 0
    let cancellable = explorer.objectWillChange.sink {
      explorerPublications += 1
    }
    defer { cancellable.cancel() }

    for line in 1...50 {
      explorer.location = "Ln \(line), Col \(line * 2)"
    }
    XCTAssertEqual(explorer.location, "Ln 50, Col 100")
    XCTAssertEqual(explorer.cursor.location, "Ln 50, Col 100")
    XCTAssertEqual(
      explorerPublications, 0,
      "Updating explorer.location must not trigger WorkspaceExplorer.objectWillChange")
  }
}
