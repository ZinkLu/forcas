import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct ModalControls<Content: View>: View {
  let ui: CompanionUI
  let name: String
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
      .frame(width: 384).panelSurface(radius: 16)
  }
}

struct PreferencesSheet: View {
  enum CacheState { case kept, clearing, cleared }

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var primary: ForcasStore
  private let service = SystemLaunchAtLoginService()
  @State private var login = LaunchAtLoginState.unavailable
  @State private var connection = ""
  @State private var active = false
  @State private var confirming = false
  @State private var issue: String?
  @State private var cache = CacheState.kept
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
      HStack {
        Text("File Cache")
        Spacer(minLength: 4)
        if cache == .cleared {
          Text("Cleared").font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        }
        PillButton("Clear Cache", height: 24, action: clearCache).disabled(cache == .clearing)
          .help("Remove the copies of remote files on this Mac")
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

  /// Only the copies go. The files on their hosts and unsaved edits stay.
  private func clearCache() {
    cache = .clearing
    Task {
      await store.clearFileCache()
      cache = .cleared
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
