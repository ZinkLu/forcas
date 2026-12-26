import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

@MainActor
final class WindowPreferences: PreferencesStoring {
  var flags: [String: Bool] = [:]
  var arrays: [String: [String]] = [:]
  func bool(forKey key: String) -> Bool { flags[key] ?? false }
  func stringArray(forKey key: String) -> [String]? { arrays[key] }
  func save(_ value: Bool, key: String) { flags[key] = value }
  func save(_ values: [String], key: String) { arrays[key] = values }
}

struct SamplePorts: PortInventoryReading {
  func read() async -> PortSnapshot {
    PortSnapshot.merge(
      [
        .init(
          id: "box", name: "lab-1", kind: .environment, connection: .online,
          entries: [
            ["localPort": 4187, "remoteHost": "127.0.0.1", "remotePort": 4187],
            ["localPort": 8080, "remoteHost": "127.0.0.1", "remotePort": 8000]
          ])
      ], listeners: [4187, 8080], issues: [])
  }
}

/// All sample content stays in the test target. It travels through the same typed DTO
/// decoders and SwiftUI hierarchy as a live session without a host, credentials or network.
@MainActor
enum RenderExamples {
  static let project = CompanionTarget.project(source: "desktop", id: "forcas")
  static let chat = CompanionTarget.bot(source: "desktop", bot: "forcass", chat: "v2")
  static let main = OrcaWorkspace.Key(host: "local", worktree: "main")
  static let branch = CompanionTarget.worktree(source: "desktop", key: main, tab: nil)
  static let agent = CompanionTarget.worktree(source: "desktop", key: main, tab: .chat("phase"))
  static let terminal = CompanionTarget.terminal(host: "box", handle: "a")

  static func bots() -> [CompanionGroup] {
    func bot(_ name: String, _ activity: CompanionActivity = .idle, _ rows: [CompanionRow] = [])
      -> CompanionGroup
    {
      let id = CompanionTarget.bot(source: "desktop", bot: name, chat: nil)
      let icon = CompanionIcon.bot(data: nil, avatar: name == "firebuddy" ? "bot" : nil, color: "#E07B00")
      let main = CompanionRow(
        .bot(source: "desktop", bot: name, chat: name + "-home"), title: "Main Chat",
        icon: .asset("chat-bubble"), agent: "claude")
      return .init(
        header: .init(id, title: name, icon: icon, activity: activity, agent: "claude"), main: main,
        rows: rows)
    }
    return [
      bot(
        "forcass", .working,
        [
          .init(chat, title: "Forcas v2 原型与协议", icon: .asset("chat-bubble"), activity: .working, updated: 8),
          .init(
            .bot(source: "desktop", bot: "forcass", chat: "critique"), title: "Critique of Forcas",
            icon: .symbol("bubble.left"), activity: .unread, updated: 2)
        ]),
      bot(
        "firebuddy", .needsYou,
        [
          .init(
            .bot(source: "desktop", bot: "firebuddy", chat: "merge"), title: "Story Table 合并审批",
            icon: .symbol("bubble.left"), activity: .needsYou, updated: 5)
        ]),
      bot("puzle-bot"), bot("infra-watch"), bot("pr-reviewer")
    ]
  }

  static func projects(empty: Bool = false) -> [CompanionGroup] {
    func tree(_ label: String, remote: Bool = false, rows: [(String, String, CompanionActivity)])
      -> CompanionBranch
    {
      let key = OrcaWorkspace.Key(host: remote ? "ssh:box" : "local", worktree: label)
      let id = CompanionTarget.worktree(source: "desktop", key: key, tab: nil)
      let tasks = rows.enumerated().map { index, record in
        let (title, icon, state) = record
        let identity = CommandIcons.agent(icon)
        let tag = title == "Phase 0 架构设计" ? "phase" : "\(label)-\(index)"
        let tab = identity == nil ? OrcaWorkspaceTab.Key.pane(tag) : .chat(tag)
        let target = CompanionTarget.worktree(source: "desktop", key: key, tab: tab)
        return CompanionRow(
          target, title: title, icon: .asset(icon), activity: state,
          updated: target == agent ? 10 : 2, agent: identity)
      }
      return .init(
        id, title: label, baseBranch: OrcaBranch("refs/heads/" + label),
        host: remote ? "lab-1" : "Local", rail: remote ? 1 : 0, isMain: label == "main", rows: tasks)
    }
    func repo(_ name: String, _ count: Int, _ branches: [CompanionBranch] = []) -> CompanionGroup {
      .init(
        header: .init(
          .project(source: "desktop", id: name.lowercased()), title: name,
          icon: .project(icon: nil, color: nil),
          activity: branches.flatMap(\.rows).map(\.activity).max() ?? .idle),
        branches: branches, count: count)
    }
    return [
      repo(
        "Forcas", 2,
        [
          tree(
            "main",
            rows: [
              ("Phase 0 架构设计", "claude", .working), ("codex · auth fix", "codex", .needsYou),
              ("swift", "swift", .idle)
            ]),
          tree(
            "feat/notch", remote: true,
            rows: empty
              ? []
              : [
                ("灵动岛动效联调", "claude", .needsYou), ("xcodebuild", "swift", .idle)
              ])
        ]),
      repo(
        "Fireside", 1,
        [
          tree(
            "feat/glass", remote: true,
            rows: [
              ("玻璃材质渲染", "codex", .unread), ("vite", "vite", .idle)
            ])
        ]),
      repo("orca-repo", 2), repo("puzle-charts", 1)
    ]
  }

  static let hosts: [CompanionHost] = [
    .init(id: "box", source: "box", title: "lab-1", connected: true),
    .init(id: "desktop", source: "desktop", title: "Local", connected: true, local: true),
    .init(id: "dev", source: "desktop", title: "studio-1", connected: true, sshAlias: "studio-1"),
    .init(id: "gpu", source: "gpu", title: "gpu-01", connected: false)
  ]

  static func terminals() -> [CompanionGroup] {
    func host(_ index: Int, _ rows: [(String, String, String)]) -> CompanionGroup {
      let item = hosts[index]
      return .init(
        header: .init(.host(item.id), title: item.title, icon: .host(local: item.local)),
        rows: rows.map { handle, title, icon in
          .init(.terminal(host: item.id, handle: handle), title: title, icon: .asset(icon))
        })
    }
    return [
      host(0, [("a", "htop", "activity"), ("b", "nvidia-smi", "activity")]),
      host(1, [("c", "scratch", "terminal")]), host(2, [("d", "tail", "file-text")])
    ]
  }

  /// The sample snapshot with other terminal groups or hosts.
  static func snapshot(terminals groups: [CompanionGroup]? = nil, hosts list: [CompanionHost]? = nil)
    -> CompanionSnapshot
  {
    .init(bots: bots(), projects: projects(), terminals: groups ?? terminals(), hosts: list ?? hosts)
  }

  static func quotas() throws -> [HostQuotas] {
    func account(_ provider: String, _ plan: String, _ usage: Int64, _ weekly: Int64, _ cached: Bool = false)
      throws -> OrcaAccountUsage
    {
      let value: JSONValue = [
        "status": "ok", "account": ["email": "dev@example.test"],
        "rateLimits": [
          "provider": .string(provider), "status": cached ? "error" : "ok", "planType": .string(plan),
          "session": ["usedPercent": .int(usage), "windowMinutes": 300, "resetDescription": "2h 18m"],
          "weekly": ["usedPercent": .int(weekly), "windowMinutes": 10080, "resetDescription": "4d 8h"]
        ]
      ]
      return try XCTUnwrap(OrcaAccountUsage.parse(value)?.first)
    }
    let claude = try account("claude", "Max", 84, 62)
    let codex = try account("codex", "Pro", 48, 31)
    return [
      .init(id: "local", label: "Local", accounts: [claude, codex]),
      .init(id: "box", label: "lab-1", accounts: [claude]),
      .init(id: "gpu", label: "gpu-01", accounts: [try account("antigravity", "Pro", 32, 28, true)])
    ]
  }

  /// `count` accounts on one host, the first at 48 %.
  static func quotas(accounts count: Int) throws -> [HostQuotas] {
    let accounts = try (0..<count).map { index in
      let name = "dev\(index)"
      // Codex logins without an account id all count as one, the login of their host.
      return try XCTUnwrap(
        OrcaAccountUsage.parse([
          "status": "ok",
          "account": ["email": .string(name + "@example.test"), "providerAccountId": .string(name)],
          "rateLimits": [
            "provider": "codex", "status": "ok", "planType": "Pro",
            "session": ["usedPercent": .int(Int64(48 - index)), "windowMinutes": 300]
          ]
        ])?.first)
    }
    return [.init(id: "local", label: "Local", accounts: accounts)]
  }

  static func window(
    _ mode: CompanionMode, minimal: Bool = false, empty: Bool = false,
    snapshot custom: CompanionSnapshot? = nil, usage: [HostQuotas]? = nil, shown: Int = 2
  ) async throws -> CompanionUI {
    let prefs = WindowPreferences()
    prefs.save(minimal, key: "companion.minimal")
    let snapshot =
      custom
      ?? CompanionSnapshot(
        bots: bots(), projects: projects(empty: empty), terminals: terminals(), hosts: hosts)
    let selection: CompanionTarget =
      switch mode {
      case .bots: chat
      case .projects: agent
      case .term: terminal
      }
    let store = CompanionStore(
      primary: ForcasStore(portInventory: SamplePorts()), preferences: prefs, preview: snapshot,
      mode: mode, selected: selection, initialUsage: try usage ?? quotas())
    for entry in store.subscriptions.entries.prefix(shown) { store.subscriptions.togglePin(entry.id) }
    store.subscriptions.showInPill = true
    fillLaunches(in: store)
    await store.forwards.refresh()
    return CompanionUI(store: store)
  }

  /// What these hosts answer about their Agents, and which of them have the first project.
  private static func fillLaunches(in store: CompanionStore) {
    let agents = LaunchAgents(
      chats: OrcaAgentChoices([
        "defaultAgent": "claude",
        "newChatAgents": [
          ["agent": "claude"], ["agent": "codex"], ["agent": "antigravity"], ["agent": "kimi"],
          ["agent": "goose"]
        ]
      ]), installed: ["claude", "codex", "antigravity", "kimi", "gemini"])
    let efforts: JSONValue = .array(
      ["Low", "Medium", "High", "Max"].map {
        ["value": .string($0.lowercased()), "label": .string($0)]
      })
    let models = OrcaModelCatalog([
      "models": [
        [
          "id": "opus", "label": "Opus", "isDefault": true, "defaultEffort": "high", "efforts": efforts,
          "chatEfforts": efforts
        ], ["id": "sonnet", "label": "Sonnet", "efforts": efforts, "chatEfforts": efforts],
        ["id": "haiku", "label": "Haiku", "efforts": []]
      ]
    ])
    let hosts = [
      LaunchHost(
        id: "desktop", title: "Local", isLocal: true, availability: .online, repositories: ["r1"]),
      LaunchHost(id: "box", title: "lab-1", isLocal: false, availability: .online, repositories: ["r1"]),
      LaunchHost(id: "gpu", title: "gpu-01", isLocal: false, availability: .offline, repositories: ["r1"])
    ]
    for host in hosts {
      for repository in [nil, "r1"] {
        store.launchCache.agents[.init(host: host.id, id: repository)] = .init(agents, on: UUID())
      }
      store.launchCache.models[.init(host: host.id, id: "claude")] = .init(models, on: UUID())
    }
    store.projectHosts[.init(source: "desktop", project: "forcas")] = hosts
  }
}

extension RenderExamples {
  static func indicator(_ mark: CompanionActivity) -> CompanionUI {
    let bot = CompanionGroup(
      header: .init(
        .bot(source: "local", bot: "one", chat: nil), title: "forcass",
        icon: .asset("bot"), activity: mark),
      rows: [.init(chat, title: "Verification", icon: .asset("chat-bubble"), activity: mark, updated: 1)])
    let child = CompanionRow(
      agent, title: "Review", icon: .asset("claude"), activity: mark, updated: 8, agent: "claude")
    let group = CompanionGroup(
      header: .init(project, title: "Forcas", icon: .asset("repo"), activity: mark),
      branches: [.init(branch, title: "main", host: "Local", rail: 0, rows: [child])])
    let store = CompanionStore(
      preferences: WindowPreferences(), preview: .init(bots: [bot], projects: [group]))
    return CompanionUI(store: store)
  }

  /// The resting notch as the panel shows it, or the small panel that unfolded from it.
  static func notch(
    _ ui: CompanionUI, on display: DisplayGeometry, at place: DockPlacement? = nil,
    bar: MenuBarState = .clear, opened: Bool = false
  ) -> CanvasState {
    let metrics = DockMetrics(display, bar: bar)
    let placement = place ?? DockPlacement.first(on: display)
    let host = placement.host(on: display, bar: bar)
    let rect = metrics.rest(NotchExtent(ui.store.notch), at: placement)
    let pose =
      opened
      ? IslandPose.small(metrics.panel(from: rect, on: host), from: rect, on: host)
      : IslandPose.notch(rect, on: host)
    let state = CanvasState(pose)
    state.look.housing = display.notch?.width ?? 0
    return state
  }
}
