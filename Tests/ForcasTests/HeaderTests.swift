import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

extension OffscreenTests {
  @MainActor
  func testEmptyCenterHeaderSpansTheTopOfTheColumn() async throws {
    let layouts: [(CompanionMode, Bool, Bool)] = [
      (.bots, false, false), (.projects, false, true), (.term, true, false), (.bots, true, true)
    ]
    for (mode, minimal, files) in layouts {
      let store = CompanionStore(preferences: WindowPreferences(), preview: .init(), mode: mode)
      store.minimal = minimal
      store.showingFiles = files
      store.session.connectionStatus = .liveUnix(runtimeId: "fixture")
      store.busy = true  // SessionSurface has neither a selection nor a creation button.
      let ui = CompanionUI(store: store)
      let layout = ui.companion
      let header = CGRect(x: layout.leading, y: 0, width: layout.center, height: 44)
      let actions = CGRect(x: header.maxX - 16 - 60, y: 8, width: 60, height: 28)
      let name = "empty-\(mode.rawValue)-\(files ? "drawer" : "plain")"
      for scheme in [ColorScheme.light, .dark] {
        try await render(name, scheme: scheme, size: layout.size, CompanionScene(ui: ui))
        XCTAssertEqual(ui.anchors["sheetHeader"], header, name)
        XCTAssertEqual(ui.anchors["headerActions"], actions, name)
      }
    }
  }

  @MainActor
  func testEmptyStickyHeaderSpansTheTopBesideTheRail() async throws {
    // A selected worktree with no tabs has also disappeared from the sidebar.
    let store = CompanionStore(
      preferences: WindowPreferences(), preview: .init(), mode: .projects, selected: RenderExamples.branch)
    store.session.connectionStatus = .liveUnix(runtimeId: "fixture")
    let ui = CompanionUI(store: store)
    let size = DockMetrics.panelSize
    let rail = CompanionLayout.rail
    for scheme in [ColorScheme.light, .dark] {
      try await render(
        "empty-sticky", scheme: scheme, size: size,
        StickyChat(ui: ui, store: store, session: store.session)
          .background(StickyPanelBackdrop(railWidth: rail)))
      XCTAssertEqual(ui.anchors["sheetHeader"], CGRect(x: rail, y: 0, width: size.width - rail, height: 44))
    }
  }
}

/// The capsules of the header and what hangs from them. The numbers are those of `sheet-header.elyx`.
@MainActor
final class HeaderTests: XCTestCase {
  private struct Host: OrcaUnaryRpcTransport {
    let answers: [String: JSONValue]
    func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
      -> JSONValue
    {
      guard let answer = answers[method] else { throw OrcaRpcError.invalidResponse }
      return answer
    }
  }

  private func worker(_ id: String, state: String, environment: JSONValue = .null) throws -> OrcaChatWorker {
    let identity = try XCTUnwrap(
      WorkerDockIdentity(["id": .string(id), "dispatchId": .string(id), "state": .string(state)]))
    let entry = try XCTUnwrap(
      WorkerDockEntry([
        "id": .string(id), "dispatchId": .string(id), "source": "chat", "name": "Atlas",
        "title": "Write tests", "agent": "codex", "state": .string(state), "environmentId": environment
      ]))
    return try XCTUnwrap(
      ChatWorkerRoster(identities: [identity], entries: [entry], located: []).workers.first)
  }

  private func view(_ content: WorkerView.Content, _ worker: OrcaChatWorker?) throws -> WorkerView {
    WorkerView(
      link: try XCTUnwrap(WorkerLink(dispatch: "one")), content: content, worker: worker,
      source: "desktop", host: "Local", workspace: nil)
  }

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
  }

  func testHeaderStaysPinnedWhenAChatDisappearsAndReturns() async throws {
    let ui = try await RenderExamples.window(.bots)
    ui.enlarged = CGSize(width: 1120, height: 760)
    let store = ui.store
    store.session.connectionStatus = .liveUnix(runtimeId: "fixture")
    let surface = SessionSurface(ui: ui, store: store, session: store.session)
    try await withWindow(ui, .light, surface) { host in
      let header = try XCTUnwrap(ui.anchors["sheetHeader"])
      XCTAssertEqual(header, CGRect(x: 240, y: 0, width: 880, height: 44))
      let actions = try XCTUnwrap(ui.anchors["headerActions"])
      XCTAssertGreaterThan(actions.width, 60)

      // With no selection, the pane can be blank while busy or show the creation button when idle.
      let states: [(CompanionTarget?, Bool, CGFloat)] = [
        (nil, true, 60), (RenderExamples.chat, false, actions.width), (nil, false, 60)
      ]
      for (selection, busy, width) in states {
        store.busy = busy
        store.selection = selection
        // Wait for the action capsule to change before reading the header's frame.
        try await wait {
          host.layoutSubtreeIfNeeded()
          return ui.anchors["headerActions"]?.width == width
        }
        XCTAssertEqual(ui.anchors["headerActions"]?.width, width)
        XCTAssertEqual(ui.anchors["sheetHeader"], header)
      }
    }
  }

  // MARK: - The right capsule

  func testWorkersAndPortsShowNumbersOnlyWhenThereAreSome() {
    let busy = HeaderControls(workers: 3, ports: 2, hasSelection: true)
    XCTAssertEqual(busy.parts, [.find, .workers, .ports, .files, .more])
    XCTAssertEqual(busy.workers, "3")
    XCTAssertEqual(busy.ports, "2")
    let quiet = HeaderControls(workers: 0, ports: 0, hasSelection: true)
    XCTAssertEqual(quiet.parts, [.find, .ports, .files, .more])
    XCTAssertNil(quiet.workers)
    XCTAssertNil(quiet.ports)
    XCTAssertEqual(HeaderControls(workers: 120, ports: 0, hasSelection: true).workers, "99+")
    let empty = HeaderControls(workers: 0, ports: 4, hasSelection: false)
    XCTAssertEqual(empty.parts, [.files, .more])
    XCTAssertFalse(empty.canOpenFiles)
    XCTAssertFalse(empty.canOpenMenu)
  }

  func testATerminalNeverShowsWorkers() {
    let terminal = HeaderControls(workers: 5, ports: 1, hasSelection: true, isTerminal: true)
    XCTAssertEqual(terminal.parts, [.ports, .files, .more])
    XCTAssertNil(terminal.workers)
  }

  func testAWorkerShowsTheOthersAndKeepOpenOnlyWhileItCloses() {
    let running = HeaderControls(workers: 2, ports: 1, hasSelection: true, isWorker: true)
    XCTAssertEqual(running.parts, [.find, .workers, .files, .more])
    let done = HeaderControls(workers: 1, ports: 1, hasSelection: true, isWorker: true, closes: true)
    XCTAssertEqual(done.parts, [.keepOpen, .find, .workers, .files, .more])
    // Only a Worker is ever closed by Orca.
    let chat = HeaderControls(workers: 1, ports: 1, hasSelection: true, closes: true)
    XCTAssertEqual(chat.parts, [.find, .workers, .ports, .files, .more])
  }

  func testAFileTakesTheCapsuleOver() {
    let text = HeaderControls(workers: 2, ports: 2, hasSelection: true, hasFile: true, canWrap: true)
    XCTAssertEqual(text.parts, [.wrap, .find, .files, .more])
    let image = HeaderControls(workers: 2, ports: 2, hasSelection: true, hasFile: true)
    XCTAssertEqual(image.parts, [.files, .more])
  }

  // MARK: - More

  func testCloseIsHiddenInMainChatAndInAWorker() async throws {
    let ui = try await RenderExamples.window(.bots)
    let store = ui.store
    XCTAssertEqual(
      ChatMenu.items(in: store), [.reveal, .openInOrca, .close(RenderExamples.chat)])
    XCTAssertEqual(
      ChatMenu.items(in: store).map { ChatMenu.title(of: $0) },
      ["Reveal in Sidebar", "Open in Orca", "Close Chat"])

    store.workerView = try view(.chat(session: "worker"), nil)
    XCTAssertEqual(ChatMenu.items(in: store), [.reveal, .openInOrca])
    store.workerView = nil

    store.primary.bots = [
      OrcaBot(
        id: "forcass", name: "forcass", agent: "claude", folderWorkspaceId: "folder", chatSessionId: "daily")
    ]
    store.selection = .bot(source: "primary", bot: "forcass", chat: "daily")
    XCTAssertEqual(ChatMenu.items(in: store), [.reveal, .openInOrca])
    let side = CompanionTarget.bot(source: "primary", bot: "forcass", chat: "side")
    store.selection = side
    XCTAssertEqual(ChatMenu.items(in: store), [.reveal, .openInOrca, .close(side)])
    XCTAssertEqual(ChatMenu.title(of: .close(RenderExamples.terminal)), "Close Terminal")
  }

  // MARK: - A Worker

  func testTheWorkerViewHasBackAndTheCountdown() async throws {
    let ui = try await RenderExamples.window(.bots)
    let store = ui.store
    let atlas = try worker("one", state: "running")
    store.workerView = try view(.chat(session: "worker"), atlas)
    XCTAssertEqual(HeaderTitle.identity(of: try XCTUnwrap(store.workerView)), "Atlas · Codex")
    XCTAssertEqual(HeaderControls(store).parts, [.find, .files, .more])

    let end = Date().addingTimeInterval(110).formatted(.iso8601)
    let host = Host(answers: [
      "orchestration.workerAutoClose": ["autoClose": ["kept": false, "closesAt": .string(end)]],
      "orchestration.workerKeepOpen": ["autoClose": ["kept": true]]
    ])
    let closing = WorkerClosingFeed(.session("worker"), client: host, interval: .seconds(60))
    closing.start()
    defer { closing.stop() }
    try await wait { closing.closing.countdown() != nil }
    store.workerClosing = closing
    XCTAssertEqual(HeaderControls(store).parts, [.keepOpen, .find, .files, .more])
    try await withWindow(ui, .light, EmptyView()) { view in
      let back = try XCTUnwrap(ui.anchors["headerBack"])
      XCTAssertEqual(back.minX, 256, accuracy: 0.5)
      XCTAssertEqual(back.height, 28)
      XCTAssertNil(ui.anchors["sessions"])
      let actions = try XCTUnwrap(ui.anchors["headerActions"])
      XCTAssertGreaterThan(actions.width, 140, "Keep Open and its time")
      try clickCompanion(view, at: .init(x: actions.minX + 24, y: actions.midY))
      try await wait { closing.closing == .kept }
      XCTAssertEqual(closing.closing, .kept)
      XCTAssertEqual(HeaderControls(store).parts, [.find, .files, .more])
      try clickCompanion(view, at: .init(x: back.midX, y: back.midY))
      try await wait { store.workerView == nil }
      XCTAssertNil(store.workerView)
    }
  }

  // MARK: - The menus

  func testAWorkerRowSaysWhereItRunsAndWhatOpeningDoes() throws {
    let link = try XCTUnwrap(WorkerLink(dispatch: "one"))
    let atlas = try worker("one", state: "running")
    let plain = WorkerMenuItem(atlas, host: nil, home: "Local", current: nil, opening: nil)
    XCTAssertEqual(plain.state, .running)
    XCTAssertEqual(plain.title, "Write tests")
    XCTAssertNil(plain.note)
    XCTAssertTrue(plain.isAtWork)
    XCTAssertTrue(plain.isEnabled)
    XCTAssertEqual(WorkerMenuItem(atlas, host: "lab-1", home: nil, current: nil, opening: nil).note, "lab-1")
    let current = WorkerMenuItem(atlas, host: nil, home: nil, current: link, opening: nil)
    XCTAssertEqual(current.state, .current)
    let opening = WorkerMenuItem(atlas, host: nil, home: nil, current: nil, opening: link)
    XCTAssertEqual(opening.note, "Opening…")
    XCTAssertFalse(opening.isEnabled)
    let lost = WorkerMenuItem(
      try worker("one", state: "unavailable"), host: "lab-1", home: nil, current: nil, opening: nil)
    XCTAssertEqual(lost.note, "lab-1 offline")
    XCTAssertFalse(lost.isEnabled)
    XCTAssertFalse(lost.isAtWork)
  }

  func testAFinishedWorkerSaysOnlyWhenItEnded() throws {
    let now = Date(timeIntervalSince1970: 100_000)
    func row(_ state: String) throws -> BotChatTreeWorker {
      try XCTUnwrap(
        BotChatTreeWorker([
          "key": "one", "dispatchId": "one", "title": "Audit", "state": .string(state), "startedAt": 1,
          "settledAt": .double((now.timeIntervalSince1970 - 7_200) * 1_000)
        ]))
    }
    let done = WorkerMenuItem(try row("done"), current: nil, opening: nil, now: now)
    XCTAssertEqual(done.state, .finished)
    XCTAssertEqual(done.note, "2h")
    XCTAssertFalse(done.isAtWork)
    XCTAssertTrue(done.isEnabled)
    XCTAssertEqual(WorkerMenuItem(try row("failed"), current: nil, opening: nil, now: now).note, "Failed")
  }

  func testTheCursorOfAListWrapsAndSurvivesALostRow() {
    var cursor = ListCursor<String>()
    cursor.move(-1, in: ["a", "b", "c"])
    XCTAssertEqual(cursor.id, "c")
    cursor.move(1, in: ["a", "b", "c"])
    XCTAssertEqual(cursor.id, "a")
    cursor.move(-1, in: ["a", "b", "c"])
    XCTAssertEqual(cursor.id, "c")
    cursor.move(1, in: ["a", "b"])
    XCTAssertEqual(cursor.id, "a")
    cursor.move(1, in: [])
    XCTAssertNil(cursor.id)
  }

  func testATakenPortOffersTheNextFreeOne() {
    let mappings = [
      PortMapping(id: "app", host: "lab-1", local: 4187, remote: 4187, managed: true),
      PortMapping(id: "next", host: "lab-1", local: 4188, remote: 80, managed: true)
    ]
    let remote = RenderExamples.hosts[0]
    XCTAssertNil(PortInput(remote: "3000").suggestion(host: remote, mappings: mappings))
    XCTAssertEqual(PortInput(remote: "4187").suggestion(host: remote, mappings: mappings), 4189)
    XCTAssertNil(PortInput(remote: "65535").suggestion(host: RenderExamples.hosts[1], mappings: []))
    // A port of this Mac needs another number here.
    XCTAssertEqual(PortInput(remote: "3000").suggestion(host: RenderExamples.hosts[1], mappings: []), 3001)
    XCTAssertEqual(PortForwardRow.service(of: mappings[0]), "lab-1")
    XCTAssertNotEqual(PortForwardRow.service(of: mappings[1]), "lab-1")
  }

  func testEveryDropdownHangsFromTheCapsuleAndCommandWClosesIt() async throws {
    let ui = try await RenderExamples.window(.projects)
    var hidden = 0
    ui.onClose = { hidden += 1 }
    let sizes: [(CompanionOverlay, CGSize)] = [
      (.workers, .init(width: 240, height: 44)), (.ports, .init(width: 344, height: 148)),
      (.chatMenu, .init(width: 208, height: 116))
    ]
    for (overlay, size) in sizes {
      ui.show(overlay)
      try await withWindow(ui, .light, EmptyView()) { _ in
        XCTAssertEqual(ui.overlayFrame.size, size, "\(overlay)")
        XCTAssertEqual(ui.overlayFrame.minY, 40)
        XCTAssertEqual(ui.overlayFrame.maxX, ui.companion.size.width - 16, accuracy: 0.5)
        ui.closeNext()
        XCTAssertNil(ui.overlay)
      }
    }
    XCTAssertEqual(hidden, 0)
    XCTAssertEqual(ui.store.selection, RenderExamples.agent)
  }
}
