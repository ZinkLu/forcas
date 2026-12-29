import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

/// The windows of their own that previews open in. None of them comes on screen here.
@MainActor
final class PreviewWindowTests: XCTestCase {
  @MainActor
  private final class Desk {
    var presented: [PreviewWindow] = []
    var files: [URL] = []
    var problems: [String] = []
    var answers: [OrcaVisualPage] = []
    var waiting: CheckedContinuation<OrcaVisualPage, Never>?
  }

  /// What should be gone once a window is closed.
  @MainActor
  private final class Trace {
    weak var window: PreviewWindow?
    weak var model: PreviewModel?

    init(window: PreviewWindow, model: PreviewModel) {
      self.window = window
      self.model = model
    }
  }

  private var suite = ""
  private var root = URL.temporaryDirectory

  override func setUp() async throws {
    _ = NSApplication.shared
    suite = "forcas-preview-" + UUID().uuidString
    root = URL.temporaryDirectory.appending(path: suite)
  }

  override func tearDown() async throws {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }

  private func windows(_ desk: Desk) throws -> PreviewWindows {
    let previews = PreviewWindows(
      defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), root: root,
      present: { [weak desk] in desk?.presented.append($0) },
      openFile: { [weak desk] in desk?.files.append($0) })
    previews.report = { [weak desk] in desk?.problems.append($0) }
    return previews
  }

  private func page(
    _ file: String, session: String = "a", _ read: @escaping @MainActor () async -> OrcaVisualPage
  ) -> PreviewItem {
    .page(file, title: "Timings", session: session, host: "lab-1", callbacks: .init(), read: read)
  }

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
  }

  private func key(_ text: String, _ code: UInt16, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
  }

  // MARK: - The life of a window

  func testFindInSandboxAndMarkdownUsesTheKeyPreviewOnly() async throws {
    let desk = Desk()
    let previews = try windows(desk)
    defer { previews.closeAll() }
    let html = """
      <style>body{margin:0}#box{overflow:auto;width:140px;height:40px}</style>
      <div id="box"><p>Safe <b>page</b></p><p hidden>Safe page</p><p>SAFE PAGE</p></div>
      <script>
      if (window.webkit?.messageHandlers?.forcasFind || window.forcasFind) document.body.textContent = 'exposed'
      </script>
      """
    previews.open(page("a.html") { .page(html) })
    previews.open(.content(.markdown("Safe page"), callbacks: .init()))
    let first = try XCTUnwrap(desk.presented.first)
    let second = try XCTUnwrap(desk.presented.last)
    try await wait { first.model.canFind && second.model.canFind }
    for window in [first, second] {
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertTrue(window.performKeyEquivalent(with: try key("f", 3, in: window)))
      XCTAssertTrue(window.model.find.isOpen)
      window.model.find.query = "safe page"
    }
    let find = first.model.find
    try await wait { find.count == 2 && second.model.find.count == 1 }
    XCTAssertEqual([find.position, find.count], [1, 2])
    XCTAssertEqual(second.model.find.count, 1)
    XCTAssertTrue(first.performKeyEquivalent(with: try key("g", 5, in: first)))
    try await wait { find.position == 2 }
    XCTAssertEqual(find.position, 2)
    first.model.isFullScreen = true
    first.sendEvent(try key("\u{1b}", ShellKeyCode.escape, in: first))
    XCTAssertFalse(find.isOpen)
    XCTAssertTrue(first.model.isFullScreen)
    XCTAssertTrue(second.model.find.isOpen)
  }

  func testTheSameThingHasOneWindow() async throws {
    let desk = Desk()
    let previews = try windows(desk)
    defer { previews.closeAll() }
    previews.open(page("a.html") { .page("1") })
    previews.open(page("a.html") { .page("2") })
    XCTAssertEqual(previews.windows.count, 1)
    XCTAssertEqual(desk.presented.count, 2)
    XCTAssertTrue(desk.presented.first === desk.presented.last)
    let model = try XCTUnwrap(desk.presented.first?.model)
    try await wait { model.phase == .shown(.page("2")) }
    XCTAssertEqual(model.phase, .shown(.page("2")))

    previews.open(page("b.html") { .page("1") })
    previews.open(page("a.html", session: "b") { .page("1") })
    XCTAssertEqual(previews.windows.count, 3)
  }

  /// Holds the window only for as long as this runs.
  private func openAndClose(_ previews: PreviewWindows, _ desk: Desk) async throws -> Trace {
    previews.open(page("plot.html") { .page("<p>Plot</p>") })
    let window = try XCTUnwrap(desk.presented.first)
    let model = window.model
    try await wait { model.phase != .loading }
    model.openInBrowser(isDark: false)
    let file = try XCTUnwrap(desk.files.first)
    XCTAssertEqual(file.lastPathComponent, "plot.html")
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "<p>Plot</p>")
    desk.presented = []
    window.performClose(nil)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    return Trace(window: window, model: model)
  }

  func testClosingLeavesNothingBehind() async throws {
    let desk = Desk()
    let previews = try windows(desk)
    let trace = try await openAndClose(previews, desk)
    XCTAssertTrue(previews.windows.isEmpty)
    XCTAssertTrue(desk.problems.isEmpty)
    try await wait { trace.window == nil && trace.model == nil }
    XCTAssertNil(trace.window)
    XCTAssertNil(trace.model)

    previews.open(page("plot.html") { .page("<p>Plot</p>") })
    XCTAssertEqual(previews.windows.count, 1, "A closed preview opens again")
    previews.closeAll()
    XCTAssertTrue(previews.windows.isEmpty)
  }

  func testAPageThatArrivesAfterClosingIsDropped() async throws {
    let desk = Desk()
    let previews = try windows(desk)
    previews.open(page("slow.html") { await withCheckedContinuation { desk.waiting = $0 } })
    let model = try XCTUnwrap(desk.presented.first?.model)
    try await wait { desk.waiting != nil }
    previews.closeAll()
    try XCTUnwrap(desk.waiting).resume(returning: .page("late"))
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(model.phase, .loading)
  }

  func testOnlyThisWindowFillsTheScreen() throws {
    let desk = Desk()
    let previews = try windows(desk)
    defer { previews.closeAll() }
    previews.open(page("plot.html") { .missing })
    let window = try XCTUnwrap(desk.presented.first)
    XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
    XCTAssertTrue(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
    XCTAssertFalse(window.isReleasedWhenClosed)
    XCTAssertTrue(window.canBecomeKey)
    XCTAssertEqual(window.level, .normal)
    XCTAssertFalse(window.hidesOnDeactivate)

    window.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
    XCTAssertTrue(window.model.isFullScreen)
    XCTAssertEqual(window.level, .normal)
    window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification))
    XCTAssertFalse(window.model.isFullScreen)
    XCTAssertEqual(window.level, .normal)
    window.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
    window.windowDidFailToEnterFullScreen(window)
    XCTAssertFalse(window.model.isFullScreen)
    XCTAssertEqual(window.level, .normal)

    let companion = IslandPanel(rect: CGRect(x: 0, y: 0, width: 100, height: 100))
    XCTAssertFalse(companion.collectionBehavior.contains(.fullScreenPrimary))
  }

  func testModelessFilePickersUseNormalWindowOrdering() {
    for panel in [NSOpenPanel(), NSSavePanel()] {
      panel.isFloatingPanel = true
      panel.level = .modalPanel
      panel.hidesOnDeactivate = true
      panel.applyPresentationLevel(.normal)
      XCTAssertEqual(panel.level, .normal)
      XCTAssertFalse(panel.isFloatingPanel)
      XCTAssertFalse(panel.hidesOnDeactivate)
    }
  }

  func testRefreshKeepsTheOldPageAndRetryStartsOver() async throws {
    let desk = Desk()
    let previews = try windows(desk)
    defer { previews.closeAll() }
    desk.answers = [.failed, .page("1"), .page("2")]
    previews.open(page("plot.html") { desk.answers.removeFirst() })
    let window = try XCTUnwrap(desk.presented.first)
    let model = window.model
    try await wait { model.phase == .failed }
    XCTAssertNil(model.html(isDark: false))
    model.load()
    XCTAssertEqual(model.phase, .loading)
    try await wait { model.phase == .shown(.page("1")) }
    let refresh = try key("r", 15, in: window)
    XCTAssertTrue(window.performKeyEquivalent(with: refresh))
    XCTAssertEqual(model.phase, .shown(.page("1")))
    try await wait { model.phase == .shown(.page("2")) }
    XCTAssertEqual(model.phase, .shown(.page("2")))
  }

  // MARK: - Where it opens

  func testItOpensBesideTheCompanionWhenThereIsRoom() {
    let wide = CGRect(x: 0, y: 0, width: 2560, height: 1400)
    let left = CGRect(x: 100, y: 500, width: 864, height: 632)
    XCTAssertEqual(
      PreviewWindows.frame(saved: nil, beside: left, on: [wide]),
      CGRect(x: 980, y: 452, width: 960, height: 680))
    let right = CGRect(x: 1600, y: 500, width: 864, height: 632)
    XCTAssertEqual(PreviewWindows.frame(saved: nil, beside: right, on: [wide]).maxX, 1584)
    let narrow = CGRect(x: 0, y: 0, width: 1440, height: 860)
    let middle = CGRect(x: 288, y: 114, width: 864, height: 632)
    let centered = PreviewWindows.frame(saved: nil, beside: middle, on: [narrow])
    XCTAssertEqual(centered.midX, narrow.midX)
    XCTAssertTrue(narrow.contains(centered))
    let small = CGRect(x: 0, y: 0, width: 800, height: 600)
    XCTAssertEqual(PreviewWindows.frame(saved: nil, beside: nil, on: [small]), small)
  }

  func testTheLastPlaceIsKeptWhileAScreenShowsIt() {
    let screen = CGRect(x: 0, y: 0, width: 2560, height: 1400)
    let saved = CGRect(x: 40, y: 60, width: 1200, height: 800)
    XCTAssertEqual(PreviewWindows.frame(saved: saved, beside: nil, on: [screen]), saved)
    XCTAssertEqual(
      PreviewWindows.frame(saved: saved, beside: nil, on: [screen], taken: [saved.origin]).origin,
      CGPoint(x: 64, y: 36))
    let gone = saved.offsetBy(dx: 5000, dy: 0)
    XCTAssertTrue(screen.contains(PreviewWindows.frame(saved: gone, beside: nil, on: [screen])))
  }

  func testClosingRemembersTheFrame() throws {
    let desk = Desk()
    let previews = try windows(desk)
    previews.open(page("a.html") { .missing })
    let first = try XCTUnwrap(desk.presented.first)
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first).visibleFrame
    let frame = CGRect(x: screen.minX + 8, y: screen.minY + 8, width: 640, height: 480)
    first.setFrame(frame, display: false)
    let placed = first.frame
    first.close()
    previews.open(page("b.html") { .missing })
    defer { previews.closeAll() }
    XCTAssertEqual(try XCTUnwrap(desk.presented.last).frame, placed)
  }

  // MARK: - What it shows

  func testHostAnswersBecomeStates() {
    XCTAssertEqual(PreviewItem.Phase(OrcaVisualPage.page("1")), .shown(.page("1")))
    XCTAssertEqual(PreviewItem.Phase(OrcaVisualPage.missing), .missing)
    XCTAssertEqual(PreviewItem.Phase(OrcaVisualPage.tooLarge), .tooLarge(nil))
    XCTAssertEqual(PreviewItem.Phase(OrcaVisualPage.failed), .failed)
  }

  private func document(_ name: String, _ content: WorkspaceDocument.Content) -> WorkspaceDocument {
    WorkspaceDocument(path: ["docs", name], content: content, url: nil, cached: false, bytes: 1)
  }

  func testFilesThatAWindowCanShow() {
    func phase(_ name: String, _ text: String) -> PreviewItem.Phase? {
      PreviewItem.Phase(document(name, .text(text, markers: [:])))
    }
    XCTAssertEqual(phase("a.html", "<p>"), .shown(.page("<p>")))
    XCTAssertEqual(phase("README.MD", "# A"), .shown(.markdown("# A")))
    XCTAssertEqual(phase("flow.mmd", "flowchart LR"), .shown(.diagram("flowchart LR")))
    let large = String(repeating: "a", count: OrcaVisualPage.limit + 1)
    XCTAssertEqual(phase("a.html", large), .tooLarge(large))
    XCTAssertNil(phase("main.swift", "let a = 1"))
    let image = document("a.png", .image)
    XCTAssertEqual(PreviewItem.Phase(image), .file(image))
    XCTAssertNil(PreviewItem.Phase(document("a.bin", .binary)))

    let files = WorkspaceExplorer()
    let item = PreviewItem.document(document("a.pdf", .pdf), of: nil, in: files, callbacks: .init())
    XCTAssertEqual(item?.title, "a.pdf")
    XCTAssertEqual(item?.kind, "PDF")
    XCTAssertEqual(item?.key, .file(nil, ["docs", "a.pdf"]))
  }

  func testPicturesOfOneMessageShareAWindow() {
    let images = [OrcaChatImage(path: "/a.png", alt: "Before"), OrcaChatImage(path: "/b.png")]
    let first = PreviewItem.content(.pictures(images, 0), callbacks: .init())
    let second = PreviewItem.content(.pictures(images, 1), callbacks: .init())
    XCTAssertEqual(first.key, second.key)
    XCTAssertEqual(first.title, "Before")
    XCTAssertEqual(second.title, "Image")
    XCTAssertEqual(first.kind, "Images")
    let diagram = PreviewItem.content(.diagram("flowchart LR"), callbacks: .init())
    XCTAssertEqual(diagram.kind, "Mermaid")
    XCTAssertNotEqual(diagram.key, first.key)
  }

  func testABrowserGetsOnlyPages() async throws {
    XCTAssertEqual(PreviewModel.browserName("plot.html"), "plot.html")
    XCTAssertEqual(PreviewModel.browserName("../plot.html"), "plot.html")
    XCTAssertEqual(PreviewModel.browserName("run.command"), "preview.html")
    XCTAssertEqual(PreviewModel.browserName(".html"), "preview.html")

    let desk = Desk()
    let previews = try windows(desk)
    defer { previews.closeAll() }
    previews.open(.content(.markdown("# A"), callbacks: .init()))
    let model = try XCTUnwrap(desk.presented.first?.model)
    try await wait { model.phase != .loading }
    model.openInBrowser(isDark: false)
    XCTAssertTrue(desk.files.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
  }

  func testTheOpenFileIsOfferedInMore() async throws {
    let ui = try await RenderExamples.window(.projects)
    XCTAssertNil(ui.filePreview)
    XCTAssertFalse(ChatMenu.items(in: ui.store).contains(.openInWindow))
    XCTAssertEqual(ChatMenu.title(of: .openInWindow), "Open in Window")
  }

  private struct PageFiles: WorkspaceFileTransport {
    let content = Data([0x89, 0x50, 0x4E, 0x47])
    func list(_ path: [String]) -> [OrcaFileEntry] { [] }
    func stat(_ path: [String]) throws -> OrcaFileInfo {
      try .init(["size": .int(Int64(content.count)), "mtime": 1, "isDirectory": false])
    }
    func data(_ path: [String], size: Int) -> Data { content }
    func status() -> [String: String] { [:] }
    func original(_ path: [String]) -> String? { nil }
    func save(_ path: [String], baseline: String, content: String) throws {
      throw OrcaFileProblem.unsupported
    }
  }

  /// The window draws the page in a sandbox, which can read none of its pictures.
  func testThePageOfAFileComesWithItsPictures() async throws {
    let files = WorkspaceExplorer()
    let service = WorkspaceExplorerService(
      transport: PageFiles(), host: "sample", root: "/work", cache: .init(directory: root))
    await files.bind(service, listing: false)
    let page = document("report.html", .text("<img src=\"plot.png\">", markers: [:]))
    let item = try XCTUnwrap(PreviewItem.document(page, of: nil, in: files, callbacks: .init()))
    let phase = await item.read()
    let address = "data:image/png;base64," + PageFiles().content.base64EncodedString()
    XCTAssertEqual(phase, .shown(.page("<img src=\"\(address)\">")))
  }
}
