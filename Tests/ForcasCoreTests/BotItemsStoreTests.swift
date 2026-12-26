import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// A host with one Bot's items. It records one comment per request, as Orca does.
final class ItemsHost: Sendable {
  struct State: Sendable {
    var items: [String: JSONValue] = [:]
    var events: [String: [JSONValue]] = [:]
    var older: JSONValue?
    var comments: [[String: JSONValue]] = []
    var recorded: [String: String] = [:]
    var losesAnswer = false
    var refusal: String?
  }

  let peer = MockWebSocketTransport()
  let state = OSAllocatedUnfairLock(initialState: State())

  static func item(
    _ number: Int, _ status: String, at hours: Double, _ more: [String: JSONValue] = [:]
  ) -> JSONValue {
    let base: [String: JSONValue] = [
      "uid": .string("u\(number)"), "number": .int(Int64(number)), "title": .string("Item \(number)"),
      "status": .string(status), "lastActivityAt": .double(hours * 3_600_000)
    ]
    return .object(base.merging(more) { $1 })
  }

  static func asking(_ number: Int, _ event: String, _ replies: [String] = ["Now", "Friday"]) -> JSONValue {
    item(
      number, "needs_you", at: 9,
      [
        "waitingAsk": .string(event), "lastEventId": .string(event), "othersLastEventId": .string(event),
        "question": [
          "eventId": .string(event), "text": "When?",
          "decisions": [
            ["question": "When?", "replies": .array(replies.map { ["label": .string($0)] })]
          ]
        ]
      ])
  }

  init(_ items: JSONValue...) async {
    for item in items { put(item) }
    let state = state
    await peer.on("bots.items.owner.list") { params in
      state.withLock { state in
        if params?["closedOnly"] == true { return state.older ?? ["items": []] }
        let wanted = params?["uids"]?.stringArrayValue
        let rows = state.items.filter { wanted?.contains($0.key) ?? true }.map(\.value)
        var counts: [String: Int64] = [:]
        for row in state.items.values { counts[row["status"]?.stringValue ?? "", default: 0] += 1 }
        var page: [String: JSONValue] = [
          "items": .array(rows), "counts": .object(counts.mapValues(JSONValue.int)), "seenEventId": "e10"
        ]
        if wanted == nil, state.older != nil { page["nextClosedCursor"] = "page-2" }
        return .object(page)
      }
    }
    await peer.on("bots.items.owner.show") { params in
      try state.withLock { state in
        let uid = params?["item"]?.stringValue ?? ""
        guard let item = state.items[uid] else {
          throw OrcaRpcError.rpcError(code: "not_found", message: "No such item", refusal: nil)
        }
        return ["item": item, "events": .array(state.events[uid] ?? [])]
      }
    }
    await peer.on("bots.items.owner.comment") { params in
      try state.withLock { state in
        let params = params ?? [:]
        state.comments.append(params)
        if let refusal = state.refusal {
          throw OrcaRpcError.rpcError(code: refusal, message: refusal, refusal: nil)
        }
        let uid = params["item"]?.stringValue ?? ""
        let request = params["requestId"]?.stringValue
        if let event = request.flatMap({ state.recorded[$0] }) { return ["eventId": .string(event)] }
        if let request { state.recorded[request] = "e90" }
        state.items[uid] = Self.item(1, "working", at: 10, ["lastEventId": "e91"])
        state.events[uid, default: []].append([
          "id": "e90", "kind": "commented", "actor": ["kind": "owner"], "at": 36_000_000,
          "data": ["text": params["text"] ?? "", "answers": params["questionId"] ?? ""]
        ])
        if state.losesAnswer { throw OrcaRpcError.timeout }
        return ["eventId": "e90"]
      }
    }
  }

  func put(_ item: JSONValue) {
    let uid = item["uid"]?.stringValue ?? ""
    state.withLock { $0.items[uid] = item }
  }

  func delete(_ uid: String) { state.withLock { $0.items[uid] = nil } }

  var comments: [[String: JSONValue]] { state.withLock { $0.comments } }

  func params(_ method: String) async -> [[String: JSONValue]] {
    await peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  func lists() async -> [[String: JSONValue]] { await params("bots.items.owner.list") }
}

@MainActor
final class BotItemsStoreTests: XCTestCase {
  private nonisolated static let answers = BotItemAccess.answers(namesRequest: true, skips: true)

  private func store(_ host: ItemsHost, _ access: BotItemAccess = answers) -> BotItemsStore {
    BotItemsStore(settle: .milliseconds(5)) { .init(client: host.peer, access: access) }
  }

  private func numbers(_ rows: [BotItemRow]) -> [Int] { rows.map(\.item.number) }

  private func notice(_ uids: String...) -> OrcaBotChange {
    OrcaBotChange([
      "kinds": ["items"], "botIds": ["b"], "namesItems": true,
      "itemUids": ["b": .array(uids.map(JSONValue.string))]
    ])
  }

  private func settled(_ store: BotItemsStore) async throws {
    // Longer than the wait that gathers notices.
    try await Task.sleep(for: .milliseconds(40))
    try await until { store.reading("b") == .idle }
  }

  // MARK: - The list

  func testOpenItemsAreListedByStatusThenActivity() throws {
    let now = Date(timeIntervalSince1970: 20 * 3600)
    let rows = [
      ItemsHost.item(1, "planned", at: 9), ItemsHost.item(2, "working", at: 3),
      ItemsHost.item(3, "working", at: 8), ItemsHost.item(4, "needs_you", at: 1),
      ItemsHost.item(5, "waiting", at: 2), ItemsHost.item(6, "done", at: 10),
      ItemsHost.item(7, "canceled", at: 11),
      ItemsHost.item(8, "needs_you", at: 12, ["snoozedUntil": .double(30 * 3_600_000)]),
      // Back from a snooze, so it counts from then.
      ItemsHost.item(9, "working", at: 1, ["snoozedUntil": .double(10 * 3_600_000)])
    ]
    let board = BotItemBoard(
      rows.compactMap(BotItem.init), counts: [.done: 40, .needsYou: 2, .working: 3], hasMoreClosed: true,
      isUnread: { $0.number == 3 }, now: now)
    XCTAssertEqual(numbers(board.open), [4, 9, 3, 2, 5, 1])
    XCTAssertEqual(numbers(board.all), [4, 9, 3, 2, 5, 1, 8, 7, 6])
    XCTAssertEqual(board.total, 45)
    XCTAssertEqual(board.open.filter(\.isUnread).map(\.item.number), [3])
    XCTAssertEqual(board.all.filter(\.isSnoozed).map(\.item.number), [8])
  }

  func testALineCountsWorkersOnceAndNamesTheNewestPullRequest() throws {
    let raw = ItemsHost.item(
      1, "waiting", at: 1,
      [
        "wait": ["text": "CI"],
        "links": [
          ["kind": "dispatch", "ref": "ctx_1", "latest": "ctx_3", "state": "working"],
          ["kind": "dispatch", "ref": "ctx_3", "state": "working"],
          ["kind": "dispatch", "ref": "ctx_4", "state": "working"],
          ["kind": "dispatch", "ref": "ctx_5", "state": "unknown"],
          ["kind": "pr", "ref": "acme/app#41"],
          ["kind": "url", "ref": "https://github.com/acme/app/pull/45/files"],
          ["kind": "pr", "ref": "ACME/app#41"]
        ]
      ])
    let item = try XCTUnwrap(BotItem(raw))
    let row = BotItemRow(item, unread: false, now: Date(timeIntervalSince1970: 3600 + 720))
    XCTAssertEqual(row.workers, 2)
    XCTAssertEqual(row.facts, ["2 workers", "PR #41"])
    XCTAssertEqual(row.wait, "CI")
    XCTAssertEqual(row.age(at: Date(timeIntervalSince1970: 3600 + 720)), "12m")
    XCTAssertEqual(BotItemRow.age(Date(timeIntervalSince1970: 0), at: Date(timeIntervalSince1970: 30)), "now")
    XCTAssertEqual(
      BotItemRow.age(Date(timeIntervalSince1970: 0), at: Date(timeIntervalSince1970: 3 * 86_400)), "3d")
  }

  func testAPageShowsEveryLinkOnceAndItsActivityNewestFirst() async throws {
    let host = await ItemsHost(
      ItemsHost.item(
        1, "needs_you", at: 5,
        [
          "doneMeans": "It ships", "waitingAsk": "e5",
          "question": ["eventId": "e5", "text": "When?"],
          "links": [
            ["kind": "file", "ref": "notes/plan.md:3"],
            [
              "kind": "dispatch", "ref": "ctx_1", "title": "Tests", "state": "completed",
              "startedAt": 3_000_000, "settledAt": 4_000_000
            ],
            ["kind": "dispatch", "ref": "ctx_2", "title": "Lost", "state": "failed", "neverStarted": true],
            ["kind": "pr", "ref": "acme/app#45"], ["kind": "pr", "ref": "acme/site#2"],
            ["kind": "pr", "ref": "acme/app#46"], ["kind": "url", "ref": "https://www.example.test/a"],
            ["kind": "automation", "ref": "a1"]
          ]
        ]))
    host.state.withLock {
      $0.events["u1"] = [
        [
          "id": "e1", "kind": "made", "actor": ["kind": "owner"], "at": 1_000_000,
          "data": ["title": "Item 1", "status": "planned"]
        ],
        [
          "id": "e2", "kind": "linked", "actor": ["kind": "bot"], "at": 2_000_000,
          "data": ["links": ["pr:acme/app#45", "dispatch:ctx_1", "file:notes/plan.md"]]
        ],
        [
          "id": "e3", "kind": "linked", "actor": ["kind": "bot"], "at": 2_500_000,
          "data": ["links": ["dispatch:ctx_1"]]
        ],
        [
          "id": "e4", "kind": "status", "actor": ["kind": "bot"], "at": 4_500_000,
          "data": ["from": "planned", "to": "working", "note": "On it"]
        ],
        [
          "id": "e5", "kind": "commented", "actor": ["kind": "bot"], "at": 5_000_000,
          "data": ["text": "When?"]
        ],
        [
          "id": "e6", "kind": "status", "actor": ["kind": "bot"], "at": 5_000_000,
          "data": ["from": "working", "to": "needs_you"]
        ]
      ]
    }
    let items = store(host)
    items.setPane(.items, of: "b")
    items.watch("b")
    items.open("u1", of: "b")
    try await until { items.page(of: "u1") != nil }
    let page = try XCTUnwrap(items.page(of: "u1"))
    XCTAssertEqual(page.item.doneMeans, "It ships")
    XCTAssertEqual(page.question?.eventId, "e5")
    XCTAssertEqual(
      page.chips.map(\.title),
      ["Tests", "Lost", "#45", "acme/site#2", "#46", "plan.md:3", "example.test"])
    XCTAssertEqual(page.chips.map(\.isEnabled), [true, false, true, true, true, true, true])
    XCTAssertEqual(
      page.activity.map(\.content),
      [
        .moved(.working, note: "On it"), .worker(title: "Tests", finished: .completed),
        .worker(title: "Tests", finished: nil), .linked(["PR #45", "plan.md"]), .added(.you)
      ])
  }

  // MARK: - Reading

  func testNothingIsReadUntilSomeoneLooks() async throws {
    let host = await ItemsHost(ItemsHost.item(1, "working", at: 1), ItemsHost.item(2, "planned", at: 2))
    let items = store(host)
    items.changed(OrcaBotChange([:]))
    items.connected()
    try await Task.sleep(for: .milliseconds(30))
    let early = await host.lists()
    XCTAssertTrue(early.isEmpty)
    XCTAssertNil(items.board(of: "b"))

    items.watch("b")
    try await until { items.board(of: "b") != nil }
    let first = await host.lists()
    XCTAssertEqual(first, [["botId": "b", "summary": true]])

    items.watch(nil)
    host.put(ItemsHost.item(2, "done", at: 3))
    items.changed(notice("u2"))
    items.changed(notice("u3"))
    try await Task.sleep(for: .milliseconds(30))
    let closed = await host.lists()
    XCTAssertEqual(closed.count, 1)
    XCTAssertEqual(numbers(items.board(of: "b")?.open ?? []), [1, 2])

    items.watch("b")
    try await until { items.board(of: "b")?.open.count == 1 }
    let last = await host.lists()
    XCTAssertEqual(last.count, 2)
    XCTAssertEqual(last.last?["uids"], ["u2", "u3"])
  }

  func testNoticesThatComeTogetherAreReadTogether() async throws {
    let linked: JSONValue = ["links": [["kind": "dispatch", "ref": "ctx_1", "state": "working"]]]
    let host = await ItemsHost(
      ItemsHost.item(1, "working", at: 1), ItemsHost.item(2, "working", at: 2, linked.objectValue ?? [:]),
      ItemsHost.item(3, "planned", at: 3))
    let items = store(host)
    items.watch("b")
    try await until { items.board(of: "b") != nil }
    for uid in ["u1", "u3", "u1"] { items.changed(notice(uid)) }
    items.changed(OrcaBotChange(["kinds": ["workers"], "botIds": ["b"], "namesItems": true]))
    items.changed(OrcaBotChange(["kinds": ["status"], "botIds": ["b"]]))
    try await settled(items)
    let calls = await host.lists()
    XCTAssertEqual(calls.count, 2)
    XCTAssertEqual(calls.last?["uids"], ["u1", "u2", "u3"])

    items.changed(OrcaBotChange(["kinds": ["items"], "botIds": ["b"]]))
    try await settled(items)
    let whole = await host.lists()
    XCTAssertEqual(whole.count, 3)
    XCTAssertNil(whole.last?["uids"])
  }

  func testOlderClosedItemsStayWhenTheListIsReadAgain() async throws {
    let host = await ItemsHost(ItemsHost.item(1, "working", at: 9), ItemsHost.item(2, "done", at: 8))
    host.state.withLock {
      $0.older = [
        "items": [ItemsHost.item(3, "done", at: 4), ItemsHost.item(4, "canceled", at: 3)],
        "nextClosedCursor": "page-3"
      ]
    }
    let items = store(host)
    items.watch("b")
    try await until { items.board(of: "b")?.hasMoreClosed == true }
    await items.readOlder("b")
    XCTAssertEqual(numbers(items.board(of: "b")?.all ?? []), [1, 2, 3, 4])
    let page = await host.lists().last
    XCTAssertEqual(page?["closedCursor"], "page-2")
    XCTAssertEqual(page?["closedOnly"], true)

    items.changed(OrcaBotChange([:]))
    try await settled(items)
    XCTAssertEqual(numbers(items.board(of: "b")?.all ?? []), [1, 2, 3, 4])
    await items.readOlder("b")
    let next = await host.lists().last
    XCTAssertEqual(next?["closedCursor"], "page-3")
  }

  func testAFailedReadKeepsTheListAndARetryReadsWhatWasMissed() async throws {
    let host = await ItemsHost(ItemsHost.item(1, "working", at: 1))
    let items = store(host)
    items.watch("b")
    try await until { items.board(of: "b") != nil }
    await host.peer.on("bots.items.owner.list") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "Database is locked", refusal: nil)
    }
    items.changed(notice("u1"))
    try await until { items.reading("b") == .failed("Database is locked") }
    XCTAssertEqual(numbers(items.board(of: "b")?.open ?? []), [1])
    await host.peer.on("bots.items.owner.list") { _ in ["items": [ItemsHost.item(1, "done", at: 1)]] }
    items.retry()
    try await until { items.board(of: "b")?.open.isEmpty == true }
    let last = await host.lists().last
    XCTAssertEqual(last?["uids"], ["u1"])
  }

  func testAnItemIsUnreadUntilItsPageWasOpen() async throws {
    let host = await ItemsHost(
      ItemsHost.item(1, "working", at: 1, ["lastEventId": "e12", "othersLastEventId": "e12"]),
      ItemsHost.item(2, "working", at: 2, ["lastEventId": "e9", "othersLastEventId": "e9"]))
    let items = store(host)
    items.watch("b")
    try await until { items.board(of: "b") != nil }
    XCTAssertEqual(items.board(of: "b")?.open.filter(\.isUnread).map(\.item.number), [1])
    items.open("u1", of: "b")
    try await until { items.page(of: "u1") != nil }
    XCTAssertEqual(items.board(of: "b")?.open.filter(\.isUnread).count, 0)
  }

  func testADeletedItemGivesWayToTheList() async throws {
    let host = await ItemsHost(ItemsHost.item(1, "working", at: 1), ItemsHost.item(2, "working", at: 2))
    let items = store(host)
    items.watch("b")
    items.open("u1", of: "b")
    try await until { items.page(of: "u1") != nil && items.board(of: "b") != nil }
    host.delete("u1")
    items.changed(notice("u1"))
    try await until { items.openItem(of: "b") == nil }
    XCTAssertNil(items.page(of: "u1"))
    try await until { numbers(items.board(of: "b")?.open ?? []) == [2] }
  }

  func testAnotherHostStartsFromNothing() async throws {
    let host = await ItemsHost(ItemsHost.item(1, "working", at: 1))
    let items = store(host)
    await items.prepare()
    XCTAssertEqual(items.access, Self.answers)
    items.setPane(.items, of: "b")
    items.watch("b")
    try await until { items.board(of: "b") != nil }
    items.disconnected()
    XCTAssertNotNil(items.board(of: "b"))
    items.forget()
    XCTAssertNil(items.board(of: "b"))
    XCTAssertEqual(items.access, .hidden)
    XCTAssertEqual(items.pane(of: "b"), .files)
  }

  // MARK: - Answering

  private func question(_ items: BotItemsStore) async throws -> BotItemQuestion {
    items.watch("b")
    items.open("u1", of: "b")
    try await until { items.page(of: "u1")?.question != nil }
    return try XCTUnwrap(items.page(of: "u1")?.question)
  }

  func testAnAnswerNamesItsQuestionAndShowsOnlyOnceTheHostHasIt() async throws {
    let host = await ItemsHost(ItemsHost.asking(1, "e41"))
    let items = store(host)
    let question = try await question(items)
    XCTAssertNil(items.answer(to: question, of: "u1"))
    await items.send([.init(picks: [1])], to: question, of: "u1")
    XCTAssertEqual(host.comments.count, 1)
    let sent = try XCTUnwrap(host.comments.first)
    XCTAssertEqual(sent["text"], "Friday")
    XCTAssertEqual(sent["questionId"], "e41")
    XCTAssertEqual(sent["requestId"]?.stringValue?.hasPrefix("forcas:e41:"), true)
    XCTAssertEqual(items.answer(to: question, of: "u1"), .sent)
    XCTAssertNil(items.page(of: "u1")?.question)
    XCTAssertEqual(items.page(of: "u1")?.item.status, .working)
    // A second tap changes nothing.
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(host.comments.count, 1)
  }

  func testAnAnswerWhoseReplyWasLostIsNotGivenTwice() async throws {
    let host = await ItemsHost(ItemsHost.asking(1, "e41"))
    let items = store(host)
    let question = try await question(items)
    // It never reached the host.
    host.state.withLock { $0.refusal = "runtime_error" }
    await items.send([.init(reply: "Tomorrow")], to: question, of: "u1")
    XCTAssertEqual(
      items.answer(to: question, of: "u1"), .failed(.unsent(nil)), "a bare code explains nothing")
    // It did, and only the reply was lost.
    host.state.withLock {
      $0.refusal = nil
      $0.losesAnswer = true
    }
    await items.send([.init(reply: "Tomorrow")], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .failed(.unsent(nil)))
    XCTAssertEqual(Set(host.comments.compactMap { $0["requestId"] }).count, 1)
    // The next try reads the item first, and finds the answer there.
    host.state.withLock { $0.losesAnswer = false }
    await items.send([.init(reply: "Tomorrow")], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .sent)
    XCTAssertEqual(host.comments.count, 2)
  }

  func testAQuestionThatMovedOnTakesNoAnswer() async throws {
    let host = await ItemsHost(ItemsHost.asking(1, "e41"))
    let items = store(host)
    let question = try await question(items)
    host.put(ItemsHost.asking(1, "e55"))
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .failed(.changed))
    XCTAssertEqual(items.page(of: "u1")?.question?.eventId, "e55")
    // The same comment, edited to offer something else.
    let next = try XCTUnwrap(items.page(of: "u1")?.question)
    host.put(ItemsHost.asking(1, "e55", ["Never", "Now"]))
    await items.send([.init(picks: [0])], to: next, of: "u1")
    XCTAssertEqual(items.answer(to: next, of: "u1"), .failed(.changed))
    XCTAssertTrue(host.comments.isEmpty)
    items.dismissProblem(with: next, of: "u1")
    XCTAssertNil(items.answer(to: next, of: "u1"))
  }

  func testTheHostsRefusalIsShownAndTheItemReadAgain() async throws {
    for (code, problem) in [
      ("item_changed", BotItemAnswerStatus.Problem.changed), ("item_closed", .closed)
    ] {
      let host = await ItemsHost(ItemsHost.asking(1, "e41"))
      let items = store(host)
      let question = try await question(items)
      host.state.withLock { $0.refusal = code }
      let before = await host.params("bots.items.owner.show").count
      await items.send([.init(picks: [0])], to: question, of: "u1")
      XCTAssertEqual(items.answer(to: question, of: "u1"), .failed(problem))
      let after = await host.params("bots.items.owner.show").count
      XCTAssertEqual(after - before, 2)
    }
  }

  func testClosedAndDeletedItemsTakeNoAnswer() async throws {
    let host = await ItemsHost(ItemsHost.asking(1, "e41"))
    let items = store(host)
    let question = try await question(items)
    host.put(ItemsHost.item(1, "done", at: 9))
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .failed(.closed))
    host.delete("u1")
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .failed(.missing))
    XCTAssertNil(items.openItem(of: "b"))
    XCTAssertTrue(host.comments.isEmpty)
  }

  func testAnOlderHostGetsNoFieldItWouldRefuse() async throws {
    let host = await ItemsHost(ItemsHost.asking(1, "e41"))
    let items = store(host, .answers(namesRequest: false, skips: false))
    let question = try await question(items)
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(host.comments, [["item": "u1", "text": "Now", "questionId": "e41"]])
    XCTAssertEqual(items.answer(to: question, of: "u1"), .sent)

    let old = await ItemsHost(ItemsHost.asking(1, "e41"))
    let readOnly = store(old, .readOnly)
    let asked = try await self.question(readOnly)
    await readOnly.send([.init(picks: [0])], to: asked, of: "u1")
    XCTAssertEqual(readOnly.answer(to: asked, of: "u1"), .failed(.needsUpdate))
    XCTAssertTrue(old.comments.isEmpty)
  }

  func testWithoutAPairedConnectionAnAnswerWaits() async throws {
    let host = await ItemsHost(ItemsHost.asking(1, "e41"))
    let isLive = OSAllocatedUnfairLock(initialState: true)
    let items = BotItemsStore(settle: .milliseconds(5)) {
      isLive.withLock { $0 } ? .init(client: host.peer, access: Self.answers) : nil
    }
    let question = try await question(items)
    isLive.withLock { $0 = false }
    items.disconnected()
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .failed(.offline))
    XCTAssertTrue(host.comments.isEmpty)
    // What was asked stays on screen, and the same answer goes out once the host is back.
    XCTAssertEqual(items.page(of: "u1")?.question, question)
    isLive.withLock { $0 = true }
    items.connected()
    await items.send([.init(picks: [0])], to: question, of: "u1")
    XCTAssertEqual(items.answer(to: question, of: "u1"), .sent)
  }

  // MARK: - Sections, search and status mutations

  func testBoardGroupsItemsIntoPrioritySectionsAndMatchesSearchQueries() throws {
    let now = Date(timeIntervalSince1970: 20 * 3600)
    let rows = [
      ItemsHost.item(1, "planned", at: 9),
      ItemsHost.item(
        2, "working", at: 8,
        [
          "title": "Keep the transcript in place",
          "links": [
            [
              "kind": "dispatch", "ref": "ctx_1", "title": "Fix anchor", "state": "working", "agent": "claude"
            ],
            ["kind": "pr", "ref": "acme/app#45"]
          ]
        ]),
      ItemsHost.item(
        3, "waiting", at: 7,
        ["title": "Publish build", "wait": ["text": "CI"], "links": [["kind": "pr", "ref": "acme/app#41"]]]),
      ItemsHost.asking(4, "e5"),
      ItemsHost.item(5, "done", at: 10, ["title": "Match sidebar icons"]),
      ItemsHost.item(6, "planned", at: 11, ["snoozedUntil": .double(30 * 3_600_000)])
    ]
    let board = BotItemBoard(
      rows.compactMap(BotItem.init), counts: [.done: 1], hasMoreClosed: false,
      isUnread: { _ in false }, now: now)

    let openSections = board.sections(showingAll: false)
    XCTAssertEqual(openSections.map(\.id), [.needsYou, .working, .waiting, .planned])
    XCTAssertEqual(openSections.first?.isCollapsible, false)
    XCTAssertEqual(openSections.first?.rows.first?.questionPrompt, "When?")
    XCTAssertEqual(openSections[1].rows.first?.primaryWorker?.title, "Fix anchor")
    XCTAssertEqual(openSections[1].rows.first?.hasContextLine, true)
    XCTAssertEqual(openSections[3].rows.first?.hasContextLine, false)

    let allSections = board.sections(showingAll: true)
    XCTAssertEqual(allSections.map(\.id), [.needsYou, .working, .waiting, .planned, .snoozed, .closed])

    // Search spans both open and closed items and matches title, #number, wait text, PR and worker title.
    XCTAssertEqual(
      board.sections(showingAll: false, query: "sidebar").flatMap(\.rows).map(\.item.number), [5])
    XCTAssertEqual(board.sections(showingAll: false, query: "#45").flatMap(\.rows).map(\.item.number), [2])
    XCTAssertEqual(
      board.sections(showingAll: false, query: "Fix anchor").flatMap(\.rows).map(\.item.number), [2])
    XCTAssertEqual(board.sections(showingAll: false, query: "CI").flatMap(\.rows).map(\.item.number), [3])
    XCTAssertEqual(board.sections(showingAll: false, query: "#1").flatMap(\.rows).map(\.item.number), [1])
    XCTAssertEqual(
      board.sections(showingAll: false, query: "#4").flatMap(\.rows).map(\.item.number), [4, 2, 3])
  }

  func testSetStatusAndSnoozeUpdateTheBoardAndReportHostRefusals() async throws {
    let host = await ItemsHost(
      ItemsHost.item(1, "working", at: 9, ["othersLastEventId": "e12"]),
      ItemsHost.item(2, "planned", at: 8))
    let state = host.state
    await host.peer.on("bots.items.owner.status") { params in
      try state.withLock { state in
        if let refusal = state.refusal {
          throw OrcaRpcError.rpcError(code: refusal, message: "Item still has open work", refusal: nil)
        }
        guard let uid = params?["items"]?.arrayValue?.first?.stringValue,
          let next = params?["status"]?.stringValue
        else { throw OrcaRpcError.invalidResponse }
        state.items[uid] = ItemsHost.item(1, next, at: 10, ["othersLastEventId": "e13"])
        return ["items": [["uid": .string(uid), "eventId": "e13"]]]
      }
    }
    await host.peer.on("bots.items.owner.snooze") { params in
      state.withLock { state in
        let until = params?["until"]
        if let entry = params?["items"]?.arrayValue?.first, let uid = entry["item"]?.stringValue {
          var more: [String: JSONValue] = ["othersLastEventId": "e12"]
          if let until, until != .null { more["snoozedUntil"] = until }
          state.items[uid] = ItemsHost.item(1, "working", at: 9, more)
        }
        return ["items": []]
      }
    }

    let items = store(host)
    items.watch("b")
    try await until { items.board(of: "b") != nil }

    let future = Date().addingTimeInterval(3600)
    let snoozeProblem = await items.snooze("u1", othersLastEventId: "e12", until: future, bot: "b")
    XCTAssertNil(snoozeProblem)
    XCTAssertEqual(numbers(items.board(of: "b")?.open ?? []), [2])

    let unsnoozeProblem = await items.snooze("u1", othersLastEventId: "e12", until: nil, bot: "b")
    XCTAssertNil(unsnoozeProblem)
    XCTAssertEqual(numbers(items.board(of: "b")?.open ?? []), [1, 2])

    let doneProblem = await items.setStatus(.done, of: "u1", bot: "b")
    XCTAssertNil(doneProblem)
    XCTAssertEqual(numbers(items.board(of: "b")?.open ?? []), [2])
    XCTAssertEqual(items.board(of: "b")?.all.first(where: { $0.id == "u1" })?.item.status, .done)

    host.state.withLock { $0.refusal = "item_has_open_work" }
    let refusal = await items.setStatus(.canceled, of: "u2", bot: "b")
    XCTAssertEqual(refusal, "Item still has open work")
  }
}
