import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Which colours a terminal is given. How they are drawn is tested in `TerminalGridTests`.
@MainActor
final class TerminalColorTests: XCTestCase {
  func testTheTerminalOnScreenFollowsTheWindowAndItsHost() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let store = try rig.store(rig.east)
    // The project tab has its own theme. The floating shell belongs to another workspace.
    await app.select(.terminal(host: rig.east.id, handle: "tty"))
    XCTAssertEqual(store.terminal.palette, .dark)
    app.terminalMode = .light
    XCTAssertEqual(store.terminal.palette, .light)

    // East's Orca is light too, with a theme of its own.
    await rig.east.peer.on("session.tabs.list") { _ in
      [
        "worktree": "main", "hostId": "local",
        "tabs": [
          [
            "id": "1", "type": "terminal", "terminal": "tty", "title": "zsh",
            "terminalTheme": ["mode": "light", "theme": ["background": "#fafafa"]]
          ]
        ]
      ]
    }
    let workspace = try XCTUnwrap(store.navigation.catalog?.workspaces.first { $0.id.worktree == "main" })
    _ = await store.loadProjectTabs(workspace, replacing: true)
    try await until { store.terminal.palette.background.hex == "#fafafa" }

    // Its theme does not suit a dark window.
    app.terminalMode = .dark
    XCTAssertEqual(store.terminal.palette, .dark)
  }

  func testANewTerminalStartsWithTheColoursOfTheWindow() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    rig.app.terminalMode = .light
    await rig.app.createTerminal(in: .host(rig.east.id))
    let calls = await rig.east.peer.calls
    let call = try XCTUnwrap(calls.first { $0.method == "terminal.create" })
    XCTAssertEqual(
      call.params?["terminalColorQueryReplies"], ["foreground": "#2e3434", "background": "#ffffff"])
  }
}
