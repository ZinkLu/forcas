import AppKit
import ForcasChatUI
import SwiftUI
import WebKit
import XCTest

@testable import Forcas
@testable import ForcasCore

extension OffscreenTests {
  @MainActor
  func testFindFitsTheNormalAndNarrowHeader() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.bots)
    ui.openFind()
    ui.find.query = "Find in messages"
    for width in [CGFloat(360), 624] {
      let size = CGSize(width: width, height: CompanionLayout.header)
      for scheme in [ColorScheme.light, .dark] {
        try await render(
          "find-header-\(Int(width))", scheme: scheme, size: size,
          SheetHeader(ui: ui, store: ui.store, files: ui.store.files)
            .background(scheme == .light ? Color.white : Color.black)
            .coordinateSpace(name: "Companion"))
        XCTAssertEqual(ui.anchors["sheetHeader"]?.size, size)
      }
    }
  }
}

@MainActor
final class PaneFindTests: XCTestCase {
  private func command(_ char: String, shift: Bool = false) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
        timestamp: 0, windowNumber: 0, context: nil, characters: char, charactersIgnoringModifiers: char,
        isARepeat: false, keyCode: char == "f" ? 3 : 5))
  }

  private func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(15)) }
    XCTAssertTrue(condition())
  }

  func testHeaderClickShortcutAndEscapeShareTheVisibleChat() async throws {
    let ui = try await RenderExamples.window(.bots)
    let shortcut = try command("f")
    ui.requestComposerFocus()
    try await withWindow(ui, .light, RenderExamples.chatContent(.bots)) { root in
      let button = try XCTUnwrap(ui.anchors["paneFind"])
      try clickCompanion(root, at: .init(x: button.midX, y: button.midY))
      XCTAssertTrue(ui.find.isOpen)
      XCTAssertNil(ui.composerFocus)
      ui.find.query = "把灵动岛精简成"
      try await wait { ui.find.count == 1 }
      let before = ui.find.focus
      XCTAssertTrue(ui.routeKey(shortcut, composing: false))
      XCTAssertGreaterThan(ui.find.focus, before)
      XCTAssertEqual(ui.find.query, "把灵动岛精简成")
      XCTAssertFalse(ui.routeKey(ShellKeyCode.escape, composing: true))
      XCTAssertTrue(ui.find.isOpen)
      ui.show(.quickJump)
      XCTAssertFalse(ui.routeKey(shortcut, composing: false))
      XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
      XCTAssertTrue(ui.find.isOpen)
      XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
      XCTAssertFalse(ui.find.isOpen)
      XCTAssertEqual(ui.find.query, "")
      XCTAssertFalse(ui.routeKey(try command("f", shift: true), composing: false))
      XCTAssertFalse(ui.routeKey(shortcut, composing: true))
      XCTAssertTrue(ui.routeKey(shortcut, composing: false))
      ui.store.selection = RenderExamples.terminal
      try await wait { !ui.find.isOpen }
      XCTAssertFalse(ui.routeKey(shortcut, composing: false), "TerminalResponder owns its own Find")
    }
  }

  func testEditorFindNavigatesOutsideViewportAndPreservesEdits() async throws {
    _ = NSApplication.shared
    let explorer = WorkspaceExplorer()
    let bridge = EditorBridge(explorer: explorer)
    let web = bridge.makeView()
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 460, height: 240), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = web
    defer {
      CodeEditor.dismantleNSView(web, coordinator: bridge)
      window.close()
    }
    let page = String(repeating: "let filler = 1\r\n", count: 600)
    let source = "let x = \"A+B a+b\"\r\n" + page + "// 🐋 A+b"
    let doc = WorkspaceDocument(
      path: ["File.swift"], content: .text(source, markers: [1: "A"]), url: nil,
      cached: false, bytes: source.utf8.count)
    let find = PaneFind()
    bridge.findPage.bind(find)
    bridge.update(doc, dark: true, saveRequest: 0)
    XCTAssertTrue(find.shortcut(try command("f"), canOpen: true))
    find.query = "a+b"
    try await wait { find.count == 3 }
    func read(_ script: String) async throws -> String {
      try await OffscreenTests.inspect(web, "String(\(script))")
    }
    let first = try await read("document.querySelector('.cm-findCurrent')?.textContent")
    XCTAssertEqual(first, "A+B")
    let rest = try await read("document.querySelector('.cm-findMatch')?.textContent")
    XCTAssertEqual(rest, "a+b")
    XCTAssertTrue(find.shortcut(try command("g", shift: true), canOpen: true))
    try await wait { find.position == 3 }
    // CodeMirror scrolls during its next measure pass, after the count has arrived.
    func waitForScroll(toEnd: Bool) async throws {
      for _ in 0..<120 {
        let value = try await read("document.querySelector('.cm-scroller').scrollTop")
        if let y = Double(value), toEnd ? y > 5000 : y == 0 { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTFail("The active match did not scroll into view")
    }
    try await waitForScroll(toEnd: true)
    let last = try await read("document.querySelector('.cm-findCurrent')?.textContent")
    XCTAssertEqual(last, "A+b")
    XCTAssertTrue(find.shortcut(try command("g"), canOpen: true))
    try await wait { find.position == 1 }
    try await waitForScroll(toEnd: false)
    bridge.update(doc, dark: false, saveRequest: 0, wrapLines: true)
    _ = try await OffscreenTests.inspect(
      web,
      """
      (() => {
        const content = document.querySelector('.cm-content');
        content.querySelector('.cm-line').append(' // a+b');
        content.dispatchEvent(new InputEvent('input', {bubbles:true}));
        return 'edited'
      })()
      """)
    try await wait { find.count == 4 }
    find.close()
    let marks = try await read("document.querySelectorAll('.cm-findMatch, .cm-findCurrent').length")
    XCTAssertEqual(marks, "0")
    let edited = try await read("document.querySelector('.cm-content .cm-line').textContent")
    XCTAssertEqual(edited, "let x = \"A+B a+b\" // a+b")
    XCTAssertEqual(bridge.presented, doc.id)
  }

  func testFileTakesPrecedenceOverItsTerminal() async throws {
    let ui = try await RenderExamples.window(.term)
    let cache = URL.temporaryDirectory.appending(path: "Forcas-find-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    let files = ui.store.files
    await files.bind(
      .init(
        transport: PreviewFileSource(), host: "sample", root: "/Forcas", cache: .init(directory: cache)))
    await files.select(try XCTUnwrap(files.visibleFiles.first))
    try await withWindow(ui, .dark, EmptyView()) { _ in
      XCTAssertTrue(ui.routeKey(try command("f"), composing: false))
      ui.find.query = "Count"
      try await wait { ui.find.count == 2 }
      XCTAssertTrue(ui.routeKey(try command("g"), composing: false))
      try await wait { ui.find.position == 2 }
      files.close()
      try await wait { !ui.find.isOpen }
      XCTAssertEqual(ui.find.query, "")
    }
  }
}
