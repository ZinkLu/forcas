import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct ModalControls<Content: View>: View {
  let ui: CompanionUI
  let name: String
  var minHeight: CGFloat? = nil
  @ViewBuilder let content: () -> Content
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(verbatim: name).font(.chat(14, medium: true)).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
        IconAction("Close", "x-close", size: 14, svg: true) { ui.show(nil) }
      }.foregroundStyle(glass.primary)
      content()
    }.font(.system(size: 12)).foregroundStyle(glass.secondary).padding(16)
      .frame(width: 384).frame(minHeight: minHeight, alignment: .top).panelSurface(radius: 16)
  }
}

struct PreferencesSheet: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var primary: ForcasStore
  private let service = SystemLaunchAtLoginService()
  @State private var login = LaunchAtLoginState.unavailable
  @State private var connection = ""
  @State private var active = false
  @State private var confirming = false
  @State private var issue: String?
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  var body: some View {
    ModalControls(ui: ui, name: "Settings") {
      HStack {
        Text("Minimal Rail")
        Spacer(minLength: 4)
        GlassSwitch(
          name: "Minimal Rail",
          value: .init(
            get: { store.minimal },
            set: { _ in
              store.setMinimal(!store.minimal)
              ui.onResize()
            }))
      }
      HStack {
        Text("Launch at Login")
        Spacer(minLength: 4)
        if login == .requiresApproval || login == .unavailable {
          Text(verbatim: login.statusLabel).font(.system(size: 10)).foregroundStyle(glass.tertiary)
        }
        GlassSwitch(
          name: "Launch at Login",
          value: .init(
            get: { login.isEnabled },
            set: { value in
              do {
                login = try service.setEnabled(value)
                issue = nil
              } catch { issue = "Couldn’t update login settings" }
            })
        ).disabled(login == .unavailable)
      }
      Rectangle().fill(glass.subtle).frame(height: 0.5)
      HStack {
        Text("Orca").font(.system(size: 12, weight: .medium)).foregroundStyle(glass.primary)
        Text(verbatim: label).font(.system(size: 11)).foregroundStyle(glass.tertiary)
        Spacer(minLength: 4)
        PillButton("Reconnect", height: 24) {
          perform { await primary.connectBestAvailable() }
        }
        if case .liveUnix = primary.connectionStatus {
          PillButton("Connect Live", height: 24) {
            perform { await primary.upgradeLocalToLiveStream(persist: false) }
          }
        }
        if !primary.connectionStatus.isConnected {
          PillButton("Start Server", height: 24) { perform { await primary.launchLocalOrcaServe() } }
            .disabled(primary.isStartingServe)
        }
      }.disabled(active)
      HStack(spacing: 8) {
        SecureField("Pairing URL", text: $connection).glassInput().focusEffectDisabled().padding(
          .horizontal, 8
        ).frame(height: 32)
          .glassBox(glass.card, stroke: glass.subtle, width: 0.5).onSubmit(pair)
        PillButton("Pair", primary: true, action: pair).disabled(active || connection.isEmpty)
      }
      if primary.hasSavedPairingCredential {
        HStack {
          if confirming {
            PillButton("Cancel") { confirming = false }
            PillButton("Remove Pairing", primary: true) {
              confirming = false
              perform { await primary.clearSavedPairingAndReconnect() }
            }
          } else {
            PillButton("Forget Pairing") { confirming = true }
          }
        }
      }
      if let issue { Text(verbatim: issue).foregroundStyle(glass.error).font(.system(size: 11)) }
    }.onAppear { if runtime { login = service.currentState() } }
      .onChange(of: ui.pendingPairing, initial: true) { _, next in
        if let next {
          connection = next
          ui.pendingPairing = nil
        }
      }
  }

  private var label: String {
    switch primary.connectionStatus {
    case .connecting: "Connecting…"
    case .offline: "Offline"
    case .liveUnix: "Local"
    case .liveWebSocket: primary.runtimeIsLocal ? "Local · Live" : "Paired"
    }
  }

  private func pair() {
    guard !connection.isEmpty, !active else { return }
    let value = connection
    connection = ""
    perform { await primary.connectWithPairingURL(value) }
  }

  private func perform(_ operation: @escaping @MainActor () async -> Void) {
    guard !active else { return }
    active = true
    issue = nil
    Task {
      await operation()
      if primary.lastErrorMessage != nil || !primary.connectionStatus.isConnected {
        issue = "Couldn’t connect to Orca"
      }
      active = false
    }
  }
}

struct AddResource: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  var bot: Bool
  @State private var host = ""
  @State private var agent = ""
  @State private var agents: [String] = []
  @State private var value = ""
  @FocusState private var focused: Bool
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.glassPalette) private var glass
  @Environment(\.agentChoices) private var choicesForPreview
  private var sources: [WorkspaceSource] {
    store.directory.sources.filter { $0.session.connectionStatus.isConnected }
  }

  var body: some View {
    ModalControls(ui: ui, name: bot ? "Create Bot" : "Add Project", minHeight: bot ? 240 : nil) {
      if bot || sources.count > 1 {
        HStack(alignment: .top) {
          Text("Host").frame(height: 28)
          Spacer()
          let ids = runtime ? sources.map(\.id) : ["local"]
          if ids.count > 1 {
            CustomSelection(label: "Host", values: ids, selection: $host) { hostTitle($0) }.frame(width: 160)
          } else {
            Text(verbatim: hostTitle(ids.first ?? "")).lineLimit(1).truncationMode(.tail)
              .padding(.horizontal, 8).frame(width: 160, height: 28, alignment: .leading).glassBox(
                glass.pill, stroke: glass.subtle)
          }
        }
      }
      HStack(spacing: 8) {
        TextField(bot ? "Name" : "Project path", text: $value).glassInput().focused($focused)
          .onSubmit(save).padding(.horizontal, 8).frame(height: 32).glassBox(
            glass.card, stroke: glass.subtle, width: 0.5)
        if !bot, sources.first(where: { $0.id == host })?.isLocal == true {
          IconAction("Choose Folder", "folder-open", size: 16, svg: true, action: browse)
        }
      }
      if bot {
        HStack(alignment: .top) {
          Text("Agent").frame(height: 28)
          Spacer()
          CustomSelection(label: "Agent", values: [""] + agents, selection: $agent) { id in
            id.isEmpty ? "Default Agent" : AgentLabel.name(id)
          }.frame(width: 160).disabled(agents.isEmpty)
        }
      }
      if let issue = store.error {
        Text(verbatim: issue).foregroundStyle(glass.error).font(.system(size: 11))
      }
      HStack(spacing: 8) {
        Spacer(minLength: 4)
        PillButton("Cancel", height: 32, width: 76) { ui.show(nil) }
        PillButton(bot ? "Create Bot" : "Add Project", primary: true, height: 32, width: 100, action: save)
          .disabled(
            host.isEmpty || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
      }
    }.onAppear {
      host = sources.first(where: { $0.id == store.source?.id })?.id ?? sources.first?.id ?? ""
      if runtime { focused = true }
    }.task(id: host) {
      if !runtime {
        agents = choicesForPreview
        return
      }
      guard bot, !host.isEmpty else { return }
      agent = ""
      agents = []
      let roster = await store.availableAgents(for: .bot(source: host, bot: "", chat: nil), creatingBot: true)
      if !Task.isCancelled { agents = roster }
    }
  }

  private func hostTitle(_ id: String) -> String {
    if !runtime { return "Local" }
    guard let item = sources.first(where: { $0.id == id }) else { return "Unavailable" }
    return item.isLocal ? "Local" : item.label
  }

  private func browse() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    // The expanded companion floats above document windows. Never open the panel behind it.
    panel.level = .modalPanel
    panel.begin { reply in
      if reply == .OK, let location = panel.url { value = location.path }
    }
  }
  private func save() {
    guard !host.isEmpty, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !store.busy else {
      return
    }
    Task {
      let success =
        bot
        ? await store.createBot(value, agent: agent.isEmpty ? nil : agent, sourceID: host)
        : await store.addProject(path: value, sourceID: host)
      if success, ui.overlay == (bot ? .addBot : .addProject) { ui.show(nil) }
    }
  }
}

struct DiscardChanges: View {
  let ui: CompanionUI
  var body: some View {
    ModalControls(ui: ui, name: "Discard Changes?") {
      if let document = ui.store.files.document {
        Text(verbatim: document.name).font(.system(size: 12, design: .monospaced)).lineLimit(1)
          .truncationMode(.tail)
      }
      HStack(spacing: 8) {
        Spacer(minLength: 8)
        PillButton("Cancel") { ui.show(nil) }
        PillButton("Discard", primary: true) {
          let quit = ui.overlay == .discardAndQuit
          ui.store.files.close()
          ui.show(nil)
          if quit { ui.onQuit() }
        }
      }
    }
  }
}
