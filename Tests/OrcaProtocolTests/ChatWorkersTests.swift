import Foundation
import OrcaProtocol
import XCTest

final class ChatWorkersTests: XCTestCase {
  private func identity(_ dispatch: String, _ state: JSONValue, kind: JSONValue = "worker") -> JSONValue {
    ["id": .string("row-" + dispatch), "dispatchId": .string(dispatch), "state": state, "kind": kind]
  }

  private func entry(_ dispatch: String, _ state: JSONValue, started: JSONValue = .null) -> JSONValue {
    [
      "id": .string("row-" + dispatch), "dispatchId": .string(dispatch), "source": "s", "name": "Atlas",
      "title": .string("Task " + dispatch), "agent": "codex", "model": "gpt-5", "state": state,
      "startedAt": started
    ]
  }

  private func place(_ dispatch: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
    let row: [String: JSONValue] = [
      "dispatchId": .string(dispatch), "taskId": "t", "runId": "r", "title": .string("Listed " + dispatch),
      "state": "working", "liveness": "live", "host": "local", "startedAt": 5
    ]
    return .object(row.merging(fields) { _, new in new })
  }

  private func roster(
    _ identities: [JSONValue], _ entries: [JSONValue] = [], _ places: [JSONValue] = []
  ) -> ChatWorkerRoster {
    ChatWorkerRoster(
      identities: identities.compactMap(WorkerDockIdentity.init),
      entries: entries.compactMap(WorkerDockEntry.init),
      located: places.compactMap(SessionWorker.init))
  }

  func testOnlyWorkersAtWorkCount() {
    let states: [(String, Bool, Bool)] = [
      ("starting", true, true), ("running", true, true), ("stopping", true, true),
      ("unavailable", true, false), ("waiting", false, false), ("needs-you", false, false),
      ("saving", false, false), ("failed", false, false), ("unexpected", false, false),
      ("idle", false, false), ("coordinator", false, false)
    ]
    for (state, listed, counted) in states {
      let found = roster([identity("a", .string(state))])
      XCTAssertEqual(found.workers.count, listed ? 1 : 0, state)
      XCTAssertEqual(found.running, counted ? 1 : 0, state)
      XCTAssertEqual(found.isVisible, counted, state)
    }
    for kind in ["agent", "command", "workflow", "monitor", "unknown", "later"] {
      XCTAssertTrue(roster([identity("a", "running", kind: .string(kind))]).workers.isEmpty, kind)
    }
    // An older host sends no kind.
    XCTAssertEqual(roster([identity("a", "running", kind: .null)]).running, 1)
  }

  func testTerminalAndChatWorkersJoinByDispatch() throws {
    let found = roster(
      [identity("chat", "running"), identity("tui", "running"), identity("paged", "starting")],
      [entry("tui", "running", started: 20), entry("chat", "running", started: 10)],
      [
        place("chat", ["chatSessionId": "s1", "worktreeId": "w"]),
        place("tui", ["paneKey": "tab:leaf", "host": "remote", "hostEnvironmentId": "env"]),
        place("paged", ["startedAt": 30, "progressNote": "Reading"]),
        // Open but resting on a question. The dock leaves it out, so its `working` counts for nothing.
        place("asks", ["pendingQuestion": true])
      ])
    XCTAssertEqual(found.workers.map(\.id), ["chat", "tui", "paged"])
    XCTAssertEqual(found.workers.map(\.surface), [.chat, .terminal, nil])
    XCTAssertEqual(found.workers.map(\.title), ["Task chat", "Task tui", "Listed paged"])
    XCTAssertEqual(found.workers[0].chatSessionId, "s1")
    XCTAssertEqual(found.workers[1].environmentId, "env")
    XCTAssertEqual(found.workers[2].note, "Reading")
    XCTAssertEqual(found.workers[2].name, "Worker")
    XCTAssertEqual(found.workers[0].link?.address, "dispatch:chat")
    XCTAssertEqual(found.badge, "3")
  }

  func testRowsKeepTheirPlaceAndCountOnce() {
    let entries = [entry("a", "running", started: 2), entry("b", "running", started: 1)]
    let before = roster(
      [identity("a", "running"), identity("b", "running"), identity("b", "running")], entries)
    let after = roster([identity("a", "stopping"), identity("b", "unavailable")], entries)
    XCTAssertEqual(before.workers.map(\.id), ["b", "a"])
    XCTAssertEqual(after.workers.map(\.id), ["b", "a"])
    XCTAssertEqual(before.running, 2)
    XCTAssertEqual(after.running, 1)
    XCTAssertEqual(roster([], entries).running, 2)
  }

  func testTheNumberHidesAtZeroAndStopsAtNinetyNine() {
    XCTAssertNil(ChatWorkerRoster.empty.badge)
    XCTAssertNil(ChatWorkerRoster.badge(0))
    XCTAssertEqual(ChatWorkerRoster.badge(99), "99")
    XCTAssertEqual(ChatWorkerRoster.badge(100), "99+")
  }

  func testKeepOpenCountsDownToTheHostsTime() async throws {
    let end = "2026-12-22T14:40:12.000Z"
    let transport = CompanionRPCFixture([
      "orchestration.workerAutoClose": [
        ["autoClose": ["kept": false, "closesAt": .string(end)]],
        ["autoClose": ["kept": false, "closesAt": .null]], ["autoClose": .null], [:]
      ],
      "orchestration.workerKeepOpen": [["autoClose": ["kept": true]]]
    ])
    let client = WorkerClient(transport)
    let closing = try await client.closing(.session("s1"))
    let time = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T14:40:12Z"))
    XCTAssertEqual(closing, .at(time))
    XCTAssertEqual(closing.countdown(at: time.addingTimeInterval(-105.5)), "1:46")
    XCTAssertEqual(closing.countdown(at: time.addingTimeInterval(-9)), "0:09")
    XCTAssertEqual(closing.countdown(at: time.addingTimeInterval(5)), "0:00")
    XCTAssertEqual(closing.pollInterval, .seconds(15))
    let working = try await client.closing(.pane("p"))
    XCTAssertEqual(working, .whenDone)
    XCTAssertNil(working.countdown())
    let never = try await client.closing(.terminal("term_1"))
    XCTAssertEqual(never, .never)
    XCTAssertEqual(never.pollInterval, .seconds(60))
    let older = try await client.closing(.terminal("term_1"))
    XCTAssertEqual(older, .never)
    let kept = try await client.keepOpen(.session("s1"))
    XCTAssertEqual(kept, .kept)
    let calls = await transport.calls
    XCTAssertEqual(
      calls.map(\.params),
      [
        ["sessionId": "s1"], ["paneKey": "p"], ["terminal": "term_1"], ["terminal": "term_1"],
        ["sessionId": "s1", "keep": true]
      ])
  }

  func testOpeningAsksTheHostWithoutMovingOrca() async throws {
    let transport = CompanionRPCFixture([
      "orchestration.partyLocation": [["location": .null, "lost": "terminal"]],
      "orchestration.partyOpen": [["location": ["kind": "terminal", "handle": "term_2"]]]
    ])
    let client = WorkerClient(transport)
    let link = try XCTUnwrap(WorkerLink(dispatch: "ctx_1"))
    let lost = try await client.location(link)
    XCTAssertEqual(lost, .lost(kind: "terminal", pairedServer: nil))
    let opened = try await client.reopen(link)
    XCTAssertEqual(opened, .terminal(handle: "term_2", environment: nil))
    let calls = await transport.calls
    XCTAssertEqual(calls.map(\.params), [["address": "dispatch:ctx_1"], ["address": "dispatch:ctx_1"]])
  }

  func testARecordReadsAsAChatOrATerminal() async throws {
    let transport = CompanionRPCFixture([
      "orchestration.workerRead": [
        [
          "dispatchId": "ctx_1", "source": "transcript", "provider": "codex", "cursor": "c2",
          "transcript": [
            "messages": [
              [
                "id": "m1", "role": "user", "timestamp": 10,
                "blocks": [["type": "text", "text": "Profile it"]]
              ],
              [
                "id": "m2", "role": "assistant", "timestamp": .null,
                "blocks": [
                  ["type": "tool-call", "name": "Bash", "input": ["command": "make"]],
                  ["type": "text", "text": "Done."]
                ]
              ]
            ], "nextCursor": "c1", "limited": true, "returnedMessageCount": 2
          ], "status": ["worker": "succeeded", "terminal": "exited"], "archived": true, "warnings": []
        ],
        [
          "dispatchId": "ctx_1", "source": "terminal", "cursor": .null,
          "terminal": [
            "handle": "h", "status": "exited", "tail": ["$ make", "ok"], "truncated": false,
            "nextCursor": "n"
          ], "fallbackReason": "transcript_missing", "warnings": ["Old output"]
        ],
        ["dispatchId": "ctx_other", "source": "terminal", "terminal": ["tail": []]]
      ]
    ])
    let client = WorkerClient(transport)
    let chat = try await client.record("ctx_1")
    guard case .chat(let items) = chat.content else { return XCTFail("Not a chat") }
    XCTAssertEqual(items.map(\.itemId), ["m1", "m2"])
    XCTAssertEqual(items[1].fragments.count, 2)
    XCTAssertEqual(chat.cursor, "c2")
    XCTAssertTrue(chat.isPartial)
    let screen = try await client.record("ctx_1", after: "c2")
    XCTAssertEqual(screen.content, .terminal(["$ make", "ok"]))
    XCTAssertEqual(screen.warnings, ["Old output"])
    XCTAssertEqual(screen.cursor, "n")
    do {
      _ = try await client.record("ctx_1")
      XCTFail("Another Worker's record was accepted")
    } catch OrcaRpcError.invalidResponse {}
    let calls = await transport.calls
    XCTAssertEqual(calls[1].params, ["dispatch": "ctx_1", "source": "auto", "limit": 200, "cursor": "c2"])
  }

  // MARK: - Every host

  private func fleet(_ dispatch: String, _ change: [String: JSONValue] = [:], stage: JSONValue = "working")
    -> JSONValue
  {
    let row: [String: JSONValue] = [
      "dispatchId": .string(dispatch), "workerState": "running", "dispatchStatus": "dispatched",
      "agentTerminalHandle": "term_1",
      "projection": [
        "stage": ["activity": stage], "liveness": ["verdict": "live"], "attention": ["categories": []]
      ]
    ]
    return .object(row.merging(change) { _, new in new })
  }

  private func count(_ rows: [JSONValue]) async throws -> [Bool] {
    let transport = CompanionRPCFixture(["orchestration.workerList": [["workers": .array(rows)]]])
    return try await WorkerClient(transport).fleet().map(\.isRunning)
  }

  func testTheFleetCountsLiveWorkersThatWaitForNobody() async throws {
    func projection(
      _ activity: JSONValue = "working", _ verdict: JSONValue = "live", asks: JSONValue = [],
      wait: JSONValue = .null
    ) -> [String: JSONValue] {
      [
        "projection": [
          "stage": ["activity": activity, "backgroundWait": wait], "liveness": ["verdict": verdict],
          "attention": ["categories": asks]
        ]
      ]
    }
    let working = try await count([
      fleet("a"), fleet("b", stage: "unknown"), fleet("c", ["dispatchStatus": "pending"]),
      fleet("d", projection(asks: ["guidance"]))
    ])
    XCTAssertEqual(working, [true, true, true, true])
    let resting = try await count([
      fleet("a", ["workerState": "succeeded"]), fleet("b", ["workerState": "abandoned"]),
      fleet("c", ["dispatchStatus": "completed"]), fleet("d", projection("working", "unverifiable")),
      fleet("e", projection("working", "exited")), fleet("f", projection("blocked")),
      fleet("g", projection("waiting")), fleet("h", projection("done")),
      fleet("i", projection(asks: ["input"])), fleet("j", projection(asks: ["approval"])),
      fleet("k", projection(wait: ["since": 1, "commands": ["make"]])), fleet("l", ["projection": .null])
    ])
    XCTAssertEqual(resting, Array(repeating: false, count: 12))
  }

  func testALongFleetAlsoReadsOlderTerminals() async throws {
    let transport = CompanionRPCFixture([
      "orchestration.workerList": [
        ["workers": [fleet("new")], "page": ["hasMore": true]],
        ["workers": [fleet("new"), fleet("old")], "page": ["hasMore": true]]
      ]
    ])
    let rows = try await WorkerClient(transport).fleet()
    XCTAssertEqual(rows.map(\.dispatchId), ["new", "old"])
    let calls = await transport.calls
    XCTAssertEqual(
      calls.map(\.params),
      [
        ["paginate": true, "limit": 100], ["terminalState": "active", "paginate": true, "limit": 100]
      ])
  }

  func testADispatchKnownToTwoHostsCountsWhereItRuns() async throws {
    let asker = CompanionRPCFixture([
      "orchestration.workerList": [["workers": [fleet("a", ["projection": .null]), fleet("b")]]]
    ])
    let runner = CompanionRPCFixture([
      "orchestration.workerList": [
        ["workers": [fleet("a", ["agentTerminalHandle": "structworker_1"]), fleet("b", stage: "done")]]
      ]
    ])
    let merged = try await FleetWorker.merge([
      WorkerClient(asker).fleet(), WorkerClient(runner).fleet()
    ])
    XCTAssertEqual(merged.map(\.dispatchId), ["a", "b"])
    XCTAssertEqual(merged.map(\.isRunning), [true, true])
    XCTAssertEqual(merged.map(\.isChat), [true, false])
  }
}
