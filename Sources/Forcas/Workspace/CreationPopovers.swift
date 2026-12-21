import ForcasChatUI
import ForcasCore
import SwiftUI

struct CreationHostTag: View {
  let host: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    HStack(spacing: 4) {
      Glyph(host == "Local" ? "laptop" : "server", size: 9)
      Text(verbatim: host).font(CompanionType.micro.mono).lineLimit(1).truncationMode(.middle)
    }.foregroundStyle(glass.tertiary).padding(.horizontal, 5).frame(height: 16)
      .glassBox(glass.card, radius: 4, stroke: glass.subtle)
  }
}

struct CreationEscape: View {
  let close: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Button(action: close) {
      Text("Esc").font(CompanionType.micro.regular).foregroundStyle(glass.tertiary)
        .padding(.horizontal, 4).frame(minWidth: 26).frame(height: 20)
        .glassBox(glass.card, radius: 4, stroke: glass.subtle).highlightOnHover(radius: 4)
    }.glassControl().accessibilityLabel("Close").keyboardShortcut(.cancelAction)
  }
}

struct CreationHighlight: View {
  let namespace: Namespace.ID
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Color.clear.glassBox(glass.ink(0x15171D, 0xFFFFFF, 0.055, 0.10), stroke: glass.focus)
      .matchedGeometryEffect(id: "selection", in: namespace)
      .allowsHitTesting(false)
  }
}

struct WorktreeQuickCreate: View {
  let ui: CompanionUI
  let branch: CompanionBranch
  let compact: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.agentChoices) private var choicesForPreview
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var highlight
  @State private var agents: [String] = []
  @State private var active: Action = .terminal
  @State private var registry = false

  private enum Action: Hashable {
    case terminal
    case agent(String)
    case registry, back, pin, worktree
  }

  private var glass: Glass { Glass(scheme) }
  private var actions: [Action] {
    if registry { return [.back] + agents.map(Action.agent) }
    let choices: [String] = ["claude", "codex", "antigravity"].prefix(compact ? 2 : 3).map { (name: String) in
      agents.first { CommandIcons.agent($0) == name } ?? name
    }
    var entries = [Action.terminal] + choices.map(Action.agent)
    if !compact || agents.contains(where: { !choices.contains($0) }) { entries.append(.registry) }
    if compact { entries += [.pin, .worktree] }
    return entries
  }

  private func available(_ action: Action) -> Bool {
    switch action {
    case .agent(let name): agents.contains(name)
    case .registry: !agents.isEmpty
    default: true
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        if !compact { Circle().fill(glass.rail(branch.rail)).frame(width: 6, height: 6) }
        Text(verbatim: compact ? branch.title + " · " + branch.host : branch.title)
          .font(.system(size: 10, weight: compact ? .regular : .medium, design: .monospaced))
          .foregroundStyle(compact ? glass.tertiary : glass.primary)
          .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
        if !compact { CreationHostTag(host: branch.host).frame(maxWidth: 96, alignment: .trailing) }
      }.padding(.horizontal, 8).frame(height: compact ? 20 : 24)
      if registry {
        ScrollViewReader { proxy in
          ScrollView { rows }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: min(252, CGFloat(actions.count) * 32 - 4))
            .onChange(of: active) { _, value in proxy.scrollTo(value) }
        }
      } else {
        rows
      }
    }.padding(7).frame(width: compact ? 176 : 222)
      .panelSurface(radius: compact ? 12 : 16)
      .animation(reduce ? nil : .spring(response: 0.19, dampingFraction: 0.9), value: active)
      .task(id: branch.id) {
        active = .terminal
        registry = false
        agents = []
        let choices = runtime ? await ui.store.availableAgents(for: branch.id) : choicesForPreview
        if !Task.isCancelled { agents = choices }
      }
      .onAppear {
        guard runtime else { return }
        ui.onNavigate = { step in
          let entries = actions.filter(available)
          let index = entries.firstIndex(of: active) ?? 0
          active = entries[(index + step + entries.count) % entries.count]
        }
      }
      .onDisappear { if ui.overlay == nil && ui.hover.branch == nil { ui.onNavigate = nil } }
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(actions, id: \.self) { item in
        if item == .pin { rule }
        Button {
          choose(item)
        } label: {
          HStack(spacing: 8) {
            icon(item).frame(width: 15).foregroundStyle(glass.agent)
            Text(verbatim: title(item)).font(CompanionType.caption.regular)
              .foregroundStyle(active == item ? glass.primary : glass.secondary)
              .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if item == .terminal {
              Text(compact ? "Default" : "Default ↩").font(CompanionType.micro.regular)
                .foregroundStyle(active == item ? glass.primary : glass.tertiary)
            } else if item == .registry || item == .worktree {
              Glyph("chevron-right", size: 10).foregroundStyle(glass.tertiary)
            }
          }.padding(.horizontal, 8).frame(height: item == .terminal && !compact ? 32 : 28)
            .background { if active == item { CreationHighlight(namespace: highlight) } }
        }.glassControl()
          .keyboardShortcut(active == item ? .defaultAction : nil)
          .disabled(!available(item))
          .onHover { inside in if inside && available(item) { active = item } }
          .id(item)
        if item == .terminal && !compact {
          rule
          Text("New Agent Chat").font(CompanionType.micro.regular).foregroundStyle(glass.tertiary)
            .padding(.horizontal, 8).frame(height: 18)
        }
      }
    }
  }

  private var rule: some View {
    Rectangle().fill(glass.subtle).frame(height: 0.5).frame(height: 6)
  }

  @ViewBuilder private func icon(_ item: Action) -> some View {
    switch item {
    case .terminal: Glyph("terminal", size: 13)
    case .agent(let id): IdentityGlyph(icon: AgentLabel.icon(id), size: 13)
    case .registry: Image(systemName: "powerplug").font(.system(size: 10)).rotationEffect(.degrees(-90))
    case .back: Glyph("arrow-left")
    case .pin: Glyph(branch.pinned ? "pin-off" : "pin")
    case .worktree: Glyph("branch")
    }
  }

  private func title(_ item: Action) -> String {
    switch item {
    case .terminal: compact ? "Terminal" : "New Terminal"
    case .agent(let id): AgentLabel.name(id, short: compact)
    case .registry: "More ACP Agents…"
    case .back: "Back"
    case .pin: branch.pinned ? "Unpin Group" : "Pin Group"
    case .worktree: "New Worktree"
    }
  }

  private func choose(_ item: Action) {
    guard available(item) else { return }
    switch item {
    case .terminal:
      ui.show(nil)
      Task { await ui.store.createTerminal(in: branch.id) }
    case .agent(let id): ui.startChat(in: branch.id, agent: id)
    case .registry:
      registry = true
      active = agents.first.map(Action.agent) ?? .back
    case .back:
      registry = false
      active = .registry
    case .pin:
      ui.show(nil)
      ui.store.togglePin(branch.id)
    case .worktree: ui.show(.newSession(branch.id, worktree: true))
    }
  }
}

struct SSHHostPicker: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var highlight
  @FocusState private var focused: Bool
  @State private var query = ""
  @State private var selection: QuickDestination.ID?
  private var glass: Glass { Glass(scheme) }
  private var matches: [QuickDestination] {
    store.quickJump(query.trimmingCharacters(in: .whitespacesAndNewlines), hostsOnly: true)
  }

  var body: some View {
    let current = matches
    let active = current.first(where: { $0.id == selection }) ?? current.first
    let host = store.hosts.first { .start($0.id) == active?.id }
    let listed = current.count { if case .start = $0.id { true } else { false } }
    VStack(spacing: 4) {
      HStack(spacing: 8) {
        Glyph("search").foregroundStyle(glass.tertiary)
        TextField("Host", text: $query).glassInput(size: 11).font(CompanionType.caption.mono)
          .autocorrectionDisabled()
          .foregroundStyle(glass.primary).focused($focused)
          .onSubmit { if let active { ui.navigate(active) } }
        CreationEscape { ui.show(nil) }
      }.padding(.horizontal, 8).frame(height: 32)
        .glassBox(glass.card, stroke: focused ? glass.focus : glass.subtle)
      rule
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(current) { entry in
              row(entry, active: entry.id == active?.id).id(entry.id)
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: Self.listHeight(rows: current.count))
          .onChange(of: active?.id) { _, next in
            if let next { proxy.scrollTo(next) }
          }
      }
      rule
      HStack(spacing: 8) {
        Text(verbatim: "\(listed) of \(store.hosts.count) hosts").fixedSize()
        Spacer(minLength: 0)
        Text(verbatim: Self.preview(active, host: host)).monospaced().lineLimit(1).truncationMode(.middle)
      }.font(CompanionType.micro.regular).foregroundStyle(glass.tertiary)
        .padding(.horizontal, 8).frame(height: 18)
    }.padding(7).frame(width: 256).panelSurface(radius: 16)
      .onChange(of: query) { selection = nil }
      .animation(reduce ? nil : .spring(response: 0.18, dampingFraction: 0.92), value: selection)
      .onAppear {
        guard runtime else { return }
        focused = true
        ui.onNavigate = { step in
          let items = matches
          guard !items.isEmpty else { return }
          let index = items.firstIndex { $0.id == selection } ?? 0
          selection = items[(index + step + items.count) % items.count].id
        }
      }
      .onDisappear { if ui.overlay == .hosts { ui.onNavigate = nil } }
      .task { if runtime { await store.refreshHosts() } }
  }

  private var rule: some View {
    Rectangle().fill(glass.subtle).frame(height: 0.5).padding(.horizontal, 4).frame(height: 2)
  }

  /// The search field's vertical center, below the 7 pt panel padding.
  static let fieldCenter: CGFloat = 23

  static func listHeight(rows: Int) -> CGFloat { min(284, max(0, CGFloat(rows) * 36 - 4)) }

  /// The search field, two rules, the list and the footer, with the stack spacing and panel padding.
  static func height(rows: Int) -> CGFloat { 84 + listHeight(rows: rows) }

  /// In the minimal rail the picker opens beside the add button, its search field level with the
  /// button. It stays inside the companion's top and bottom margins however far down the rail the
  /// button sits.
  static func railOffset(beside add: CGRect?, height: CGFloat) -> CGSize {
    let proposed = add.map { $0.midY - fieldCenter } ?? 140
    return .init(
      width: CompanionLayout.rail + 4, height: CompanionLayout.railPopoverTop(proposed, height: height))
  }

  static func preview(_ active: QuickDestination?, host: CompanionHost?) -> String {
    if let active, case .ssh(let address) = active.id { return address }
    if let host, host.isSSH {
      if let alias = host.sshAlias, alias.contains("@") { return alias }
      if let name = host.hostname, !name.isEmpty, name != host.title { return name }
    }
    return "user@host"
  }

  private func row(_ item: QuickDestination, active: Bool) -> some View {
    let host = store.hosts.first { .start($0.id) == item.id }
    return Button {
      ui.navigate(item)
    } label: {
      HStack(spacing: 8) {
        IdentityGlyph(icon: item.icon, size: 14).foregroundStyle(active ? glass.primary : glass.tertiary)
        Text(verbatim: item.title)
          .font(.system(size: 11, weight: active ? .medium : .regular, design: .monospaced))
          .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
          .foregroundStyle(active ? glass.primary : glass.secondary)
        Text(host?.local == true ? "Local" : host?.isSSH == false ? "Orca" : "SSH")
          .font(CompanionType.micro.mono).foregroundStyle(glass.tertiary)
        if active { Image(systemName: "return").font(.system(size: 10)).foregroundStyle(glass.primary) }
      }.padding(.horizontal, 8).frame(height: 32)
        .background { if active { CreationHighlight(namespace: highlight) } }
    }.glassControl().onHover { inside in if inside { selection = item.id } }
  }
}
