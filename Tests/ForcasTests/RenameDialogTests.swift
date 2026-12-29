import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

private actor RenamePeer: OrcaUnaryRpcTransport {
  private(set) var attempts = 0

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) throws -> JSONValue {
    guard method == "agentSession.rename", params?["sessionId"] == "side" else {
      throw OrcaRpcError.invalidResponse
    }
    attempts += 1
    if attempts == 1 { throw OrcaRpcError.rpcError(code: "runtime_error", message: "Try again") }
    return ["name": params?["name"] ?? .null, "applied": true]
  }
}

extension OffscreenTests {
  @MainActor
  func testSidebarRenameVisibilityDialogKeysAndRetry() async throws {
    let ui = try await RenderExamples.window(.bots)
    let app = ui.store
    let store = app.primary
    let peer = RenamePeer()
    store.connection.unixClient = peer
    store.connectionStatus = .liveUnix(runtimeId: "test")
    store.bots = [.init(id: "bot", name: "Notes", agent: "codex", folderWorkspaceId: "notes")]
    let chats = try OrcaSidebarIndex.botChats(
      [
        "chats": [
          ["chatId": "home", "origin": "home", "liveSessionId": "successor"],
          ["chatId": "side", "title": "First draft"]
        ]
      ], botID: "bot")
    store.outline.install(chats, botID: "bot")
    let main = CompanionTarget.bot(source: "primary", bot: "bot", chat: "successor")
    let side = CompanionTarget.bot(source: "primary", bot: "bot", chat: "side")
    app.selection = side
    app.rebuild()
    XCTAssertNil(app.renameItem(for: main))
    XCTAssertNil(app.renameItem(for: try XCTUnwrap(main.botHeader)))
    XCTAssertEqual(ContextActions.height(for: side, canRename: app.renameItem(for: side) != nil), 116)
    let point = CGPoint(x: 112, y: 98)
    ui.show(.context(side, point))
    try await withWindow(ui, .dark, EmptyView()) { view in
      try clickCompanion(view, at: CGPoint(x: point.x + 60, y: point.y + 52))
    }
    guard case .rename(let form) = ui.overlay else { return XCTFail("Missing Rename…") }
    XCTAssertEqual(form.text, "First draft")
    XCTAssertTrue(ui.overlay?.requiresFullWindow == true && ui.overlay?.dim == true)
    try await render(
      "rename-chat", scheme: .dark, size: ui.companion.size, CompanionFrame(ui: ui) { EmptyView() })
    XCTAssertEqual(ui.anchors["dialog"]?.width, 384)
    form.text = "   "
    XCTAssertFalse(form.canSave)
    XCTAssertTrue(ui.routeKey(ShellKeyCode.returnKey, composing: false))
    XCTAssertFalse(form.saving)
    form.text = "Revised"
    XCTAssertFalse(ui.routeKey(ShellKeyCode.enter, composing: true))
    XCTAssertTrue(ui.routeKey(ShellKeyCode.enter, composing: false))
    XCTAssertTrue(ui.routeKey(ShellKeyCode.returnKey, composing: false))
    XCTAssertFalse(form.canSave)
    try await waitForRename(form)
    XCTAssertEqual(form.problem, "Try again")
    XCTAssertEqual(form.text, "Revised")
    XCTAssertEqual(app.selected?.title, "First draft")
    XCTAssertEqual(ui.overlay, .rename(form))
    XCTAssertTrue(ui.routeKey(ShellKeyCode.returnKey, composing: false))
    try await waitForRename(form)
    XCTAssertNil(ui.overlay)
    XCTAssertEqual(app.selected?.title, "Revised")
    let attempts = await peer.attempts
    XCTAssertEqual(attempts, 2)
    ui.show(.rename(RenameForm(try XCTUnwrap(app.renameItem(for: side)))))
    XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
    XCTAssertNil(ui.overlay)
  }

  @MainActor
  private func waitForRename(_ form: RenameForm) async throws {
    let limit = ContinuousClock.now + .seconds(2)
    while form.saving {
      guard ContinuousClock.now < limit else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @MainActor
  func testRenameMenuNeedsALiveTerminalHandleAndResetIsExplicit() async throws {
    let ui = try await RenderExamples.window(.term)
    let app = ui.store
    let store = app.primary
    store.connectionStatus = .liveUnix(runtimeId: "test")
    let target = CompanionTarget.terminal(host: "primary", handle: "tty")
    let tty = try XCTUnwrap(
      OrcaTerminal([
        "handle": "tty", "worktreeId": "global-floating-terminal", "executionHostId": "local",
        "ptyId": "p", "connected": true, "worktreePath": "/srv/app"
      ]))
    app.inventories["primary"] = [tty]
    app.inventoryEpochs["primary"] = store.connectionID
    app.rebuild()
    let item = try XCTUnwrap(app.renameItem(for: target))
    let form = RenameForm(item)
    XCTAssertEqual(form.text, "app")
    form.text = ""
    XCTAssertTrue(form.canSave && form.resets)
    ui.show(.rename(form))
    try await render(
      "rename-terminal", scheme: .light, size: ui.companion.size, CompanionFrame(ui: ui) { EmptyView() })
    ui.show(nil)
    app.inventories["primary"] = []
    XCTAssertNil(app.renameItem(for: target), "The menu can outlive the terminal")
    let alias = CompanionTarget.terminal(host: "alias:box", handle: "")
    app.snapshot = .init(terminals: [
      .init(
        header: .init(.host("alias:box"), title: "box", icon: .host(local: false)),
        rows: [.init(alias, title: "ssh", icon: .asset("terminal"))])
    ])
    XCTAssertNil(app.renameItem(for: alias))
    XCTAssertEqual(ContextActions.height(for: alias, canRename: app.renameItem(for: alias) != nil), 84)
  }
}
