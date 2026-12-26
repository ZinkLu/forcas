import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// What the + of a Bot offers: a chat with the Bot, or another Agent or a terminal in its folder.
// elyx: blocks/new-task-panel.elyx#botAddPopover
struct SessionPopup: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let menu: BotLaunch
  @State private var choosesAgent = false
  /// Where the pointer or the arrow keys went. Nil stays on the usual line.
  @State private var cursor: Line?
  @State private var started: Line?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  enum Line: Hashable {
    case chat, agents, terminal
    case agent(String)
  }

  private var agents: [LaunchAgent] { menu.pick.agents == nil ? [] : menu.pick.quick + menu.pick.others }

  private var lines: [Line] {
    (choosesAgent ? agents.map { .agent($0.id) } : [.chat, .agents, .terminal]).filter(canRun)
  }

  private var active: Line? {
    let lines = lines
    if let cursor, lines.contains(cursor) { return cursor }
    if choosesAgent, let last = menu.pick.agent, lines.contains(.agent(last)) { return .agent(last) }
    return lines.first
  }

  var body: some View {
    let bot = store.snapshot.parent(menu.bot)?.header
    VStack(spacing: 4) {
      if choosesAgent { back(bot) } else { context(bot) }
      PanelRule()
      if choosesAgent {
        list
      } else {
        line(.chat, "New Bot Chat", .asset("chat-bubble"))
        line(.agents, "New Agent Chat", .asset("sparkles"), note: menu.issue, mark: "chevron-right")
        line(.terminal, "New Terminal", .asset("terminal"), note: menu.issue)
      }
      if let problem = menu.problem { FormProblem(text: problem).padding(.horizontal, 8) }
    }.padding(8).frame(width: 264).panelSurface(radius: 16)
      .animation(reduce ? nil : .sidebar, value: choosesAgent)
      .animation(reduce ? nil : .sidebar, value: menu.problem)
      .onAppear {
        ui.onNavigate = { move($0) }
        ui.onConfirm = { if let active { run(active) } }
        ui.onBack = { leaveAgents() }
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
    }.padding(.leading, 4).padding(.trailing, 8).frame(height: 32)
  }

  // elyx: blocks/new-task-panel.elyx#botAddAgentPicker.header
  private func back(_ bot: CompanionRow?) -> some View {
    Button {
      _ = leaveAgents()
    } label: {
      HStack(spacing: 8) {
        Glyph("arrow-left").foregroundStyle(glass.primary)
        Text("Back").font(CompanionType.label.medium).foregroundStyle(glass.primary).fixedSize()
        Text(verbatim: bot?.title ?? "").font(CompanionType.caption.medium).foregroundStyle(glass.secondary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .trailing)
      }.padding(.horizontal, 8).frame(height: 32).highlightOnHover()
    }.glassControl()
  }

  @ViewBuilder private var list: some View {
    let agents = agents
    if agents.isEmpty {
      MenuRow(
        title: menu.pick.agents == nil ? "Loading…" : "No agents", note: menu.issue, isEnabled: false)
    } else {
      ScrollViewReader { reader in
        ScrollView {
          VStack(spacing: 4) {
            ForEach(agents) { agent in
              line(
                .agent(agent.id), AgentLabel.name(agent.id, short: true), AgentLabel.icon(agent.id),
                note: menu.note(of: agent)
              ).id(Line.agent(agent.id))
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: CGFloat(min(agents.count, ChoiceList.limit)) * 32 - 4)
          .onChange(of: cursor) { _, next in if let next { reader.scrollTo(next) } }
      }
    }
  }

  private func line(
    _ id: Line, _ title: String, _ icon: CompanionIcon, note: String? = nil, mark: String? = nil
  ) -> some View {
    let isActive = active == id
    let isRunning = menu.isStarting && started == id
    return Button {
      run(id)
    } label: {
      MenuRow(
        title: title, icon: icon, isActive: isActive || isRunning,
        note: isRunning ? "Starting…" : note ?? (isActive && mark == nil ? "↩" : nil), mark: mark,
        isEnabled: canRun(id) || isRunning)
    }.buttonStyle(.plain).focusEffectDisabled().allowsHitTesting(canRun(id))
      .onHover { if $0 && canRun(id) { cursor = id } }
  }

  private func canRun(_ line: Line) -> Bool {
    switch line {
    case .chat: menu.canChat
    case .agents: menu.issue == nil && !menu.isStarting
    case .terminal: menu.canStart(nil)
    case .agent(let id): agents.first { $0.id == id }.map { menu.canStart($0) } ?? false
    }
  }

  private func run(_ line: Line) {
    guard canRun(line) else { return }
    switch line {
    case .chat: ui.startChat(in: menu.bot)
    case .agents:
      cursor = nil
      choosesAgent = true
    case .terminal:
      started = line
      ui.start(nil, in: menu)
    case .agent(let id):
      guard let agent = agents.first(where: { $0.id == id }) else { return }
      started = line
      ui.start(agent, in: menu)
    }
  }

  private func move(_ step: Int) {
    let lines = lines
    guard let active, let index = lines.firstIndex(of: active) else { return }
    cursor = lines[(index + step + lines.count) % lines.count]
  }

  private func leaveAgents() -> Bool {
    guard choosesAgent else { return false }
    choosesAgent = false
    cursor = .agents
    return true
  }
}

/// The + of the rail in Bots: a new Bot, or a chat with one that is there.
// elyx: blocks/new-task-panel.elyx#botCreatePanel
struct BotCreatePanel: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let form: BotForm
  /// It was clicked, so it takes the keyboard.
  let isLocked: Bool
  @State private var chats = false
  @State private var cursor: CompanionTarget?
  @FocusState private var focus: BotFields.Field?
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var bots: [CompanionRow] { store.snapshot.bots.map(\.header) }
  private var active: CompanionTarget? { cursor ?? bots.first?.id }

  var body: some View {
    VStack(spacing: 8) {
      Segments(
        values: [false, true], selection: chats, width: { _ in 126 }, icon: { $0 ? "chat-bubble" : "bot" },
        isEnabled: { !$0 || !bots.isEmpty }, title: { $0 ? "New Chat" : "New Bot" }
      ) { chats = $0 }
      if chats {
        list
      } else {
        VStack(spacing: 4) { BotFields(ui: ui, form: form, focus: $focus) { ui.create(form) } }
        if let problem = form.problem { FormProblem(text: problem) }
        ActionButton(
          title: form.isCreating ? "Creating…" : "Create Bot", showsReturn: !form.isCreating
        ) { ui.create(form) }
        .disabled(!form.canCreate)
      }
    }.padding(12).frame(width: 288).panelSurface(radius: 16)
      .animation(reduce ? nil : .sidebar, value: chats)
      .animation(reduce ? nil : .sidebar, value: form.pick.agent)
      .animation(reduce ? nil : .sidebar, value: form.problem)
      .onAppear {
        ui.onNavigate = { move($0) }
        ui.onConfirm = { if !chats { ui.create(form) } else if let active { ui.startChat(in: active) } }
      }
      .onChange(of: isLocked && !chats, initial: true) { _, wanted in
        if wanted && runtime { focus = .name }
      }
      .onChange(of: focus) { _, next in if next != nil { ui.hover.lock() } }
      .loadsAgents(of: form.pick)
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

/// Where a Bot is made, its name and its Agent. What can be set for an Agent follows once there is one.
// elyx: blocks/new-task-panel.elyx#createBotModal.form
struct BotFields: View {
  let ui: CompanionUI
  @Bindable var form: BotForm
  var column: CGFloat = 56
  let focus: FocusState<Field?>.Binding
  let submit: () -> Void

  enum Field { case name }

  var body: some View {
    FormRow(label: "Host", column: column) {
      HostField(hosts: form.hosts, host: form.host) { form.choose(host: $0) }
    }
    FormRow(label: "Name", column: column) {
      HStack(spacing: 8) {
        BotAvatarButton(draft: form.avatar) { ui.show(.botAvatar(nil)) }.disabled(form.isCreating)
        EntryField(name: "Name", text: $form.name, focus: focus, id: .name, submit: submit)
      }
    }
    FormRow(label: "Agent", column: column) {
      ChoiceField(
        name: "Agent", value: form.pick.agent.map { AgentLabel.name($0, short: true) } ?? "Default Agent",
        icon: form.pick.agent.map { AgentLabel.icon($0) } ?? .asset("bot")
      ) { agents }
    }
    if form.pick.agent != nil {
      AgentRows(pick: form.pick, hasMode: false, column: column)
      if !form.permissions.isEmpty {
        FormRow(label: "Access", column: column) {
          ChoiceField(name: "Access", value: form.permission?.label ?? "Default") { permissions }
        }
      }
    }
  }

  private var agents: [ChoiceItem] {
    let own = ChoiceItem(
      id: "", title: "Default Agent", icon: .asset("bot"), isSelected: form.pick.agent == nil
    ) { form.pick.choose(agent: nil) }
    guard form.pick.agents != nil else {
      return [own, ChoiceItem(id: "loading", title: "Loading…", isEnabled: false) {}]
    }
    return [own]
      + (form.pick.quick + form.pick.others).map { agent in
        let isEnabled = form.pick.canStart(agent)
        return ChoiceItem(
          id: agent.id, title: AgentLabel.name(agent.id, short: true), icon: AgentLabel.icon(agent.id),
          note: isEnabled ? nil : agent.chat?.note, isSelected: agent.id == form.pick.agent,
          isEnabled: isEnabled
        ) { form.pick.choose(agent: agent.id) }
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
