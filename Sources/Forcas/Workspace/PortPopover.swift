import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct PortTrigger: View {
  @ObservedObject var center: PortForwardCenter
  @ObservedObject var ui: CompanionUI
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    let count = center.active.count
    Button {
      ui.toggle(.ports)
    } label: {
      HStack(spacing: 4) {
        Glyph("port-globe").foregroundStyle(glass.accent)
        Text(verbatim: "\(count) " + (count == 1 ? "port" : "ports"))
          .font(CompanionType.micro.mono).foregroundStyle(glass.secondary)
          .contentTransition(.numericText())
      }.headerCapsule(glass, active: ui.overlay == .ports)
    }.glassControl().help("Ports").saveAnchor("ports", in: ui)
  }
}

struct PortPopover: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var center: PortForwardCenter
  @Environment(\.allowsRuntimeRequests) private var runtime

  private var selectedHost: String? {
    if case .terminal(let host, _) = store.selection { return host }
    if case .host(let host) = store.selection { return host }
    return store.source?.id
  }

  var body: some View {
    PortPanel(
      mappings: center.active,
      hosts: store.hosts.filter { $0.sshAlias != nil || $0.executionHost == "local" },
      currentHost: selectedHost, starting: center.starting, issue: $center.issue,
      add: { host, local, remote in
        await center.add(host: host, local: local, remote: remote, directory: store.directory)
      },
      close: { id in Task { await center.close(id) } }
    ).task { if runtime { await center.refresh() } }
  }
}

struct PortInput: Equatable {
  var remote = ""
  var local = ""
  var remotePort: UInt16? { PortMapping.port(remote) }
  var localPort: UInt16? { local.isEmpty ? remotePort : PortMapping.port(local) }

  func validation(host: CompanionHost?, mappings: [PortMapping]) -> String? {
    guard !remote.isEmpty || !local.isEmpty else { return nil }
    if (!remote.isEmpty && remotePort == nil) || (!local.isEmpty && localPort == nil) {
      return "Use ports from 1 to 65535"
    }
    guard let host else { return "Select a host" }
    if let localPort, mappings.contains(where: { $0.local == localPort }) {
      return "Local port \(localPort) is in use"
    }
    if host.local, let localPort, remotePort == localPort {
      return "Choose a different local port"
    }
    return nil
  }
}

struct PortPanel: View {
  let mappings: [PortMapping]
  let hosts: [CompanionHost]
  let currentHost: String?
  let starting: Bool
  @Binding var issue: String?
  let add: @MainActor (CompanionHost, UInt16, UInt16) async -> Void
  let close: (String) -> Void

  private enum Field { case remote, local }
  @State private var selection: String?
  @State private var input = PortInput()
  @State private var hostsVisible = false
  @FocusState private var focused: Field?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var glass: Glass { Glass(scheme) }
  private var spring: Animation? { reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.88) }

  private var host: CompanionHost? {
    if let selection { return hosts.first { $0.id == selection } }
    return hosts.first { $0.id == currentHost } ?? hosts.first
  }
  private var validation: String? { input.validation(host: host, mappings: mappings) }
  private var valid: Bool {
    host != nil && input.remotePort != nil && input.localPort != nil && validation == nil && !starting
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !mappings.isEmpty {
        forwards
        Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline).frame(height: 1)
      }
      HStack(spacing: 4) {
        hostButton
        portField(.remote, prompt: ":remote", text: $input.remote)
        Glyph("arrow-left", size: 10).rotationEffect(.degrees(180)).foregroundStyle(glass.tertiary)
        portField(.local, prompt: input.remotePort.map { ":\($0)" } ?? ":local", text: $input.local)
        IconAction("Add Forward", "plus", side: 28, size: 12, svg: true, action: submit)
          .foregroundStyle(glass.inverted).glassBox(glass.accent).disabled(!valid)
      }.disabled(starting)
      if hostsVisible { hostChoices }
      if let message = issue ?? validation {
        Text(verbatim: message).font(CompanionType.caption.regular).foregroundStyle(glass.error).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
      }
    }.padding(12).frame(width: 344).panelSurface(radius: 16)
      .animation(spring, value: mappings.map(\.id))
      .animation(spring, value: hostsVisible)
      .animation(spring, value: (issue ?? validation) != nil)
      .onChange(of: input) { issue = nil }
      .onChange(of: focused) { if focused != nil { hostsVisible = false } }
  }

  private var forwards: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(mappings) { item in
            PortForwardRow(item: item) { close(item.id) }.id(item.id)
              .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: min(hostsVisible ? 276 : 316, CGFloat(mappings.count) * 40 - 4))
        .onChange(of: mappings) { old, new in
          if let added = new.first(where: { $0.managed && !old.contains($0) }) {
            withAnimation(spring) { proxy.scrollTo(added.id) }
          }
        }
    }
  }

  private var hostButton: some View {
    Button {
      focused = nil
      hostsVisible.toggle()
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: host?.title ?? "Host").font(CompanionType.micro.mono)
          .lineLimit(1).truncationMode(.middle)
        Glyph("chevron-down", size: 10).rotationEffect(.degrees(hostsVisible ? 180 : 0))
      }.foregroundStyle(glass.primary).padding(.horizontal, 8)
        .frame(width: 88, height: 28, alignment: .leading)
        .glassBox(glass.sheetSubtle, stroke: hostsVisible ? glass.focus : glass.subtle, width: 0.75)
        .highlightOnHover()
    }.glassControl().disabled(hosts.isEmpty).help(host?.title ?? "Host")
      .accessibilityLabel("Host").accessibilityValue(host?.title ?? "")
  }

  private var hostChoices: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(hosts) { item in
            ChoiceRow(title: item.title, icon: .host(local: item.local), selected: item.id == host?.id) {
              selection = item.id
              issue = nil
              hostsVisible = false
              focused = .remote
            }.id(item.id)
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: min(140, CGFloat(hosts.count) * 28))
        .onAppear { if let host { proxy.scrollTo(host.id) } }
    }.padding(4).glassBox(glass.sheetSubtle, stroke: glass.subtle)
      .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
  }

  private func portField(_ field: Field, prompt: String, text: Binding<String>) -> some View {
    TextField("", text: text)
      .textFieldStyle(.plain).focusEffectDisabled().tint(glass.accent)
      .font(CompanionType.micro.mono).foregroundStyle(glass.primary)
      .background(alignment: .leading) {
        if text.wrappedValue.isEmpty {
          Text(verbatim: prompt).font(CompanionType.micro.mono).foregroundStyle(glass.tertiary)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .focused($focused, equals: field)
      .accessibilityLabel(field == .remote ? "Remote Port" : "Local Port")
      .onSubmit(submit).padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 28)
      .glassBox(glass.sheetSubtle, stroke: focused == field ? glass.focus : glass.subtle, width: 0.75)
      .contentShape(Rectangle()).onTapGesture { focused = field }
  }

  private func submit() {
    guard valid, let host, let local = input.localPort, let remote = input.remotePort else { return }
    hostsVisible = false
    Task {
      await add(host, local, remote)
      if issue == nil { input = PortInput() }
    }
  }
}

struct PortForwardRow: View {
  let item: PortMapping
  let close: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    HStack(spacing: 4) {
      Text(verbatim: ":\(item.local)").font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(glass.primary)
      Glyph("arrow-left").foregroundStyle(glass.tertiary)
      Text(verbatim: item.target).font(CompanionType.micro.mono).lineLimit(1)
        .truncationMode(.middle).foregroundStyle(glass.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      IconAction("Open", "external-open", size: 12, svg: true) {
        if let url = item.url { NSWorkspace.shared.open(url) }
      }.foregroundStyle(glass.secondary).glassBox(glass.sheet, radius: 4, stroke: glass.subtle)
        .disabled(item.url == nil)
      IconAction("Copy", "copy", size: 12, svg: true) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(item.endpoint, forType: .string)
      }.foregroundStyle(glass.secondary).glassBox(glass.sheet, radius: 4, stroke: glass.subtle)
      IconAction(item.managed ? "Close Forward" : "Managed by Orca", "power-off", size: 12, svg: true) {
        if item.managed { close() }
      }.foregroundStyle(item.managed ? glass.error : glass.secondary)
        .glassBox(
          item.managed ? glass.errorSoft : .clear, radius: 4,
          stroke: item.managed ? .clear : glass.subtle
        )
        .disabled(!item.managed)
        .overlay {
          if !item.managed { Color.clear.contentShape(Rectangle()).help("Managed by Orca") }
        }
    }.padding(.leading, 12).padding(.trailing, 8).frame(height: 36)
      .glassBox(glass.sheetSubtle, stroke: glass.subtle)
  }
}
