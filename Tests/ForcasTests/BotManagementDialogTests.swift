import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

extension OffscreenTests {
  @MainActor
  func testBotManagementDialogs() async throws {
    SidebarArtwork.configureResourceRoots(AppResources.resourceRoots)
    defer { SidebarArtwork.configureResourceRoots([]) }

    let ui = try await RenderExamples.window(.bots)
    let host = ui.store.primary
    host.currentIdentity = "test"
    let target = CompanionTarget.bot(source: "primary", bot: "notes", chat: nil)
    host.bots = [
      .init(id: "notes", name: "Notes", agent: "codex", folderWorkspaceId: "notes", avatar: "mascot:A1")
    ]
    let bot = try XCTUnwrap(ui.store.managedBot(target))
    let bytes = await SidebarArtwork.shared.mascot("A1")
    let icon = CompanionIcon.bot(data: bytes, avatar: bot.bot.avatar, color: bot.bot.avatarColor)
    ui.store.snapshot = .init(bots: [.init(header: .init(target, title: bot.bot.name, icon: icon))])

    func chooseAction(at offset: CGFloat) async throws {
      let point = CGPoint(x: 128, y: 120)
      ui.show(.context(target, point))
      try await withWindow(ui, .dark, EmptyView()) { view in
        try clickCompanion(view, at: .init(x: point.x + 60, y: point.y + offset))
      }
    }

    func show(_ name: String) async throws {
      for scheme in [ColorScheme.light, .dark] {
        try await render(
          name, scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { EmptyView() })
        let dialog = try XCTUnwrap(ui.anchors["dialog"])
        XCTAssertEqual(dialog.width, 384)
        XCTAssertLessThan(dialog.maxY, ui.companion.size.height)
      }
    }

    ui.show(.addBot)
    try await show("new-bot-avatar")
    try await chooseAction(at: 52)
    XCTAssertEqual(ui.overlay, .botAvatar(bot))
    try await show("bot-avatar")
    try await chooseAction(at: 92)
    XCTAssertEqual(ui.overlay, .deleteBot(bot))
    try await show("delete-bot")
    XCTAssertFalse(ui.routeKey(ShellKeyCode.returnKey, composing: false))
    XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
    XCTAssertNil(ui.overlay)
    XCTAssertEqual(ui.store.managedBot(target), bot)
    XCTAssertFalse(ui.store.busy)
  }
}
