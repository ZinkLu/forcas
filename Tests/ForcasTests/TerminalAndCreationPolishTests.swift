import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

/// Drives the production subscription, Ghostty decoder and NSView without affecting a user's PTY.
private actor CanvasTransport: OrcaTerminalTransport {
  private(set) var frames: [TerminalFrame] = []
  private(set) var clears = 0
  private(set) var creations: [[String: JSONValue]] = []
  private var listener: (@Sendable (OrcaRpcStreamFrame) -> Void)?

  func output(_ text: String) {
    listener?(
      .init(
        id: "terminal-subscription", ok: true,
        terminal: .init(opcode: .output, streamID: 9, payload: Data(text.utf8))))
  }
  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() {}
  func disconnect(failureReason: String?) {}
  func cancelLocalStream(requestId: String) {}
  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) { frames.append(frame) }

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) -> JSONValue {
    if method == "terminal.unsubscribe" { return ["ok": true] }
    if method == "terminal.clearBuffer" {
      clears += 1
      return ["clear": ["handle": "terminal-test", "cleared": true]]
    }
    if method == "terminal.create" { creations.append(params ?? [:]) }
    let worktree = creations.isEmpty ? "worktree" : OrcaWorkspace.Key.floating.worktree
    let terminal: JSONValue = [
      "handle": "terminal-test", "worktreeId": .string(worktree), "executionHostId": "local",
      "ptyId": "shell", "incarnationId": "incarnation", "title": "shell", "connected": true, "writable": true
    ]
    return method == "terminal.create" ? ["terminal": terminal] : ["terminals": [terminal]]
  }

  func subscribe(
    method: String, params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) throws -> String {
    let id = "terminal-subscription"
    listener = onFrame
    let size = try TerminalViewport(columns: 80, rows: 24).json.encodeToData()
    let prompt = Data("hello 中文\u{1b}[?2004h\u{1b}[?1h".utf8)
    onFrame(.init(id: id, ok: true, result: ["type": "subscribed", "streamId": 9]))
    for packet in [
      TerminalFrame(opcode: .snapshotStart, streamID: 9, payload: size),
      .init(opcode: .snapshotChunk, streamID: 9, payload: prompt),
      .init(opcode: .snapshotEnd, streamID: 9)
    ] {
      onFrame(.init(id: id, ok: true, terminal: packet))
    }
    return id
  }
}

@MainActor
final class TerminalAndCreationPolishTests: XCTestCase {
  private func until(timeout: Duration = .seconds(4), _ condition: () async -> Bool) async throws {
    let end = ContinuousClock.now + timeout
    while !(await condition()) {
      guard ContinuousClock.now < end else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(15))
    }
  }

  private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    if let match = view as? T { return [match] }
    return view.subviews.flatMap { find(type, in: $0) }
  }

  func testRetinaGridUsesSharedEdgesWithNoAccumulatedRounding() throws {
    let layout = TerminalLayout(
      column: TerminalLayout.cellWidth, size: .init(width: 552, height: 512), scale: 2)
    XCTAssertEqual(layout.viewport.rows, 32)
    XCTAssertTrue(layout.fitsMinimum)
    XCTAssertEqual(layout.viewport.columns, Int(552 / TerminalLayout.cellWidth))
    for i in 0..<layout.viewport.columns {
      let cell = TerminalCell(column: i, row: 31)
      let rect = layout.frame(cell)
      XCTAssertEqual(layout.cell(.init(x: rect.minX, y: rect.midY)), cell)
      XCTAssertEqual(rect.maxX, layout.frame(.init(column: i + 1, row: 31)).minX)
      XCTAssertEqual(rect.minX * 2, (rect.minX * 2).rounded())
      XCTAssertEqual(rect.minX, CGFloat(i) * layout.column, accuracy: 0.25)
    }
    let grid = try TerminalGrid(layout.viewport)
    grid.write(Data("aa 前\u{1b}[32m中\u{1b}[0mword\u{301}   z".utf8))
    let screen = try grid.screen()
    let click = TerminalCell(column: 6, row: 0)
    let word = try XCTUnwrap(grid.select(.init(click, click), unit: .words))
    XCTAssertEqual(word.text(from: screen), "前中word\u{301}")
    let wide = screen.selection(from: .init(column: 5, row: 0), to: .init(column: 4, row: 0))
    XCTAssertEqual(wide.start.column, 3)
    XCTAssertEqual(wide.end.column, 6)
    XCTAssertEqual(wide.text(from: screen), "前中")
  }

  func testTrackpadMomentumAndDirectionReversal() {
    var wheel = TerminalWheel()
    XCTAssertEqual(wheel.lines(delta: 8, precise: true, began: true), 0)
    XCTAssertEqual(wheel.lines(delta: 9, precise: true, began: false), 1)
    XCTAssertEqual(wheel.lines(delta: -16, precise: true, began: false), -1)
    XCTAssertEqual(wheel.lines(delta: -3, precise: false, began: false), -3)
    XCTAssertEqual(wheel.lines(delta: 4000, precise: true, began: false), 32)
    XCTAssertEqual(wheel.lines(delta: 0, precise: true, began: false), 0)
  }

  private func canvasWindow(
    _ session: TerminalSession, watches: Bool = false,
    openLink: @escaping @MainActor (TerminalLink) -> Void = { _ in }
  ) -> (NSWindow, NSView) {
    let root = LiveTerminal(terminal: session, openLink: openLink, watches: watches, retry: {})
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let bounds = CGRect(x: 0, y: 0, width: 624, height: 588)
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    return (window, host)
  }

  /// Opt-in visual regression captures share the suite's external render directory.
  private func captureCanvas(_ host: NSView, name: String) throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_TERMINAL_RENDER_DIR"] else { return }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: folder.appending(path: name + ".png"), options: .atomic)
  }

  private func keyEvent(
    _ window: NSWindow, _ code: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags,
    type: NSEvent.EventType = .keyDown
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers,
        timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
  }

  /// The loopback harness owns a fresh, empty profile and a matching server process.
  /// Never type into an existing desktop runtime or use its credentials.
  func testPrivateTerminalCanvasRoundTrip() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let pid = env["FORCAS_TEST_SERVER_PID"].flatMap(Int.init),
      let port = env["FORCAS_TEST_SERVER_PORT"].flatMap(UInt16.init),
      let path = env["ORCA_USER_DATA_PATH"]
    else { throw XCTSkip("Requires an isolated Orca test runtime.") }
    let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    let parent = root.deletingLastPathComponent()
    guard root.lastPathComponent == "profile", parent.lastPathComponent.hasPrefix("forcas-pty-"),
      parent.deletingLastPathComponent().path == URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path,
      let server = OrcaRuntimeMetadata.discoverLocal(), server.metadata.pid == pid,
      server.userDataPath.resolvingSymlinksInPath().path == root.path,
      let endpoint = server.metadata.websocketEndpoint.flatMap(URL.init(string:)),
      endpoint.host == "127.0.0.1", endpoint.port == Int(port)
    else { return XCTFail("The runtime is outside the isolated test profile.") }
    _ = NSApplication.shared
    let store = ForcasStore(credentialStore: SessionCredentials())
    defer { store.stop() }
    await store.connectBestAvailable()
    guard case .liveUnix(let id) = store.connectionStatus, id == server.metadata.runtimeId,
      let client = store.transport, try await CompanionRPC(client).terminals().isEmpty
    else { return XCTFail("Expected an empty private runtime.") }
    let app = CompanionStore(primary: store, preferences: WindowPreferences())
    app.rebuild()
    await app.createTerminal(in: .host("primary"))
    guard let target = app.selection, let tty = app.terminalSelection, tty.workspace == .floating,
      tty.connected, tty.writable, app.session === store, app.error == nil
    else { return XCTFail("Could not create a private terminal.") }
    let session = store.terminal
    let observation = Task { await app.observeSelection() }
    defer { observation.cancel() }
    let (window, host) = canvasWindow(session)
    defer {
      window.contentView = nil
      window.close()
    }
    // Standard to minimal sidebar. Only the grid's 16 pt content padding surrounds the PTY.
    let viewport = TerminalViewport(columns: Int(592 / TerminalLayout.cellWidth), rows: 34)
    try await until(timeout: .seconds(12)) { session.controlling && session.screen?.viewport == viewport }
    guard session.selection?.isSameProcess(as: tty) == true else {
      return XCTFail("Private terminal changed.")
    }
    let view = try XCTUnwrap(find(TerminalResponder.InputView.self, in: host).first)
    XCTAssertTrue(window.makeFirstResponder(view))
    // An echo of the input alone cannot produce the expanded string.
    view.insertText(
      "printf 'CANVAS_%s_%s\\n' LIVE 中文", replacementRange: .init(location: NSNotFound, length: 0))
    view.keyDown(with: try keyEvent(window, 36, "\r", []))
    try await until(timeout: .seconds(8)) { session.screen?.visibleText.contains("CANVAS_LIVE_中文") == true }
    window.setContentSize(.init(width: 676, height: 588))
    host.layoutSubtreeIfNeeded()
    let resized = TerminalViewport(columns: Int(644 / TerminalLayout.cellWidth), rows: 34)
    try await until { session.screen?.viewport == resized }
    // A local optimistic paint alone must not satisfy the PTY resize check.
    let dimensions = "\(resized.rows) \(resized.columns)"
    let check = """
      for i in {1..40}; do [ "$(stty size)" = "\(dimensions)" ] && break; sleep 0.05; done
      printf 'GRID_%s\\n' "$(stty size)"
      """
    session.type(check.replacingOccurrences(of: "\n", with: "\r") + "\r")
    try await until { session.screen?.visibleText.contains("GRID_\(dimensions)") == true }
    print("Private canvas host rows and columns \(dimensions)")
    observation.cancel()
    await observation.value
    let closed = await app.close(target)
    XCTAssertTrue(closed)
    XCTAssertNil(app.terminalSelection)
    XCTAssertEqual(app.retainedContext, .host("primary"))
  }

  func testKittyResponderPreservesPhysicalReleasesAndIMEUsesHiddenCursor() async throws {
    _ = NSApplication.shared
    let session = TerminalSession()
    let client = CanvasTransport()
    let binding = Task {
      await session.bind(
        workspace: .init(host: "local", worktree: "worktree"), runtime: "test", client: client)
    }
    defer {
      binding.cancel()
      session.unbind()
    }
    let (window, host) = canvasWindow(session)
    defer {
      window.contentView = nil
      window.close()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.controlling }
    await client.output("\u{1b}[>31u\u{1b}[?25l\u{1b}[6;20H")
    let view = try XCTUnwrap(find(TerminalResponder.InputView.self, in: host).first)
    XCTAssertTrue(window.makeFirstResponder(view))
    try await until { view.parent.screen.kittyKeyboardFlags == 31 }
    XCTAssertNil(view.parent.screen.cursor)
    XCTAssertEqual(view.parent.screen.inputCursor, .init(column: 19, row: 5))
    view.keyDown(with: try keyEvent(window, 36, "\r", []))
    let up = try keyEvent(window, 36, "\r", [], type: .keyUp)
    view.keyUp(with: up)
    view.keyUp(with: up)
    view.keyDown(with: try keyEvent(window, 123, "", [.command, .shift]))
    view.keyUp(with: try keyEvent(window, 123, "", [.command, .shift], type: .keyUp))
    view.keyDown(with: try keyEvent(window, 36, "\r", []))
    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertTrue(window.makeFirstResponder(view))
    view.keyUp(with: up)
    let none = NSRange(location: NSNotFound, length: 0)
    view.setMarkedText("a🦊好", selectedRange: .init(location: 3, length: 0), replacementRange: none)
    var actual = none
    let candidate = view.firstRect(forCharacterRange: .init(location: 1, length: 1), actualRange: &actual)
    XCTAssertEqual(actual, NSRange(location: 1, length: 2))
    let point = view.convert(window.convertPoint(fromScreen: candidate.origin), from: nil)
    XCTAssertEqual(point.y, 16 + 6 * TerminalLayout.row, accuracy: 1)
    XCTAssertGreaterThan(point.x, 16 + 19 * view.parent.layout.column)
    view.insertText("🦊好", replacementRange: none)
    try await until { await client.frames.filter { $0.opcode == .input }.count >= 7 }
    let bytes = await client.frames.filter { $0.opcode == .input }.map {
      String(decoding: $0.payload, as: UTF8.self)
    }
    XCTAssertEqual(
      bytes,
      [
        "\u{1b}[13u", "\u{1b}[13;1:3u", "\u{1b}[1;10:1D", "\u{1b}[1;10:3D",
        "\u{1b}[13u", "\u{1b}[13;1:3u", "🦊好"
      ])
    await client.output("\u{1b}[?1002h\u{1b}[?1006h")
    try await until { view.parent.screen.mouseMode == 1002 && view.parent.screen.sgrMouse }
    for direction in [Int32(1), -1] {
      let scroll = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: direction, wheel3: 0))
      scroll.flags = []
      view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scroll)))
    }
    try await until { await client.frames.filter { $0.opcode == .input }.count >= 9 }
    let gestures = await client.frames.filter { $0.opcode == .input }.dropFirst(bytes.count).map {
      String(decoding: $0.payload, as: UTF8.self)
    }
    XCTAssertTrue(gestures.first?.hasPrefix("\u{1b}[<66;") == true)
    XCTAssertTrue(gestures.last?.hasPrefix("\u{1b}[<67;") == true)
  }

  func testTheSmallPanelOnlyWatchesATerminalUntilTheFirstClick() async throws {
    _ = NSApplication.shared
    let session = TerminalSession()
    let client = CanvasTransport()
    let binding = Task {
      await session.bind(
        workspace: .init(host: "local", worktree: "worktree"), runtime: "test", client: client)
    }
    defer {
      binding.cancel()
      session.unbind()
    }
    let (window, host) = canvasWindow(session, watches: true)
    defer {
      window.contentView = nil
      window.close()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.canControl }
    try await Task.sleep(for: .milliseconds(120))
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(session.controlling)
    XCTAssertTrue(find(TerminalResponder.InputView.self, in: host).isEmpty, "Nothing takes the keyboard")
    XCTAssertEqual(session.screen?.viewport, .init(columns: 80, rows: 24), "Its size belongs to others")
    let quiet = await client.frames.filter { $0.opcode == .input }
    XCTAssertTrue(quiet.isEmpty)

    try clickCompanion(host, at: CGPoint(x: 120, y: 120))
    try await until { session.controlling }
    try await until { !find(TerminalResponder.InputView.self, in: host).isEmpty }
    // What folding the panel does. The view must not take the terminal back while it fades.
    session.setControl(false)
    try await until { session.canControl }
    try await Task.sleep(for: .milliseconds(120))
    XCTAssertFalse(session.controlling)
  }

  func testAWatchedTerminalShowsTheRowsAroundItsCursor() {
    func hidden(_ visible: Int, cursor: Int, full: Bool = false) -> Int {
      TerminalLayout.hiddenRows(of: 24, showing: visible, cursor: cursor, isFullScreen: full)
    }
    XCTAssertEqual(hidden(10, cursor: 5), 0)
    XCTAssertEqual(hidden(10, cursor: 20), 11)
    XCTAssertEqual(hidden(10, cursor: 2, full: true), 14)
    XCTAssertEqual(hidden(30, cursor: 23, full: true), 0)
  }

  func testCommandHoverAndClickResolveOnlyTheCurrentLinkAndJumpToPrompts() async throws {
    _ = NSApplication.shared
    let session = TerminalSession()
    let client = CanvasTransport()
    let binding = Task {
      await session.bind(
        workspace: .init(host: "local", worktree: "worktree"), runtime: "test", client: client)
    }
    defer {
      binding.cancel()
      session.unbind()
    }
    var opened: [URL] = []
    let (window, host) = canvasWindow(session) { opened.append($0.url) }
    defer {
      window.contentView = nil
      window.close()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.controlling }
    let view = try XCTUnwrap(find(TerminalResponder.InputView.self, in: host).first)
    XCTAssertTrue(window.makeFirstResponder(view))
    await client.output("\r\n\u{1b}]8;;http://localhost:3000/first\u{7}Docs\u{1b}]8;;\u{7}")
    try await until { view.parent.screen.visibleText.contains("Docs") }
    func mouse(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(.init(x: 24, y: 40), to: nil),
          modifierFlags: flags, timestamp: 1, windowNumber: window.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseMoved(with: try mouse(.mouseMoved, flags: .command))
    try await until { view.parent.hoveredLink.wrappedValue?.url.lastPathComponent == "first" }
    try captureCanvas(host, name: "terminal-link")
    view.mouseDown(with: try mouse(.leftMouseDown, flags: []))
    view.mouseUp(with: try mouse(.leftMouseUp, flags: []))
    XCTAssertTrue(opened.isEmpty, "Output, hover and ordinary clicks must never open a link")
    await client.output("\r\u{1b}]8;;http://localhost:3000/second\u{7}Docs\u{1b}]8;;\u{7}")
    try await until { await session.link(at: .init(column: 0, row: 1))?.url.lastPathComponent == "second" }
    view.mouseDown(with: try mouse(.leftMouseDown, flags: .command))
    view.mouseUp(with: try mouse(.leftMouseUp, flags: .command))
    try await until { !opened.isEmpty }
    XCTAssertEqual(opened.map(\.absoluteString), ["http://localhost:3000/second"])
    view.mouseMoved(with: try mouse(.mouseMoved, flags: []))
    XCTAssertNil(view.parent.hoveredLink.wrappedValue)
    await client.output(
      String(repeating: "\r\n\u{1b}]133;A\u{7}$ cmd\r\n\u{1b}]133;C\u{7}output\u{1b}]133;D;0\u{7}", count: 30)
    )
    try await until { view.parent.screen.scrollOffset > 10 }
    let bottom = view.parent.screen.scrollOffset
    XCTAssertTrue(view.performKeyEquivalent(with: try keyEvent(window, 126, "", .command)))
    try await until { view.parent.screen.scrollOffset < bottom }
    let older = view.parent.screen.scrollOffset
    XCTAssertTrue(view.performKeyEquivalent(with: try keyEvent(window, 125, "", .command)))
    try await until { view.parent.screen.scrollOffset > older }
    let input = await client.frames.filter { $0.opcode == .input }
    XCTAssertTrue(input.isEmpty)
  }

  func testFindBarEditsHistorySelectionAndReturnsKeyboardFocusOnEscape() async throws {
    _ = NSApplication.shared
    let session = TerminalSession()
    let client = CanvasTransport()
    let binding = Task {
      await session.bind(
        workspace: .init(host: "local", worktree: "worktree"), runtime: "test", client: client)
    }
    defer {
      binding.cancel()
      session.unbind()
    }
    let (window, host) = canvasWindow(session)
    defer {
      window.contentView = nil
      window.close()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.controlling }
    let view = try XCTUnwrap(find(TerminalResponder.InputView.self, in: host).first)
    XCTAssertTrue(window.makeFirstResponder(view))
    await client.output(String(repeating: "\r\nline", count: 48) + "\r\nHELLO hello")
    try await until { view.parent.screen.scrollOffset > 12 }
    XCTAssertTrue(view.performKeyEquivalent(with: try keyEvent(window, 3, "f", .command)))
    try await until { self.find(NSTextField.self, in: host).contains(where: \.isEditable) }
    let field = try XCTUnwrap(find(NSTextField.self, in: host).first(where: \.isEditable))
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.insertText("hello", replacementRange: editor.selectedRange())
    try await until { view.parent.screen.matches?.count == 3 }
    XCTAssertEqual(view.parent.screen.matches?.position, 1)
    XCTAssertEqual(view.parent.screen.matches?.visible.count, 2)
    try captureCanvas(host, name: "terminal-find")
    session.find("hello", step: .older)
    session.find("hello", step: .older)
    try await until { view.parent.screen.matches?.position == 3 }
    XCTAssertEqual(view.parent.screen.scrollOffset, 0)
    editor.keyDown(with: try keyEvent(window, 53, "\u{1b}", []))
    try await until { window.firstResponder === view && view.parent.screen.matches == nil }
    let packets = await client.frames.filter { $0.opcode == .input }
    XCTAssertTrue(packets.isEmpty)
  }

  func testDraggingAtBothEdgesExtendsSelectionIntoHistoryAndStopsOnRelease() async throws {
    _ = NSApplication.shared
    let session = TerminalSession()
    let client = CanvasTransport()
    let binding = Task {
      await session.bind(
        workspace: .init(host: "local", worktree: "worktree"), runtime: "test", client: client)
    }
    defer {
      binding.cancel()
      session.unbind()
    }
    let (window, host) = canvasWindow(session)
    defer {
      window.contentView = nil
      window.close()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.controlling }
    let view = try XCTUnwrap(find(TerminalResponder.InputView.self, in: host).first)
    XCTAssertTrue(window.makeFirstResponder(view))
    await client.output((0..<90).map { "\r\nitem-\($0)   " }.joined())
    try await until { view.parent.screen.scrollOffset >= 50 }
    func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat, count: Int = 1) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(.init(x: x + 16, y: y + 16), to: nil), modifierFlags: [],
          timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 2,
          clickCount: count, pressure: 1))
    }
    let bottom = view.parent.screen.scrollOffset
    view.mouseDown(with: try mouse(.leftMouseDown, x: 71, y: 8))
    view.mouseDragged(with: try mouse(.leftMouseDragged, x: 0, y: -110))
    try await until { (view.parent.selection?.start.row ?? bottom) < bottom - 8 }
    view.mouseUp(with: try mouse(.leftMouseUp, x: 0, y: -110))
    let chosen = try XCTUnwrap(session.textSelection)
    let text = await session.selectedText()
    XCTAssertEqual(text, (chosen.start.row...bottom).map { "item-\($0 - 1)" }.joined(separator: "\n"))
    try await Task.sleep(for: .milliseconds(75))
    let held = session.screen?.scrollOffset
    try await Task.sleep(for: .milliseconds(95))
    XCTAssertEqual(session.screen?.scrollOffset, held)
    XCTAssertEqual(session.textSelection, chosen)
    view.mouseDown(with: try mouse(.leftMouseDown, x: 0, y: 8))
    view.mouseDragged(with: try mouse(.leftMouseDragged, x: 68, y: 596))
    try await until { view.parent.screen.scrollOffset == bottom }
    view.mouseUp(with: try mouse(.leftMouseUp, x: 68, y: 596))
    let forward = await session.selectedText()
    XCTAssertTrue(forward?.hasSuffix("item-89") == true)
    view.mouseDown(with: try mouse(.leftMouseDown, x: 12, y: 8, count: 3))
    view.mouseUp(with: try mouse(.leftMouseUp, x: 12, y: 8, count: 3))
    let line = await session.selectedText()
    XCTAssertEqual(line, "item-\(bottom - 1)")
    view.selectAll(nil)
    let all = await session.selectedText()
    XCTAssertTrue(all?.hasPrefix("hello 中文\nitem-0\n") == true)
    XCTAssertTrue(all?.hasSuffix("item-89") == true)
  }

  func testLiveAttachmentMouseInputIMEAndLocalClear() async throws {
    _ = NSApplication.shared
    let session = TerminalSession()
    let client = CanvasTransport()
    let key = OrcaWorkspace.Key(host: "local", worktree: "worktree")
    let binding = Task { await session.bind(workspace: key, runtime: "test", client: client) }
    defer {
      binding.cancel()
      session.unbind()
    }
    let (window, host) = canvasWindow(session)
    defer {
      window.contentView = nil
      window.close()
    }
    try await until { session.terminals.count == 1 }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { await client.frames.count >= 2 }
    XCTAssertTrue(session.controlling)
    let view = try XCTUnwrap(find(TerminalResponder.InputView.self, in: host).first)
    XCTAssertTrue(window.makeFirstResponder(view))
    XCTAssertTrue(window.firstResponder === view)
    let layout = view.parent.layout
    XCTAssertEqual(layout.size, CGSize(width: 592, height: 556))
    let first = await client.frames
    XCTAssertEqual(first.map(\.opcode), [.claimViewport, .resize])
    XCTAssertEqual(try JSONValue.decode(from: first[1].payload), layout.viewport.json)

    func mouse(_ type: NSEvent.EventType, column: Int) throws -> NSEvent {
      let rect = layout.frame(.init(column: column, row: 0))
      let local = CGPoint(x: rect.midX + 16, y: rect.midY + 16)
      return try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(local, to: nil),
          modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try mouse(.leftMouseDown, column: 0))
    view.mouseDragged(with: try mouse(.leftMouseDragged, column: 4))
    view.mouseUp(with: try mouse(.leftMouseUp, column: 4))
    XCTAssertEqual(view.parent.selection?.text(from: view.parent.screen), "hello")
    let menu = view.terminalMenu()
    XCTAssertTrue(menu.enabled(.copy))
    XCTAssertEqual(TerminalMenu.Command.clear.shortcut, "⌥⌘K")

    view.keyDown(with: try keyEvent(window, 8, "c", .control))
    view.keyDown(with: try keyEvent(window, 2, "d", .control))
    view.keyDown(with: try keyEvent(window, 37, "l", .control))
    view.keyDown(with: try keyEvent(window, 126, "", []))
    view.keyDown(with: try keyEvent(window, 3, "f", .option))
    let none = NSRange(location: NSNotFound, length: 0)
    view.setMarkedText("ni好", selectedRange: .init(location: 2, length: 1), replacementRange: none)
    XCTAssertTrue(view.hasMarkedText())
    let candidate = view.firstRect(forCharacterRange: .init(location: 2, length: 1), actualRange: nil)
    XCTAssertGreaterThan(candidate.width, layout.column)
    XCTAssertEqual(candidate.height, TerminalLayout.row)
    view.insertText(NSAttributedString(string: "你好🦊"), replacementRange: none)
    XCTAssertFalse(view.hasMarkedText())
    view.pasteText("a\r\nb")
    try await until { await client.frames.count >= 9 }
    let bytes = await client.frames.filter { $0.opcode == .input }.map {
      String(decoding: $0.payload, as: UTF8.self)
    }
    XCTAssertEqual(
      bytes,
      [
        "\u{3}", "\u{4}", "\u{c}", "\u{1b}OA", "\u{1b}f", "你好🦊",
        "\u{1b}[200~a\nb\u{1b}[201~"
      ])
    XCTAssertFalse(view.performKeyEquivalent(with: try keyEvent(window, 40, "k", .command)))
    XCTAssertTrue(view.performKeyEquivalent(with: try keyEvent(window, 40, "k", [.command, .option])))
    try await until { session.screen?.visibleText.contains("hello") == false }
    try await until { await client.clears == 1 }
    await client.output(String(repeating: "discard\r\n", count: 60))
    try await until { (session.screen?.totalRows ?? 0) > 50 }
    view.rightMouseDown(with: try mouse(.rightMouseDown, column: 3))
    try await until { view.parent.menu.wrappedValue != nil }
    try captureCanvas(host, name: "terminal-menu")
    view.keyDown(with: try keyEvent(window, 126, "", []))
    XCTAssertEqual(view.parent.menu.wrappedValue?.active, .clear)
    view.keyDown(with: try keyEvent(window, 36, "\r", []))
    try await until { await client.clears == 2 }
    XCTAssertNil(view.parent.menu.wrappedValue)
    XCTAssertEqual(session.screen?.totalRows, session.screen?.viewport.rows)
    XCTAssertFalse(session.screen?.visibleText.contains("discard") == true)
    XCTAssertTrue(session.screen?.bracketedPaste == true)
    XCTAssertTrue(session.screen?.applicationCursor == true)
    let afterClear = await client.frames
    XCTAssertEqual(afterClear.count, 9)
    for width in [622, 640, 652] {
      window.setContentSize(.init(width: width, height: 604))
      host.layoutSubtreeIfNeeded()
    }
    try await until { await client.frames.count >= 11 }
    let resized = await client.frames
    XCTAssertEqual(resized.count, 11)
    XCTAssertEqual(
      try JSONValue.decode(from: resized[10].payload),
      TerminalViewport(columns: Int(620 / TerminalLayout.cellWidth), rows: 35).json)
  }

  func testHostSearchKeepsSourceAndDirectSSHDestination() throws {
    let data = CompanionSnapshot(hosts: RenderExamples.hosts)
    let local = QuickDestination.search("lcl", in: data, ports: [], hostsOnly: true)
    let alias = QuickDestination.search("sdo1", in: data, ports: [], hostsOnly: true)
    let paired = QuickDestination.search("gp1", in: data, ports: [], hostsOnly: true)
    let direct = QuickDestination.search("dev@build", in: data, ports: [], hostsOnly: true)
    XCTAssertEqual(local.first?.id, .start("desktop"))
    XCTAssertEqual(alias.first?.id, .start("dev"))
    XCTAssertEqual(paired.first?.id, .start("gpu"))
    XCTAssertEqual(direct.first?.id, .ssh("dev@build"))
    XCTAssertEqual(SSHHostPicker.preview(direct.first, host: nil), "dev@build")
    let host = CompanionHost(
      id: "build", source: "desktop", title: "build", connected: false,
      sshAlias: "dev@build", hostname: "build.local")
    XCTAssertEqual(SSHHostPicker.preview(nil, host: host), "dev@build")
    XCTAssertEqual(SSHHostPicker.preview(nil, host: nil), "user@host")
  }

  func testHostPickerClickAndReturnOpenThePairedTerminalWithoutSSH() async throws {
    let mac = try XCTUnwrap(RenderExamples.hosts.first(where: \.local))
    let alias = CompanionHost(
      id: "alias:box", source: mac.id, title: "box", connected: false, sshAlias: "box")
    let paired = CompanionHost(id: "primary", source: "primary", title: "box", connected: true)
    let hosts = [mac, alias, paired]
    for key in [nil, ShellKeyCode.returnKey, ShellKeyCode.enter] {
      let initial = key == ShellKeyCode.enter ? [mac, alias] : hosts
      let ui = try await RenderExamples.window(.term, snapshot: RenderExamples.snapshot(hosts: initial))
      let peer = CanvasTransport()
      ui.store.primary.remoteIdentity = Data([1])
      ui.store.primary.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
      ui.store.primary.wsClient = peer
      ui.launch(.add(.term), beside: nil)
      try await withWindow(ui, .light, EmptyView()) { view in
        if let key {
          XCTAssertTrue(ui.routeKey(ShellKeyCode.downArrow, composing: false))
          if key == ShellKeyCode.enter {
            // The selected SSH row becomes a direct Orca row while the picker is open.
            ui.store.snapshot = RenderExamples.snapshot(hosts: hosts)
          }
          XCTAssertTrue(ui.routeKey(key, composing: false))
        } else {
          // Click where the disclosure used to be on the second row.
          let panel = ui.hover.launchPanel
          try clickCompanion(view, at: .init(x: panel.maxX - 24, y: panel.minY + 104))
        }
        XCTAssertNil(ui.choices.active)
        XCTAssertNil(ui.hover.launch)
      }
      try await until { ui.store.selection == .terminal(host: paired.id, handle: "terminal-test") }
      let creations = await peer.creations
      XCTAssertEqual(creations.count, 1)
      XCTAssertEqual(creations.first?["worktree"], "id:global-floating-terminal")
      XCTAssertNil(creations.first?["command"])
    }
  }

  func testCompanionTerminalAndCreationRetinaRenders() async throws {
    for scheme in [ColorScheme.light, .dark] {
      let term = try await RenderExamples.window(.term)
      let terminal = try RenderExamples.terminalContent(term, scheme)
      try await render("terminal", scheme, CompanionFrame(ui: term) { terminal })
      term.launch(.add(.term), beside: .init(x: 160, y: 10, width: 68, height: 24))
      try await render("term-hosts", scheme, CompanionFrame(ui: term) { terminal })
      let gpu: [CompanionHost] = ["gpu-worker-02", "gpu-train-a100", "gpu-eval-01"].map {
        .init(id: $0, source: "desktop", title: $0, connected: false, sshAlias: $0)
      }
      term.store.snapshot = .init(
        terminals: RenderExamples.terminals(), hosts: [RenderExamples.hosts[1]] + gpu)
      try await render(
        "term-hosts-filtered", scheme, CompanionFrame(ui: term) { terminal },
        fields: ["gpu"])
      let project = try await RenderExamples.window(.projects)
      let store = project.store
      let target = RenderExamples.project
      let remote = try XCTUnwrap(store.snapshot.parent(target)?.branches.last)
      let extra = ["lab-1", "gpu"].map { host in
        let key = OrcaWorkspace.Key(host: "ssh:" + (host == "lab-1" ? "box" : "gpu"), worktree: "main")
        return CompanionBranch(
          .worktree(source: "desktop", key: key, tab: nil),
          title: "main", host: host, rail: 2, rows: [])
      }
      store.catalogBranches[target] = store.worktrees(for: target) + extra
      project.create(target)
      let chat = try RenderExamples.chatContent(.projects)
      try await render("launch-project", scheme, CompanionFrame(ui: project) { chat })
      project.create(target, worktree: true)
      // The base comes from a list.
      try await render(
        "launch-worktree", scheme, CompanionFrame(ui: project) { chat }, fields: ["feat/file-preview"])
      project.create(remote.id)
      try await render("launch", scheme, CompanionFrame(ui: project) { chat })
      XCTAssertEqual(project.hover.launchPanel.width, 288)
      project.hover.clear()
      let empty = try await RenderExamples.window(.projects, empty: true)
      let branch = try XCTUnwrap(empty.store.snapshot.projects.first?.branches.last?.id)
      let ticket = empty.store.retention.sidebarAction()
      empty.store.retention.didClose(try XCTUnwrap(branch.groupKey), remaining: 0, action: ticket)
      empty.store.selection = branch
      XCTAssertEqual(empty.store.retainedContext, branch)
      try await render("retained-worktree", scheme, CompanionScene(ui: empty))
    }
  }

  private func render<Content: View>(
    _ name: String, _ scheme: ColorScheme, _ content: Content,
    fields: [String] = []
  ) async throws {
    _ = NSApplication.shared
    let size = CompanionLayout(minimal: false, files: false).size
    let bounds = CGRect(origin: .zero, size: size)
    let root = content.frame(width: size.width, height: size.height)
      .environment(\.displayScale, 2)
      .environment(\.colorScheme, scheme).environment(\.allowsRuntimeRequests, false)
      .environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(140))
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(window.isVisible)
    if !fields.isEmpty {
      let inputs = find(NSTextField.self, in: host).filter(\.isEditable)
        .sorted { $0.convert(.zero, to: nil as NSView?).y > $1.convert(.zero, to: nil as NSView?).y }
      XCTAssertEqual(inputs.count, fields.count)
      for (field, value) in zip(inputs, fields) {
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(value, replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, value)
      }
      window.makeFirstResponder(nil)
      try await Task.sleep(for: .milliseconds(100))
      host.layoutSubtreeIfNeeded()
    }
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    host.cacheDisplay(in: bounds, to: bitmap)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(data.count, 12_000)
    if let path = ProcessInfo.processInfo.environment["FORCAS_TERMINAL_RENDER_DIR"] {
      let folder = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let filename = name + (scheme == .light ? "-light.png" : "-dark.png")
      try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
    }
  }
}
