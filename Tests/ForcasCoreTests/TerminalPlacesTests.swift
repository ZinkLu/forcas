import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// A terminal stands where it runs: in its worktree, below its Bot, or in a folder among the projects. The
/// page of terminals has those that belong to none of them.
@MainActor
final class TerminalPlacesTests: XCTestCase {
  private func terminal(
    _ handle: String, in worktree: String, _ more: [String: JSONValue] = [:]
  ) -> JSONValue {
    let fields: [String: JSONValue] = [
      "handle": .string(handle), "ptyId": .string("pty-" + handle), "incarnationId": "i",
      "worktreeId": .string(worktree), "executionHostId": "local", "connected": true, "writable": true
    ]
    return .object(fields.merging(more) { $1 })
  }

  /// East runs these as well as the two of the rig.
  private func list(_ terminals: JSONValue..., on rig: Rig) async throws {
    let known = pairedAnswers("East", project: "App")["terminal.list"]?["terminals"]?.arrayValue ?? []
    await rig.east.peer.on("terminal.list") { _ in ["terminals": .array(known + terminals)] }
    await rig.app.refreshTerminals(on: try XCTUnwrap(rig.app.source(rig.east.id)))
  }

  func testEveryPageListsItsOwnTerminals() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    try await list(terminal("luna", in: "folder:home"), on: rig)
    let shown = rig.app.snapshot
    func terminals(_ groups: [CompanionGroup]) -> [CompanionTarget] {
      groups.flatMap(\.leaves).map(\.id).filter { $0.isTerminal && $0.owner == rig.east.id }
    }
    XCTAssertEqual(terminals(shown.terminals), [rig.east.terminal])
    XCTAssertEqual(terminals(shown.projects), [rig.east.target(.handle("tty"))])
    XCTAssertEqual(terminals(shown.bots), [rig.east.botTerminal("luna")])
  }

  func testDeletingABotClosesItsSelectedTerminalWithoutClosingOtherWorkspaces() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let row = rig.east.botTerminal("luna")
    try await list(terminal("luna", in: "folder:home"), on: rig)
    await app.select(row)
    XCTAssertEqual(app.terminalSelection?.id, "luna")
    let item = try XCTUnwrap(app.managedBot(rig.east.bot))
    await rig.east.peer.on("bots.delete") { _ in ["deleted": true] }
    let deleted = await app.deleteBot(item)
    XCTAssertTrue(deleted)
    XCTAssertNil(app.terminalSelection)
    XCTAssertNil(app.snapshot.row(row))
    XCTAssertFalse(app.quickJump("").contains { $0.id == .show(row) })
    XCTAssertNotNil(app.snapshot.row(rig.east.terminal))
    XCTAssertNotNil(app.selection?.botHeader)
    XCTAssertNotEqual(app.selection?.botHeader, rig.east.bot)
    let closes = await rig.east.peer.calls.filter { $0.method == "terminal.close" }
    XCTAssertTrue(closes.isEmpty, "Only bots.delete owns cleanup on the host")
  }

  func testATerminalOfABotOpensAndClosesBelowItsBot() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    await rig.east.peer.on("terminal.close") { _ in ["close": ["closed": true]] }
    let first = terminal("luna", in: "folder:home")
    try await list(first, on: rig)
    let row = rig.east.botTerminal("luna")
    XCTAssertTrue(app.quickJump("").contains { $0.id == .show(row) && $0.detail == "East bot" })
    await app.select(rig.east.session)
    XCTAssertEqual(app.mode, .projects)
    await app.select(row)
    XCTAssertEqual(app.selection, row)
    XCTAssertEqual(app.mode, .bots)
    XCTAssertEqual(app.group?.id, rig.east.bot)
    XCTAssertEqual(app.terminalSelection?.id, "luna")

    // Another one from there opens in the same folder.
    let second = terminal("next", in: "folder:home")
    await rig.east.peer.on("terminal.create") { _ in ["terminal": second] }
    try await list(first, second, on: rig)
    await app.createTerminal(in: row)
    XCTAssertEqual(app.selection, rig.east.botTerminal("next"))
    let made = await rig.east.peer.calls.filter { $0.method == "terminal.create" }
    XCTAssertEqual(made.map { $0.params?["worktree"] }, ["folder:home"])

    let closed = await app.close(rig.east.botTerminal("next"))
    XCTAssertTrue(closed)
    XCTAssertEqual(app.selection, rig.east.chat, "the Bot's Main Chat")
    XCTAssertNotNil(app.snapshot.row(row))
  }

  func testAFolderWithoutGitStandsAmongTheProjectsWhileATerminalRunsThere() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let trees = pairedAnswers("East", project: "App")["worktree.ps"]?["worktrees"]?.arrayValue ?? []
    let folder: JSONValue = [
      "worktreeId": "folder:notes", "hostId": "local", "workspaceKind": "folder-workspace",
      "displayName": "Scratch", "path": "/srv/notes"
    ]
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": .array(trees + [folder])] }
    await rig.east.peer.on("terminal.close") { _ in ["close": ["closed": true]] }
    try await rig.start()
    let app = rig.app
    let place = rig.east.id + "|folder:notes"
    let group = CompanionTarget.host(place)
    let row = CompanionTarget.terminal(host: place, handle: "notes")
    XCTAssertNil(app.snapshot.parent(group))
    try await list(terminal("notes", in: "folder:notes"), on: rig)
    XCTAssertEqual(app.snapshot.parent(row)?.id, group)
    XCTAssertEqual(app.snapshot.parent(row)?.header.title, "Scratch")
    let form = LaunchForm(.anyProject, in: app)
    XCTAssertFalse(form.projects.contains { $0.id == group }, "it has no worktree to start in")

    app.reorder(group, onto: try XCTUnwrap(app.snapshot.projects.first?.id))
    XCTAssertEqual(app.snapshot.projects.first?.id, group)
    await app.select(row)
    XCTAssertEqual(app.selection, row)
    XCTAssertEqual(app.mode, .projects)
    let closed = await app.close(row)
    XCTAssertTrue(closed)
    XCTAssertNil(app.selection)
    XCTAssertNil(app.snapshot.parent(group), "nothing runs there any more")
  }

  func testATerminalThatLosesItsTabKeepsItsRowAndStaysOpen() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    try await list(terminal("kept", in: "main", ["tabId": "t", "leafId": "l"]), on: rig)
    let row = rig.east.target(.pane("t:l"))
    await app.select(row)
    XCTAssertEqual(app.terminalSelection?.id, "kept")

    let lost: [String: JSONValue] = [
      "orphaned": true, "tabId": "pty:pty-kept", "leafId": "pty:pty-kept", "recordedPaneKey": "t:l"
    ]
    try await list(terminal("kept", in: "main", lost), on: rig)
    XCTAssertEqual(app.selection, row)
    await app.loadChildren(rig.east.tree)
    XCTAssertNotNil(app.snapshot.row(row))
    XCTAssertEqual(app.selection, row)

    // Now its process ends too.
    try await list(on: rig)
    XCTAssertNil(app.selection)
    XCTAssertNil(app.snapshot.row(row))
  }
}
