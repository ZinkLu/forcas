import AppKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import ForcasChatUI

final class ChatComposerPolishTests: XCTestCase {
  func testCaretReplacesOnlyCurrentTokenAndPreservesUnicodeAndEscapes() throws {
    let draft = "🌊 看 @oriLater   then $review"
    let token = try XCTUnwrap(ComposerToken(draft, caret: "🌊 看 @ori".utf16.count))
    let file = OrcaComposerCommand(.file, name: #"Docs/A \"B\".md"#)
    XCTAssertEqual(token.query, "ori")
    XCTAssertEqual((draft as NSString).substring(with: token.replacementRange), "@oriLater")
    XCTAssertEqual(token.inserting(file), #"🌊 看 @"Docs/A \\\"B\\\".md"   then $review"#)
    XCTAssertNil(ComposerToken(draft, caret: 1))
    XCTAssertNil(ComposerToken(draft, caret: draft.utf16.count + 1))
    XCTAssertNil(ComposerToken("foo@example.org"))
  }

  func testPillsOnlyStyleCommittedTokens() {
    let text = #"/plan check @src/File.swift $elyx @"Docs/Welcome \"Home\".md" "#
    XCTAssertEqual(
      ComposerPills.ranges(in: text).map { (text as NSString).substring(with: $0) },
      ["/plan", "@src/File.swift", "$elyx", #"@"Docs/Welcome \"Home\".md""#])
    for input in [
      "@partial", "$partial", "@\"partial path", "mail@site.com ", "hello /tmp ", "/usr/local ", "$(shell) "
    ] {
      XCTAssertTrue(ComposerPills.ranges(in: input).isEmpty)
    }
  }

  @MainActor
  func testRingBoundsAndWarningTints() {
    let glass = Glass(.light)
    XCTAssertEqual(ComposerContextRing.fraction(-1), 0)
    XCTAssertEqual(ComposerContextRing.fraction(42), 0.42, accuracy: 0.001)
    XCTAssertEqual(ComposerContextRing.fraction(124), 1)
    XCTAssertEqual(ComposerContextRing.tint(48, glass), glass.accent)
    XCTAssertEqual(ComposerContextRing.tint(84, glass), glass.amber)
    XCTAssertNotEqual(ComposerContextRing.tint(90, glass), glass.amber)
  }

  @MainActor
  func testContextRingKeepsAHollowCenterAndVisibleTrack() throws {
    _ = NSApplication.shared
    let renderer = ImageRenderer(
      content: ComposerContextRing(value: 48)
        .background(Color.white).environment(\.colorScheme, .light))
    renderer.scale = 2
    let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    func ink(_ x: Int) throws -> CGFloat {
      try XCTUnwrap(image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)).greenComponent
    }
    // Centered at 11.5 pt, with the progress stroke on the right and track on the left.
    XCTAssertGreaterThan(try ink(23), 0.98)
    XCTAssertLessThan(try ink(36), 0.3)
    XCTAssertGreaterThan(try ink(10), 0.7)
    XCTAssertLessThan(try ink(10), 0.96)
  }

  @MainActor
  func testPastingUsesOnlyExplicitClipboardObjects() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var actions = ChatComposerActions()
    var received: [Data] = []
    var urls: [URL] = []
    actions.pasteImages = { received = $0 }
    actions.importImages = { urls = $0 }
    board.setString("/tmp/screenshot.png", forType: .string)
    XCTAssertFalse(actions.paste(board, selection: .init(location: 0, length: 0), images: true))
    XCTAssertTrue(received.isEmpty)
    XCTAssertTrue(urls.isEmpty)
    board.clearContents()
    let image = try XCTUnwrap(NSImage(systemSymbolName: "photo", accessibilityDescription: nil))
    let data = try XCTUnwrap(image.tiffRepresentation)
    board.setData(data, forType: .tiff)
    XCTAssertTrue(actions.paste(board, selection: .init(location: 0, length: 0), images: true))
    XCTAssertEqual(received.count, 1)
    XCTAssertTrue(try XCTUnwrap(received.first).starts(with: [137, 80, 78, 71]))
    board.clearContents()
    let file = URL(fileURLWithPath: "/tmp/screenshot.png")
    board.writeObjects([file as NSURL])
    XCTAssertTrue(actions.paste(board, selection: .init(location: 0, length: 0), images: true))
    XCTAssertEqual(urls, [file])
    board.clearContents()
    let large = String(repeating: "中", count: 12_000)
    board.setString(large, forType: .string)
    let selection = NSRange(location: 2, length: 4)
    actions.pasteTextAttachment = { $0 == large && $1 == selection }
    XCTAssertTrue(actions.paste(board, selection: selection, images: false))
  }

  func testQueueMoveRejectsOtherPublicationsAndProtectedCards() throws {
    let a = try queuedCard(id: "a")
    let b = try queuedCard(id: "b")
    let mail = try queuedCard(id: "c", mail: true)
    let scope = UUID()
    let drag = QueueDrag(scope: scope, message: a.id)
    let cards = [a, b, mail]
    XCTAssertEqual(drag.source(in: cards, scope: scope, target: b), a)
    XCTAssertNil(drag.source(in: cards, scope: UUID(), target: b))
    XCTAssertNil(drag.source(in: cards, scope: scope, target: mail))
    XCTAssertNil(drag.source(in: cards, scope: scope, target: a))
    XCTAssertNil(drag.source(in: [b], scope: scope, target: b))
    XCTAssertNil(QueueDrag(scope: scope, message: mail.id).source(in: cards, scope: scope, target: a))
  }

  private func queuedCard(id: String, mail: Bool = false) throws -> OrcaQueueCard {
    var body: [String: JSONValue] = [
      "kind": "message", "role": "user",
      "blocks": [["type": "text", "text": "验证完灵动岛双翼形态后，顺手测一下 SSH 端口转发关闭逻辑。"]]
    ]
    if mail { body["from"] = "worker" }
    return try XCTUnwrap(
      OrcaQueueCard([
        "messageId": .string(id), "position": 1, "state": "waiting", "body": .object(body)
      ]))
  }

  @MainActor
  func testEditorFontAndKeyboard() async throws {
    _ = NSApplication.shared
    let handle = ComposerEditorHandle()
    var input = "把灵动岛需要你角标调成实心琥珀，收拢动画压到 260ms"
    var keys: [ComposerKey] = []
    let field = ComposerEditor(
      text: Binding(get: { input }, set: { input = $0 }), handle: handle, editable: true,
      placeholder: "",
      onKey: {
        keys.append($0)
        return true
      })
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 500, height: 100), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: field.frame(width: 480, height: 80))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let view = try XCTUnwrap(handle.view)
    let font = try XCTUnwrap(view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    XCTAssertEqual(font.pointSize, 13)
    XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.bold))
    let latin = try XCTUnwrap(
      view.textStorage?.attribute(.font, at: input.utf16.count - 1, effectiveRange: nil) as? NSFont)
    XCTAssertEqual(
      latin, NSFont.systemFont(ofSize: 13, weight: .regular))
    XCTAssertEqual(view.focusRingType, .none)
    XCTAssertEqual(view.height(for: 480, lines: 6), 18)
    XCTAssertGreaterThan(view.height(for: 120, lines: 6), 18)
    handle.focus()
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
      view.keyDown(with: event)
    }
    view.setSelectedRange(.init(location: view.string.utf16.count, length: 0))
    try key(36, .shift)
    XCTAssertTrue(input.hasSuffix("\n"))
    XCTAssertTrue(keys.isEmpty)
    try key(36)
    try key(36, .command)
    try key(36, [.command, .shift])
    try key(76, [.control, .shift])
    try key(126)
    try key(125)
    try key(48)
    try key(53)
    XCTAssertEqual(
      keys,
      [.submit(command: false), .submit(command: true), .steerHead, .steerHead, .up, .down, .tab, .escape])
    view.insertText("@ov", replacementRange: view.selectedRange())
    let token = try XCTUnwrap(view.token)
    XCTAssertTrue(handle.insert(.init(.file, name: "overview.elyx"), for: token))
    XCTAssertTrue(input.hasSuffix("\n@overview.elyx "))
    XCTAssertFalse(handle.insert(.init(.file, name: "other"), for: token))
    view.setMarkedText(
      "zhong", selectedRange: .init(location: 5, length: 0), replacementRange: view.selectedRange())
    XCTAssertTrue(view.hasMarkedText())
    XCTAssertNil(view.token)
    try key(36)
    XCTAssertEqual(keys.count, 8)
    view.unmarkText()
  }

  @MainActor
  private func editor(in view: NSView) -> ComposerTextView? {
    if let text = view as? ComposerTextView { return text }
    for child in view.subviews {
      if let field = editor(in: child) { return field }
    }
    return nil
  }

  @MainActor
  func testMarkedTextKeepsRunningChatWithinPane() async throws {
    struct Chat: View {
      let compact: Bool
      let state: ChatComposerState
      let row: ChatRow
      let callbacks: ChatCallbacks
      @State private var draft = ""

      var body: some View {
        ChatTranscript(rows: [row], callbacks: callbacks, isCompact: compact)
          .composerDock(transcriptID: "ime") {
            ChatComposer(text: $draft, state: state).padding(.horizontal, compact ? 12 : 16)
          }
      }
    }

    _ = NSApplication.shared
    let text = String(repeating: "窄窗口中文输入测试", count: 100)
    let row = try AgentFixtures.row(
      ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": .string(text)]]], "reply")
    for compact in [true, false] {
      let width: CGFloat = compact ? 384 : 360
      let pool = CanvasPagePool()
      var height: CGFloat = 0
      var callbacks = ChatCallbacks()
      callbacks.dockHeight = { height = $0 }
      let chat = Chat(compact: compact, state: sample(working: true), row: row, callbacks: callbacks)
        .environment(\.canvasPagePool, pool)
      let host = NSHostingView(rootView: chat)
      host.sizingOptions = []
      let window = NSWindow(
        contentRect: .init(x: 0, y: 0, width: width, height: 400), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer {
        pool.evictAll()
        window.close()
      }
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      let field = try XCTUnwrap(editor(in: host))
      let entry = pool.entry(forKey: "ime")
      for _ in 0..<200 where !entry.bridge.isPainted { try await Task.sleep(for: .milliseconds(20)) }
      XCTAssertTrue(entry.bridge.isPainted)
      XCTAssertTrue(window.makeFirstResponder(field))
      let initialWidth = field.bounds.width
      let initialHeight = height
      XCTAssertEqual(entry.webView.bounds.width, width)

      func checkWidths() async throws {
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(field.bounds.width, initialWidth)
        let scroll = try XCTUnwrap(field.enclosingScrollView)
        XCTAssertFalse(scroll.hasHorizontalScroller || scroll.hasVerticalScroller)
        XCTAssertEqual(entry.webView.bounds.width, width)
        let widths = try await entry.webView.evaluateJavaScript(
          """
          (() => {
            const box = document.getElementById('scroll');
            return [innerWidth, box.clientWidth, box.scrollWidth, box.scrollLeft];
          })()
          """)
        XCTAssertEqual(widths as? [Int], [Int(width), Int(width), Int(width), 0])
      }

      // The first marked character already makes Queue and Steer visible.
      field.setMarkedText(
        "zhong", selectedRange: .init(location: 5, length: 0), replacementRange: field.selectedRange())
      for _ in 0..<100 where height <= initialHeight { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertGreaterThan(height, initialHeight)
      XCTAssertTrue(field.hasMarkedText())
      try await checkWidths()
      field.insertText("中", replacementRange: field.markedRange())
      XCTAssertFalse(field.hasMarkedText())
      try await checkWidths()
    }
  }

  @MainActor
  func testComposerKeyboardSelectionAndDelivery() async throws {
    _ = NSApplication.shared
    var input = ""
    var calls: [OrcaChatDelivery] = []
    var stops = 0
    var skills: [String] = []
    var state = sample(working: true)
    state.commands = [
      .init(.skill, name: "elyx"), .init(.skill, name: "elyx-code"), .init(.command, name: "plan")
    ]
    var actions = ChatComposerActions()
    actions.selectSkill = { skills.append($0.name) }
    actions.send = { calls.append($0) }
    actions.stop = { stops += 1 }
    actions.files = { _ in [.init(.file, name: "Overview notes.md")] }
    let root = ChatComposer(
      text: Binding(get: { input }, set: { input = $0 }), state: state, actions: actions
    )
    .frame(width: 584, height: 400, alignment: .bottom)
    let host = NSHostingView(rootView: root)
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 584, height: 400), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(editor(in: host))
    XCTAssertTrue(window.makeFirstResponder(field))
    func key(_ key: ComposerKey) throws {
      XCTAssertTrue(try XCTUnwrap(field.editor).onKey(key))
    }
    func replace(_ text: String) {
      field.insertText(text, replacementRange: .init(location: 0, length: field.string.utf16.count))
    }
    replace("$el")
    try await Task.sleep(for: .milliseconds(50))
    try key(.down)
    try key(.tab)
    XCTAssertEqual(input, "$elyx-code ")
    XCTAssertEqual(skills, ["elyx-code"])
    replace("/pl")
    try await Task.sleep(for: .milliseconds(50))
    try key(.submit(command: false))
    XCTAssertEqual(input, "/plan ")
    XCTAssertTrue(calls.isEmpty)
    replace("Use @ov for review")
    field.setSelectedRange(.init(location: "Use @ov".utf16.count, length: 0))
    try await Task.sleep(for: .milliseconds(200))
    try key(.tab)
    XCTAssertEqual(input, #"Use @"Overview notes.md" for review"#)
    XCTAssertNil(field.token)
    replace("$el")
    try await Task.sleep(for: .milliseconds(50))
    try key(.escape)
    XCTAssertEqual(stops, 0)
    try key(.submit(command: false))
    try await Task.sleep(for: .milliseconds(20))
    try key(.submit(command: true))
    try await Task.sleep(for: .milliseconds(20))
    try key(.escape)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(calls, [.steer, .queue])
    XCTAssertEqual(stops, 1)
  }

  @MainActor
  private func sample(working: Bool, planning: Bool = false) -> ChatComposerState {
    var state = ChatComposerState()
    state.agent = "claude"
    state.modelLabel = "Neon"
    state.effortLabel = "XHigh"
    state.effort = "xhigh"
    state.canAttach = true
    state.changeModel = true
    state.changeOptions = true
    state.supportsCompact = true
    state.working = working
    state.canSend = !working
    state.offersQueue = working
    state.offersSteer = working
    state.canQueue = working
    state.canSteer = working
    state.canStop = working
    let efforts: [JSONValue] = ["Low", "Medium", "High", "XHigh"].map {
      ["value": .string($0.lowercased()), "label": .string($0)]
    }
    let catalog: [JSONValue] = ["Neon", "Sonnet", "Opus"].map {
      [
        "id": .string($0.lowercased()), "label": .string($0), "efforts": .array(efforts),
        "supportsFastMode": true
      ]
    }
    state.catalog = .init([
      "models": .array(catalog),
      "current": [
        "model": "neon", "effort": "xhigh", "permissionMode": working ? "auto" : "accept-edits",
        "interactionMode": planning ? "plan" : "default", "fastMode": false
      ],
      "fastModeSupport": ["supported": true]
    ])
    state.contextUsage = .init(
      percent: working ? 48 : 42, tokens: working ? 96000 : 84000, window: 200000,
      categories: [
        .init(name: "Messages", tokens: working ? 64000 : 52000),
        .init(name: "Tool results", tokens: 24000),
        .init(name: "System instructions", tokens: 8000)
      ])
    return state
  }

  @MainActor
  func testComposerRenders() async throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_COMPOSER_RENDER_DIR"], path.hasPrefix("/")
    else { return }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    var actions = ChatComposerActions()
    actions.clearGoal = {}
    actions.removeTextAttachment = { _ in }
    var queue = QueueActions()
    queue.editable = { _ in true }
    queue.removable = { _ in true }
    queue.resume = {}
    let card = try queuedCard(id: "queued")
    let working = sample(working: true)
    let idle = sample(working: false)
    let prompt = "把灵动岛需要你角标调成实心琥珀，收拢动画压到 260ms"
    for scheme in [ColorScheme.light, .dark] {
      let empty = try await render("idle", height: 128, scheme: scheme, folder: folder) {
        ChatComposer(text: .constant(""), state: idle, actions: actions)
      }
      try await render("typing", height: 128, scheme: scheme, folder: folder) {
        ChatComposer(
          text: .constant("@overview.elyx $elyx Check the composer layout."),
          state: sample(working: false, planning: true), actions: actions)
      }
      try await render("working-empty", height: 128, scheme: scheme, folder: folder) {
        ChatComposer(text: .constant(""), state: working, actions: actions)
      }
      let streaming = try await render("working", height: 174, scheme: scheme, folder: folder) {
        QueueStrip([card], working: true, actions: queue)
        ChatComposer(text: .constant(prompt), state: working, actions: actions)
      }
      var activeQueue = queue
      activeQueue.resume = nil
      activeQueue.sendable = { _ in true }
      var active = sample(working: true, planning: true)
      active.catalog = .init([
        "current": ["model": "neon", "effort": "xhigh", "permissionMode": "auto", "interactionMode": "plan"],
        "threadGoal": ["current": ["objective": "Review the layout"]]
      ])
      active.contextUsage = .init(percent: 92)
      try await render("modes", height: 174, scheme: scheme, folder: folder) {
        QueueStrip([card], working: true, actions: activeQueue)
        ChatComposer(text: .constant(prompt), state: active, actions: actions)
      }
      var editing = working
      editing.editable = false
      try await render("queue-edit", height: 222, scheme: scheme, folder: folder) {
        QueueStrip([card], working: true)
        QueueEditor(
          text: .constant("Check the SSH port forwarding logic."), held: true,
          canSave: true, issue: nil, save: {}, cancel: {})
        ChatComposer(text: .constant(prompt), state: editing, actions: actions)
      }
      var images = idle
      images.textAttachments = [.init(id: UUID(), title: "Pasted text")]
      images.images = [
        .init(id: UUID(), title: "Idle.png", data: empty),
        .init(id: UUID(), title: "Working.png", data: streaming)
      ]
      try await render("attachments", height: 194, scheme: scheme, folder: folder) {
        ChatComposer(text: .constant("Compare the two layouts."), state: images, actions: actions)
      }
      for (name, menu, height) in [
        ("harness", ComposerMenu.harness, 432), ("permission", .permission, 340), ("context", .context, 342)
      ] {
        try await render(name, height: height, scheme: scheme, folder: folder) {
          ChatComposer(
            text: .constant("@overview.elyx "), state: sample(working: false, planning: true),
            initialMenu: menu, actions: actions)
        }
      }
      var typing = idle
      typing.commands = [
        .init(.skill, name: "elyx", description: "Inspect the design"),
        .init(.skill, name: "elyx-code", description: "Implement the design"),
        .init(.skill, name: "review")
      ]
      try await render("autocomplete", height: 242, scheme: scheme, folder: folder, focus: true) {
        ChatComposer(text: .constant("Use $"), state: typing, actions: actions)
      }
    }
  }

  @MainActor
  @discardableResult
  private func render<Content: View>(
    _ name: String, height: Int, scheme: ColorScheme, folder: URL, focus: Bool = false,
    @ViewBuilder content: () -> Content
  ) async throws -> Data {
    let bounds = NSRect(x: 0, y: 0, width: 632, height: height)
    let root = VStack(alignment: .leading, spacing: 8) { content() }
      .frame(width: 584).padding(24).frame(width: bounds.width, height: bounds.height, alignment: .bottom)
      .background(Glass(scheme).sheet).background(Glass(scheme).shell)
      .environment(\.colorScheme, scheme).environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    if focus {
      let field = try XCTUnwrap(editor(in: host))
      XCTAssertTrue(window.makeFirstResponder(field))
      field.setSelectedRange(.init(location: field.string.utf16.count, length: 0))
    }
    try await Task.sleep(for: .milliseconds(focus ? 320 : 150))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1264, pixelsHigh: height * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = bounds.size
    host.cacheDisplay(in: bounds, to: bitmap)
    XCTAssertEqual(bitmap.pixelsWide, 1264)
    XCTAssertEqual(bitmap.pixelsHigh, height * 2)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try data.write(
      to: folder.appendingPathComponent(name + (scheme == .dark ? "-dark" : "-light") + "@2x.png"))
    return data
  }
}

extension ChatComposerPolishTests {
  @MainActor func testIdleComposerHasOneLinePromptAndEightyPointLens() throws {
    _ = NSApplication.shared
    let host = NSHostingView(
      rootView: ChatComposer(text: .constant(""), state: .init())
        .frame(width: 592).environment(\.glassTier, .solid))
    XCTAssertEqual(host.fittingSize.height, 80, accuracy: 0.5)
    XCTAssertEqual(ChatComposer.placeholder, "Message, /command, or @file…")
  }
}

extension ChatComposerPolishTests {
  @MainActor
  func testTheContextPanelFollowsTheReadingAndLeavesWithIt() async throws {
    _ = NSApplication.shared
    func composer(_ usage: OrcaContextUsage?) -> some View {
      var state = sample(working: false)
      state.contextUsage = usage
      return ChatComposer(text: .constant(""), state: state, initialMenu: .context)
        .frame(width: 584, height: 400, alignment: .bottom).background(Color.white)
        .environment(\.colorScheme, .light).environment(\.glassTier, .solid)
        .environment(\.controlActiveState, .key)
    }
    let bounds = NSRect(x: 0, y: 0, width: 584, height: 400)
    let host = NSHostingView(rootView: composer(.init(percent: 42, tokens: 84000, window: 200_000)))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds

    // Only the panel draws above the composer. Its dark pixels are its text and its bar.
    func panel() throws -> Set<Int> {
      host.layoutSubtreeIfNeeded()
      let area = NSRect(x: 320, y: 100, width: 264, height: 200)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
      host.cacheDisplay(in: area, to: bitmap)
      var dark: Set<Int> = []
      for x in 0..<bitmap.pixelsWide {
        for y in 0..<bitmap.pixelsHigh {
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
          if max(color.redComponent, color.greenComponent) < 0.5 { dark.insert(y * bitmap.pixelsWide + x) }
        }
      }
      return dark
    }
    func settles(_ expected: (Set<Int>) -> Bool) async throws -> Bool {
      for _ in 0..<30 {
        if expected(try panel()) { return true }
        try await Task.sleep(for: .milliseconds(50))
      }
      return false
    }
    try await Task.sleep(for: .milliseconds(300))
    let opened = try panel()
    XCTAssertGreaterThan(opened.count, 100)
    host.rootView = composer(.init(percent: 77, tokens: 154_321, window: 200_000))
    let redrawn = try await settles { $0.count > 100 && $0 != opened }
    XCTAssertTrue(redrawn, "An open panel must follow the reading")
    host.rootView = composer(nil)
    let closed = try await settles(\.isEmpty)
    XCTAssertTrue(closed, "The panel must not outlive its ring")
    host.rootView = composer(.init(percent: 12, tokens: 24000, window: 200_000))
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertTrue(try panel().isEmpty, "A new reading must not reopen a panel nobody asked for")
  }
}

extension ChatComposerPolishTests {
  /// ⌘W closes what is open above the composer before it closes the chat.
  @MainActor
  func testTheComposerTellsHowItsOpenListCloses() async throws {
    _ = NSApplication.shared
    var dismiss: (@MainActor () -> Void)?
    var state = sample(working: false)
    state.commands = [.init(.skill, name: "elyx", description: "Inspect the design")]
    var actions = ChatComposerActions()
    actions.menuChanged = { dismiss = $0 }
    let bounds = NSRect(x: 0, y: 0, width: 584, height: 242)
    let host = NSHostingView(
      rootView: ChatComposer(text: .constant("Use $"), state: state, actions: actions)
        .frame(width: 584, height: 242, alignment: .bottom))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    XCTAssertNil(dismiss)
    let field = try XCTUnwrap(editor(in: host))
    XCTAssertTrue(window.makeFirstResponder(field))
    field.setSelectedRange(.init(location: field.string.utf16.count, length: 0))
    func wait(for condition: () -> Bool) async throws {
      for _ in 0..<100 where !condition() {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    try await wait { dismiss != nil }
    let close = try XCTUnwrap(dismiss, "The list of skills is open")
    close()
    try await wait { dismiss == nil }
    XCTAssertNil(dismiss)
  }

  @MainActor
  func testNewlineShortcutsInsertPlainLFWithoutLeadingSpaceOrHeightDoubleCount() throws {
    _ = NSApplication.shared
    let handle = ComposerEditorHandle()
    var input = ""
    var keys: [ComposerKey] = []
    let field = ComposerEditor(
      text: Binding(get: { input }, set: { input = $0 }), handle: handle, editable: true,
      placeholder: "",
      onKey: {
        keys.append($0)
        return true
      })
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 500, height: 180), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: field.frame(width: 480, height: 140))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let view = try XCTUnwrap(handle.view)
    let scroll = try XCTUnwrap(view.enclosingScrollView)
    handle.focus()

    XCTAssertFalse(view.smartInsertDeleteEnabled)
    XCTAssertFalse(view.isAutomaticTextReplacementEnabled)
    XCTAssertFalse(view.isAutomaticTextCompletionEnabled)
    XCTAssertFalse(view.isGrammarCheckingEnabled)
    XCTAssertFalse(scroll.automaticallyAdjustsContentInsets)

    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
      view.keyDown(with: event)
    }

    // 1 -> 2 lines via Shift+Return: plain "\n", no leading space, height 18 -> 36 (not 54).
    view.insertText("hello", replacementRange: view.selectedRange())
    XCTAssertEqual(view.height(for: 480, lines: 6), 18)
    try key(36, .shift)
    XCTAssertEqual(input, "hello\n")
    XCTAssertEqual(view.height(for: 480, lines: 6), 36)
    XCTAssertEqual(scroll.contentView.bounds.origin, .zero)
    view.insertText("world", replacementRange: view.selectedRange())
    XCTAssertEqual(input, "hello\nworld")
    XCTAssertEqual(view.height(for: 480, lines: 6), 36)

    // Option+Return and Control+Return both insert plain "\n" (never U+2028) without leading space.
    try key(36, .option)
    XCTAssertEqual(input, "hello\nworld\n")
    XCTAssertEqual(view.height(for: 480, lines: 6), 54)
    view.insertText("three", replacementRange: view.selectedRange())
    try key(36, .control)
    XCTAssertEqual(input, "hello\nworld\nthree\n")
    XCTAssertFalse(input.contains("\u{2028}"))
    XCTAssertEqual(view.height(for: 480, lines: 6), 72)

    // Command selectors normalize line/paragraph separators to plain "\n".
    view.insertLineBreak(nil)
    RunLoop.main.run(until: .now)
    view.breakUndoCoalescing()
    view.insertParagraphSeparator(nil)
    RunLoop.main.run(until: .now)
    XCTAssertEqual(input, "hello\nworld\nthree\n\n\n")
    XCTAssertFalse(input.contains("\u{2028}"))
    XCTAssertFalse(input.contains("\u{2029}"))
    XCTAssertEqual(view.height(for: 480, lines: 6), 108)

    // Undo cleanly reverts the last inserted newline.
    let undoManager = try XCTUnwrap(view.undoManager)
    XCTAssertTrue(undoManager.canUndo)
    undoManager.undo()
    XCTAssertEqual(input, "hello\nworld\nthree\n\n")

    // While composing (Chinese IME), Return is passed through and never intercepted as submit.
    view.insertText("", replacementRange: NSRange(location: 0, length: view.string.utf16.count))
    view.setMarkedText(
      "nihao", selectedRange: .init(location: 5, length: 0), replacementRange: view.selectedRange())
    XCTAssertTrue(view.hasMarkedText())
    try key(36)
    XCTAssertTrue(keys.isEmpty)

    // Chinese IME commit + Shift+Return + pill on line 2 + normal line 3 stay aligned with no leaked indent/kern.
    view.insertText("", replacementRange: NSRange(location: 0, length: view.string.utf16.count))
    view.setMarkedText(
      "nihao", selectedRange: .init(location: 5, length: 0), replacementRange: view.selectedRange())
    view.insertText("你好", replacementRange: view.markedRange())
    XCTAssertFalse(view.hasMarkedText())
    try key(36, .shift)
    XCTAssertEqual(input, "你好\n")
    XCTAssertEqual(view.height(for: 480, lines: 6), 36)

    view.insertText("@ov", replacementRange: view.selectedRange())
    let token = try XCTUnwrap(view.token)
    XCTAssertTrue(handle.insert(.init(.file, name: "overview.elyx"), for: token))
    XCTAssertEqual(input, "你好\n@overview.elyx ")
    try key(36, .shift)
    view.insertText("第三行", replacementRange: view.selectedRange())
    XCTAssertEqual(input, "你好\n@overview.elyx \n第三行")
    XCTAssertEqual(view.height(for: 480, lines: 6), 54)
    XCTAssertNil(view.typingAttributes[.kern])

    let manager = try XCTUnwrap(view.layoutManager)
    let container = try XCTUnwrap(view.textContainer)
    manager.ensureLayout(for: container)
    let line1 = manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
    let line2Glyph = manager.glyphIndexForCharacter(at: "你好\n".utf16.count)
    let line2 = manager.lineFragmentUsedRect(forGlyphAt: line2Glyph, effectiveRange: nil)
    let line3Glyph = manager.glyphIndexForCharacter(at: "你好\n@overview.elyx \n".utf16.count)
    let line3 = manager.lineFragmentUsedRect(forGlyphAt: line3Glyph, effectiveRange: nil)
    XCTAssertEqual(line1.minX, 0, accuracy: 0.1)
    XCTAssertEqual(line2.minX, 6, accuracy: 0.1)
    XCTAssertEqual(line3.minX, 0, accuracy: 0.1)

    // Exceeding maxLines clamps height to 6 * 18 = 108 and allows scrolling.
    XCTAssertTrue(view.fitsWithoutScrolling)
    view.insertText("\n4\n5\n6\n7\n8", replacementRange: view.selectedRange())
    XCTAssertEqual(view.height(for: 480, lines: 6), 108)
    XCTAssertFalse(view.fitsWithoutScrolling)
  }

  @MainActor
  func testComposerUpwardExpansionGrowsMonotonicallyWithoutClipJump() async throws {
    _ = NSApplication.shared
    final class DraftBox: ObservableObject {
      @Published var text = "hello"
    }
    struct HostView: View {
      @ObservedObject var draft: DraftBox
      let state: ChatComposerState
      let onHeight: (CGFloat) -> Void
      var body: some View {
        ChatComposer(text: $draft.text, state: state)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            onHeight($0)
          }
          .frame(width: 584, height: 240, alignment: .bottom)
      }
    }
    let draft = DraftBox()
    var heights: [CGFloat] = []
    let bounds = NSRect(x: 0, y: 0, width: 584, height: 240)
    let host = NSHostingView(
      rootView: HostView(draft: draft, state: sample(working: false)) { heights.append($0) }
        .environment(\.glassTier, .solid))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(editor(in: host))
    let scroll = try XCTUnwrap(field.enclosingScrollView)
    XCTAssertTrue(window.makeFirstResponder(field))
    field.setSelectedRange(.init(location: field.string.utf16.count, length: 0))

    let shiftReturn = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    field.keyDown(with: shiftReturn)

    var maxClipY: CGFloat = 0
    for _ in 0..<15 {
      try await Task.sleep(for: .milliseconds(20))
      host.layoutSubtreeIfNeeded()
      maxClipY = max(maxClipY, abs(scroll.contentView.bounds.origin.y))
    }
    XCTAssertEqual(draft.text, "hello\n")
    XCTAssertEqual(heights.first ?? 0, 80, accuracy: 0.5)
    XCTAssertEqual(heights.last ?? 0, 96, accuracy: 0.5)
    XCTAssertFalse(heights.contains { $0 > 96.5 }, "Newline must expand 80 -> 96 without jumping to 114")
    XCTAssertLessThan(maxClipY, 1.0, "Clip view must stay pinned near y=0 while expanding upward")

    // Typing on line 2 keeps the composer height steady at 96 without shrinking back.
    field.insertText("world", replacementRange: field.selectedRange())
    try await Task.sleep(for: .milliseconds(40))
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(draft.text, "hello\nworld")
    XCTAssertEqual(heights.last ?? 0, 96, accuracy: 0.5)
  }
}
