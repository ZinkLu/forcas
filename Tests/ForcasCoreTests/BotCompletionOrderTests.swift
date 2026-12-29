import OrcaProtocol
import XCTest

@testable import ForcasCore

final class BotCompletionOrderTests: XCTestCase {
  private let bots: [OrcaBot] = [
    OrcaBot(
      id: "bot-nova", name: "Nova", agent: "claude", folderWorkspaceId: "ws-nova",
      chatSessionId: "demo-bot-nova", sidebarOrder: 0),
    OrcaBot(
      id: "bot-atlas", name: "Atlas", agent: "codex", folderWorkspaceId: "ws-atlas",
      chatSessionId: "demo-bot-atlas", sidebarOrder: 1),
    OrcaBot(
      id: "bot-iris", name: "Iris", agent: "antigravity", folderWorkspaceId: "ws-iris",
      chatSessionId: "demo-bot-iris", sidebarOrder: 2)
  ]

  private func status(_ bot: String, _ state: OrcaSessionActivityState, time: Double, stopping: Bool = false)
    -> OrcaSessionStatus
  {
    .init(
      sessionId: "demo-bot-\(bot)", workspaceId: "ws-\(bot)", agent: "test",
      status: state, stopping: stopping, updatedAt: time)
  }

  private func statuses(_ rows: OrcaSessionStatus...) -> [String: OrcaSessionStatus] {
    Dictionary(uniqueKeysWithValues: rows.map { ($0.sessionId, $0) })
  }

  func testTransitionAndOnlyTransitionReordersAvatars() {
    var order = BotCompletionOrder()
    order.observe(bots: bots, statuses: statuses(status("iris", .idle, time: 1)))
    XCTAssertEqual(order.event, 0)
    order.observe(bots: bots, statuses: statuses(status("iris", .working, time: 2)))
    let done = statuses(status("iris", .idle, time: 3))
    order.observe(bots: bots, statuses: done)
    order.observe(bots: bots, statuses: done)
    order.observe(bots: bots, statuses: statuses(status("iris", .working, time: 2)))
    order.observe(bots: bots, statuses: statuses(status("iris", .idle, time: 4)))
    XCTAssertEqual(order.ids, ["bot-iris"])
    XCTAssertEqual(order.event, 1)
    let rows = BotStatusReducer.rankBotRows(
      bots: bots,
      sessionStatuses: statuses(
        status("nova", .working, time: 1),
        status("atlas", .attention, time: 2),
        status("iris", .idle, time: 3)
      ),
      needsYouCounts: [:])
    XCTAssertEqual(order.avatars(rows).first?.id, "bot-iris")
    XCTAssertEqual(rows.first?.id, "bot-atlas")
    order.observe(bots: Array(bots.prefix(2)), statuses: [:])
    XCTAssertTrue(order.ids.isEmpty)
  }

  func testHostlessStatusCannotCrossTwoWorkspacesWithTheSameID() {
    let local = OrcaBot(
      id: "a", name: "Local", agent: "test", folderWorkspaceId: "shared", chatSessionId: "a-home")
    let remote = OrcaBot(
      id: "b", name: "Remote", agent: "test", folderWorkspaceId: "shared",
      hostId: "ssh:x", chatSessionId: "b-home")
    let both = [local, remote]
    func frame(_ session: String, _ state: OrcaSessionActivityState) -> [String: OrcaSessionStatus] {
      statuses(
        .init(
          sessionId: session, workspaceId: "folder:shared", agent: "test", status: state,
          updatedAt: state == .working ? 10 : 12))
    }
    var order = BotCompletionOrder()
    for session in ["unscoped", "b-home"] {
      let active = frame(session, .working)
      let rows = BotStatusReducer.rankBotRows(bots: both, sessionStatuses: active, needsYouCounts: [:])
      let expected = session == "unscoped" ? [] : ["b"]
      XCTAssertEqual(rows.filter(\.isActive).map(\.id), expected)
      order.observe(bots: both, statuses: active)
      order.observe(bots: both, statuses: frame(session, .idle))
      XCTAssertEqual(order.ids, expected)
    }
    XCTAssertEqual(order.event, 1)
  }

  func testSimultaneousCompletionsOrderedByTimeThenStableID() {
    var order = BotCompletionOrder()
    order.observe(
      bots: bots,
      statuses: statuses(
        status("nova", .working, time: 1), status("atlas", .working, time: 1),
        status("iris", .working, time: 1)
      ))
    order.observe(
      bots: bots,
      statuses: statuses(
        status("nova", .idle, time: 2), status("atlas", .idle, time: 2), status("iris", .idle, time: 4)
      ))
    XCTAssertEqual(order.ids, ["bot-iris", "bot-atlas", "bot-nova"])
    XCTAssertEqual(order.event, 1)
    order.observe(bots: bots, statuses: statuses(status("nova", .working, time: 5)))
    order.observe(bots: bots, statuses: statuses(status("nova", .idle, time: 6)))
    XCTAssertEqual(order.ids, ["bot-nova", "bot-iris", "bot-atlas"])
    XCTAssertEqual(order.event, 2)
  }

  func testStopsAttentionReconnectAndRepeatSnapshotsAreNotCompletions() {
    var order = BotCompletionOrder()
    order.observe(
      bots: bots,
      statuses: statuses(
        status("nova", .working, time: 1, stopping: true), status("atlas", .attention, time: 1),
        status("iris", .working, time: 1)
      ))
    order.observe(
      bots: bots,
      statuses: statuses(
        status("nova", .idle, time: 2), status("atlas", .idle, time: 2), status("iris", .attention, time: 2)
      ))
    order.observe(bots: bots, statuses: statuses(status("iris", .working, time: 3)))
    order.resetBaseline()
    order.observe(bots: bots, statuses: statuses(status("iris", .idle, time: 4)))
    XCTAssertEqual(order.event, 0)
  }

  func testHistoryAttentionRequiresCurrentPromptScope() {
    let item = OrcaChatItem(
      itemId: "request", sequence: 1,
      kind: .approval(
        title: "Run", detail: nil, options: [], resolutionState: "pending", selectedOptionId: nil))
    func status(_ page: JSONValue) -> OrcaSessionActivityState {
      BotStatusReducer.deriveStatusFromPage(
        sessionId: "s", workspaceId: "w", agent: "a",
        page: page, items: [item]
      ).status
    }
    XCTAssertEqual(status(["working": true, "actionablePromptIds": []]), .working)
    XCTAssertEqual(status(["working": false, "actionablePromptIds": ["request"]]), .attention)
    XCTAssertEqual(status(["working": false, "actionablePromptIds": ["different"]]), .idle)
    XCTAssertEqual(status(["working": false, "latestTurn": ["turn": ["outcome": "success"]]]), .idle)
  }

  func testUnixOutcomeAndExplicitStopGuardAgainstFalseCompletions() {
    for verdict in ["failure", "cancellation", "superseded", "interruption", "unknown", "success"] {
      var order = BotCompletionOrder()
      order.observe(bots: bots, statuses: statuses(status("nova", .working, time: 1)))
      let result = BotStatusReducer.deriveStatusFromPage(
        sessionId: "demo-bot-nova", workspaceId: "ws-nova", agent: "test",
        page: [
          "working": false,
          "latestTurn": ["turn": ["outcome": .string(verdict), "completedAt": 5]]
        ], items: []
      )
      order.observe(bots: bots, statuses: statuses(result))
      XCTAssertEqual(result.updatedAt, 5)
      XCTAssertEqual(order.event, verdict == "success" ? 1 : 0)
    }
    var order = BotCompletionOrder()
    order.observe(bots: bots, statuses: statuses(status("iris", .working, time: 10)))
    order.requestedStop("demo-bot-iris")
    order.observe(bots: bots, statuses: statuses(status("iris", .working, time: 11)))
    order.observe(bots: bots, statuses: statuses(status("iris", .idle, time: 12)))
    XCTAssertEqual(order.event, 0)
    order.observe(bots: bots, statuses: statuses(status("iris", .working, time: 13)))
    order.observe(bots: bots, statuses: statuses(status("iris", .idle, time: 14)))
    XCTAssertEqual(order.event, 1)
  }

  func testCompletionPreviewUsesOnlyTheNewestMatchingTurnAndHonorsSilence() throws {
    var order = BotCompletionOrder()
    let bot = bots[0]
    let chat = OrcaBotChatRow(
      id: "old", title: nil, lastActivityAt: 1, lastAsked: nil, lastSaid: "earlier", home: true,
      closed: false,
      liveSessionID: "session")
    func edge(_ turn: String, _ at: Int64, text: String? = nil, silent: Bool = false) throws
      -> OrcaTurnCompletion
    {
      try XCTUnwrap(
        OrcaTurnCompletion([
          "scope": ["executionHostId": "local", "workspaceId": "folder:ws-nova"],
          "sessionId": "session", "turnId": .string(turn), "completedAt": .int(at), "outcome": "success",
          "lastAssistantMessage": text.map(JSONValue.string) ?? .null,
          "withoutAssistantMessage": .bool(silent)
        ]))
    }
    let reply = try edge("one", 2, text: "this turn")
    order.record(bots: bots, edges: [reply])
    XCTAssertEqual(order.preview(for: chat, of: bot, updated: 2), "this turn")
    XCTAssertEqual(order.preview(for: chat, of: bots[1], updated: 2), "earlier")
    XCTAssertEqual(order.preview(for: chat, of: bot, updated: 3), "earlier")
    let silent = try edge("two", 4, text: "stale", silent: true)
    order.record(bots: bots, edges: [silent, try edge("delayed", 3, text: "late"), reply])
    XCTAssertNil(order.preview(for: chat, of: bot, updated: 4))
    order.record(bots: bots, edges: [try edge("legacy", 5)])
    XCTAssertEqual(order.preview(for: chat, of: bot, updated: 5), "earlier")
    order.record(bots: bots, edges: [try edge("new", 6, text: "now")])
    order.resetBaseline()
    XCTAssertEqual(order.preview(for: chat, of: bot, updated: 6), "earlier")
  }

  func testCommittedTurnsAreScopedDeduplicatedAndDistinctFromStatus() throws {
    var order = BotCompletionOrder()
    func edge(
      _ bot: String, _ time: Int64, host: String = "local", outcome: String = "success",
      awaiting: Bool = false, quiet: Bool = false
    ) -> OrcaTurnCompletion? {
      OrcaTurnCompletion([
        "sessionId": .string("s-\(bot)"), "turnId": "same-provider-turn",
        "scope": ["workspaceId": .string("ws-\(bot)"), "executionHostId": .string(host)],
        "completedAt": .int(time), "outcome": .string(outcome), "awaitingUser": .bool(awaiting),
        "quiet": .bool(quiet)
      ])
    }
    for outcome in ["failure", "superseded", "cancellation", "unconfirmed"] {
      XCTAssertNil(edge("iris", 1, outcome: outcome))
    }
    XCTAssertNil(edge("iris", 1, awaiting: true))
    XCTAssertNil(edge("iris", 1, quiet: true))
    let wrongHost = try XCTUnwrap(edge("iris", 1, host: "ssh:elsewhere"))
    order.record(bots: bots, edges: [wrongHost])
    order.observe(bots: bots, statuses: statuses(status("nova", .working, time: 2)), infer: false)
    order.observe(bots: bots, statuses: statuses(status("nova", .idle, time: 3)), infer: false)
    XCTAssertEqual(order.event, 0)
    let first = try XCTUnwrap(edge("nova", 4))
    let second = try XCTUnwrap(edge("iris", 6))
    order.record(bots: bots, edges: [second, first, first])
    order.record(bots: bots, edges: [second])
    XCTAssertEqual(order.ids, ["bot-iris", "bot-nova"])
    XCTAssertEqual(order.event, 1)
  }
}
