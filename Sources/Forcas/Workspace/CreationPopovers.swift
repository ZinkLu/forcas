import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Unified Projects tab + creation popover: New Task and Add Project share one 288 pt shell.
// elyx: blocks/new-task-panel.elyx#launchRail
struct ProjectsCreatePanel: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Bindable var draft: ProjectsCreateDraft
  let place: LaunchPlace
  let isLocked: Bool
  @State private var showsAgentPicker = false
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var hasProjects: Bool { !draft.form.projects.isEmpty }
  private var project: NewProject { draft.project }
  private var isCloning: Bool { project.clones && project.clone?.state == .cloning }

  private struct Outline: Equatable {
    let tab: ProjectsCreateDraft.Tab
    let picking: Bool
    let clones: Bool
    let conflict: String?
    let status: String?
    let isCloning: Bool
  }

  private var outline: Outline {
    .init(
      tab: draft.tab, picking: showsAgentPicker, clones: project.clones,
      conflict: project.clones ? project.conflict?.text : nil,
      status: project.problem ?? (project.clones ? project.clone?.note : nil),
      isCloning: isCloning)
  }

  var body: some View {
    Group {
      if showsAgentPicker {
        AgentPickerModal(
          ui: ui, pick: draft.form.pick, title: "Agents", host: currentHost, isLocked: isLocked
        ) {
          showsAgentPicker = false
        }
        .padding(12).frame(width: 288).panelSurface(radius: 16)
      } else {
        VStack(spacing: 8) {
          Segments(
            values: [ProjectsCreateDraft.Tab.newTask, .addProject], selection: draft.tab,
            width: { _ in 126 }, icon: { $0 == .newTask ? "sparkles" : "repo" },
            isEnabled: { $0 == .addProject || hasProjects },
            title: { $0 == .newTask ? "New Task" : "Add Project" }
          ) { draft.tab = $0 }
          if draft.tab == .newTask && hasProjects {
            LaunchFormContent(
              ui: ui, store: store, form: draft.form, place: place, isLocked: isLocked,
              onAddProject: { draft.tab = .addProject },
              onOpenAgentPicker: {
                ui.hover.lock()
                showsAgentPicker = true
              })
          } else {
            addProjectBody
          }
        }.padding(12).frame(width: 288).panelSurface(radius: 16)
      }
    }
    .animation(reduce ? nil : .sidebar, value: outline)
    .onChange(of: hasProjects) { _, available in
      if !available { draft.tab = .addProject }
    }
    .onChange(of: draft.tab, initial: true) { _, tab in
      if tab == .addProject && !showsAgentPicker { installAddProjectKeys() }
    }
    .onChange(of: showsAgentPicker) { _, picking in
      if !picking && draft.tab == .addProject { installAddProjectKeys() }
    }
    .loadsAgents(of: draft.form.pick)
  }

  private var currentHost: LaunchHost? {
    guard let id = draft.form.pick.hostID else { return draft.form.host }
    return store.launchHosts().first { $0.id == id }
  }

  @ViewBuilder private var addProjectBody: some View {
    AddProjectFields(
      ui: ui, store: store, form: project, column: 56, segmentWidth: 126, isActive: isLocked,
      locksHoverOnFocus: true)
    addProjectAction
  }

  @ViewBuilder private var addProjectAction: some View {
    if isCloning, let clone = project.clone {
      HStack(spacing: 8) {
        ActionButton(
          title: !clone.canCancel ? "Close" : clone.isCancelling ? "Stopping…" : "Cancel", isMain: false
        ) {
          if clone.canCancel { Task { await store.cancel(clone) } } else { ui.hover.cancelLaunch() }
        }.disabled(clone.isCancelling)
        ActionButton(title: "Cloning…", isMain: true) {}.disabled(true)
      }
    } else if project.clones {
      let isRetry = project.clone.map { $0.state != .cloning && $0.state != .cancelled } ?? false
      ActionButton(title: isRetry ? "Retry" : "Clone & Add", showsReturn: project.canClone) {
        ui.submit(project)
      }.disabled(!project.canClone)
    } else {
      ActionButton(
        title: project.isAdding ? "Adding…" : "Add Project", showsReturn: !project.isAdding
      ) {
        ui.submit(project)
      }.disabled(!project.canAdd)
    }
  }

  private func installAddProjectKeys() {
    ui.onNavigate = nil
    ui.onConfirm = { ui.submit(project) }
    ui.onBack = nil
  }
}

/// Starts a terminal or an Agent, in a worktree that is there or in a new one.
// elyx: blocks/new-task-panel.elyx#launchPanel
struct LaunchPanel: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let form: LaunchForm
  let place: LaunchPlace
  /// It was clicked, so it takes the keyboard.
  let isLocked: Bool
  @State private var showsAgentPicker = false
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var currentHost: LaunchHost? {
    guard let id = form.pick.hostID else { return form.host }
    return store.launchHosts().first { $0.id == id }
  }

  var body: some View {
    Group {
      if showsAgentPicker {
        AgentPickerModal(
          ui: ui, pick: form.pick, title: "Agents", host: currentHost, isLocked: isLocked
        ) {
          showsAgentPicker = false
        }
      } else {
        LaunchFormContent(
          ui: ui, store: store, form: form, place: place, isLocked: isLocked,
          onAddProject: { ui.show(.addProject) },
          onOpenAgentPicker: {
            ui.hover.lock()
            showsAgentPicker = true
          })
      }
    }
    .padding(12).frame(width: 288).panelSurface(radius: 16)
    .animation(reduce ? nil : .sidebar, value: showsAgentPicker)
    .onChange(of: form.project == nil) { _, isGone in if isGone { ui.hover.cancelLaunch() } }
    .loadsAgents(of: form.pick)
  }
}

/// Core launch form body reused by both `LaunchPanel` (row +) and `ProjectsCreatePanel` (tab +).
private struct LaunchFormContent: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let form: LaunchForm
  let place: LaunchPlace
  let isLocked: Bool
  let onAddProject: () -> Void
  let onOpenAgentPicker: () -> Void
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
        values: [LaunchForm.Tool.agent, .terminal], selection: form.tool, width: { _ in 126 },
        icon: { $0 == .agent ? "sparkles" : "terminal" }, title: { $0 == .agent ? "Agent" : "Terminal" }
      ) { form.tool = $0 }
      if form.tool == .agent {
        AgentQuickGrid(pick: form.pick, onOpenPicker: onOpenAgentPicker)
        VStack(spacing: 4) { AgentRows(pick: form.pick) }
      }
      if let problem = form.problem { FormProblem(text: problem) }
      ActionButton(title: form.isStarting ? "Starting…" : "Start", showsReturn: !form.isStarting) { start() }
        .disabled(!form.canStart)
    }
    .animation(reduce ? nil : .sidebar, value: outline)
    .onAppear {
      ui.onNavigate = nil
      ui.onConfirm = { start() }
      ui.onBack = nil
    }
    .onChange(of: isLocked && form.isNew, initial: true) { _, wanted in
      if wanted && runtime { focus = .branch }
    }
    .onChange(of: focus) { _, next in if next != nil { ui.hover.lock() } }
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
      onAddProject()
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

/// How the Agent opens, its model and its inline effort strip. What it does not take is dimmed.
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
      EffortStrip(pick: pick)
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
