import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct PortPopover: View {
  let ui: CompanionUI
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
      currentHost: store.hosts.contains { $0.id == selectedHost } ? selectedHost : store.source?.id,
      starting: center.starting, issue: $center.issue, ui: ui,
      add: { host, local, remote in
        await center.add(host: host, local: local, remote: remote, directory: store.directory)
      },
      close: { id in Task { await center.close(id) } }
    ).task { if runtime { await center.refresh() } }
  }
}

struct PortInput: Equatable {
  var remote = ""
  /// Empty while it is the same as the remote one.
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

  /// The next local port that nothing here uses, for a remote one whose own number is taken.
  func suggestion(host: CompanionHost?, mappings: [PortMapping]) -> UInt16? {
    guard let port = remotePort, let host else { return nil }
    let taken = Set(mappings.map(\.local))
    guard host.local || taken.contains(port) else { return nil }
    return (1...100).lazy.compactMap { UInt16(exactly: Int(port) + $0) }.first { !taken.contains($0) }
  }
}

/// Active forwards and an inline host/port form. Empty local port reuses the remote port.
// elyx: blocks/ports-popover.elyx#portsPopover
struct PortPanel: View {
  static let width: CGFloat = 344

  let mappings: [PortMapping]
  let hosts: [CompanionHost]
  let currentHost: String?
  let starting: Bool
  @Binding var issue: String?
  /// Set while its panel is open in the window. Escape closes the host list before the panel.
  var ui: CompanionUI?
  let add: @MainActor (CompanionHost, UInt16, UInt16) async -> Void
  let close: (String) -> Void

  private enum Field { case remote, local }
  @State private var selection: String?
  @State private var input = PortInput()
  @State private var hostsVisible = false
  @FocusState private var focused: Field?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        PanelRule()
      }
      addRow
      if hostsVisible { hostChoices }
      if let message = issue ?? validation {
        Text(verbatim: message).font(CompanionType.caption.regular).foregroundStyle(glass.error).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }.padding(12).frame(width: Self.width).panelSurface(radius: 16)
      .animation(spring, value: mappings.map(\.id))
      .animation(spring, value: hostsVisible)
      .animation(spring, value: (issue ?? validation) != nil)
      .onChange(of: input) { issue = nil }
      .onChange(of: focused) { if focused != nil { hostsVisible = false } }
      .onAppear { installKeys() }
      .onDisappear {
        guard ui?.overlay == .ports else { return }
        ui?.onEscape = nil
      }
  }

  private func installKeys() {
    guard let ui else { return }
    ui.onEscape = {
      guard hostsVisible else { return false }
      hostsVisible = false
      focused = .remote
      return true
    }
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

  private var addRow: some View {
    HStack(spacing: 4) {
      hostButton
      portField(.remote, prompt: ":remote", text: $input.remote)
      Glyph("arrow-left", size: 12).rotationEffect(.degrees(180)).foregroundStyle(glass.secondary)
      portField(.local, prompt: input.remotePort.map { ":\($0)" } ?? ":local", text: $input.local)
      addButton
    }.disabled(starting).opacity(starting ? 0.45 : 1)
  }

  private var hostButton: some View {
    Button {
      focused = nil
      hostsVisible.toggle()
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: host?.title ?? "Host").font(CompanionType.micro.mono)
          .lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        Glyph("chevron-down", size: 12)
          .foregroundStyle(hostsVisible ? glass.primary : glass.secondary)
          .rotationEffect(.degrees(hostsVisible ? 180 : 0))
      }.foregroundStyle(glass.primary).padding(.horizontal, 8)
        .frame(width: 88, height: 28)
        .background { FieldSurface(isActive: hostsVisible) }
        .highlightOnHover(radius: 8)
    }.glassControl(disabled: starting ? 1 : 0.45).disabled(hosts.isEmpty)
      .help(host?.title ?? "Host")
      .accessibilityLabel("Host").accessibilityValue(host?.title ?? "")
  }

  private var addButton: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    return Button(action: submit) {
      Glyph("plus", size: 12).foregroundStyle(glass.inverted)
        .frame(width: 28, height: 28)
        .controlLens(shape, fill: glass.inkButton, edge: glass.glassEdge)
        .contentShape(shape)
    }.glassControl(disabled: starting ? 1 : 0.45).disabled(!valid)
      .help("Add Forward").accessibilityLabel("Add Forward")
  }

  private var hostChoices: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(hosts) { item in
            PortHostRow(host: item, isChosen: item.id == host?.id) {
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
    }.padding(4).glassBox(glass.sheetSubtle, radius: 8, stroke: glass.subtle)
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
      .background { FieldSurface(isActive: focused == field) }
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

private struct PortHostRow: View {
  let host: CompanionHost
  let isChosen: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        IdentityGlyph(icon: .host(local: host.local), size: 12).foregroundStyle(glass.secondary)
        Text(verbatim: host.title)
          .font(isChosen ? CompanionType.caption.medium : CompanionType.caption.regular)
          .foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        if isChosen { Glyph("check", size: 12).foregroundStyle(glass.primary) }
      }.padding(.horizontal, 8).frame(height: 28)
        .glassBox(isChosen ? glass.groupInset : hovered ? glass.hover : .clear, radius: 4)
        .contentShape(Rectangle())
    }.glassControl().onHover { hovered = $0 }
      .accessibilityAddTraits(isChosen ? .isSelected : [])
  }
}

/// One active forward card with always-visible Open, Copy, and Close/Managed actions.
// elyx: blocks/ports-popover.elyx#portsPopover.activeList.row4187
struct PortForwardRow: View {
  let item: PortMapping
  let close: () -> Void
  @Environment(\.glassPalette) private var glass

  /// The host, with the port there when it is another one.
  static func service(of item: PortMapping) -> String {
    item.local == item.remote ? item.host : item.target
  }

  var body: some View {
    HStack(spacing: 4) {
      Text(verbatim: ":\(item.local)").font(CompanionType.caption.monoBold)
        .foregroundStyle(glass.primary).fixedSize()
      Glyph("arrow-left", size: 12).foregroundStyle(glass.secondary)
      Text(verbatim: item.target).font(CompanionType.micro.mono).lineLimit(1)
        .truncationMode(.tail).foregroundStyle(glass.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 4) {
        PortRowButton("Open", icon: "external-open", enabled: item.url != nil, kind: .neutral) {
          if let url = item.url { NSWorkspace.shared.open(url) }
        }
        PortRowButton("Copy", icon: "copy", enabled: true, kind: .neutral) {
          let board = NSPasteboard.general
          board.clearContents()
          board.setString(item.endpoint, forType: .string)
        }
        PortRowButton(
          item.managed ? "Close Forward" : "Managed by Orca", icon: "power-off",
          enabled: item.managed, kind: item.managed ? .destructive : .disabledOutline
        ) {
          if item.managed { close() }
        }
      }
    }.padding(.leading, 12).padding(.trailing, 8).frame(height: 36)
      .glassBox(glass.sheetSubtle, radius: 8, stroke: glass.subtle)
      .accessibilityElement(children: .contain).accessibilityLabel(item.target)
  }
}

private struct PortRowButton: View {
  enum Kind { case neutral, destructive, disabledOutline }

  let label: String
  let icon: String
  let enabled: Bool
  let kind: Kind
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  init(_ label: String, icon: String, enabled: Bool, kind: Kind, action: @escaping () -> Void) {
    self.label = label
    self.icon = icon
    self.enabled = enabled
    self.kind = kind
    self.action = action
  }

  private var fill: Color {
    switch kind {
    case .neutral: hovered && enabled ? glass.sheetHover : glass.sheet
    case .destructive: glass.errorSoft
    case .disabledOutline: .clear
    }
  }

  private var stroke: Color {
    switch kind {
    case .neutral, .disabledOutline: glass.strong
    case .destructive: glass.increased ? glass.error : .clear
    }
  }

  private var foreground: Color {
    switch kind {
    case .neutral: hovered && enabled ? glass.primary : glass.secondary
    case .destructive: glass.error
    case .disabledOutline: glass.disabled
    }
  }

  var body: some View {
    let borderWidth: CGFloat = glass.increased ? 1 : CompanionLayout.hairline
    Button(action: action) {
      Glyph(icon, size: 12).foregroundStyle(foreground)
        .frame(width: 24, height: 24)
        .glassBox(fill, radius: 4, stroke: stroke, width: borderWidth)
        .overlay {
          if kind == .destructive, hovered, enabled {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(glass.hover)
              .allowsHitTesting(false)
          }
        }
        .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }.glassControl(disabled: kind == .disabledOutline ? 1 : 0.45)
      .disabled(!enabled)
      .onHover { hovered = $0 }
      .help(label)
      .accessibilityLabel(label)
      .overlay {
        if !enabled { Color.clear.contentShape(Rectangle()).help(label) }
      }
  }
}
