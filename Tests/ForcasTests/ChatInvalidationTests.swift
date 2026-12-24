import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

final class ChatInvalidationTests: XCTestCase {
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
  func testBoundedRenderCacheEvictsLRU() {
    let lru = BoundedLRUCache<String, Int>(maxCount: 2, maxCost: 100)
    lru.set(1, for: "a", cost: 10)
    lru.set(2, for: "b", cost: 10)
    XCTAssertEqual(lru.get("a"), 1)  // promotes "a" over "b"
    lru.set(3, for: "c", cost: 10)
    XCTAssertNil(lru.get("b"))
    XCTAssertEqual(lru.get("a"), 1)
    XCTAssertEqual(lru.get("c"), 3)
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
