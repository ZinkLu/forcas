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

  @MainActor
  func testStreamingFlushOnlyReEvaluatesTheStreamingRow() async throws {
    _ = NSApplication.shared
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init())
    let ui = CompanionUI(store: store)
    let session = store.primary
    session.activeSessionId = "s-stream"

    var items = (0..<12).map { index in
      OrcaChatItem(
        itemId: "m-\(index)",
        sequence: index + 1,
        revision: 1,
        kind: index.isMultiple(of: 2)
          ? .userMessage(text: "Prompt #\(index)")
          : .assistantMessage(text: "Settled reply #\(index) with **bold** and `code`.", isStreaming: false)
      )
    }
    items.append(
      OrcaChatItem(
        itemId: "m-live",
        sequence: 13,
        revision: 1,
        kind: .assistantMessage(text: "Streaming", isStreaming: true)
      ))

    let page: JSONValue = [
      "sessionId": "s-stream",
      "epoch": "e1",
      "working": true,
      "actionablePromptIds": []
    ]
    session.installChatPage(page, items: items, polling: false)
    let draft = session.activeDraft

    let bounds = CGRect(x: 0, y: 0, width: 640, height: 640)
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

    ChatTranscriptMetrics.reset(recordRowIDs: true)
    defer { ChatTranscriptMetrics.reset() }

    // Stream 5 consecutive token appends to the final message.
    var text = "Streaming"
    for step in 1...5 {
      text += " token\(step)"
      items[items.count - 1] = OrcaChatItem(
        itemId: "m-live",
        sequence: 13,
        revision: step + 1,
        kind: .assistantMessage(text: text, isStreaming: true)
      )
      session.installChatPage(page, items: items, polling: true)
      host.layoutSubtreeIfNeeded()
      await Task.yield()
    }
    try await Task.sleep(for: .milliseconds(40))
    host.layoutSubtreeIfNeeded()

    let evaluatedSettled = ChatTranscriptMetrics.evaluatedRowIDs.filter { $0 != "m-live" }
    XCTAssertTrue(
      ChatTranscriptMetrics.evaluatedRowIDs.contains("m-live"),
      "The streaming tail row must update")
    XCTAssertTrue(
      evaluatedSettled.isEmpty,
      "Settled rows must be skipped during streaming flushes, got: \(evaluatedSettled)")
  }

  @MainActor
  func testBoundedRenderCacheEvictsLRUAndSeparatesThemes() {
    let lru = BoundedLRUCache<String, Int>(maxCount: 2, maxCost: 100)
    lru.set(1, for: "a", cost: 10)
    lru.set(2, for: "b", cost: 10)
    XCTAssertEqual(lru.get("a"), 1)  // promotes "a" over "b"
    lru.set(3, for: "c", cost: 10)
    XCTAssertNil(lru.get("b"))
    XCTAssertEqual(lru.get("a"), 1)
    XCTAssertEqual(lru.get("c"), 3)

    ChatRenderCache.clearAll()
    let sample = "let x = 42 // comment"
    let light = CodeColors.highlighted(sample, language: "swift", glass: ForcasChatUI.Glass(.light))
    let dark = CodeColors.highlighted(sample, language: "swift", glass: ForcasChatUI.Glass(.dark))
    XCTAssertEqual(String(light.characters), sample)
    XCTAssertEqual(String(dark.characters), sample)
    XCTAssertNotEqual(light, dark)
    XCTAssertEqual(CodeColors.highlighted(sample, language: "swift", glass: ForcasChatUI.Glass(.dark)), dark)
  }

  @MainActor
  func testBotStatusAndStreamingMutationsDoNotTriggerForcasStoreObjectWillChange() {
    let store = ForcasStore()
    var storePublications = 0
    let cancellable = store.objectWillChange.sink {
      storePublications += 1
    }
    defer { cancellable.cancel() }

    store.connectionStatus = .liveUnix(runtimeId: "rt-local")
    store.bots = [
      OrcaBot(
        id: "bot-1", name: "Helper", agent: "claude", folderWorkspaceId: "ws-1", hostId: "local",
        paused: false, chatSessionId: "s-1")
    ]
    store.sessionStatuses["s-other"] = OrcaSessionStatus(
      sessionId: "s-other", workspaceId: "ws-other", agent: "claude", status: .working, updatedAt: 100)
    store.needsYouCounts = ["bot-1": 1]
    store.activeSessionId = "s-1"
    store.chatItems = [
      OrcaChatItem(
        itemId: "m1", sequence: 1, revision: 1, kind: .assistantMessage(text: "Hi", isStreaming: true))
    ]

    XCTAssertEqual(
      storePublications, 0,
      "Connection, roster, and chat session updates live on @Observable sub-models and must not broadcast ForcasStore.objectWillChange"
    )
  }
}
