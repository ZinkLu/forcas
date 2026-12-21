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

struct NewSessionSheet: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let target: CompanionTarget
  var creatingWorktree = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.agentChoices) private var choicesForPreview
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var launchRing
  @State private var selected: CompanionTarget?
  @State private var launchAgent: String?
  @State private var agents: [String] = []
  @State private var branch = ""
  @State private var base = WorktreeBaseSelection()
  @State private var menu: Menu?
  @State private var starting = false
  @FocusState private var branchFocused: Bool
  @FocusState private var baseFocused: Bool
  @FocusState private var sheetFocused: Bool

  private enum Menu { case agents, bases }
  private var glass: Glass { Glass(scheme) }
  private var group: CompanionGroup? { store.snapshot.parent(target) }
  private var list: [CompanionBranch] { store.worktrees(for: target) }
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
  private var sessionName: String { launchAgent.map { AgentLabel.name($0, short: true) } ?? "Terminal" }
  private var verb: String { launchAgent == nil ? "Open" : "Start" }
  private var valid: Bool {
    !starting && !store.busy && tree != nil && (launchAgent.map(agents.contains) ?? true)
  }
  private var hasBranch: Bool { !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var animation: Animation? { reduce ? nil : .spring(response: 0.24, dampingFraction: 0.86) }

  var body: some View {
    VStack(spacing: 0) {
      header
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          VStack(alignment: .leading, spacing: 8) {
            section("Launch")
            launchTiles
          }.zIndex(2)
          VStack(alignment: .leading, spacing: 8) {
            section("Worktree")
            HStack(alignment: .top, spacing: 12) {
              existingTrees
              creation
            }
          }
          if let problem = store.error {
            Text(verbatim: problem).font(CompanionType.caption.regular).foregroundStyle(glass.error)
          }
        }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .background { Color.clear.contentShape(Rectangle()).onTapGesture { menu = nil } }
      footer
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .focusable().focusEffectDisabled().focused($sheetFocused)
      .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], action: navigate)
      .onChange(of: creatingWorktree, initial: true) { _, requested in
        guard runtime else { return }
        if requested { branchFocused = true } else { sheetFocused = true }
      }
      .onChange(of: menu) { _, next in
        if runtime && next == nil && !branchFocused && !baseFocused { sheetFocused = true }
        claimEscape(menuOpen: next != nil)
      }
      // The sheet unmounts when the island folds. A reopened sheet starts with its menus closed.
      .onDisappear { ui.onEscape = nil }
      .onChange(of: branchFocused) { _, focused in if focused { menu = nil } }
      .onChange(of: baseFocused) { _, focused in
        if focused { menu = nil } else { base.select(base.ref) }
      }
      .task(id: tree?.id) {
        guard let tree else { return }
        base = WorktreeBaseSelection(tree: tree)
        menu = nil
        let available = runtime ? await store.baseBranches(for: tree.id) : list.compactMap(\.baseBranch)
        guard !Task.isCancelled else { return }
        base.include(available)
      }
      .task(id: tree.flatMap(Origin.init)?.source) {
        guard let tree else { return }
        agents = []
        let available = runtime ? await store.availableAgents(for: tree.id) : choicesForPreview
        guard !Task.isCancelled else { return }
        agents = available
        if let launchAgent, !agents.contains(launchAgent) { self.launchAgent = nil }
      }
  }

  private func navigate(_ event: KeyPress) -> KeyPress.Result {
    guard menu == nil, !branchFocused, !baseFocused, !starting else { return .ignored }
    let forward = event.key == .downArrow || event.key == .rightArrow
    let step = forward ? 1 : -1
    if event.key == .upArrow || event.key == .downArrow {
      let trees = list
      guard let tree, let index = trees.firstIndex(where: { $0.id == tree.id }) else { return .ignored }
      selected = trees[(index + step + trees.count) % trees.count].id
    } else {
      let favorites = ["claude", "codex"].compactMap { name in
        agents.first { CommandIcons.agent($0) == name }
      }
      let items: [String?] = [nil] + favorites.map(Optional.some)
      let index = items.firstIndex(of: launchAgent) ?? (forward ? -1 : items.count)
      let next = index + step
      if (next == items.count || next < 0) && agents.count > favorites.count {
        menu = .agents
      } else {
        chooseAgent(items[(next + items.count) % items.count])
      }
    }
    return .handled
  }

  private var header: some View {
    HStack(spacing: 8) {
      if let group {
        HStack(spacing: 4) {
          IdentityGlyph(icon: group.header.icon)
          Text(verbatim: group.header.title).font(CompanionType.micro.regular).lineLimit(1).truncationMode(
            .middle)
        }.padding(.horizontal, 7).frame(height: 18).glassBox(glass.card, radius: 8, stroke: glass.subtle)
      }
      Text("New Session").font(CompanionType.title.regular).fixedSize()
      Spacer(minLength: 4)
      CreationEscape { ui.show(nil) }
      IconAction("Close", "x-close", side: 28, size: 16, svg: true) { ui.show(nil) }
        .foregroundStyle(glass.secondary)
    }.foregroundStyle(glass.primary).padding(.leading, 18).padding(.trailing, 14).frame(height: 44)
      .contentShape(Rectangle()).windowDrag(ui)
      .overlay(alignment: .bottom) { Rectangle().fill(glass.subtle).frame(height: 0.5) }
  }

  private func section(_ label: String) -> some View {
    Text(verbatim: label).font(CompanionType.caption.regular).foregroundStyle(glass.secondary).frame(
      height: 15)
  }

  private var launchTiles: some View {
    let native = ["claude", "codex"]
    let custom = launchAgent.flatMap { native.contains(CommandIcons.agent($0) ?? $0) ? nil : $0 }
    return HStack(spacing: 8) {
      LaunchCard(
        title: "Terminal", category: "Interactive PTY", icon: .asset("terminal"),
        active: launchAgent == nil, ring: launchRing
      ) { chooseAgent(nil) }
      ForEach(native, id: \.self) { name in
        let id = agents.first { CommandIcons.agent($0) == name }
        LaunchCard(
          title: AgentLabel.name(name, short: true), category: "Native Chat", icon: .asset(name),
          active: id != nil && id == launchAgent, ring: launchRing
        ) {
          if let id { chooseAgent(id) }
        }.disabled(id == nil)
      }
      LaunchCard(
        title: custom.map { AgentLabel.name($0, short: true) } ?? "More Agents",
        category: "ACP Registry", icon: custom.map(AgentLabel.icon) ?? .symbol("powerplug"),
        active: custom != nil, ring: launchRing
      ) {
        menu = menu == .agents ? nil : .agents
      }.disabled(agents.isEmpty)
    }.animation(animation, value: launchAgent)
      .overlay(alignment: .topTrailing) {
        if menu == .agents {
          CreationMenu(entries: agents, selected: launchAgent, agents: true, choose: chooseAgent)
            .frame(width: 208).offset(y: 88)
        }
      }
  }

  /// Escape closes an open agent or branch menu before the sheet and its typed branch.
  private func claimEscape(menuOpen: Bool) {
    guard menuOpen else {
      ui.onEscape = nil
      return
    }
    ui.onEscape = {
      menu = nil
      return true
    }
  }

  private func chooseAgent(_ value: String?) {
    launchAgent = value
    menu = nil
    if runtime { sheetFocused = true }
  }

  private var existingTrees: some View {
    VStack(spacing: 8) {
      HStack {
        Text("Worktrees").font(CompanionType.caption.regular).foregroundStyle(glass.primary)
        Spacer(minLength: 4)
        Text(verbatim: String(list.count)).font(CompanionType.micro.regular).foregroundStyle(glass.tertiary)
      }.padding(.horizontal, 2).frame(height: 15).padding(.bottom, 4)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 8) {
            ForEach(list) { node in
              worktreeRow(node, current: tree?.id == node.id).id(node.id)
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .onChange(of: tree?.id, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
      }
    }.padding(12).frame(maxWidth: .infinity).frame(height: 263, alignment: .top)
      .glassBox(glass.card, radius: 12, stroke: glass.subtle)
  }

  private func worktreeRow(_ node: CompanionBranch, current: Bool) -> some View {
    let active = node.rows.count
    let count = active == 0 ? "Idle" : "\(active) active"
    return Button {
      selected = node.id
      menu = nil
      if runtime { sheetFocused = true }
    } label: {
      HStack(spacing: 8) {
        Circle().fill(active == 0 && !current ? glass.tertiary.opacity(0.78) : glass.rail(node.rail)).frame(
          width: 7, height: 7)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: node.title)
            .font(.system(size: 11, weight: current ? .medium : .regular, design: .monospaced))
            .foregroundStyle(current || active > 0 ? glass.primary : glass.secondary)
          Text(verbatim: current ? node.host + " · " + count : count)
            .font(CompanionType.micro.regular).foregroundStyle(glass.tertiary)
        }.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
        if current {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .light)).foregroundStyle(
            glass.secondary)
        } else {
          CreationHostTag(host: node.host).frame(maxWidth: 88, alignment: .trailing)
        }
      }.padding(.horizontal, 9).frame(height: 44)
        .glassBox(
          current || active > 0 ? glass.sheet : .clear,
          stroke: current ? glass.focus : active > 0 ? glass.subtle : .clear, width: current ? 0.75 : 0.5
        )
        .highlightOnHover()
    }.glassControl().accessibilityAddTraits(current ? .isSelected : [])
  }

  private var creation: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 4) {
        Glyph("plus")
        Text("New Worktree").font(CompanionType.caption.regular)
      }.padding(.horizontal, 2).frame(height: 17)
      labeled("Host") { hostPills }
      labeled("Branch") {
        HStack(spacing: 8) {
          Glyph("branch").foregroundStyle(glass.tertiary)
          CreationField(label: "Branch", text: $branch, focused: $branchFocused) {
            launch(new: hasBranch)
          }
        }.padding(.horizontal, 8).frame(height: 32)
          .glassBox(
            glass.sheet, stroke: branchFocused ? glass.focus : glass.strong, width: branchFocused ? 1 : 0.5
          )
          .contentShape(Rectangle()).onTapGesture { branchFocused = true }
      }
      labeled("Base") {
        HStack(spacing: 4) {
          CreationField(label: "Base", text: $base.text, focused: $baseFocused) { launch(new: hasBranch) }
          IconAction("Branches", "chevron-down", side: 20, size: 10, svg: true) {
            menu = menu == .bases ? nil : .bases
          }.foregroundStyle(glass.tertiary).disabled(base.choices.isEmpty)
        }.foregroundStyle(glass.secondary).padding(.horizontal, 8).frame(height: 28)
          .glassBox(glass.sheet, stroke: baseFocused || menu == .bases ? glass.focus : glass.subtle)
      }.overlay(alignment: .bottom) {
        if menu == .bases {
          CreationMenu(entries: base.choices.map(\.ref), selected: base.ref, agents: false) { value in
            base.select(value)
            menu = nil
          }.offset(y: -32)
        }
      }.zIndex(1)
      CreationButton(title: "Create Worktree & " + sessionName, icon: "plus", wide: true) {
        launch(new: true)
      }.disabled(!valid || !hasBranch)
    }.foregroundStyle(glass.primary).padding(12).frame(maxWidth: .infinity)
      .frame(height: 263, alignment: .top)
      .glassBox(glass.card, radius: 12, stroke: glass.subtle)
  }

  private var hostPills: some View {
    let items = origins
    return GeometryReader { geometry in
      let width = (geometry.size.width - 8) / 3
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 4) {
            ForEach(items) { origin in
              let current = tree.flatMap(Origin.init) == Origin(origin)
              Button {
                menu = nil
                if !current { selected = origin.id }
              } label: {
                HStack(spacing: 4) {
                  Glyph(origin.host == "Local" ? "laptop" : "server", size: 10)
                  Text(verbatim: origin.host).font(
                    origin.host == "Local" ? CompanionType.micro.regular : CompanionType.micro.mono
                  )
                  .lineLimit(1).truncationMode(.middle)
                }.padding(.horizontal, 4).frame(width: width, height: 28)
                  .foregroundStyle(current ? glass.primary : glass.secondary)
                  .glassBox(
                    glass.sheet, stroke: current ? glass.focus : glass.subtle, width: current ? 0.75 : 0.5
                  )
                  .highlightOnHover()
              }.glassControl().id(origin.id).help(origin.host)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .onChange(of: tree.flatMap(Origin.init), initial: true) { _, host in
            if let item = items.first(where: { Origin($0) == host }) { proxy.scrollTo(item.id) }
          }
      }
    }.frame(height: 28)
  }

  private func labeled<C: View>(_ name: String, @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: name).font(CompanionType.micro.regular).foregroundStyle(glass.tertiary).frame(height: 14)
      content()
    }
  }
  private var footer: some View {
    HStack(spacing: 8) {
      if let tree, let group {
        Circle().fill(glass.rail(tree.rail)).frame(width: 6, height: 6)
        Text(verbatim: "\(verb) \(sessionName) in \(group.header.title) / \(tree.title) (\(tree.host))")
          .font(CompanionType.caption.regular).lineLimit(1).truncationMode(.middle).foregroundStyle(
            glass.secondary)
      }
      Spacer(minLength: 4)
      CreationButton(title: "Cancel") { ui.show(nil) }.fixedSize()
      CreationButton(title: "\(verb) \(sessionName)", primary: true, showsReturn: true) {
        launch(new: false)
      }.fixedSize().disabled(!valid)
        .keyboardShortcut(menu == nil && !branchFocused && !baseFocused ? .defaultAction : nil)
    }.padding(.horizontal, 20).frame(height: 52)
      .overlay(alignment: .top) { Rectangle().fill(glass.subtle).frame(height: 0.5) }
  }

  private func launch(new: Bool) {
    guard let tree, valid, !new || hasBranch else { return }
    menu = nil
    starting = true
    let ref = base.ref
    Task {
      let success = await store.launch(
        in: tree.id, agent: launchAgent, branch: new ? branch : nil, base: ref)
      if success, case .newSession(let origin, _) = ui.overlay, origin == target {
        ui.show(nil)
        ui.requestComposerFocus()
      }
      starting = false
    }
  }
}
