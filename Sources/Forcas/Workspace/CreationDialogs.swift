import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// A dialog over the window. Its title stays where it is while the form below it grows.
// elyx: blocks/new-task-panel.elyx#createBotModal
struct CreationDialog<Form: View, Actions: View>: View {
  let ui: CompanionUI
  let title: String
  /// In a window of the usual height.
  let top: CGFloat
  @ViewBuilder let form: Form
  @ViewBuilder let actions: Actions
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 16) {
      HStack(spacing: 8) {
        Text(verbatim: title).font(CompanionType.title.medium).foregroundStyle(glass.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        IconAction("Close", "x-close", size: 12, svg: true) { ui.show(nil) }
          .foregroundStyle(glass.secondary)
      }.frame(height: 24)
      form
      HStack(spacing: 8) { actions }.frame(maxWidth: .infinity, alignment: .trailing)
    }.padding(16).frame(width: 384).panelSurface(radius: 16).saveAnchor("dialog", in: ui)
      .padding(.top, max(16, top + (ui.companion.size.height - CompanionLayout.height) / 2))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

struct CreateBotDialog: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let form: BotForm
  @State private var showsAgentPicker = false
  @FocusState private var focus: BotFields.Field?
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    Group {
      if showsAgentPicker {
        AgentPickerModal(
          ui: ui, pick: form.pick, title: "Agents", host: form.host, isLocked: true
        ) {
          showsAgentPicker = false
        }
        .padding(16)
        .frame(width: 384)
        .panelSurface(radius: 16)
        .saveAnchor("dialog", in: ui)
        .padding(.top, max(16, 148 + (ui.companion.size.height - CompanionLayout.height) / 2))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      } else {
        CreationDialog(ui: ui, title: "New Bot", top: 204) {
          VStack(spacing: 8) {
            BotFields(
              form: form, column: 64, focus: $focus,
              onOpenAgentPicker: {
                showsAgentPicker = true
              }
            ) { ui.create(form) }
          }
          if let problem = form.problem { FormProblem(text: problem) }
        } actions: {
          ActionButton(title: "Cancel", isMain: false, width: 76) { ui.cancelDialog() }
          ActionButton(title: form.isCreating ? "Creating…" : "Create Bot", width: 100) { ui.create(form) }
            .disabled(!form.canCreate)
        }
      }
    }
    .animation(reduce ? nil : .sidebar, value: showsAgentPicker)
    .animation(reduce ? nil : .sidebar, value: form.pick.agent)
    .animation(reduce ? nil : .sidebar, value: form.problem)
    .onChange(of: showsAgentPicker, initial: true) { _, picking in
      if !picking {
        ui.onNavigate = nil
        ui.onConfirm = { ui.create(form) }
        ui.onBack = nil
        if runtime { focus = .name }
      }
    }
    .loadsAgents(of: form.pick)
  }
}

/// Shared Add Project fields (Existing Path + Clone URL) used by both the unified Projects + popover
/// and `AddProjectDialog`.
struct AddProjectFields: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Bindable var form: NewProject
  var column: CGFloat = 56
  var segmentWidth: CGFloat? = 126
  var isActive = true
  var locksHoverOnFocus = false
  @FocusState private var focus: Field?
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  private enum Field { case path, url, destination }

  private struct Browse: Hashable {
    let host: String
    let text: String
  }

  private var host: LaunchHost? { store.launchHosts().first { $0.id == form.source } }
  private var clones: Bool { form.clones }
  private var isCloning: Bool { form.clone?.state == .cloning }
  private var isBusy: Bool { clones && isCloning }

  private var browse: Browse? {
    guard host?.isLocal == false else { return nil }
    switch focus {
    case .path: return .init(host: form.source, text: form.path)
    case .destination: return .init(host: form.source, text: form.destination)
    case .url, nil: return nil
    }
  }

  var body: some View {
    VStack(spacing: 8) {
      FormRow(label: "Host", column: column) {
        HostField(hosts: store.launchHosts(), host: host) { form.move(to: $0) }
      }.modifier(Held(isHeld: isBusy))
      Segments(
        values: [false, true], selection: clones, height: column == 56 ? 28 : 32,
        width: segmentWidth.map { w in { _ in w } },
        isEnabled: { !$0 || form.hasGit }, title: { $0 ? "Clone URL" : "Existing Path" }
      ) { form.clones = $0 }
      if clones { clone.modifier(Held(isHeld: isBusy)) } else { path }
      status
    }
    .onChange(of: isActive && !isBusy, initial: true) { _, wanted in
      if wanted && runtime { focus = clones ? .url : .path }
    }
    .onChange(of: clones) { _, next in
      if isActive && !isBusy && runtime { focus = next ? .url : .path }
    }
    .onChange(of: isBusy) { _, next in if next { focus = nil } }
    .onChange(of: focus) { _, next in
      if locksHoverOnFocus && next != nil { ui.hover.lock() }
    }
    .onChange(of: form.clone?.state) { _, next in if next == .done { ui.finish(form) } }
    .task(id: form.source) { if runtime { await store.prepare(form) } }
    .task(id: clones && !isCloning ? form.draft : nil) {
      if runtime && clones && !isCloning { await store.check(form) }
    }
    .task(id: browse) { if runtime, let browse { await store.browse(browse.text, in: form) } }
  }

  private var path: some View {
    FormRow(label: "Path", column: column) {
      folder("Path", $form.path, id: .path, offers: { items(for: form.path) { form.choose($0) } }) {
        form.path = $0
      }
    }
  }

  // elyx: blocks/new-task-panel.elyx#addProjectClone.form
  private var clone: some View {
    VStack(spacing: column == 56 ? 4 : 8) {
      FormRow(label: column == 56 ? "Repo" : "Repository", column: column) {
        EntryField(
          name: "Repository", text: $form.url, isMono: true, focus: $focus, id: .url, submit: confirm)
      }
      FormRow(label: "Clone to", column: column) {
        folder(
          "Clone to", $form.destination, id: .destination, isWrong: form.conflict != nil,
          offers: { items(for: form.destination) { form.cloneInto($0.path) } }
        ) { form.cloneInto($0) }
      }
      if let conflict = form.conflict {
        FolderConflict(conflict: conflict, indent: column) { form.rename(to: $0) }
      }
    }
  }

  private func folder(
    _ name: String, _ text: Binding<String>, id: Field, isWrong: Bool = false,
    offers: @escaping () -> [ChoiceItem], choose: @escaping (String) -> Void
  ) -> some View {
    HStack(spacing: 8) {
      EntryField(
        name: name, text: text, isMono: true, isWrong: isWrong, focus: $focus, id: id, offers: offers,
        submit: confirm)
      if host?.isLocal == true {
        IconAction("Choose Folder", "folder-open", side: 28, size: 12, svg: true) { pickFolder(choose) }
          .foregroundStyle(glass.secondary)
      }
    }
  }

  /// A plain folder is on the way to a repository, so its own folders come next.
  private func items(for text: String, pick: @escaping (NewProject.Folder) -> Void) -> [ChoiceItem] {
    guard host?.isLocal == false else { return [] }
    return form.folders(for: text).map { folder in
      ChoiceItem(
        id: folder.id, title: folder.name, icon: .asset(folder.isRepository ? "repo" : "folder"),
        isMono: true, keepsOpen: !folder.isRepository
      ) { pick(folder) }
    }
  }

  private func pickFolder(_ choose: @escaping (String) -> Void) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    // The expanded companion floats above document windows. Never open the panel behind it.
    panel.level = .modalPanel
    panel.begin { reply in
      if reply == .OK, let folder = panel.url { choose(form.shortened(folder.path)) }
    }
  }

  @ViewBuilder private var status: some View {
    if let problem = form.problem {
      FormProblem(text: problem)
    } else if clones, let clone = form.clone {
      switch clone.state {
      case .cloning: CloneProgress(clone: clone, host: host?.title ?? "")
      case .failed, .unknown: FormProblem(text: clone.note ?? "")
      case .done, .cancelled: EmptyView()
      }
    }
  }

  private func confirm() { ui.submit(form) }
}

/// Adds a folder that is there, or clones a repository, on any of the hosts.
// elyx: blocks/new-task-panel.elyx#addProjectModal
struct AddProjectDialog: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Bindable var form: NewProject
  @Environment(\.accessibilityReduceMotion) private var reduce

  private struct Outline: Equatable {
    let clones: Bool
    let conflict: String?
    let status: String?
    let isCloning: Bool
  }

  private var clones: Bool { form.clones }
  private var isCloning: Bool { form.clone?.state == .cloning }
  private var isBusy: Bool { clones && isCloning }

  private var outline: Outline {
    .init(
      clones: clones, conflict: clones ? form.conflict?.text : nil,
      status: form.problem ?? (clones ? form.clone?.note : nil), isCloning: isBusy)
  }

  var body: some View {
    CreationDialog(ui: ui, title: "Add Project", top: 184) {
      AddProjectFields(ui: ui, store: store, form: form, column: 80, segmentWidth: 170)
    } actions: {
      actions
    }.animation(reduce ? nil : .sidebar, value: outline)
  }

  @ViewBuilder private var actions: some View {
    if isBusy, let clone = form.clone {
      ActionButton(
        title: !clone.canCancel ? "Close" : clone.isCancelling ? "Stopping…" : "Cancel", isMain: false,
        width: 76
      ) {
        if clone.canCancel { Task { await store.cancel(clone) } } else { ui.show(nil) }
      }.disabled(clone.isCancelling)
    } else {
      ActionButton(title: "Cancel", isMain: false, width: 76) { ui.cancelDialog() }
    }
    if clones {
      let isRetry = form.clone.map { $0.state != .cloning && $0.state != .cancelled } ?? false
      ActionButton(title: isRetry ? "Retry" : "Clone & Add", width: isRetry ? 76 : 112) { ui.submit(form) }
        .disabled(!form.canClone)
    } else {
      ActionButton(title: form.isAdding ? "Adding…" : "Add Project", width: 108) { ui.submit(form) }
        .disabled(!form.canAdd)
    }
  }
}

/// A clone runs with what is in these fields, so they wait.
private struct Held: ViewModifier {
  let isHeld: Bool

  func body(content: Content) -> some View {
    content.opacity(isHeld ? 0.72 : 1).allowsHitTesting(!isHeld)
  }
}

/// Something is in the way at the clone's folder. The host knows a free name beside it.
// elyx: blocks/new-task-panel.elyx#launchBranchConflict
private struct FolderConflict: View {
  let conflict: (text: String, suggestion: String?)
  var indent: CGFloat = 80
  let rename: (String) -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: conflict.text).foregroundStyle(glass.error).fixedSize()
      if let name = conflict.suggestion {
        Button {
          rename(name)
        } label: {
          Text(verbatim: "Use " + name).font(CompanionType.micro.medium).foregroundStyle(glass.primary)
            .truncationMode(.middle).padding(.horizontal, 4).frame(height: 16).highlightOnHover(radius: 4)
        }.glassControl()
      }
      Spacer(minLength: 0)
    }.font(CompanionType.micro.regular).lineLimit(1).padding(.leading, indent).frame(height: 16)
  }
}

/// Orca does not say how far a clone is.
// elyx: blocks/new-task-panel.elyx#addProjectCloning.status
private struct CloneProgress: View {
  let clone: ProjectClone
  let host: String
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 4) {
      Text(verbatim: clone.note ?? "Cloning to " + host).font(CompanionType.caption.regular)
        .foregroundStyle(clone.note == nil ? glass.secondary : glass.error)
        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 16)
      LoadingLine(label: "Cloning").frame(height: 4)
    }
  }
}
