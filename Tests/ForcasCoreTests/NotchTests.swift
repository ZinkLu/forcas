import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

@MainActor
final class NotchTests: XCTestCase {
  private func bot(_ name: String, _ activity: CompanionActivity, _ stamp: Double) -> CompanionRow {
    .init(
      .bot(source: "r", bot: name, chat: nil), title: name, icon: .symbol("bot"), activity: activity,
      updated: stamp)
  }

  private func chat(_ id: String, _ activity: CompanionActivity, _ stamp: Double) -> CompanionRow {
    let key = OrcaWorkspace.Key(host: "local", worktree: "main")
    return .init(
      .worktree(source: "r", key: key, tab: .chat(id)), title: id, icon: .asset("claude"),
      activity: activity, updated: stamp)
  }

  private func titles(_ bots: [CompanionRow], _ waiting: [CompanionRow] = []) -> [String] {
    NotchContent.avatars(bots: bots, waiting: waiting).map(\.title)
  }

  func testAnOldBotThatNeedsYouKeepsAPlaceBesideNewerWork() {
    let busy = (1...4).map { bot("work\($0)", .working, Double(10 + $0)) }
    XCTAssertEqual(titles(busy + [bot("asks", .needsYou, 1)]), ["work4", "work3", "asks"])
  }

  func testWorkComesBeforeNewsAndTheNewestStandsInFront() {
    let bots = [
      bot("news", .unread, 9), bot("work", .working, 2), bot("asks", .needsYou, 5), bot("idle", .idle, 20)
    ]
    XCTAssertEqual(titles(bots), ["news", "asks", "work"])
    XCTAssertEqual(titles(bots + [bot("more", .working, 1)]), ["asks", "work", "more"])
  }

  func testAQuietNotchKeepsOnlyTheLatestBotWithoutAMark() {
    let quiet = NotchContent.avatars(bots: [bot("old", .idle, 1), bot("new", .idle, 2)])
    XCTAssertEqual(quiet.map(\.title), ["new"])
    XCTAssertEqual(quiet.map(\.activity), [.idle])
    XCTAssertEqual(titles([]), [])
  }

  func testAProjectGetsAnAvatarOnlyWhileOneOfItsChatsNeedsYou() {
    func snapshot(_ rows: [CompanionRow]) -> IndicatorSnapshot {
      let header = CompanionRow(
        .project(source: "r", id: "p"), title: "Site", icon: .project(icon: nil, color: "#336699"),
        activity: .working, updated: 90)
      return IndicatorSnapshot(
        bots: [.init(header: bot("reed", .working, 3))], projects: [.init(header: header, rows: rows)])
    }
    let busy = snapshot([chat("build", .working, 50), chat("done", .unread, 60)])
    XCTAssertEqual(busy.avatars.map(\.title), ["reed"])

    let asks = snapshot([
      chat("first", .needsYou, 5), chat("second", .needsYou, 7), chat("done", .unread, 60)
    ])
    XCTAssertEqual(asks.avatars.map(\.title), ["Site", "reed"])
    XCTAssertEqual(asks.avatars[0].id, chat("second", .needsYou, 7).id, "It opens the newest question")
    XCTAssertEqual(asks.avatars[0].icon, .project(icon: nil, color: "#336699"))
    XCTAssertEqual(asks.avatars[0].activity, .needsYou)
    XCTAssertEqual(asks.waitingCount, 2)

    let waiting = titles(
      (1...4).map { bot("work\($0)", .working, Double(10 + $0)) }, [chat("ask", .needsYou, 1)])
    XCTAssertEqual(waiting, ["work4", "work3", "ask"], "It ranks like a Bot that needs you")
  }

  func testABotsAvatarOpensTheChatThatAsksAndOtherwiseItsMainChat() {
    func row(_ chat: String, _ activity: CompanionActivity, _ stamp: Double) -> CompanionRow {
      .init(
        .bot(source: "r", bot: "reed", chat: chat), title: chat, icon: .asset("claude"),
        activity: activity, updated: stamp)
    }
    let rows = [row("a", .needsYou, 1), row("b", .needsYou, 2), row("c", .working, 9)]
    let asks = IndicatorSnapshot(bots: [.init(header: bot("reed", .needsYou, 3), rows: rows)], projects: [])
    XCTAssertEqual(asks.avatars.map(\.id), [rows[1].id])
    XCTAssertEqual(asks.avatars.map(\.updated), [9])
    let works = IndicatorSnapshot(
      bots: [.init(header: bot("reed", .working, 3), rows: [rows[2]])], projects: [])
    XCTAssertEqual(works.avatars.map(\.id), [.bot(source: "r", bot: "reed", chat: nil)])
  }

  private func account(_ name: String, _ percent: Int64) throws -> Subscription {
    let usage = try XCTUnwrap(
      OrcaAccountUsage.parse([
        "rateLimits": [
          "claude": ["provider": "claude", "status": "ok", "session": ["usedPercent": .int(percent)]]
        ]
      ]))
    return try XCTUnwrap(Subscription.merge([.init(id: name, label: name, accounts: usage)]).first)
  }

  func testAFullAccountFurtherDownTakesTheFourthRingOnlyFromAnEmptierOne() throws {
    func rings(_ usage: Int64...) throws -> [Int] {
      let cards = try usage.enumerated().map { try account("\($0.offset)", $0.element) }
      return NotchContent.rings(cards).map(\.percent)
    }
    XCTAssertEqual(try rings(1, 2, 3), [1, 2, 3])
    XCTAssertEqual(try rings(90, 10, 20, 30, 79), [90, 10, 20, 30], "79 is not almost used up")
    XCTAssertEqual(try rings(90, 10, 20, 30, 80), [90, 10, 20, 80])
    XCTAssertEqual(try rings(90, 10, 20, 85, 80), [90, 10, 20, 85], "The fourth is fuller still")
    XCTAssertEqual(try rings(90, 10, 20, 80, 80), [90, 10, 20, 80])
    XCTAssertEqual(try rings(0, 0, 0, 0, 81, 99, 95), [0, 0, 0, 99], "The fullest of them")
    XCTAssertEqual(try rings(), [])
  }

  func testTheSlotShowsThePreferredPageUnlessItIsEmpty() throws {
    func page(_ preferred: SlotPage, _ workers: Int, _ rings: Int) -> SlotPage? {
      .shown(preferred: preferred, workers: workers, rings: rings)
    }
    XCTAssertEqual(page(.workers, 2, 3), .workers)
    XCTAssertEqual(page(.usage, 2, 3), .usage)
    XCTAssertEqual(page(.workers, 0, 3), .usage)
    XCTAssertEqual(page(.usage, 2, 0), .workers)
    XCTAssertNil(page(.usage, 0, 0))

    let accounts = [try account("a", 10)]
    func content(workers: Int, shown: Bool) -> NotchContent {
      .init(avatars: [], workers: workers, usage: accounts, showsUsage: shown, preferred: .usage)
    }
    XCTAssertTrue(content(workers: 1, shown: true).canTurn)
    XCTAssertFalse(content(workers: 0, shown: true).canTurn)
    XCTAssertFalse(content(workers: 1, shown: false).canTurn)
    XCTAssertEqual(content(workers: 1, shown: false).page, .workers)
    XCTAssertEqual(content(workers: 1, shown: false).rings, [])
    XCTAssertNil(content(workers: 0, shown: false).page)
  }

  func testTurningThePageIsRememberedAndNeedsTwoPages() {
    let preferences = TestPreferences()
    preferences.save(true, key: "subscriptions.visible")
    let store = CompanionStore(preferences: preferences)
    store.turnSlot()
    XCTAssertEqual(store.slotPage, .workers, "There is nothing to turn to")
    preferences.save(true, key: "notch.usage")
    XCTAssertEqual(CompanionStore(preferences: preferences).slotPage, .usage)
  }

  func testOneGestureTurnsOnePage() {
    var pager = SlotPager()
    func scroll(_ dy: CGFloat, _ phase: SlotPager.Phase, at time: TimeInterval) -> Bool {
      pager.turns(dx: 0, dy: dy, phase: phase, precise: true, time: time)
    }
    XCTAssertFalse(scroll(10, .began, at: 0))
    XCTAssertFalse(scroll(13, .changed, at: 0.01))
    XCTAssertTrue(scroll(1, .changed, at: 0.02))
    XCTAssertFalse(scroll(200, .changed, at: 0.03), "Not again before the fingers lift")
    XCTAssertFalse(scroll(0, .ended, at: 0.04))
    XCTAssertFalse(scroll(200, .momentum, at: 0.05))
    XCTAssertFalse(scroll(-20, .began, at: 0.5))
    XCTAssertTrue(scroll(-4, .changed, at: 0.51), "Either way turns")
    XCTAssertFalse(scroll(0, .ended, at: 0.52))
    XCTAssertFalse(pager.turns(dx: 23, dy: 5, phase: .began, precise: true, time: 1))
    XCTAssertTrue(pager.turns(dx: 1, dy: 0, phase: .changed, precise: true, time: 1.01), "The longer axis")
  }

  func testAPlainWheelTurnsPerNotchAndASmoothOneAfterADistance() {
    var wheel = SlotPager()
    func notch(_ dy: CGFloat, at time: TimeInterval) -> Bool {
      wheel.turns(dx: 0, dy: dy, phase: .unphased, precise: false, time: time)
    }
    XCTAssertTrue(notch(1, at: 0))
    XCTAssertFalse(notch(1, at: 0.17))
    XCTAssertTrue(notch(-1, at: 0.18))
    XCTAssertFalse(notch(0, at: 9))

    var smooth = SlotPager()
    func glide(_ dy: CGFloat, at time: TimeInterval) -> Bool {
      smooth.turns(dx: 0, dy: dy, phase: .unphased, precise: true, time: time)
    }
    XCTAssertFalse(glide(23, at: 0))
    XCTAssertTrue(glide(1, at: 0.1))
    XCTAssertFalse(glide(90, at: 0.2))
    XCTAssertFalse(glide(23, at: 0.36), "A pause starts a new gesture")
    XCTAssertTrue(glide(1, at: 0.4))
  }
}

/// The number of Workers, from the hosts to the notch.
@MainActor
final class FleetWorkerTests: XCTestCase {
  private nonisolated static func row(
    _ id: String, handle: String = "term_1", activity: String = "working", asks: [JSONValue] = []
  ) -> JSONValue {
    [
      "dispatchId": .string(id), "agentTerminalHandle": .string(handle), "workerState": "started",
      "dispatchStatus": "dispatched",
      "projection": [
        "stage": ["activity": .string(activity)], "liveness": ["verdict": "live"],
        "attention": ["categories": .array(asks)]
      ]
    ]
  }

  private func serve(_ rows: JSONValue..., on server: PairedServer) async {
    let answer: JSONValue = ["workers": .array(rows)]
    await server.peer.on("orchestration.workerList") { _ in answer }
  }

  private func reads(_ server: PairedServer) async -> Int {
    await server.peer.calls.filter { $0.method == "orchestration.workerList" }.count
  }

  private func say(_ type: String, on server: PairedServer) async {
    await server.peer.emit(
      method: "runtime.clientEvents.subscribe", result: ["type": .string(type), "sessionId": "review-chat"])
  }

  func testWorkersOfEveryHostAreCountedOnceWhileNobodyLooks() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let foreign: JSONValue = ["dispatchId": "shared", "projection": .null]
    await rig.unix.on("orchestration.workerList") { _ in ["workers": [Self.row("mac"), foreign]] }
    await serve(
      Self.row("shared"), Self.row("asks", asks: ["approval"]), Self.row("done", activity: "done"),
      on: rig.east)
    await serve(Self.row("chat", handle: "structworker_1"), Self.row("shared"), on: rig.west)
    rig.app.setVisible(false)
    try await rig.start()
    try await until { rig.app.fleet.running == 3 }
    XCTAssertEqual(rig.app.fleet.inChats, 1)
    XCTAssertEqual(rig.app.notch.workers, 3)
    XCTAssertEqual(rig.app.notch.page, .workers)
  }

  func testAReportOfTheHostIsFollowedByOneRead() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await serve(on: rig.east)
    try await rig.start()
    try await until { await reads(rig.east) == 1 }
    await serve(Self.row("new"), on: rig.east)
    for _ in 0..<5 { await say("agentOrchestrationChanged", on: rig.east) }
    await say("orchestrationSessionWorkersChanged", on: rig.east)
    try await until { rig.app.fleet.running == 1 }
    let count = await reads(rig.east)
    XCTAssertEqual(count, 2, "Six reports in a row ask once")
    let other = await reads(rig.west)
    XCTAssertEqual(other, 1, "The other host said nothing")
  }

  func testALostHostTakesItsWorkersAlongAndBringsThemBack() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await serve(Self.row("east"), on: rig.east)
    await serve(Self.row("west"), on: rig.west)
    try await rig.start()
    try await until { rig.app.fleet.running == 2 }
    try await rig.drop(rig.east)
    try await until { rig.app.fleet.running == 1 }
    await rig.restore(rig.east)
    rig.directory.refresh(try XCTUnwrap(rig.app.source(rig.east.id)))
    try await until { rig.app.fleet.running == 2 }
  }

  func testAFailedReadKeepsTheNumberAndARefusedOneEndsAtZero() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await serve(Self.row("west"), on: rig.west)
    try await rig.start()
    let center = FleetWorkerCenter(
      pace: .init(busy: .milliseconds(20), idle: .milliseconds(20), settle: .milliseconds(1)))
    defer { center.stop() }
    center.follow(rig.directory.sources)
    try await until { center.running == 1 }

    await rig.west.peer.on("orchestration.workerList") { _ in throw OrcaRpcError.timeout }
    var before = await reads(rig.west)
    try await until { await reads(rig.west) > before + 1 }
    XCTAssertEqual(center.running, 1, "A slow host still has its Workers")

    await rig.west.peer.on("orchestration.workerList") { _ in
      throw OrcaRpcError.rpcError(code: "method_not_found", message: "Unknown method")
    }
    try await until { center.running == 0 }
    before = await reads(rig.west)
    try await Task.sleep(for: .milliseconds(80))
    let after = await reads(rig.west)
    XCTAssertEqual(after, before, "It is not asked again on this connection")
  }

  func testTheIntervalNoticesAWorkerThatStartsToWait() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await serve(Self.row("one"), on: rig.west)
    try await rig.start()
    let center = FleetWorkerCenter(
      pace: .init(busy: .milliseconds(20), idle: .seconds(60), settle: .milliseconds(1)))
    defer { center.stop() }
    center.follow(rig.directory.sources)
    try await until { center.running == 1 }
    await serve(Self.row("one", asks: ["input"]), on: rig.west)
    try await until { center.running == 0 }
    let before = await reads(rig.west)
    try await Task.sleep(for: .milliseconds(80))
    let after = await reads(rig.west)
    XCTAssertEqual(after, before, "Nothing runs, so it is asked less often")
    await serve(Self.row("one"), on: rig.west)
    center.changed(on: rig.west.id)
    try await until { center.running == 1 }
  }
}
