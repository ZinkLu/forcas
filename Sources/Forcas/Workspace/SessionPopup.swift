import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

struct WorktreeBaseSelection {
  private(set) var choices: [OrcaBranch] = []
  private var selected: OrcaBranch?
  var text = "" {
    didSet { if selected?.label != text { selected = nil } }
  }

  init(tree: CompanionBranch? = nil) {
    if let branch = tree?.baseBranch {
      select(branch.ref)
      choices = [branch]
    }
  }

  mutating func include(_ branches: [OrcaBranch]) {
    func key(_ branch: OrcaBranch) -> String {
      branch.ref.hasPrefix("refs/heads/") ? branch.label : branch.ref
    }
    var seen = Set(choices.map(key))
    choices += branches.filter { !$0.label.isEmpty && seen.insert(key($0)).inserted }
  }

  mutating func select(_ ref: String) {
    let branch = OrcaBranch(ref)
    selected = branch
    text = branch.label
  }

  // Free-form revisions are allowed. Never derive a Git argument from a worktree's title.
  var ref: String { selected?.ref ?? text }
}

struct SessionPopup: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let target: CompanionTarget
  var creatingWorktree = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.agentChoices) private var choicesForPreview
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var selected: CompanionTarget?
  @State private var page = Page.actions
  @State private var launchAgent: String?
  @State private var original: CompanionTarget?
  @State private var agents: [String] = []
  @State private var branch = ""
  @State private var base = WorktreeBaseSelection()
  @State private var starting = false
  @FocusState private var branchFocused: Bool
  @FocusState private var baseFocused: Bool
  enum Page { case actions, trees, agents, branch, bases, hosts, launch }
  private var bot: Bool { target.mode == .bots }
  private var group: CompanionGroup? { store.snapshot.parent(target) }
  private var list: [CompanionBranch] { store.destinations(for: target) }
  private var tree: CompanionBranch? {
    let key = (selected ?? target).groupKey
    return list.first { $0.id.groupKey == key } ?? list.first
  }

  // Host labels can coincide on paired machines. Keep the actual source and execution host together.
  private struct Origin: Hashable {
    let source: String
    let host: String

    init?(_ item: CompanionBranch) {
      guard case .worktree(let source, let key, _) = item.id else { return nil }
      self.source = source
      host = key.host
    }
  }
  private var origins: [CompanionBranch] {
    var seen = Set<Origin>()
    return list.filter { node in
      guard let key = Origin(node) else { return false }
      return seen.insert(key).inserted
    }
  }
  private var hasBranch: Bool { !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var canLaunch: Bool { tree != nil && !starting && !store.busy }
  private var hostLabel: String? {
    guard case .bot(let source, _, _) = target else { return nil }
    if let host = store.hosts.first(where: { $0.source == source }) { return host.title }
    guard let owner = store.directory.sources.first(where: { $0.id == source }) else { return nil }
    return owner.isLocal ? "Local" : owner.label
  }

  var body: some View {
    VStack(spacing: 4) {
      switch page {
      case .actions: actions
      case .branch: worktree
      case .trees, .hosts, .bases, .agents, .launch: chooser
      }
      if let error = store.error {
        Text(verbatim: error).lineLimit(2).font(.chat(11)).foregroundStyle(glass.error)
      }
    }.font(.chat(12)).foregroundStyle(glass.primary).padding(8).frame(width: 264)
      .panelSurface(radius: 16)
      .animation(reduce ? nil : .easeOut(duration: 0.15), value: page)
      .onAppear { if creatingWorktree { beginBranch() } }
      .onChange(of: page, initial: true) { _, next in
        ui.onEscape = {
          if page == .actions { return false }
          back()
          return true
        }
        if runtime, next == .branch { branchFocused = true }
      }
      .task(id: tree?.id) {
        guard let tree else { return }
        base = WorktreeBaseSelection(tree: tree)
        let available = runtime ? await store.baseBranches(for: tree.id) : list.compactMap(\.baseBranch)
        if !Task.isCancelled { base.include(available) }
      }
      .task(id: tree.flatMap(Origin.init)) {
        guard let tree else { return }
        agents = []
        launchAgent = nil
        let available = runtime ? await store.availableAgents(for: tree.id) : choicesForPreview
        guard !Task.isCancelled else { return }
        agents = available
      }
  }

  private var divider: some View {
    Rectangle().fill(glass.subtle).frame(height: 0.5).frame(height: 4).padding(.horizontal, 8)
  }

  @ViewBuilder private var actions: some View {
    if bot, let group {
      HStack(spacing: 8) {
        Avatar(row: group.header, pip: false)
        Text(verbatim: group.header.title).font(.chat(12, medium: true))
        Spacer(minLength: 4)
        if let hostLabel { Text(verbatim: hostLabel).font(.chat(10)).foregroundStyle(glass.tertiary) }
      }.lineLimit(1).truncationMode(.tail).padding(.horizontal, 4).frame(height: 32)
      divider
      action("New Bot Chat", "chat-bubble", hint: "↩") { ui.startChat(in: target) }
        .keyboardShortcut(.defaultAction).disabled(starting || store.busy)
      // No Bot-directory launch operation is advertised by this runtime.
      capability("New Agent Chat", "sparkles")
      capability("New Terminal", "terminal")
    } else {
      Button {
        page = .trees
      } label: {
        HStack(spacing: 8) {
          Circle().fill(glass.rail(tree?.rail ?? 0)).frame(width: 8, height: 8).frame(width: 16)
          Text(verbatim: tree?.title ?? "Worktree unavailable").font(.chatMono(11)).lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          if let tree {
            CreationHostTag(host: tree.host).frame(maxWidth: 100, alignment: .trailing).fixedSize()
          }
          Glyph("chevron-down")
        }.padding(.horizontal, 8).frame(height: 32).highlightOnHover()
      }.glassControl().disabled(list.isEmpty)
      divider
      action("New Worktree", "git-branch-plus", more: true, perform: beginBranch).disabled(!canLaunch)
      action("New Terminal", "terminal", hint: "↩") { launch(agent: nil) }.disabled(!canLaunch)
        .keyboardShortcut(.defaultAction)
      action("New Agent Chat", "sparkles", hint: "Agent", more: true) { page = .agents }
        .disabled(!canLaunch || agents.isEmpty)
    }
  }

  private func capability(_ name: String, _ icon: String) -> some View {
    HStack(spacing: 8) {
      Glyph(icon, size: 16)
      Text(verbatim: name)
      Spacer()
      Text("Unavailable").font(.chat(10))
    }.padding(.horizontal, 8).frame(height: 32).foregroundStyle(glass.tertiary)
      .help("This host does not support launches in the bot directory.")
  }

  private func action(
    _ label: String, _ icon: String, hint: String? = nil, more: Bool = false, perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      HStack(spacing: 8) {
        Glyph(icon, size: 16).foregroundStyle(glass.secondary)
        Text(verbatim: label).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        HStack(spacing: 4) {
          if let hint { Text(verbatim: hint).font(.chat(11)) }
          if more { Glyph("chevron-right") }
        }.foregroundStyle(glass.secondary).padding(.horizontal, more && hint != nil ? 8 : 0)
          .frame(height: 24).glassBox(more && hint != nil ? glass.lens : .clear, radius: 12)
      }.padding(.horizontal, 8).frame(height: 32).highlightOnHover()
    }.glassControl()
  }

  private func beginBranch() {
    original = tree?.id
    page = .branch
  }
  private func back() {
    switch page {
    case .branch:
      selected = original
      page = .actions
    case .hosts, .bases, .launch: page = .branch
    default: page = .actions
    }
  }

  private var worktree: some View {
    VStack(spacing: 4) {
      action("New Worktree", "arrow-left", perform: back)
      if origins.count > 1 { action(tree?.host ?? "Host", "server", more: true) { page = .hosts } }
      HStack(spacing: 8) {
        Text("Branch").foregroundStyle(glass.secondary)
        CreationField(label: "Branch", text: $branch, focused: $branchFocused) {
          launch(agent: launchAgent, new: true)
        }
      }.padding(.horizontal, 8).frame(height: 32).glassBox(
        glass.raised, stroke: branchFocused ? glass.focus : glass.subtle)
      HStack(spacing: 8) {
        Text("Base").foregroundStyle(glass.secondary)
        CreationField(label: "Base", text: $base.text, focused: $baseFocused) {
          launch(agent: launchAgent, new: true)
        }
        if !base.choices.isEmpty {
          IconAction("Branches", "chevron-down", side: 20, size: 12, svg: true) { page = .bases }
        }
      }.padding(.horizontal, 8).frame(height: 32).glassBox(
        glass.raised, stroke: baseFocused ? glass.focus : glass.subtle)
      HStack(spacing: 8) {
        Button {
          page = .launch
        } label: {
          HStack(spacing: 4) {
            Text(verbatim: launchAgent.map { AgentLabel.name($0, short: true) } ?? "Terminal")
              .lineLimit(1).truncationMode(.tail)
            Glyph("chevron-down")
          }.frame(maxWidth: .infinity).frame(height: 28).highlightOnHover()
        }.glassControl().disabled(agents.isEmpty)
        PillButton("Create", primary: true) { launch(agent: launchAgent, new: true) }
          .disabled(!hasBranch || !canLaunch)
      }.padding(.horizontal, 4).frame(height: 32)
    }
  }

  private var chooser: some View {
    VStack(spacing: 4) {
      action(
        page == .trees ? "Worktree" : page == .bases ? "Base" : page == .hosts ? "Host" : "Agent",
        "arrow-left", perform: back)
      ScrollView {
        LazyVStack(spacing: 4) {
          if page == .trees || page == .hosts {
            ForEach(page == .trees ? list : origins) { item in
              ChoiceRow(
                title: item.title, icon: .asset("branch"), suffix: item.host, selected: tree?.id == item.id
              ) {
                selected = item.id
                back()
              }
            }
          } else if page == .bases {
            ForEach(base.choices, id: \.ref) { item in
              ChoiceRow(title: item.label, selected: base.ref == item.ref) {
                base.select(item.ref)
                back()
              }
            }
          } else {
            if page == .launch {
              ChoiceRow(title: "Terminal", icon: .asset("terminal"), selected: launchAgent == nil) {
                launchAgent = nil
                back()
              }
            }
            ForEach(agents, id: \.self) { agent in
              ChoiceRow(
                title: AgentLabel.name(agent), icon: AgentLabel.icon(agent), selected: agent == launchAgent
              ) {
                if page == .launch {
                  launchAgent = agent
                  back()
                } else {
                  launch(agent: agent)
                }
              }.disabled(!canLaunch)
            }
          }
        }
      }.scrollIndicators(.never)
    }.frame(height: 184)
  }

  private func launch(agent: String?, new: Bool = false) {
    guard let tree, canLaunch, !new || hasBranch, agent.map(agents.contains) ?? true else { return }
    starting = true
    let name = new ? branch : nil
    let ref = base.ref
    Task {
      let success = await store.launch(in: tree.id, agent: agent, branch: name, base: ref)
      if success, case .newSession(let origin, _) = ui.overlay, origin == target {
        ui.show(nil)
        ui.requestComposerFocus()
      }
      starting = false
    }
  }
}
