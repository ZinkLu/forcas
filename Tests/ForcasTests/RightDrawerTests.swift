import AppKit
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import Forcas
@testable import ForcasCore

/// A host with one Bot, whose items can be read and answered.
private actor ItemsPeer: OrcaStreamingRpcTransport {
  private(set) var answers: [[String: JSONValue]] = []

  private static func recent(_ minutesAgo: Double) -> JSONValue {
    .double((Date.now.timeIntervalSince1970 - minutesAgo * 60) * 1000)
  }

  private static var items: [JSONValue] {
    [
      [
        "uid": "u1", "number": 12, "title": "Pick what goes out today", "status": "needs_you",
        "lastActivityAt": recent(4), "doneMeans": "It ships", "waitingAsk": "e5", "question": question,
        "chat": ["id": "release", "kind": "chat", "title": "Release prep"],
        "links": [
          ["kind": "file", "ref": "../../etc/hosts"], ["kind": "file", "ref": "notes/plan.md"],
          ["kind": "pr", "ref": "acme/app#45"]
        ]
      ],
      [
        "uid": "u2", "number": 13, "title": "Search archived chats", "status": "working",
        "lastActivityAt": recent(12), "othersLastEventId": "e4",
        "links": [
          ["kind": "dispatch", "ref": "ctx_1", "title": "Fix anchor", "state": "working", "agent": "claude"],
          ["kind": "pr", "ref": "acme/app#46"]
        ]
      ],
      [
        "uid": "u4", "number": 14, "title": "Publish the signed build", "status": "waiting",
        "wait": ["text": "CI"], "lastActivityAt": recent(120),
        "links": [["kind": "pr", "ref": "acme/app#41"]]
      ],
      [
        "uid": "u5", "number": 15, "title": "Write the upgrade notes", "status": "planned",
        "lastActivityAt": recent(3 * 1440)
      ],
      [
        "uid": "u3", "number": 9, "title": "Old idea", "status": "canceled",
        "lastActivityAt": recent(5 * 1440)
      ]
    ]
  }

  private static let question: JSONValue = [
    "eventId": "e5", "text": "When?",
    "decisions": [["question": "When?", "replies": [["label": "Now"], ["label": "Friday"]]]]
  ]

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) throws -> JSONValue {
    switch method {
    case "status.get":
      return [
        "runtimeId": "fixture",
        "capabilities": [
          "bots.items.v1", "bots.item-comment-question-id.v1", "bots.item-comment-request-id.v1"
        ]
      ]
    case "bots.items.owner.list":
      return [
        "items": .array(Self.items),
        "counts": ["needs_you": 1, "working": 1, "waiting": 1, "planned": 1, "canceled": 1]
      ]
    case "bots.items.owner.status":
      return ["items": []]
    case "bots.items.owner.show":
      guard let item = Self.items.first(where: { $0["uid"] == params?["item"] }) else {
        throw OrcaRpcError.invalidResponse
      }
      return [
        "item": item,
        "events": [
          [
            "id": "e5", "kind": "commented", "actor": ["kind": "bot"], "at": 5_000_000,
            "data": ["text": "When?"]
          ]
        ]
      ]
    case "bots.items.owner.comment":
      answers.append(params ?? [:])
      return ["eventId": "e6"]
    default: return [:]
    }
  }

  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() {}
  func disconnect(failureReason: String?) {}
  func subscribe(
    method: String, params: [String: JSONValue]?, onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) -> String { method }
  func cancelLocalStream(requestId: String) {}
}

@MainActor
private final class Written { var urls: [URL] = [] }

/// The right column: files, the menu of a row, transfers, and a Bot's items.
@MainActor
final class RightDrawerTests: XCTestCase {
  private let file = WorkspaceFile(components: ["Sources", "App.swift"], isDirectory: false, canOpen: true)
  private let folder = WorkspaceFile(components: ["Sources"], isDirectory: true, canOpen: true)

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
  }

  // MARK: - Icons

  func testEveryIconOfTheDrawerIsDrawn() throws {
    var names = FileKind.allCases.map(\.icon) + [true, false].map { FileIcon.folder(isOpen: $0) }
    XCTAssertEqual(Set(names).count, 19)
    names += BotItemStatus.allCases.compactMap { ItemMark.icon($0) }
    names += ["download", "upload", "folder-down", "folder-up", "folder-open", "git-pr"]
    for name in names {
      XCTAssertNotNil(DesignGlyph.shapes[name], name)
      let image = try XCTUnwrap(GlyphCache.image(named: name, size: 14), name)
      let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep, name)
      let data = try XCTUnwrap(bitmap.bitmapData, name)
      var inked = 0
      for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide where data[y * bitmap.bytesPerRow + 4 * x + 3] > 200 { inked += 1 }
      }
      let share = Double(inked) / Double(bitmap.pixelsWide * bitmap.pixelsHigh)
      // Neither empty nor a full square, which a lost view box or fill would give.
      XCTAssertGreaterThan(share, 0.02, name)
      XCTAssertLessThan(share, 0.85, name)
    }
  }

  func testATintFollowsTheAppearance() {
    let (light, dark) = (ForcasChatUI.Glass(.light), ForcasChatUI.Glass(.dark))
    for kind in FileKind.allCases {
      XCTAssertNotEqual(light.iconColor(of: kind), dark.iconColor(of: kind), kind.rawValue)
    }
    XCTAssertEqual(light.iconColor(of: .video), light.iconColor(of: .audio))
    XCTAssertEqual(light.iconColor(of: .archive), light.iconColor(of: .unknown))
  }

  // MARK: - The tree

  func testRowsAreIndentedWithoutAnArrow() {
    XCTAssertEqual((0...7).map { FileRow.inset(depth: $0) }, [8, 20, 32, 44, 56, 68, 80, 80])
    // 24 pt rows of an icon and a name. An arrow would add to the width that a folder needs.
    func width(_ file: WorkspaceFile, expanded: Bool = false) -> CGFloat {
      let row = FileRow(
        file: file, filtering: true, expanded: expanded, selected: false, isNew: false, hasMenu: false,
        cached: false, mark: "M"
      ) {}
      let size = NSHostingView(rootView: row.fixedSize()).fittingSize
      XCTAssertEqual(size.height, 24)
      return size.width
    }
    let name = WorkspaceFile(components: ["abc"], isDirectory: true, canOpen: true)
    let plain = WorkspaceFile(components: ["abc"], isDirectory: false, canOpen: true)
    XCTAssertEqual(width(name), width(name, expanded: true))
    XCTAssertGreaterThan(width(plain), width(name), "only the file carries its Git letter")
  }

  func testARightClickFindsTheRowUnderIt() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.store.showingFiles = true
    await ui.store.files.bind(.init(transport: PreviewFileSource(), host: "sample", root: "/work"))
    try await withWindow(ui, .light, EmptyView()) { _ in
      let rows = try XCTUnwrap(ui.fileRows)
      let content = try XCTUnwrap(ui.anchors["fileRows"])
      XCTAssertEqual(rows.files.count, 3)
      let point = CGPoint(x: content.midX, y: content.minY + 8 + 24 + 4)
      let place = try XCTUnwrap(ui.fileMenu(at: point))
      XCTAssertEqual(place.file, rows.files[1])
      XCTAssertEqual(place.row?.minY, content.minY + 32)
      XCTAssertEqual(place.actions, [.copyPath])
      let below = try XCTUnwrap(ui.fileMenu(at: .init(x: content.midX, y: content.minY + 200)))
      XCTAssertNil(below.file)
      XCTAssertNil(ui.fileMenu(at: .init(x: content.midX, y: 20)), "the header has no menu")
      ui.show(.fileMenu(place))
      XCTAssertEqual(ui.fileMenuFile, rows.files[1])
      ui.closeNext()
      XCTAssertNil(ui.overlay)
    }
  }

  func testTheMenuStaysInTheWindow() {
    let size = CGSize(width: 1080, height: 632)
    func origin(_ y: CGFloat, row: Bool = true) -> CGPoint {
      let place = FileMenuPlace(
        file: row ? file : nil, row: row ? CGRect(x: 880, y: y, width: 192, height: 24) : nil,
        point: .init(x: 1000, y: y), actions: [.download, .downloadTo, .copyPath])
      return FileMenu.origin(place, in: size)
    }
    XCTAssertEqual(FileMenu.height(rows: 3), 108)
    XCTAssertEqual(origin(100), CGPoint(x: 880, y: 128))
    XCTAssertEqual(origin(560), CGPoint(x: 880, y: 448), "above the row")
    XCTAssertEqual(origin(600, row: false), CGPoint(x: 880, y: 516))
  }

  func testFinderIsAskedOnlyForWhatLiesInTheFolder() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("forcas-drawer-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(
      at: project.appendingPathComponent("Sources"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: project.appendingPathComponent("Sources/App.swift"))
    try Data("x".utf8).write(to: root.appendingPathComponent("secret"))
    try FileManager.default.createSymbolicLink(
      at: project.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("secret"))

    let ui = try await RenderExamples.window(.projects)
    var shown: [FinderTarget] = []
    ui.showInFinder = { shown.append($0) }
    let workspace = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "main", "hostId": "local", "projectId": "p", "displayName": "main",
        "path": .string(project.path)
      ]))
    await ui.store.files.bind(
      .init(
        transport: PreviewFileSource(), host: "sample", root: project.path,
        localScope: FileScope(workspace: workspace, runtimeIsLocal: true)))
    XCTAssertEqual(ui.store.fileAccess.header(), .openInFinder)
    XCTAssertEqual(ui.store.fileMenu(for: file), [.reveal, .copyPath])
    XCTAssertEqual(ui.store.fileMenu(for: folder), [.openInFinder, .copyPath])

    ui.store.error = nil
    ui.perform(.openInFinder)
    try await wait { shown.count == 1 }
    ui.perform(.openInFinder, on: folder)
    try await wait { shown.count == 2 }
    ui.perform(.reveal, on: file)
    try await wait { shown.count == 3 }
    let paths = shown.map { target in
      switch target {
      case .folder(let url): "folder " + url.lastPathComponent
      case .item(let url): "item " + url.lastPathComponent
      }
    }
    XCTAssertEqual(paths, ["folder project", "folder Sources", "item App.swift"])
    XCTAssertNil(ui.store.error)

    ui.perform(.reveal, on: WorkspaceFile(components: ["link"], isDirectory: false, canOpen: true))
    try await wait { ui.store.error != nil }
    XCTAssertEqual(ui.store.error, "This file is outside the folder")
    XCTAssertEqual(shown.count, 3)
  }

  // MARK: - Dropping files

  func testAHeldFileOpensAClosedFolderAndLeavesItAsItWas() async throws {
    let target = FileDropTarget(pause: .milliseconds(20))
    var toggled: [[String]] = []
    let toggle: @MainActor ([String]) -> Void = { toggled.append($0) }
    target.move(to: ["a"], closed: true, toggle: toggle)
    XCTAssertEqual(target.folder, ["a"])
    XCTAssertEqual(toggled, [])
    try await wait { !toggled.isEmpty }
    XCTAssertEqual(toggled, [["a"]])
    target.move(to: ["a", "b"], closed: false, toggle: toggle)
    XCTAssertEqual(toggled.count, 1, "still inside")
    target.move(to: [], closed: false, toggle: toggle)
    XCTAssertEqual(toggled, [["a"], ["a"]])
    target.leave(toggle)
    XCTAssertNil(target.folder)
    XCTAssertNil(target.drop(toggle))
  }

  func testTheFolderThatGotTheFilesStaysOpen() async throws {
    let target = FileDropTarget(pause: .milliseconds(20))
    var toggled: [[String]] = []
    let toggle: @MainActor ([String]) -> Void = { toggled.append($0) }
    target.move(to: ["a"], closed: true, toggle: toggle)
    try await wait { !toggled.isEmpty }
    XCTAssertEqual(target.drop(toggle), ["a"])
    XCTAssertEqual(toggled, [["a"]])
    // Too short a stop opens nothing.
    target.move(to: ["b"], closed: true, toggle: toggle)
    target.leave(toggle)
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(toggled, [["a"]])
  }

  func testOnlyRealFilesAreTakenFromTheBoard() throws {
    let board = NSPasteboard(name: .init("forcas-drop-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    let urls = ["b.md", "a.md"].map { URL(fileURLWithPath: "/tmp/forcas-none/" + $0) }
    board.clearContents()
    board.writeObjects(urls.map { $0 as NSURL })
    XCTAssertEqual(FileDrop.files(on: board).map(\.lastPathComponent), ["b.md", "a.md"])
    board.clearContents()
    board.writeObjects([try XCTUnwrap(NSURL(string: "https://example.test/a"))])
    XCTAssertEqual(FileDrop.files(on: board), [])
    // A row of this tree is a promise and no file.
    let promise = FilePromise(name: "a.md") { _ in }
    board.clearContents()
    board.writeObjects([promise.provider(for: file)])
    XCTAssertEqual(FileDrop.files(on: board), [])
  }

  // MARK: - Dragging files out

  func testAPromiseNamesTheFileAndWritesOnlyWhenAsked() async throws {
    let written = Written()
    let promise = FilePromise(name: "App.swift") { written.urls.append($0) }
    let provider = promise.provider(for: file)
    XCTAssertTrue(provider.delegate === promise)
    XCTAssertEqual(provider.fileType, UTType.swiftSource.identifier)
    XCTAssertEqual(
      promise.filePromiseProvider(provider, fileNameForType: provider.fileType), "App.swift")
    XCTAssertFalse(promise.operationQueue(for: provider) === OperationQueue.main)
    XCTAssertEqual(written.urls, [])
    let target = URL(fileURLWithPath: "/tmp/forcas-none/App.swift")
    try await promise.write(target)
    XCTAssertEqual(written.urls, [target])

    let cancelled = FilePromise(name: "a") { _ in throw CocoaError(.userCancelled) }
    do {
      try await cancelled.write(target)
      XCTFail("A cancelled transfer ends its promise")
    } catch {
      XCTAssertEqual((error as? CocoaError)?.code, .userCancelled)
    }
  }

  func testAPromiseHasATypeFinderTakes() {
    func type(_ name: String, isFolder: Bool = false) -> UTType {
      FilePromise.contentType(of: WorkspaceFile(components: [name], isDirectory: isFolder, canOpen: true))
    }
    XCTAssertEqual(type("a.pdf"), .pdf)
    XCTAssertEqual(type("Makefile"), .data)
    XCTAssertEqual(type("a.zz-unheard-of"), .data)
    XCTAssertEqual(type("a.pdf", isFolder: true), .folder)
    XCTAssertEqual(FilePromise.fileName("12:30/log"), "12-30-log")
    XCTAssertEqual(FilePromise.fileName(".."), "untitled")
  }

  func testFilesOnThisMacMakeNoPromise() async throws {
    let ui = try await RenderExamples.window(.projects)
    XCTAssertNil(FilePromise(file, in: ui.store))
    XCTAssertNotNil(FileDragView.image(of: file, scheme: .dark))
  }

  // MARK: - Transfers

  func testTheStripSaysWhatEachTransferDoes() {
    let running = TransferLook(.running, isUpload: false, percent: 72)
    XCTAssertEqual([running.icon, running.percent], ["download", "72%"])
    XCTAssertNil(running.note)
    XCTAssertNil(TransferLook(.queued, isUpload: true, percent: 0).percent)
    XCTAssertNil(TransferLook(.preparing, isUpload: true).percent)
    XCTAssertEqual(TransferLook(.finishing, isUpload: true, percent: 99).percent, "99%")
    XCTAssertEqual(TransferLook(.running, isUpload: true).icon, "upload")
    let done = TransferLook(.done, isUpload: false)
    XCTAssertEqual([done.icon, done.note], ["check", "Reveal in Finder"])
    XCTAssertEqual(TransferLook(.done, isUpload: true).note, "Uploaded")
    XCTAssertEqual(TransferLook(.done, isUpload: true, note: "1 link skipped").note, "1 link skipped")
    let failed = TransferLook(.failed(.disconnected), isUpload: false, note: "Connection lost")
    XCTAssertTrue(failed.isFailed)
    XCTAssertEqual([failed.icon, failed.note], ["alert-circle", "Connection lost"])
    XCTAssertEqual((0...5).map { TransferStrip.height(rows: $0) }, [0, 44, 88, 132, 132, 132])
  }

  func testTheStripTakesNoRoomWithoutTransfers() {
    let store = FileTransferStore(preferences: WindowPreferences())
    func height(_ rows: [FileTransfer]) -> CGFloat {
      let strip = TransferStrip(transfers: rows, store: store) { _ in }.frame(width: 208)
      return NSHostingView(rootView: strip).fittingSize.height
    }
    let row = FileTransfer(host: "a", isUpload: false, title: "architecture.pdf")
    XCTAssertEqual(height([]), 0)
    XCTAssertEqual(height([row]), 44)
    row.finish()
    XCTAssertEqual(height([row]), 44)
    row.state = .failed(.disconnected)
    XCTAssertEqual(height([row]), 44)
    XCTAssertTrue(row.canRetry)
  }

  // MARK: - A Bot's items

  private func botWindow(_ peer: ItemsPeer?) async throws -> CompanionUI {
    let ui = try await RenderExamples.window(.bots)
    let session = ui.store.primary
    session.bots = [OrcaBot(id: "forcass", name: "forcass", agent: "claude", folderWorkspaceId: "folder")]
    session.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
    session.wsClient = peer
    ui.store.selection = .bot(source: "primary", bot: "forcass", chat: "daily")
    await session.botItems.prepare()
    ui.store.showingFiles = true
    return ui
  }

  func testItemsAreOfferedOnlyWhereTheyCanBeRead() async throws {
    let old = try await botWindow(nil)
    XCTAssertFalse(BotDrawerTabs.isShown(in: old.store))
    let ui = try await botWindow(ItemsPeer())
    XCTAssertTrue(BotDrawerTabs.isShown(in: ui.store))
    XCTAssertEqual(ui.store.drawerPane, .files)
    let project = try await RenderExamples.window(.projects)
    XCTAssertFalse(BotDrawerTabs.isShown(in: project.store))
    XCTAssertEqual([0, 1, 3].map { DrawerTabs.hint(needsYou: $0) }, ["Items", "1 needs you", "3 need you"])
    let tabs = DrawerTabs(pane: .files, needsYou: 1) { _ in }
    XCTAssertEqual(NSHostingView(rootView: tabs).fittingSize, CGSize(width: 120, height: 28))
  }

  func testAnItemOpensInPlaceAndTakesAnAnswer() async throws {
    let peer = ItemsPeer()
    let ui = try await botWindow(peer)
    let items = ui.store.primary.botItems
    await ui.store.showDrawer(.items)
    try await wait { items.board(of: "forcass") != nil }
    let board = try XCTUnwrap(items.board(of: "forcass"))
    XCTAssertEqual(board.open.map(\.item.number), [12, 13, 14, 15])
    XCTAssertEqual(board.all.last?.item.status.label, "Canceled")
    try await withWindow(ui, .light, EmptyView()) { view in
      let drawer = try XCTUnwrap(ui.anchors["drawer"])
      XCTAssertEqual(drawer, CGRect(x: 872, y: 0, width: 208, height: 632))
      XCTAssertNil(ui.fileRows, "the tree is gone")
      try await wait { ui.itemRowTargets["u1"] != nil }
      let firstCard = try XCTUnwrap(ui.itemRowTargets["u1"]?.frame)
      // Right-clicking a row resolves its action menu placement.
      let menuPlace = try XCTUnwrap(ui.itemMenu(at: CGPoint(x: firstCard.midX, y: firstCard.midY)))
      XCTAssertEqual(menuPlace.row.id, "u1")
      // Clicking the Needs You card opens its detail view in place.
      try clickCompanion(view, at: CGPoint(x: firstCard.midX, y: firstCard.midY))
      try await wait { items.page(of: "u1") != nil }
      XCTAssertEqual(items.openItem(of: "forcass"), "u1")
      try await wait { ui.onEscape != nil }
      XCTAssertEqual(ui.onEscape?(), true)
      XCTAssertNil(items.openItem(of: "forcass"), "Escape goes back to the list")
    }
    let question = try XCTUnwrap(items.page(of: "u1")?.question)
    await items.send([BotItemPick(picks: [1])], to: question, of: "u1")
    let answers = await peer.answers
    XCTAssertEqual(answers.first?["text"], "Friday")
    XCTAssertEqual(answers.first?["questionId"], "e5")
  }

  func testRedesignedItemListMenusStayInWindowAndRenderLightAndDark() async throws {
    let ui = try await botWindow(ItemsPeer())
    ui.store.primary.needsYouCounts["forcass"] = 1
    let items = ui.store.primary.botItems
    await ui.store.showDrawer(.items)
    try await wait { items.board(of: "forcass") != nil }
    let board = try XCTUnwrap(items.board(of: "forcass"))
    let row = try XCTUnwrap(board.open.first)
    let size = CGSize(width: 1080, height: 632)

    let bottomPlace = ItemMenuPlace(
      botID: "forcass", sourceID: "primary", row: row,
      anchor: CGRect(x: 880, y: 580, width: 192, height: 48), point: CGPoint(x: 1040, y: 600))
    let menuOrigin = ItemActionMenu.origin(bottomPlace, in: size)
    XCTAssertGreaterThanOrEqual(menuOrigin.x, 8)
    XCTAssertLessThanOrEqual(menuOrigin.x + ItemActionMenu.width, size.width - 8)
    XCTAssertLessThan(menuOrigin.y, 580, "flips above near bottom edge")

    let statusPlace = ItemStatusPlace(
      botID: "forcass", sourceID: "primary", item: row.item,
      anchor: CGRect(x: 980, y: 12, width: 88, height: 20))
    let statusOrigin = ItemStatusMenu.origin(statusPlace, in: size)
    XCTAssertGreaterThanOrEqual(statusOrigin.x, 8)
    XCTAssertLessThanOrEqual(statusOrigin.x + ItemStatusMenu.width, size.width - 8)
    XCTAssertEqual(statusOrigin.y, 36)

    let renderDir = ProcessInfo.processInfo.environment["FORCAS_ITEMS_RENDER_DIR"]
    for scheme in [ColorScheme.light, .dark] {
      try await withWindow(ui, scheme, EmptyView()) { view in
        try await wait { ui.itemRowTargets["u1"] != nil }
        XCTAssertNotNil(ui.itemRowTargets["u2"])
        XCTAssertNotNil(ui.itemRowTargets["u4"])
        XCTAssertNotNil(ui.itemRowTargets["u5"])
        if let renderDir {
          let bounds = view.bounds
          let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: Int(bounds.width) * 2,
              pixelsHigh: Int(bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
              bitsPerPixel: 0))
          bitmap.size = bounds.size
          view.cacheDisplay(in: bounds, to: bitmap)
          let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          let dir = URL(fileURLWithPath: renderDir, isDirectory: true)
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          let name = scheme == .dark ? "bot-items-swift-dark.png" : "bot-items-swift-light.png"
          try data.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
      }
    }
  }

  func testALinkOutOfTheFolderIsRefusedHere() async throws {
    let ui = try await botWindow(ItemsPeer())
    let result = await ui.store.openLinkedFile("../../etc/hosts")
    XCTAssertEqual(result, .outside)
    XCTAssertEqual(result.problem, "This file is outside the Bot’s folder")
    XCTAssertNil(ui.store.files.document)
  }

  func testItemsAreDescribedInShortLines() {
    func fact(_ content: BotItemTrace.Content) -> String { ItemWords.fact(content, bot: "forcass") }
    XCTAssertEqual(fact(.added(.you)), "Added by You")
    XCTAssertEqual(fact(.moved(.canceled, note: nil)), "Canceled")
    XCTAssertEqual(fact(.comment(.bot, "Hi")), "forcass")
    XCTAssertEqual(ItemWords.text(.comment(.bot, "Hi")), "Hi")
    XCTAssertEqual(ItemWords.text(.moved(.waiting, note: "CI")), "CI")
    XCTAssertEqual(fact(.linked(["PR #45", "report.md"])), "PR #45, report.md linked")
    XCTAssertEqual(fact(.worker(title: "Tests", finished: nil)), "Tests started")
    XCTAssertEqual(fact(.worker(title: "Tests", finished: .completed)), "Tests finished")
    XCTAssertEqual(
      BotItemStatus.allCases.map { ItemMark.icon($0) },
      [nil, nil, "item-waiting", nil, "check", "item-cancelled"])
  }

  func testLinksWrapInsideTheDrawer() {
    let sizes = [100, 80, 60, 30].map { CGSize(width: $0, height: 24) }
    let frames = ChipFlow().frames(sizes, within: 176)
    XCTAssertEqual(frames.map(\.minX), [0, 0, 84, 0])
    XCTAssertEqual(frames.map(\.minY), [0, 28, 28, 56])
    XCTAssertTrue(frames.allSatisfy { $0.maxX <= 176 })
  }
}
