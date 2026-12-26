import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Collapsible Bots pin a non-closable Main Chat subrow at the top; single-row Bots carry Main Chat directly.
@MainActor
final class MainChatTests: XCTestCase {
  private let side = "side-chat"

  private func chats(_ rows: JSONValue...) -> JSONValue { ["botId": "bot", "chats": .array(rows)] }

  /// Runs East's Bot with these chats, and nothing waiting unless a chat says so.
  private func show(_ tree: JSONValue, on rig: Rig, asking: Int = 0) async throws -> CompanionGroup {
    let bot: JSONValue = [
      "id": "bot", "name": "forcass", "agent": "codex", "folderWorkspaceId": "home",
      "chatSessionId": "daily"
    ]
    let bots: JSONValue = ["bots": [bot], "needsYou": ["bot": .double(Double(asking))]]
    await rig.east.peer.on("bots.list") { _ in bots }
    await rig.east.peer.on("bots.chatTree") { _ in tree }
    await rig.east.peer.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "items": [], "working": false, "fence": 1]]
    }
    rig.app.start()
    try await until {
      rig.isLive(rig.east) && rig.app.snapshot.parent(rig.east.bot)?.entries.isEmpty == false
    }
    return try XCTUnwrap(rig.app.snapshot.parent(rig.east.bot))
  }

  private func target(_ rig: Rig, _ chat: String) -> CompanionTarget {
    .bot(source: rig.east.id, bot: "bot", chat: chat)
  }

  func testTheBotsRowOpensItsMainChat() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let bot = try await show(
      chats(
        ["chatId": "daily", "origin": "home", "title": "Morning plan", "live": "idle", "lastActiveAt": 3],
        ["chatId": .string(side), "title": "Release notes", "live": "idle", "lastActiveAt": 9]),
      on: rig)
    XCTAssertEqual(bot.main?.id, rig.east.chat)
    XCTAssertEqual(bot.main?.title, "Main Chat")
    XCTAssertEqual(bot.rows.map(\.id), [target(rig, side)])
    XCTAssertEqual(bot.leaves.map(\.id), [target(rig, side)])
    XCTAssertEqual(bot.entries.map(\.id), [rig.east.chat, target(rig, side)])
    XCTAssertTrue(bot.showsMainRow)
    XCTAssertEqual(bot.sidebarRows.map(\.id), [rig.east.chat, target(rig, side)])

    // The Main Chat opens even though another one was used later.
    await rig.app.select(bot.id)
    XCTAssertEqual(rig.app.selection, rig.east.chat)
    XCTAssertEqual(try rig.store(rig.east).activeSessionId, "daily")
    XCTAssertTrue(bot.isMain(rig.app.selection))
    XCTAssertFalse(bot.carries(rig.app.selection))
    await rig.app.select(target(rig, side))
    XCTAssertFalse(bot.isMain(rig.app.selection))
    XCTAssertFalse(bot.carries(rig.app.selection))
    XCTAssertEqual(rig.app.selected?.title, "Release notes")
  }

  func testAFoldedBotUnfoldsWhenItsMainChatOrSideChatIsRevealed() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let bot = try await show(
      chats(["chatId": "daily", "origin": "home"], ["chatId": .string(side), "title": "Release notes"]),
      on: rig)
    await rig.app.toggle(bot.id)
    XCTAssertTrue(rig.app.collapsed.contains(bot.id))
    // Selecting Main Chat unfolds the collapsible Bot so the pinned Main Chat row is visible.
    await rig.app.select(bot.id)
    XCTAssertEqual(rig.app.selection, rig.east.chat)
    XCTAssertFalse(rig.app.collapsed.contains(bot.id))
    await rig.app.toggle(bot.id)
    XCTAssertTrue(rig.app.collapsed.contains(bot.id))
    XCTAssertEqual(rig.app.revealSelectionInSidebar(), rig.east.chat)
    XCTAssertFalse(rig.app.collapsed.contains(bot.id))

    // The row of the side chat that opens has to be on screen too.
    await rig.app.select(target(rig, side))
    XCTAssertFalse(rig.app.collapsed.contains(bot.id))
    await rig.app.toggle(bot.id)
    XCTAssertEqual(rig.app.revealSelectionInSidebar(), target(rig, side))
    XCTAssertFalse(rig.app.collapsed.contains(bot.id))
  }

  func testTheMainChatIsTheSameOneAfterAClear() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let bot = try await show(
      chats(
        ["chatId": "daily", "origin": "home", "liveSessionId": "tomorrow"],
        ["chatId": .string(side), "title": "Release notes"]),
      on: rig)
    // The Bot still names the first journal.
    XCTAssertEqual(bot.main?.id, target(rig, "tomorrow"))
    XCTAssertEqual(bot.rows.count, 1)
    XCTAssertFalse(rig.app.canClose(target(rig, "tomorrow")))
    XCTAssertTrue(rig.app.canClose(target(rig, side)))
    await rig.app.select(bot.id)
    XCTAssertEqual(rig.app.selection, target(rig, "tomorrow"))
  }

  func testAWaitingWorkerLeavesItsBotAlone() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let worker: JSONValue = ["key": "w", "state": "needs-you", "title": "Deploy", "startedAt": 2]
    let bot = try await show(
      chats(
        ["chatId": "daily", "origin": "home", "live": "idle", "running": [worker], "runningTotal": 1],
        ["chatId": .string(side), "live": "idle", "running": [worker], "runningTotal": 1]),
      on: rig)
    XCTAssertEqual(bot.main?.activity, .idle)
    XCTAssertEqual(bot.rows.map(\.activity), [.idle])
    XCTAssertEqual(bot.header.activity, .idle)
    let waiting = rig.app.snapshot.indicator.avatars.filter { $0.activity == .needsYou }
    XCTAssertFalse(waiting.contains { $0.id.owner == rig.east.id })
  }

  func testABotShowsWhatItsOwnChatsAndTasksSay() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let working = try await show(
      chats(
        ["chatId": "daily", "origin": "home", "live": "idle"], ["chatId": .string(side), "live": "working"]),
      on: rig)
    XCTAssertEqual(working.header.activity, .working)
    XCTAssertEqual(working.main?.activity, .idle)

    let asking = try await Rig()
    defer { asking.stop() }
    let bot = try await show(
      chats(["chatId": "daily", "origin": "home", "live": "working"]), on: asking, asking: 1)
    try await until { asking.app.snapshot.parent(asking.east.bot)?.header.activity == .needsYou }
    XCTAssertEqual(bot.main?.activity, .working)
    XCTAssertTrue(bot.rows.isEmpty)
  }
}
