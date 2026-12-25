import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas

extension RenderExamples {
  private static func bodies(_ mode: CompanionMode, approval: Bool) -> [JSONValue] {
    if approval {
      return [
        ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Run the test suite."]]],
        [
          "kind": "message", "role": "assistant",
          "blocks": [["type": "text", "text": "Testing the new window geometry."]]
        ],
        [
          "kind": "approval", "title": "Run shell command", "detail": "swift test --filter NotchMorphTests",
          "options": [
            ["id": "no", "label": "Deny", "intent": "reject_once"],
            ["id": "always", "label": "Always Allow", "intent": "allow_always"],
            ["id": "once", "label": "Allow Once", "intent": "allow_once"]
          ], "resolution": ["state": "pending"]
        ]
      ]
    }
    if mode == .projects {
      return [
        [
          "kind": "tool-call", "name": "update_plan", "state": "completed",
          "input": [
            "plan": [
              ["step": "Read the journal", "status": "completed"],
              ["step": "Check the panel", "status": "completed"],
              ["step": "Apply layout", "status": "completed"],
              ["step": "Sync Orca Chat UI protocol cards", "status": "inProgress"],
              ["step": "Run the tests", "status": "pending"]
            ]
          ]
        ],
        [
          "kind": "message", "role": "user",
          "blocks": [["type": "text", "text": "开始写 Phase 0 之前，把几个窗口默认行为参数让我用选项拍个板。"]]
        ],
        [
          "kind": "question",
          "questions": [
            [
              "id": "blur", "question": "失焦（点击伴侣窗外部）时，Forcas 默认应该采用哪种收拢行为？",
              "skippable": true, "freeTextQuestionId": "blur", "freeTextInput": ["multiline": false],
              "options": [
                ["id": "collapse", "label": "自动缩回灵动岛（推荐）", "description": "点击外部即丝滑缩回灵动岛/胶囊，可用 ⌘P 临时钉住窗口"],
                ["id": "keep", "label": "保持展开，仅按 ⌥Space 手动收拢", "description": "适合边盯终端输出边切回编辑器对照操作"]
              ]
            ],
            [
              "id": "dock", "question": "Docking",
              "options": [["id": "left", "label": "Left"], ["id": "right", "label": "Right"]]
            ]
          ], "resolution": ["state": "pending"]
        ]
      ]
    }
    return [
      [
        "kind": "message", "role": "user",
        "blocks": [
          [
            "type": "text",
            "text":
              "@Forcas/CompanionWindow.swift $elyx\n把灵动岛精简成最新 Bot + 最新 Agent + 待确认/完成数，并把 Orca 全部 Chat UI 协议卡片补齐到原型里。"
          ]
        ]
      ],
      [
        "kind": "message", "role": "reasoning", "completedAt": 2400,
        "blocks": [
          [
            "type": "text",
            "text":
              "先核对 AgentJournalItemBody 与 NativeChatBlock 协议联合类型，再把工具分组、审批门禁、ask_question 步进卡、队列与上下文环逐一映射到轻伴侣窗。"
          ]
        ]
      ],
      [
        "kind": "tool-call", "name": "Read", "state": "completed",
        "input": ["file_path": "src/shared/native-chat/native-chat-types.ts"], "output": "420 lines"
      ],
      [
        "kind": "tool-call", "name": "Bash", "state": "completed", "durationMs": 900,
        "input": ["command": "swift test --filter NotchMorphTests"], "output": "8 passed"
      ],
      [
        "kind": "diff", "path": "Sources/Companion/NotchDynamicIsland.swift",
        "patch":
          "- islandLayout = .singleBadge(agentSummary)\n+ islandLayout = .dual(bot: latestBot, agent: latestAgent, badge: priorityCount)\n+ terminalView.attach(.automaticallyInteractivePTY)\n+ displayLink.add(to: .main, mode: .common)"
      ]
    ]
  }

  static func chatContent(_ mode: CompanionMode, approval: Bool = false) throws -> some View {
    let running = mode == .bots && !approval
    var rows: [ChatRow] = []
    for (index, body) in bodies(mode, approval: approval).enumerated() {
      let item = try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": .string("example-\(index)"), "body": body, "sequence": .int(Int64(index + 1)),
          "observedAt": .int(Int64(index * 1000))
        ]))
      rows += item.fragments.map { ChatRow(item: $0, actionable: true) }
    }
    let turn = ChatTurnIndicator(
      working: running, activity: "Syncing Chat UI cards…",
      start: Date().addingTimeInterval(-18), workers: "1 worker · madtom", tokens: 14_200)
    var state = ChatComposerState()
    state.agent = "claude"
    state.modelLabel = "Neon"
    state.effortLabel = "XHigh"
    state.working = running
    state.canStop = running
    state.canQueue = running
    state.canSteer = running
    state.offersQueue = running
    state.offersSteer = running
    state.canAttach = true
    state.changeModel = true
    state.changeOptions = true
    state.canSend = mode == .projects
    state.catalog = OrcaModelCatalog([
      "current": [
        "permissionMode": running ? "auto" : "accept-edits", "model": "neon", "effort": "xhigh",
        "interactionMode": mode == .projects ? "plan" : "default"
      ]
    ])
    state.contextUsage = .init(percent: running ? 48 : 42)
    let queue = try XCTUnwrap(
      OrcaQueueCard([
        "messageId": "q", "position": 1, "state": "waiting", "paused": true,
        "body": [
          "kind": "message", "role": "user",
          "blocks": [["type": "text", "text": "验证完灵动岛双翼形态后，顺手测一下 SSH 端口转发关闭逻辑。"]]
        ]
      ]))
    let actions = ChatComposerActions()
    var queued = QueueActions()
    queued.editable = { _ in true }
    queued.removable = { _ in true }
    queued.resume = {}
    let text = running ? "把灵动岛需要你角标调成实心琥珀，收拢动画压到 260ms" : mode == .projects ? "@overview.elyx " : ""
    return TestConversation(
      rows: rows, turn: turn, text: .constant(text), composer: state, actions: actions,
      queue: running ? [queue] : [], queueActions: queued
    )
  }

  /// Output in the colors of one appearance, which the header above it takes too.
  static func terminalContent(_ ui: CompanionUI, _ scheme: ColorScheme) throws -> some View {
    let palette = TerminalPalette.builtin(scheme == .dark ? .dark : .light)
    ui.store.session.terminal.use(palette)
    let output = [
      "dev@lab-1 ~/scratch $ nvidia-smi --query-gpu=name,memory.used,utilization.gpu --format=csv",
      "\u{1B}[2mname, memory.used [MiB], utilization.gpu [%]\u{1B}[0m",
      "\u{1B}[38;2;8;173;125mNVIDIA RTX 4090, 14820 MiB, 64 %\u{1B}[0m", "",
      "dev@lab-1 ~/scratch $ ss -tlnp | grep -E '4187|8080'",
      "\u{1B}[38;2;33;142;238mLISTEN 0 511 127.0.0.1:4187  0.0.0.0:*  users:((\"node\",pid=19304))\u{1B}[0m",
      "\u{1B}[38;2;255;178;0mLISTEN 0 128 127.0.0.1:8080  0.0.0.0:*  users:((\"python3\",pid=24011))\u{1B}[0m",
      "",
      "\u{1B}[2mdev@lab-1 ~/scratch $ tail -n 1 /var/log/preview.log -> [21:24:12] 200 GET /__shots/\u{1B}[0m",
      "", "\u{1B}[38;2;8;173;125mdev@lab-1 ~/scratch $ \u{1B}[0mhtop "
    ].joined(separator: "\r\n")
    let columns = Int(552 / TerminalLayout.cellWidth)
    let screen = try TerminalScreen.decode(
      Data(output.utf8), viewport: .init(columns: columns, rows: 32), palette: palette)
    return TerminalBackdrop(background: screen.background) { TerminalCanvas(screen: screen) }
  }
}

/// Test-only chat fixture wrapper matching production's `ChatTranscript(...).composerDock(...)` layout.
struct TestConversation: View {
  let rows: [ChatRow]
  var turn = ChatTurnIndicator()
  var callbacks = ChatCallbacks()
  @Binding var text: String
  let composer: ChatComposerState
  var actions = ChatComposerActions()
  var queue: [OrcaQueueCard] = []
  var queueActions = QueueActions()

  var body: some View {
    let taskItem = ChatRow.dockedTaskItem(in: rows)
    let presentation = QueuePresentation(queue, editing: queueActions.editingID, transcript: true)
    VStack(spacing: 0) {
      if let goal = composer.currentOptions.goal {
        GoalBanner(text: goal).padding(.horizontal, 16).padding(.top, 12)
      }
      ChatTranscript(
        rows: rows, turn: turn, callbacks: callbacks, dockedTaskID: taskItem?.id,
        queue: presentation, queueActions: queueActions
      ).composerDock(transcriptID: nil, tailReady: true) {
        VStack(spacing: 8) {
          if taskItem != nil || !presentation.composer.isEmpty {
            ChatDockSummaries {
              if let tasks = taskItem?.acceptedTasks { ChatTasks(list: tasks, docked: true) }
              if !presentation.composer.isEmpty {
                QueueStrip(presentation.composer, working: turn.working, actions: queueActions)
              }
            }
          }
          ChatComposer(
            text: $text, state: composer, actions: actions,
            promptOwnsFocus: rows.contains { ChatPrompt.ownsFocus($0) })
        }.padding(.horizontal, 16).padding(.bottom, 12)
      }
    }
  }
}
