import AppKit
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

extension WindowSceneTests {
  func window(_ name: String) async throws -> CompanionUI {
    let minimal = name.hasPrefix("minimal-")
    let workers = ["minimal-bot-hover", "bot-workers"].contains(name)
    let mode: CompanionMode =
      name.hasPrefix("terminal")
      ? .term : name.hasPrefix("project-") || name.hasSuffix("files") ? .projects : .bots
    let bots = botGroups(
      workers: workers,
      attention: ["approvals", "unfocused", "high-contrast", "solid", "high-contrast-solid"].contains(name)
        || workers || name == "bot-sessions")
    let terminal = CompanionGroup(
      header: .init(.host("box"), title: "lab-1", icon: .host(local: false)),
      rows: [.init(RenderExamples.terminal, title: "swift test", icon: .asset("swift"))], pinned: true)
    let ui = try await RenderExamples.window(
      mode, minimal: minimal,
      snapshot: .init(
        bots: name == "bot-workers" ? [bots[0]] : bots, projects: RenderExamples.projects(),
        terminals: [terminal], hosts: RenderExamples.hosts))
    switch name {
    case "minimal-bot-hover":
      ui.hover.enter(bots[0].id, anchor: CGRect(x: 4, y: 192, width: 36, height: 36), immediate: true)
    case "project-add": ui.overlay = .newSession(RenderExamples.project, worktree: false)
    case "bot-add": ui.overlay = .newSession(bots[0].id, worktree: false)
    case "subscriptions": ui.overlay = .subscriptions
    case "ports": ui.overlay = .ports
    case "create-bot": ui.overlay = .addBot
    case "bot-sessions": ui.overlay = .sessionList
    case "files", "minimal-files":
      ui.store.showingFiles = true
      let files = ui.store.files
      await files.bind(.init(transport: PreviewFileSource(), host: "sample", root: "/Forcas"))
      await files.select(try XCTUnwrap(files.visibleFiles.first { $0.name == "NotchIsland.swift" }))
    default: break
    }
    return ui
  }

  private func botGroups(workers: Bool, attention: Bool) -> [CompanionGroup] {
    let samples = RenderExamples.bots()
    var reads = ReadMarkers()
    let tree = SidebarWorkers(tree: Self.tree(), key: "sample", reads: &reads, viewing: false)
    let row = CompanionRow(
      RenderExamples.chat, title: workers ? "Forcas v2 protocol" : "Transcript speed",
      icon: .asset("chat-bubble"), activity: attention ? .needsYou : .working,
      updated: 8, agent: "claude", workers: workers ? tree : nil)
    let chats = [row, samples[0].rows[1]]
    let secondary = CompanionRow(
      samples[1].rows[0].id, title: "Story Table merge", icon: .asset("chat-bubble"), activity: .needsYou)
    let first = CompanionRow(
      samples[0].id, title: "forcass", icon: samples[0].header.icon, activity: row.activity, updated: 8)
    let unread = CompanionRow(samples[2].id, title: "puzle-bot", icon: .asset("layers"), activity: .unread)
    return [
      CompanionGroup(header: first, rows: chats),
      CompanionGroup(header: samples[1].header, rows: [secondary]),
      CompanionGroup(header: unread),
      CompanionGroup(
        header: .init(
          samples[3].id, title: samples[3].header.title, icon: samples[3].header.icon, activity: .working))
    ] + (workers ? [] : [samples[4]])
  }

  static func tree() -> BotChatWorkers {
    let now = Date().timeIntervalSince1970 * 1000
    let examples: [(String, String, String, Double)] = [
      ("Mira", "needs-you", "Allow writing snapshots?", 252),
      ("Iris", "needs-you", "Which branch should I use?", 222),
      ("Atlas", "running", "Checking scroll anchors", 188), ("Leo", "running", "Profiling list updates", 136),
      ("Nova", "running", "Replaying the transcript", 54), ("Sage", "running", "Reviewing shortcuts", 35),
      ("Vale", "failed", "Failed · Build timed out", 48), ("Quinn", "done", "Done · 24 tests passed", 66),
      ("Finn", "done", "Completed", 121)
    ]
    let data: [JSONValue] = examples.enumerated().map { i, row in
      let finish = now - Double(i) * 1000
      return [
        "key": .string(row.0), "dispatchId": .string(row.0), "title": .string(row.0), "state": .string(row.1),
        "summary": .string(row.2), "startedAt": .double(finish - row.3 * 1000),
        "settledAt": i < 6 ? .null : .double(finish)
      ]
    }
    return BotChatWorkers(
      chatId: "sample",
      raw: [
        "running": .array(Array(data.prefix(6))), "finished": .array(Array(data.suffix(3))),
        "runningTotal": 6, "finishedTotal": 3, "failedTotal": 1
      ])
  }

  func conversation(_ name: String) throws -> some View {
    let approvals = ["bot-workers", "approvals", "unfocused", "high-contrast", "solid", "high-contrast-solid"]
      .contains(name)
    let main = name == "main" || approvals
    var state = ChatComposerState()
    state.agent = "codex"
    state.modelLabel = "GPT-5"
    state.effortLabel = "High"
    state.effort = "high"
    state.canAttach = true
    state.changeModel = true
    state.changeOptions = true
    state.canSend = true
    state.catalog = .init([
      "current": ["model": "gpt-5", "effort": "high", "permissionMode": approvals ? "ask" : "auto"],
      "contextUsage": ["current": ["used": ["percentage": main ? 80 : 68]]]
    ])
    var actions = ChatComposerActions()
    actions.dictate = {}
    var turn = ChatTurnIndicator()
    var queue: [OrcaQueueCard] = []
    var queued = QueueActions()
    queued.editable = { _ in true }
    queued.removable = { _ in true }
    queued.sendable = { _ in true }
    queued.pause = {}
    var callbacks = ChatCallbacks()
    callbacks.disclosures = .constant(["workerDock": false])
    callbacks.answerWorker = { _, _ in }
    callbacks.openWorker = { _ in }
    callbacks.workerIcon = { agent, _ in GlyphCache.image(named: agent).map { Image(nsImage: $0) } }
    callbacks.readVisual = { _ in nil }
    var rows = [
      ChatRow(
        item: .init(
          itemId: "request", sequence: 1,
          kind: .userMessage(text: "Check scroll restoration and compare timings with main.")))
    ]
    func row(_ body: JSONValue) throws -> ChatRow {
      let id = rows.count + 1
      return ChatRow(
        item: try XCTUnwrap(
          OrcaChatItem.parse([
            "itemId": .string("row-\(id)"), "sequence": .int(Int64(id)), "body": body, "observedAt": 1000
          ])))
    }
    if main {
      turn.workerState.dockAvailable = true
      let names =
        name == "bot-workers"
        ? ["Mira", "Iris", "Atlas", "Leo", "Nova", "Sage"]
        : approvals ? ["Mira", "Atlas", "Leo", "Iris", "Reed"] : ["Mira", "Atlas", "Leo"]
      for (i, name) in names.enumerated() {
        let needs = approvals && i < 2
        turn.workerState.dock.append(
          try XCTUnwrap(
            WorkerDockEntry([
              "id": .string(name), "dispatchId": .string(name),
              "title": "Check history", "name": .string(name), "agent": i == 0 ? "claude" : "codex",
              "source": "source",
              "state": needs ? "needs-you" : "running", "stoppable": true
            ])))
        if needs {
          let task = i == 0 ? "Test scroll restoration" : "Compare history loading"
          let summary: JSONValue =
            i == 0
            ? [
              "title": "Run the UI tests on this Mac to verify the restored scroll position.",
              "tool": "Shell", "detail": "swift test --filter ScrollRestorationTests"
            ] : ["title": "Write file", "detail": "Reports/history.trace"]
          turn.workerState.approvals.append(
            try XCTUnwrap(
              WorkerApprovalEntry([
                "at": "2026-01-01T00:00:05Z",
                "worker": [
                  "label": .string(name), "agentKind": i == 0 ? "claude" : "codex",
                  "task": ["title": .string(task)]
                ],
                "approval": [
                  "v": 1, "state": "open", "approvalId": .string(name),
                  "worker": ["handle": .string(name), "taskId": "task", "dispatchId": .string(name)],
                  "summary": summary,
                  "allowForSession": true, "allowedActions": ["allow", "deny"]
                ]
              ])))
        }
      }
      for (i, text) in ["Attach the report to the pull request.", "Check the build log."].enumerated() {
        queue.append(
          try XCTUnwrap(
            OrcaQueueCard([
              "messageId": .string("queued-\(i)"), "position": .int(Int64(i + 1)),
              "state": "waiting",
              "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(text)]]]
            ])))
      }
    }
    if approvals {
      rows.append(
        ChatRow(
          item: .init(
            itemId: "answer", sequence: 2,
            kind: .assistantMessage(
              text: name == "bot-workers"
                ? "The test plan is ready. Mira and Iris need permission to proceed."
                : "The test plan is ready. Mira and Atlas need permission to proceed.", isStreaming: false))
        ))
      rows.append(
        try row([
          "kind": "tool-call", "name": "TodoWrite", "state": "completed",
          "input": [
            "todos": [
              ["content": "Collect traces", "status": "completed"],
              ["content": "Verify scroll restoration", "status": "in_progress"], ["content": "Review results"]
            ]
          ]
        ]))
    } else {
      rows.append(
        ChatRow(
          item: .init(
            itemId: "thought", sequence: 2,
            kind: .reasoning(text: "Check the history cursor and compare the results.", isStreaming: false))))
      for file in ["ChatTranscript.swift", "WindowSceneTests.swift", "History.swift"] {
        rows.append(
          try row([
            "kind": "tool-call", "name": "Read", "state": "completed", "input": ["path": .string(file)],
            "durationMs": 320
          ]))
      }
      if main {
        rows.append(
          try row([
            "kind": "diff", "path": "Sources/ForcasChatUI/Transcript/ChatTranscript.swift",
            "patch": "- scrollToLatest()\n+ restoreAnchor()\n+ updateVisibility()"
          ]))
        rows.append(try row(Self.report()))
        turn.working = true
        turn.activity = "Checking shortcuts"
        turn.start = Date().addingTimeInterval(-42)
        state.working = true
        state.canQueue = true
        state.offersQueue = true
        state.canSteer = true
        state.offersSteer = true
        state.canStop = true
      }
      rows.append(
        ChatRow(
          item: .init(
            itemId: "answer", sequence: rows.count + 1,
            kind: .assistantMessage(
              text:
                "Loading older messages now keeps the current line in view.\nI’m checking the last keyboard shortcuts.",
              isStreaming: false))))
      if main {
        rows.append(
          ChatRow(
            item: .init(
              itemId: "timings", sequence: rows.count + 1,
              kind: .assistantMessage(
                text: #"::orca-visual{file="timings.html" title="Transcript timings"}"#, isStreaming: false)))
        )
      }
    }
    return Conversation(
      rows: rows, turn: turn, callbacks: callbacks,
      text: .constant(main ? "Include the keyboard test results." : ""), composer: state, actions: actions,
      queue: queue, queueActions: queued
    ) { EmptyView() }
  }

  func grid(noMatch: Bool) throws -> some View {
    let prompt = "\u{1B}[94mForcas \u{1B}[92mgit:(main) $ \u{1B}[0m"
    let tests = [
      "ReconnectBackoffTests", "WorkspaceExplorerTests", "TerminalLayoutTests",
      "FileDrawerAndPreviewPolishTests"
    ]
    var lines = [
      prompt + "swift test --parallel", "Building for debugging...",
      "[1/5] Compiling ForcasCore ReconnectBackoff.swift",
      "[2/5] Compiling ForcasCore.swift", "[3/5] Compiling Forcas TerminalCanvas.swift",
      "[4/5] Emitting module Forcas", "[5/5] Linking ForcasPackageTests",
      "\u{1B}[92mBuild complete! (1.28s)\u{1B}[0m", ""
    ]
    var ranges: [TerminalSelection] = []
    for i in 0...1 {
      if i == 1 {
        lines += [
          "", prompt + "git status --short --branch", "## main...origin/main",
          "  M Sources/Forcas/Terminal/TerminalCanvas.swift",
          "  M Tests/ForcasTests/TerminalLayoutTests.swift", "", prompt + "swift test",
          "Building for debugging...", "[1/3] Compiling Forcas TerminalCanvas.swift",
          "[2/3] Linking ForcasPackageTests", "[3/3] Build complete! (0.69s)"
        ]
      }
      lines += [
        "\u{1B}[96mTest Suite   ForcasPackageTests\u{1B}[0m",
        "Test Suite   ForcasCoreTests started at 21:24:12.102"
      ]
      for (i, test) in tests.enumerated() {
        ranges.append(.init(.init(column: 1, row: lines.count), .init(column: 6, row: lines.count)))
        lines.append(" Passed    \(test) (\(i+4) tests, 0.01\(i) s)")
      }
      lines.append("\u{1B}[92mExecuted 22 tests, with 0 failures in 0.082 seconds\u{1B}[0m")
    }
    let screen = try TerminalScreen.decode(
      Data(lines.joined(separator: "\r\n").utf8),
      viewport: .init(columns: Int(592 / TerminalLayout.cellWidth), rows: 34))
    let query = noMatch ? "Failed" : "Passed"
    let matches = TerminalMatches(
      query: query, count: noMatch ? 0 : 8, position: noMatch ? 0 : 2,
      current: noMatch ? nil : ranges[1], visible: noMatch ? [] : ranges)
    return TerminalBackdrop(screen: screen) {
      TerminalCanvas(screen: screen, matches: matches)
        .overlay(alignment: .topTrailing) {
          TerminalFindBar(query: .constant(query), matches: matches, focus: 1, step: { _ in }, close: {})
            .offset(y: -4)
        }
    }
  }

  private static func report() -> JSONValue {
    let subject = "Transcript speed"
    let body = "48 tests passed. History loads in 172 ms, down from 340 ms."
    let payload = #"{"outcome":"succeeded","dispatchId":"Atlas","reportPath":"/tmp/results/timings.md"}"#
    let mail = "──── From: Atlas (worker_done) ────\nSubject: \(subject)\n\(body)\n[Payload: \(payload)]"
    func offsets(_ text: String) -> JSONValue {
      let range = (mail as NSString).range(of: text)
      return [.int(Int64(range.location)), .int(Int64(NSMaxRange(range)))]
    }
    return [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(mail)]],
      "from": [
        "kind": "agent",
        "senders": [
          ["name": "Atlas", "agent": "codex", "relation": "worker", "party": ["address": "dispatch:Atlas"]]
        ],
        "orchestration": [
          "message": "mail-notice", "mailbox": "run:test", "dispatchId": "forcass",
          "messages": [
            [
              "messageId": "report", "runId": "test", "from": "dispatch:Atlas",
              "content": [
                "subject": offsets(subject), "body": offsets(body), "payload": offsets(payload)
              ]
            ]
          ]
        ]
      ]
    ]
  }

  func islandStates() async throws -> some View {
    let quota = try await RenderExamples.window(.bots, snapshot: .init(bots: [RenderExamples.bots()[0]]))
    let unread = RenderExamples.indicator(.unread)
    let sample = unread.store.snapshot.bots[0]
    let rows = (0...99).map { i in
      CompanionRow(
        .bot(source: "local", bot: "one", chat: "\(i)"), title: "Test", icon: .asset("bot"), activity: .unread
      )
    }
    unread.store.snapshot = .init(bots: [.init(header: sample.header, rows: rows)])
    let cases = [
      RenderExamples.indicator(.idle), RenderExamples.indicator(.working),
      RenderExamples.indicator(.needsYou), unread, quota
    ]
    return VStack(spacing: 8) {
      ForEach(cases.indices, id: \.self) { i in
        let ui = cases[i]
        let box = IndicatorProfile(ui.store).rect(on: Self.display)
        IslandIndicator(ui: ui).frame(width: box.width, height: box.height)
          .frame(maxWidth: .infinity).frame(height: 60, alignment: .top)
          .background { self.menuBackground }
      }
    }.background(Color(nsColor: .windowBackgroundColor))
  }

  private static let display = DisplayGeometry(
    frame: .init(x: 0, y: 0, width: 864, height: 424), visible: .init(x: 0, y: 0, width: 864, height: 396),
    scale: 2)

  var menuBackground: some View {
    VStack(spacing: 0) {
      Color.secondary.opacity(0.13).frame(height: 28)
      Color.secondary.opacity(0.04)
    }.background(Color(nsColor: .windowBackgroundColor))
  }

  func sticky() async throws -> some View {
    let ui = try await RenderExamples.window(
      .bots, snapshot: .init(bots: [RenderExamples.bots()[0]], projects: RenderExamples.projects()))
    let session = ui.store.session
    ui.store.subscriptions.showInPill = false
    session.activeSessionId = RenderExamples.chat.session
    session.connectionStatus = .liveUnix(runtimeId: "fixture")
    session.chatReady = true
    session.chatItems = [
      .init(itemId: "a", sequence: 1, kind: .userMessage(text: "How long does it take to open?")),
      .init(
        itemId: "b", sequence: 2,
        kind: .assistantMessage(
          text: "The main window opens in 172 ms. The transcript stays on the same line when history loads.",
          isStreaming: false)),
      .init(itemId: "c", sequence: 3, kind: .userMessage(text: "Check the keyboard shortcuts.")),
      .init(
        itemId: "d", sequence: 4,
        kind: .toolCall(
          name: "Bash", state: "running", inputSummary: "swift test --filter KeyboardTests",
          outputPreview: nil))
    ]
    session.activeDraft.text = "Include the search shortcuts."
    let notch = IndicatorProfile(ui.store).rect(on: Self.display)
    let pose = IslandPose.indicator(notch, sticky: Self.display.stickyChat(below: notch))
    return PanelCanvas(state: CanvasState(pose), files: ui.store.files, ui: ui)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background { self.menuBackground }
  }
}
