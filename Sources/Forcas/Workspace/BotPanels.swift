import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Unified Bot row + popover: shares the exact 288 pt shell and redesigned Agent picker with Projects.
// elyx: blocks/new-task-panel.elyx#botAddPopover
struct SessionPopup: View {
  enum Mode: Hashable, CaseIterable {
    case chat, agent, terminal

    var icon: String {
      switch self {
      case .chat: "chat-bubble"
      case .agent: "sparkles"
      case .terminal: "terminal"
      }
    }

    var title: String {
      switch self {
      case .chat: "Bot Chat"
      case .agent: "Agent"
      case .terminal: "Terminal"
      }
    }
  }

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let menu: BotLaunch
  let isLocked: Bool
  @State private var mode: Mode = .chat
  @State private var showsAgentPicker = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private struct Outline: Equatable {
    let mode: Mode
    let picking: Bool
    let hasNote: Bool
    let hasProblem: Bool
  }

  private var outline: Outline {
    .init(
      mode: mode, picking: showsAgentPicker, hasNote: menu.permissionNote != nil,
      hasProblem: menu.problem != nil)
  }

  private var canConfirm: Bool {
    switch mode {
    case .chat: menu.canChat
    case .agent: menu.canStartAgent
    case .terminal: menu.canStart(nil)
    }
  }

  private var actionTitle: String {
    if menu.isStarting { return "Starting…" }
    switch mode {
    case .chat: return "Start Chat"
    case .agent: return "Start"
    case .terminal: return "Open Terminal"
    }
  }

  var body: some View {
    let bot = store.snapshot.parent(menu.bot)?.header
    Group {
      if showsAgentPicker {
        AgentPickerModal(
          ui: ui, pick: menu.pick, title: bot?.title ?? "Agents", host: menu.host, isLocked: isLocked
        ) {
          showsAgentPicker = false
        }
      } else {
        VStack(spacing: 8) {
          context(bot)
          PanelRule()
          Segments(
            values: Mode.allCases, selection: mode, icon: \.icon,
            isEnabled: { $0 == .chat ? true : menu.issue == nil && !menu.isStarting },
            title: \.title
          ) { mode = $0 }
          if mode == .agent {
            AgentQuickGrid(pick: menu.pick) {
              ui.hover.lock()
              showsAgentPicker = true
            }
            VStack(spacing: 4) { AgentRows(pick: menu.pick) }
            if let note = menu.permissionNote { permissionNote(note) }
          }
          if let problem = menu.problem {
            FormProblem(text: problem)
          } else if mode != .chat, let issue = menu.issue {
            FormProblem(text: issue)
          }
          ActionButton(title: actionTitle, showsReturn: canConfirm && !menu.isStarting) { confirm() }
            .disabled(!canConfirm)
        }
      }
    }
    .padding(12).frame(width: 288).panelSurface(radius: 16)
    .animation(reduce ? nil : .sidebar, value: outline)
    .onChange(of: showsAgentPicker, initial: true) { _, picking in
      if !picking { installKeys() }
    }
    .onChange(of: bot == nil) { _, isGone in if isGone { ui.hover.cancelLaunch() } }
    .loadsAgents(of: menu.pick)
  }

  private func context(_ bot: CompanionRow?) -> some View {
    HStack(spacing: 8) {
      if let bot {
        Avatar(row: bot)
        Text(verbatim: bot.title).font(CompanionType.label.medium).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
      }
      if let host = menu.host {
        TagWidth(limit: 96) { HostTag(title: host.title, inPanel: true) }.layoutPriority(1)
      }
    }.padding(.horizontal, 4).frame(height: 28)
  }

  private func permissionNote(_ text: String) -> some View {
    HStack(spacing: 6) {
      Glyph("shield").foregroundStyle(glass.secondary)
      Text(verbatim: text).font(CompanionType.micro.regular).foregroundStyle(glass.secondary).lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 4)
    .frame(height: 16)
  }

  private func installKeys() {
    ui.onNavigate = nil
    ui.onConfirm = { confirm() }
    ui.onBack = nil
  }

  private func confirm() {
    guard canConfirm else { return }
    switch mode {
    case .chat: ui.startChat(in: menu.bot)
    case .agent: ui.startAgent(in: menu)
    case .terminal: ui.start(nil, in: menu)
    }
  }
}

/// Unified Bots tab + creation popover: New Bot or New Chat inside the shared 288 pt shell.
// elyx: blocks/new-task-panel.elyx#botCreatePanel
struct BotCreatePanel: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let form: BotForm
  /// It was clicked, so it takes the keyboard.
  let isLocked: Bool
  @State private var chats = false
  @State private var showsAgentPicker = false
  @State private var cursor: CompanionTarget?
  @FocusState private var focus: BotFields.Field?
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var bots: [CompanionRow] { store.snapshot.bots.map(\.header) }
  private var active: CompanionTarget? { cursor ?? bots.first?.id }

  var body: some View {
    Group {
      if showsAgentPicker {
        AgentPickerModal(
          ui: ui, pick: form.pick, title: "Agents", host: form.host, isLocked: isLocked
        ) {
          showsAgentPicker = false
        }
      } else {
        VStack(spacing: 8) {
          Segments(
            values: [false, true], selection: chats, width: { _ in 126 },
            icon: { $0 ? "chat-bubble" : "bot" }, isEnabled: { !$0 || !bots.isEmpty },
            title: { $0 ? "New Chat" : "New Bot" }
          ) { chats = $0 }
          if chats {
            list
          } else {
            BotFields(
              form: form, focus: $focus,
              onOpenAgentPicker: {
                ui.hover.lock()
                showsAgentPicker = true
              }
            ) { ui.create(form) }
            if let problem = form.problem { FormProblem(text: problem) }
            ActionButton(
              title: form.isCreating ? "Creating…" : "Create Bot", showsReturn: !form.isCreating
            ) { ui.create(form) }
            .disabled(!form.canCreate)
          }
        }
      }
    }
    .padding(12).frame(width: 288).panelSurface(radius: 16)
    .animation(reduce ? nil : .sidebar, value: chats)
    .animation(reduce ? nil : .sidebar, value: showsAgentPicker)
    .animation(reduce ? nil : .sidebar, value: form.pick.agent)
    .animation(reduce ? nil : .sidebar, value: form.problem)
    .onChange(of: showsAgentPicker, initial: true) { _, picking in
      if !picking { installKeys() }
    }
    .onChange(of: isLocked && !chats && !showsAgentPicker, initial: true) { _, wanted in
      if wanted && runtime { focus = .name }
    }
    .onChange(of: focus) { _, next in if next != nil { ui.hover.lock() } }
    .loadsAgents(of: form.pick)
  }

  private func installKeys() {
    ui.onNavigate = { move($0) }
    ui.onConfirm = { if !chats { ui.create(form) } else if let active { ui.startChat(in: active) } }
    ui.onBack = nil
  }

  // elyx: blocks/new-task-panel.elyx#botCreateChats.bots
  private var list: some View {
    ScrollViewReader { reader in
      ScrollView {
        VStack(spacing: 4) {
          ForEach(bots) { bot in
            BotRow(row: bot, isActive: bot.id == active) { ui.startChat(in: bot.id) }
              .onHover { if $0 { cursor = bot.id } }
              .id(bot.id)
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: max(0, CGFloat(min(bots.count, ChoiceList.limit)) * 36 - 4))
        .onChange(of: cursor) { _, next in if let next { reader.scrollTo(next) } }
    }
  }

  private func move(_ step: Int) {
    let bots = bots
    guard chats, let index = bots.firstIndex(where: { $0.id == active }) else { return }
    cursor = bots[(index + step + bots.count) % bots.count].id
  }
}

private struct BotRow: View {
  let row: CompanionRow
  let isActive: Bool
  let action: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Avatar(row: row)
        Text(verbatim: row.title).font(isActive ? CompanionType.label.medium : CompanionType.label.regular)
          .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        if isActive {
          Text(verbatim: "↩").font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
            .accessibilityHidden(true)
        }
      }.padding(.leading, 4).padding(.trailing, 8).frame(height: 32).contentShape(Rectangle())
        .rowSurface(selected: isActive, hovered: false, inPanel: true)
    }.glassControl()
  }
}

/// Where a Bot is made, its name and its Agent. Uses the exact same AgentQuickGrid and inline
/// configuration as Projects and Bot row popovers.
// elyx: blocks/new-task-panel.elyx#botCreatePanel.form
struct BotFields: View {
  @Bindable var form: BotForm
  var column: CGFloat = 56
  let focus: FocusState<Field?>.Binding
  let onOpenAgentPicker: () -> Void
  let submit: () -> Void

  enum Field { case name }

  var body: some View {
    VStack(spacing: 8) {
      VStack(spacing: 4) {
        FormRow(label: "Host", column: column) {
          HostField(hosts: form.hosts, host: form.host) { form.choose(host: $0) }
        }
        FormRow(label: "Name", column: column) {
          EntryField(name: "Name", text: $form.name, focus: focus, id: .name, submit: submit)
        }
      }
      PanelRule()
      AgentQuickGrid(pick: form.pick, onOpenPicker: onOpenAgentPicker)
      if form.pick.agent != nil {
        VStack(spacing: 4) {
          AgentRows(pick: form.pick, hasMode: false, column: column)
          if !form.permissions.isEmpty {
            FormRow(label: "Access", column: column) {
              ChoiceField(name: "Access", value: form.permission?.label ?? "Default") { permissions }
            }
          }
        }
      }
    }
  }

  private var permissions: [ChoiceItem] {
    let own = ChoiceItem(id: "", title: "Default", isSelected: form.permission == nil) {
      form.choose(permission: nil)
    }
    return [own]
      + form.permissions.map { mode in
        ChoiceItem(id: mode.rawValue, title: mode.label, isSelected: mode == form.permission) {
          form.choose(permission: mode)
        }
      }
  }
}
