import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Starts a terminal or an Agent, in a worktree that is there or in a new one.
// elyx: blocks/new-task-panel.elyx#launchPanel
struct LaunchPanel: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let form: LaunchForm
  let place: LaunchPlace
  /// It was clicked, so it takes the keyboard.
  let isLocked: Bool
  @FocusState private var focus: Field?
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private enum Field { case branch, base }

  /// What makes the panel longer or shorter.
  private struct Outline: Equatable {
    let isNew: Bool
    let tool: LaunchForm.Tool
    let hasSetup: Bool
    let hasIssue: Bool
    let hasProblem: Bool
  }

  private var outline: Outline {
    .init(
      isNew: form.isNew, tool: form.tool, hasSetup: form.hasSetup, hasIssue: form.issue != nil,
      hasProblem: form.problem != nil)
  }

  var body: some View {
    VStack(spacing: 8) {
      destination
      PanelRule()
      Segments(
        values: [LaunchForm.Tool.terminal, .agent], selection: form.tool, width: { _ in 126 },
        icon: { $0 == .terminal ? "terminal" : "sparkles" }, title: { $0 == .terminal ? "Terminal" : "Agent" }
      ) { form.tool = $0 }
      if form.tool == .agent {
        AgentGrid(pick: form.pick)
        VStack(spacing: 4) { AgentRows(pick: form.pick) }
      }
      if let problem = form.problem { FormProblem(text: problem) }
      ActionButton(title: form.isStarting ? "Starting…" : "Start", showsReturn: !form.isStarting) { start() }
        .disabled(!form.canStart)
    }.padding(12).frame(width: 288).panelSurface(radius: 16)
      .animation(reduce ? nil : .sidebar, value: outline)
      .onAppear { ui.onConfirm = { start() } }
      .onChange(of: isLocked && form.isNew, initial: true) { _, wanted in
        if wanted && runtime { focus = .branch }
      }
      .onChange(of: focus) { _, next in if next != nil { ui.hover.lock() } }
      .onChange(of: form.project == nil) { _, isGone in if isGone { ui.hover.cancelLaunch() } }
      .loadsAgents(of: form.pick)
      .task(id: form.source) { if runtime { await form.loadBases() } }
      .task(id: form.setupQuery) { if runtime { await form.loadSetup() } }
      .task(id: form.branchQuery) { if runtime { await form.checkBranch() } }
      .task(id: form.revisionQuery) { if runtime { await form.findRevisions() } }
  }

  private func start() { ui.start(form, at: place) }

  // MARK: - Where

  @ViewBuilder private var destination: some View {
    if case .worktree = form.scope {
      WorktreeLabel(tree: form.tree).padding(.horizontal, 4).frame(height: 24)
    } else {
      if case .anyProject = form.scope { projectField }
      Segments(
        values: [false, true], selection: form.isNew, width: { _ in 126 }, icon: { $0 ? "plus" : nil },
        isEnabled: { $0 ? form.canMakeNew : !form.trees.isEmpty },
        title: { $0 ? "New Worktree" : "Existing" },
        choose: { form.isNew = $0 })
      if form.isNew {
        VStack(spacing: 4) { newWorktree }
      } else {
        MenuField(name: "Worktree", value: form.tree?.title ?? "None") {
          trees
        } content: {
          WorktreeLabel(tree: form.tree)
        }
      }
    }
  }

  private var projectField: some View {
    MenuField(name: "Project", value: form.project?.header.title ?? "None") {
      projects
    } content: {
      if let project = form.project?.header {
        HStack(spacing: 8) {
          IdentityGlyph(icon: project.icon).foregroundStyle(project.icon.color ?? glass.secondary)
            .frame(width: 12)
          Text(verbatim: project.title).font(CompanionType.caption.medium).foregroundStyle(glass.primary)
            .lineLimit(1).truncationMode(.tail)
        }
      }
    }
  }

  private var projects: [ChoiceItem] {
    let known = form.projects.map { group in
      ChoiceItem(
        id: group.id, title: group.header.title, icon: group.header.icon,
        isSelected: group.id == form.project?.id
      ) { form.choose(project: group.id) }
    }
    let add = ChoiceItem(id: "add", title: "Add Project…", icon: .asset("plus"), isApart: true) {
      ui.show(.addProject)
    }
    return known + [add]
  }

  private var trees: [ChoiceItem] {
    let known = form.trees.map { tree in
      let prefix = tree.depth > 0 ? String(repeating: "  ", count: min(tree.depth, 2)) : ""
      return ChoiceItem(
        id: tree.id, title: prefix + tree.title,
        icon: .asset(tree.isMain ? "repo" : "branch"), tint: glass.rail(tree.rail, line: true),
        isMono: tree.isBranchTitle, note: tree.host, isNoteMono: tree.host != "Local",
        isSelected: tree.id == form.tree?.id
      ) { form.choose(tree: tree.id) }
    }
    guard form.canMakeNew else { return known }
    return known + [
      ChoiceItem(id: "new", title: "New Worktree", icon: .asset("plus"), isApart: true) { form.isNew = true }
    ]
  }

  // MARK: - New worktree

  @ViewBuilder private var newWorktree: some View {
    @Bindable var form = form
    FormRow(label: "Host") {
      HostField(hosts: form.hosts, host: form.host) { form.choose(host: $0) }
    }
    FormRow(label: "Branch") {
      EntryField(
        name: "Branch", text: $form.branch, isMono: true, isWrong: form.issue != nil, focus: $focus,
        id: .branch, submit: start)
    }
    if let issue = form.issue {
      Text(verbatim: issue).font(CompanionType.micro.regular).foregroundStyle(glass.error).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 56).frame(height: 16)
    }
    FormRow(label: "Base") { base }
    if form.hasSetup {
      FormRow(label: "Setup") {
        Segments(
          values: [OrcaSetupDecision.run, .skip], selection: form.setup, height: 28, width: { _ in 98 },
          title: { $0 == .run ? "Run" : "Skip" }
        ) { form.choose(setup: $0) }
      }
    }
  }

  @ViewBuilder private var base: some View {
    if case .revision(let text) = form.base {
      EntryField(
        name: "Base", text: .init(get: { text }, set: { form.choose(base: .revision($0)) }),
        prompt: "Revision", isMono: true, focus: $focus, id: .base,
        offers: { form.revisions.map(branch) }, submit: start
      )
      .onAppear { if isLocked && runtime && text.isEmpty { focus = .base } }
      .onChange(of: focus) { _, next in
        // Left empty, it is the repository's own branch again.
        if next != .base && text.isEmpty { form.choose(base: .standard) }
      }
    } else {
      ChoiceField(
        name: "Base", value: form.baseBranch?.label ?? "Default", isMono: form.baseBranch != nil
      ) {
        let custom = ChoiceItem(id: "custom", title: "Custom Revision…", icon: .asset("search")) {
          form.choose(base: .revision(""))
        }
        return form.bases.map(branch) + [custom]
      }
    }
  }

  private func branch(_ branch: OrcaBranch) -> ChoiceItem {
    ChoiceItem(
      id: branch.ref, title: branch.label, icon: .asset("branch"), isMono: true,
      isSelected: branch == form.baseBranch
    ) { form.choose(base: .branch(branch)) }
  }
}

/// A worktree with the color of its line and the host it is on.
// elyx: blocks/new-task-panel.elyx#launchPanel.contextBar
private struct WorktreeLabel: View {
  let tree: CompanionBranch?
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      if let tree {
        Circle().fill(glass.rail(tree.rail, line: true)).frame(width: 6, height: 6)
          .frame(width: 12, height: 12)
        Text(verbatim: tree.title)
          .font(tree.isBranchTitle ? CompanionType.caption.monoBold : CompanionType.caption.medium)
          .foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        TagWidth(limit: 96) { HostTag(title: tree.host, inPanel: true) }.layoutPriority(1)
      } else {
        Text("No worktree").font(CompanionType.caption.regular).foregroundStyle(glass.disabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

/// The hosts something can be made on. One that is away says so and can't be picked.
// elyx: blocks/new-task-panel.elyx#launchNewWorktreeHosts
struct HostField: View {
  let hosts: [LaunchHost]
  let host: LaunchHost?
  let choose: (String) -> Void

  var body: some View {
    ChoiceField(
      name: "Host", value: host?.title ?? "None", icon: host.map { .host(local: $0.isLocal) },
      isMono: host?.isLocal == false
    ) {
      hosts.map { item in
        ChoiceItem(
          id: item.id, title: item.title, icon: .host(local: item.isLocal), isMono: !item.isLocal,
          note: item.note, isSelected: item.id == host?.id, isEnabled: item.availability.isUsable
        ) { choose(item.id) }
      }
    }
  }
}

/// The usual Agents, and a cell with all the others.
// elyx: blocks/new-task-panel.elyx#launchPanel.agentGrid
private struct AgentGrid: View {
  let pick: AgentPick
  @State private var box: CGRect = .zero
  @State private var hovered: String?
  @Environment(\.inlineChoices) private var choices

  private static let more = "More Agents…"

  var body: some View {
    let quick = pick.quick
    // Before the host has answered, the last one used can already be known.
    let other = pick.agent.flatMap { id in quick.contains { $0.id == id } ? nil : id }
    let cells = quick.map { Optional($0) } + (pick.others.isEmpty && other == nil ? [] : [nil])
    VStack(spacing: 4) {
      if cells.isEmpty { MenuRow(title: "No agents", isEnabled: false) }
      ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { index in
        HStack(spacing: 4) {
          cell(cells[index], other: other)
          if index + 1 < cells.count {
            cell(cells[index + 1], other: other)
          } else {
            Color.clear.frame(height: 28)
          }
        }
      }
    }.frameInCompanion {
      // Its list begins where the next part of the panel does.
      box = .init(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height + 4)
      choices?.move(Self.more, to: box)
    }.onDisappear { choices?.close(Self.more) }
  }

  @ViewBuilder private func cell(_ agent: LaunchAgent?, other: String?) -> some View {
    if let agent {
      // Until the host has answered, nothing says that the others are there.
      let isEnabled = pick.agents == nil ? pick.agent == agent.id : pick.canStart(agent)
      button(
        AgentLabel.name(agent.id, short: true), AgentLabel.icon(agent.id), id: agent.id,
        isActive: pick.agent == agent.id, isEnabled: isEnabled, help: isEnabled ? nil : agent.note
      ) { pick.choose(agent: agent.id) }
    } else {
      button(
        other.map { AgentLabel.name($0, short: true) } ?? Self.more,
        other.map { AgentLabel.icon($0) } ?? .asset("plug"), id: Self.more, isActive: other != nil,
        isEnabled: !pick.others.isEmpty, help: nil
      ) {
        if choices?.active == Self.more {
          choices?.close()
        } else {
          choices?.open(Self.more, at: box) { others }
        }
      }
    }
  }

  private func button(
    _ title: String, _ icon: CompanionIcon, id: String, isActive: Bool, isEnabled: Bool, help: String?,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      MenuRow(
        title: title, icon: icon, isActive: isActive, isHovered: hovered == id,
        isEnabled: isEnabled || isActive)
    }.buttonStyle(.plain).focusEffectDisabled().allowsHitTesting(isEnabled)
      .onHover { if $0 { hovered = id } else if hovered == id { hovered = nil } }
      .help(help ?? "").accessibilityAddTraits(isActive ? .isSelected : [])
  }

  private var others: [ChoiceItem] {
    pick.others.map { agent in
      ChoiceItem(
        id: agent.id, title: AgentLabel.name(agent.id, short: true), icon: AgentLabel.icon(agent.id),
        note: agent.note, isSelected: agent.id == pick.agent, isEnabled: pick.canStart(agent)
      ) { pick.choose(agent: agent.id) }
    }
  }
}

/// How the Agent opens, its model and its effort. What it does not take is dimmed.
// elyx: blocks/new-task-panel.elyx#launchPanel.config
struct AgentRows: View {
  let pick: AgentPick
  /// A Bot only chats, so its form has no mode.
  var hasMode = true
  var column: CGFloat = 56

  var body: some View {
    if hasMode {
      FormRow(label: "Mode", column: column) {
        Segments(
          values: [AgentSurface.chat, .terminal], selection: pick.surface, height: 28, width: { _ in 98 },
          isEnabled: { pick.agent == nil || pick.offers($0) }, title: { $0 == .chat ? "Chat" : "TUI" }
        ) { pick.choose(surface: $0) }
      }
    }
    FormRow(label: "Model", column: column) {
      ChoiceField(name: "Model", value: pick.takesModel ? pick.modelLabel : "—") { models }
    }.disabled(!pick.takesModel)
    FormRow(label: "Effort", column: column) {
      ChoiceField(name: "Effort", value: pick.takesEffort ? pick.effortLabel : "—") { efforts }
    }.disabled(!pick.takesEffort)
  }

  /// Stands in for the lines while there are none.
  private var empty: ChoiceItem {
    ChoiceItem(id: "", title: pick.isLoadingModels ? "Loading…" : "Default", isEnabled: false) {}
  }

  private var models: [ChoiceItem] {
    let rows = pick.models.map { model in
      let efforts = pick.surface == .chat ? model.efforts : model.terminalEfforts
      let note =
        model.id == pick.lastModel ? "Last used" : model.effortsKnown && efforts.isEmpty ? "No effort" : nil
      return ChoiceItem(
        id: model.id, title: model.label, note: note, isSelected: model.id == pick.model?.id
      ) { pick.choose(model: model.id) }
    }
    return rows.isEmpty ? [empty] : rows
  }

  private var efforts: [ChoiceItem] {
    let rows = pick.efforts.map { effort in
      ChoiceItem(id: effort.id, title: effort.label, isSelected: effort.id == pick.effort) {
        pick.choose(effort: effort.id)
      }
    }
    return rows.isEmpty ? [empty] : rows
  }
}

/// Why it did not work, in the host's own words.
// elyx: blocks/new-task-panel.elyx#addProjectCloneFailed.status
struct FormProblem: View {
  let text: String
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Text(verbatim: text).font(CompanionType.caption.regular).foregroundStyle(glass.error)
      .lineLimit(4).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
  }
}

extension View {
  /// Asks the host about its Agents and their models, and again whenever another answer is needed.
  func loadsAgents(of pick: AgentPick) -> some View { modifier(AgentLoading(pick: pick)) }
}

private struct AgentLoading: ViewModifier {
  let pick: AgentPick
  @Environment(\.allowsRuntimeRequests) private var runtime

  func body(content: Content) -> some View {
    content
      .task(id: pick.agentsQuery) { if runtime { await pick.loadAgents() } }
      .task(id: pick.modelsQuery) { if runtime { await pick.loadModels() } }
  }
}
