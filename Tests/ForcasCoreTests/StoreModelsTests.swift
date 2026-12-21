import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class StoreModelsTests: XCTestCase {
  @MainActor
  func testBotRosterCachesRankedRowsUntilInputsChange() {
    let roster = BotRoster()
    let outline = WorkspaceOutline()
    let botA = OrcaBot(
      id: "bot-a", name: "Alpha", agent: "claude", folderWorkspaceId: "ws-a", hostId: "local",
      paused: false, chatSessionId: "s-a")
    let botB = OrcaBot(
      id: "bot-b", name: "Beta", agent: "claude", folderWorkspaceId: "ws-b", hostId: "local",
      paused: false, chatSessionId: "s-b")
    roster.bots = [botA, botB]
    roster.sessionStatuses = [
      "s-a": OrcaSessionStatus(
        sessionId: "s-a", workspaceId: "ws-a", agent: "claude", status: .working, updatedAt: 100),
      "s-b": OrcaSessionStatus(
        sessionId: "s-b", workspaceId: "ws-b", agent: "claude", status: .idle, updatedAt: 50)
    ]

    let makeStatus: (OrcaBotChatRow, String) -> OrcaSessionStatus = { row, ws in
      OrcaSessionStatus(
        sessionId: row.sessionID, workspaceId: ws, agent: "claude", status: .idle,
        updatedAt: row.lastActivityAt)
    }

    let first = roster.rankedRows(outline: outline, drivesSidebar: false, sidebarStatus: makeStatus)
    let second = roster.rankedRows(outline: outline, drivesSidebar: false, sidebarStatus: makeStatus)
    let third = roster.rankedRows(outline: outline, drivesSidebar: false, sidebarStatus: makeStatus)
    XCTAssertEqual(first, second)
    XCTAssertEqual(second, third)
    XCTAssertEqual(roster.rankComputeCount, 1, "Repeated reads with unchanged inputs must hit rank cache")
    XCTAssertEqual(first.first?.bot.id, "bot-a")

    // Changing needsYouCounts invalidates cache and promotes bot-b to attention.
    roster.needsYouCounts = ["bot-b": 2]
    let promoted = roster.rankedRows(outline: outline, drivesSidebar: false, sidebarStatus: makeStatus)
    XCTAssertEqual(roster.rankComputeCount, 2)
    XCTAssertEqual(promoted.first?.bot.id, "bot-b")
    XCTAssertEqual(promoted.first?.status, .attention)

    // Updating outline.chats also invalidates cache automatically.
    outline.install(
      [
        OrcaBotChatRow(
          id: "s-a", title: "Home", lastActivityAt: 200, lastAsked: nil, lastSaid: nil, home: true,
          closed: false)
      ], botID: "bot-a")
    _ = roster.rankedRows(outline: outline, drivesSidebar: false, sidebarStatus: makeStatus)
    XCTAssertEqual(roster.rankComputeCount, 3)
  }

  @MainActor
  func testHostConnectionSeparatesAttemptsInvalidationAndRefusals() async throws {
    let connection = HostConnection()
    var statusEvents: [OrcaConnectionStatus] = []
    let cancellable = connection.statusChanged.sink { statusEvents.append($0) }
    defer { cancellable.cancel() }

    let firstEpoch = connection.connectionID
    connection.status = .liveUnix(runtimeId: "rt-1")
    connection.status = .liveUnix(runtimeId: "rt-1")  // duplicate should not emit
    XCTAssertEqual(statusEvents, [.liveUnix(runtimeId: "rt-1")])

    let a1 = connection.beginAttempt()
    let a2 = connection.beginAttempt()
    XCTAssertNotEqual(a1, a2)

    connection.invalidateTransports()
    XCTAssertNotEqual(connection.connectionID, firstEpoch)
    XCTAssertNil(connection.transport)
    do {
      _ = try await connection.callRPC(method: "status.get")
      XCTFail("Expected closed error when disconnected")
    } catch OrcaRpcError.closed {
      // expected
    }
  }

  @MainActor
  func testChatSessionBatchesPresentationUpdatesAndTracksActiveSession() {
    let session = ChatSession()
    var activeHistory: [String?] = []
    let c1 = session.activeSessionChanged.sink { activeHistory.append($0) }
    defer { c1.cancel() }

    session.activeSessionId = "chat-1"
    XCTAssertEqual(activeHistory, ["chat-1"])

    let baseline = session.presentationRecomputeCount
    session.withBatchedPresentation {
      session.chatItems = [
        OrcaChatItem(itemId: "u1", sequence: 1, revision: 1, kind: .userMessage(text: "Hello")),
        OrcaChatItem(
          itemId: "a1", sequence: 2, revision: 1,
          kind: .assistantMessage(text: "World", isStreaming: true))
      ]
      session.liveTurn.working = true
    }
    XCTAssertEqual(
      session.presentationRecomputeCount, baseline + 1,
      "Batched mutations must coalesce into a single presentation projection")
    XCTAssertEqual(session.presentedRows.count, 2)
  }

  @MainActor
  func testCompanionSchedulerStartsOnceAndStopsCleanly() async throws {
    let scheduler = CompanionScheduler(
      intervals: {
        var cfg = CompanionScheduler.Intervals()
        cfg.outlineVisible = .milliseconds(30)
        cfg.terminalFast = .milliseconds(30)
        cfg.subscriptions = .seconds(60)
        return cfg
      }())

    var initCount = 0
    var outlineTicks = 0
    scheduler.start(
      isVisible: { true },
      isFastTerminalMode: { false },
      shouldRefreshSubscriptions: { false },
      loadInitialDirectory: { initCount += 1 },
      refreshOutlines: { outlineTicks += 1 },
      refreshTerminals: {},
      refreshSubscriptions: {}
    )
    // Duplicate start is a no-op while running.
    scheduler.start(
      isVisible: { true },
      isFastTerminalMode: { false },
      shouldRefreshSubscriptions: { false },
      loadInitialDirectory: { initCount += 1 },
      refreshOutlines: { outlineTicks += 1 },
      refreshTerminals: {},
      refreshSubscriptions: {}
    )
    XCTAssertTrue(scheduler.isRunning)
    try await Task.sleep(for: .milliseconds(90))
    XCTAssertEqual(initCount, 1)
    XCTAssertGreaterThanOrEqual(outlineTicks, 1)

    scheduler.stop()
    XCTAssertFalse(scheduler.isRunning)
    let afterStop = outlineTicks
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(outlineTicks, afterStop)
  }
}
