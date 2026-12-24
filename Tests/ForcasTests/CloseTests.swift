import AppKit
import Combine
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

/// ⌘W, and the notice that something is closed. The numbers are those of `companionChatClosed`.
@MainActor
final class CloseTests: XCTestCase {
  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
  }

  // MARK: - ⌘W

  func testCommandWClosesMenusAndPanelsFirst() async throws {
    let ui = try await RenderExamples.window(.projects)
    let plus = CGRect(x: 200, y: 124, width: 24, height: 24)
    var hidden = 0
    var menus = 1
    ui.onClose = { hidden += 1 }
    ui.closeMenu = { menus -= 1 }
    ui.launch(.row(RenderExamples.branch), beside: plus)
    ui.onBack = { true }
    ui.choices.open("Model", at: plus) { [ChoiceItem(id: "a", title: "A") {}] }
    ui.closeNext()
    XCTAssertNil(ui.choices.active)
    XCTAssertNotNil(ui.hover.launch, "the list was in this panel")
    ui.closeNext()
    XCTAssertNil(ui.hover.launch, "with all of its pages")
    XCTAssertEqual(menus, 1)
    ui.closeNext()
    XCTAssertEqual(menus, 0)
    XCTAssertNil(ui.closeMenu, "one that is gone never holds back the next press")
    ui.show(.quickJump)
    ui.closeNext()
    XCTAssertNil(ui.overlay)
    XCTAssertEqual(hidden, 0)
    XCTAssertEqual(ui.store.selection, RenderExamples.agent)
  }

  func testACardOfTheCanvasNeverTakesTheWayToCloseAMenuAway() async throws {
    let ui = try await RenderExamples.window(.projects)
    var closed: [String] = []
    ui.pageMenuChanged { closed.append("card") }
    ui.closeNext()
    XCTAssertEqual(closed, ["card"])
    XCTAssertNil(ui.closeMenu)
    ui.pageMenuChanged { closed.append("card") }
    ui.pageMenuChanged(nil)
    XCTAssertNil(ui.closeMenu)
    ui.closeMenu = { closed.append("menu") }
    ui.pageMenuChanged { closed.append("card") }
    ui.pageMenuChanged(nil)
    ui.closeNext()
    XCTAssertEqual(closed, ["card", "menu"])
  }

  func testCommandWClosesTheFileThenTheWorkerThenTheChatAndTheWindowLast() async throws {
    let ui = try await RenderExamples.window(.projects)
    let files = ui.store.files
    var hidden = 0
    var closing: [Bool] = []
    ui.onClose = { hidden += 1 }
    let watch = ui.store.$busy.dropFirst().sink { closing.append($0) }
    defer { watch.cancel() }
    ui.store.showingFiles = true
    await files.bind(.init(transport: PreviewFileSource(), host: "sample", root: "/Forcas"))
    await files.select(try XCTUnwrap(files.visibleFiles.first { $0.name == "NotchIsland.swift" }))
    ui.store.workerView = WorkerView(
      link: try XCTUnwrap(WorkerLink(dispatch: "one")), content: .chat(session: "worker"), worker: nil,
      source: "desktop", host: "Local", workspace: nil)

    XCTAssertNotNil(files.document)
    ui.closeNext()
    XCTAssertNil(files.document)
    XCTAssertNotNil(ui.store.workerView)
    ui.closeNext()
    try await wait { ui.store.workerView == nil }
    XCTAssertNil(ui.store.workerView)
    XCTAssertTrue(closing.isEmpty)
    // No host is behind this window, so the chat stays. It was asked to close, though.
    ui.closeNext()
    try await wait { closing.count == 2 }
    XCTAssertEqual(closing, [true, false])
    XCTAssertEqual(hidden, 0)
    ui.store.selection = RenderExamples.branch
    ui.closeNext()
    XCTAssertEqual(hidden, 1)
  }

  // MARK: - The notice

  func testTheNoticeStaysClearOfWhatIsDockedAtTheBottom() {
    XCTAssertEqual(ClosedChatNotice.inset(above: DockRoom().height), 100)
    XCTAssertEqual(ClosedChatNotice.inset(above: 180), 188)
    XCTAssertEqual(ClosedChatNotice.inset(above: 0), 16, "the corner of a terminal or a file")
  }

  func testTheNoticeStandsWhereTheDesignHasIt() async throws {
    for scheme in [ColorScheme.light, .dark] {
      let ui = try await RenderExamples.window(.bots)
      ui.store.closedChat = ClosedChat(RenderExamples.chat, canUndo: true, wasOpen: true)
      try await withWindow(ui, scheme, RenderExamples.chatContent(.bots)) { view in
        let notice = try XCTUnwrap(ui.anchors["closedChat"])
        XCTAssertEqual(notice.maxX, 848, accuracy: 0.5)
        XCTAssertEqual(notice.maxY, 532, accuracy: 0.5)
        XCTAssertEqual(notice.height, 36, accuracy: 0.5)
        // The design measures its text with another engine.
        XCTAssertEqual(notice.width, 148, accuracy: 6)
        try export(view, "chat-closed", scheme)
        try clickCompanion(view, at: .init(x: notice.maxX - 32, y: notice.midY))
        try await wait { ui.store.error != nil }
        XCTAssertNil(ui.store.closedChat)
        XCTAssertEqual(ui.store.error, "Couldn’t reopen this chat", "no host is behind this window")
      }
    }
  }

  func testAClosedTerminalIsGoneForGood() async throws {
    let ui = try await RenderExamples.window(.term)
    ui.store.closedChat = ClosedChat(RenderExamples.terminal, canUndo: false, wasOpen: true)
    try await withWindow(ui, .light, RenderExamples.terminalContent(ui, .light)) { view in
      let notice = try XCTUnwrap(ui.anchors["closedChat"])
      XCTAssertEqual(notice.maxX, 848, accuracy: 0.5)
      XCTAssertEqual(notice.maxY, 616, accuracy: 0.5)
      XCTAssertLessThan(notice.width, 130, "no button")
      try export(view, "terminal-closed", .light)
    }
  }

  private func export(_ view: NSView, _ name: String, _ scheme: ColorScheme) throws {
    let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
    try OffscreenTests.export(data, name: name, scheme: scheme)
  }

  /// The composer grows with its text, and the notice goes up with it.
  func testTheChatTellsHowMuchRoomItsComposerTakes() async throws {
    _ = NSApplication.shared
    let ui = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    let session = ui.store.primary
    session.activeSessionId = "chat"
    session.installChatPage(
      ["sessionId": "chat", "epoch": "e1", "working": false, "actionablePromptIds": []], items: [],
      polling: false)
    let bounds = CGRect(x: 0, y: 0, width: 624, height: 588)
    let host = NSHostingView(
      rootView: SessionChat(ui: ui, session: session, draft: session.activeDraft)
        .frame(width: bounds.width, height: bounds.height).environment(\.allowsRuntimeRequests, false))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    ui.dock.height = 0
    func settle(_ condition: () -> Bool) async throws {
      try await wait {
        host.layoutSubtreeIfNeeded()
        return condition()
      }
    }
    try await settle { ui.dock.height > 0 }
    let low = ui.dock.height
    XCTAssertGreaterThanOrEqual(low, 92)
    session.activeDraft.text = "One\nTwo\nThree\nFour"
    // It grows in a short motion.
    try await settle { ui.dock.height >= low + 32 }
    XCTAssertGreaterThanOrEqual(ui.dock.height, low + 32)
  }
}
