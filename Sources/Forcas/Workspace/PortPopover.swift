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
      return "Use 1 to 65535"
    }
    guard let host else { return "Choose a host" }
    if let localPort, mappings.contains(where: { $0.local == localPort }) {
      return "\(localPort) is in use on this Mac"
    }
    if host.local, let localPort, remotePort == localPort {
      return "Choose another local port"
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

/// Every forward, and a line that turns into a field for one more.
// elyx: blocks/ports-popover.elyx#portsPopover
struct PortPanel: View {
  static let width: CGFloat = 240
  static let limit = 7

  let mappings: [PortMapping]
  let hosts: [CompanionHost]
  let currentHost: String?
  let starting: Bool
  @Binding var issue: String?
  /// Set while its panel is open in the window. Escape and Return then belong to the field.
  var ui: CompanionUI?
  let add: @MainActor (CompanionHost, UInt16, UInt16) async -> Void
  let close: (String) -> Void

  private enum Field { case remote, local }
  private static let addLine = "add"
  @State private var isAdding = false
  @State private var selection: String?
  @State private var input = PortInput()
  @State private var hostsVisible = false
  @State private var addHovered = false
  @State private var cursor = ListCursor<String>()
  @FocusState private var focused: Field?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var spring: Animation? { reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.88) }

  private var host: CompanionHost? {
    if let selection { return hosts.first { $0.id == selection } }
    return hosts.first { $0.id == currentHost } ?? hosts.first
  }
  private var validation: String? { input.validation(host: host, mappings: mappings) }
  /// The free port that takes the place of a taken one. Return accepts it.
  private var suggestion: UInt16? {
    input.local.isEmpty ? input.suggestion(host: host, mappings: mappings) : nil
  }
  private var localPort: UInt16? { suggestion ?? input.localPort }
  private var isValid: Bool {
    host != nil && input.remotePort != nil && localPort != nil && !starting
      && (validation == nil || suggestion != nil)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !mappings.isEmpty {
        forwards
        PanelRule()
      }
      if starting {
        PortStartingRow(port: localPort)
      } else if isAdding {
        entry
        if hostsVisible { hostChoices }
      } else {
        addRow
      }
      if let message = issue ?? (isAdding && !starting ? validation : nil) {
        Text(verbatim: message).font(CompanionType.caption.regular).foregroundStyle(glass.error).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.bottom, 4)
      }
    }.padding(8).frame(width: Self.width).panelSurface(radius: 16)
      .animation(spring, value: mappings.map(\.id))
      .animation(spring, value: hostsVisible)
      .animation(spring, value: (issue ?? validation) != nil)
      .onChange(of: input) { issue = nil }
      .onChange(of: focused) { if focused != nil { hostsVisible = false } }
      .onAppear { installKeys() }
      .onChange(of: isAdding) { installKeys() }
      .onChange(of: mappings) { installKeys() }
      .onDisappear {
        guard ui?.overlay == .ports else { return }
        ui?.onEscape = nil
        ui?.onNavigate = nil
        ui?.onConfirm = nil
      }
  }

  /// The arrows and Return choose a line. While a port is typed in, they belong to its field.
  private func installKeys() {
    guard let ui else { return }
    ui.onEscape = { stepBack() }
    guard !isAdding else {
      ui.onNavigate = nil
      ui.onConfirm = nil
      return
    }
    ui.onNavigate = { cursor.move($0, in: mappings.map(\.id) + [Self.addLine]) }
    ui.onConfirm = {
      if cursor.id == Self.addLine {
        begin()
      } else if let url = mappings.first(where: { $0.id == cursor.id })?.url {
        NSWorkspace.shared.open(url)
      }
    }
  }

  private var forwards: some View {
    ScrollViewReader { proxy in
      FadingScroll(axis: .vertical, leading: 0, trailing: 24) {
        VStack(spacing: 4) {
          ForEach(mappings) { item in
            PortForwardRow(item: item, isActive: cursor.id == item.id) { close(item.id) }.id(item.id)
              .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
          }
        }
      }.frame(height: CGFloat(min(Self.limit, mappings.count)) * 32 - 4)
        .onChange(of: mappings) { old, new in
          if let added = new.first(where: { $0.managed && !old.contains($0) }) {
            withAnimation(spring) { proxy.scrollTo(added.id) }
          }
        }
    }
  }

  // elyx: blocks/ports-popover.elyx#portsPopover.add
  private var addRow: some View {
    Button(action: begin) {
      HStack(spacing: 8) {
        Glyph("plus").foregroundStyle(glass.secondary)
        Text("Forward Port").font(CompanionType.label.regular).foregroundStyle(glass.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 8).dropdownRow(isActive: addHovered || cursor.id == Self.addLine)
    }.glassControl().disabled(hosts.isEmpty).onHover { addHovered = $0 }
      .help("Forward a port from this session’s host")
  }

  // elyx: blocks/ports-popover.elyx#portsAdding.entry
  private var entry: some View {
    HStack(spacing: 0) {
      hostButton
      Rectangle().fill(glass.borderDropSlot).frame(width: CompanionLayout.hairline, height: 12)
      HStack(spacing: 4) {
        portField(.remote, prompt: "Port", text: $input.remote)
        if suggestion != nil || !input.local.isEmpty {
          Glyph("arrow-left").rotationEffect(.degrees(180)).foregroundStyle(glass.tertiary)
          portField(.local, prompt: suggestion.map(String.init) ?? "Local", text: $input.local)
        }
      }.padding(.horizontal, 8)
      Button(action: submit) {
        Glyph("send-up").foregroundStyle(glass.inverted).frame(width: 20, height: 20)
          .background(glass.inkButton, in: Circle()).frame(width: 24, height: 28)
      }.glassControl().disabled(!isValid).help("Forward").accessibilityLabel("Forward")
    }.frame(height: 28)
      .background {
        FieldSurface(isActive: focused != nil, isWrong: validation != nil && suggestion == nil)
      }
      .onAppear { focused = .remote }
  }

  private var hostButton: some View {
    Button {
      focused = nil
      hostsVisible.toggle()
    } label: {
      HStack(spacing: 4) {
        TagWidth(limit: 80) {
          Text(verbatim: host?.title ?? "Host").font(CompanionType.label.regular)
            .lineLimit(1).truncationMode(.tail)
        }.layoutPriority(1)
        Glyph("chevron-down").foregroundStyle(hostsVisible ? glass.primary : glass.tertiary)
          .rotationEffect(.degrees(hostsVisible ? 180 : 0))
      }.foregroundStyle(hostsVisible ? glass.primary : glass.secondary)
        .padding(.leading, 8).padding(.trailing, 4).frame(height: 28)
    }.glassControl().help(host?.title ?? "Host")
      .accessibilityLabel("Host").accessibilityValue(host?.title ?? "")
  }

  // elyx: blocks/ports-popover.elyx#portsChooseHost.hosts
  private var hostChoices: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 4) {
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
        .frame(height: min(156, CGFloat(hosts.count) * 32 - 4))
        .onAppear { if let host { proxy.scrollTo(host.id) } }
    }.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
  }

  private func portField(_ field: Field, prompt: String, text: Binding<String>) -> some View {
    TextField("", text: text)
      .textFieldStyle(.plain).focusEffectDisabled().tint(glass.accent)
      .font(CompanionType.label.medium).foregroundStyle(glass.primary)
      .background(alignment: .leading) {
        if text.wrappedValue.isEmpty {
          Text(verbatim: prompt).font(CompanionType.label.regular)
            .foregroundStyle(field == .local && suggestion != nil ? glass.primary : glass.tertiary)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .focused($focused, equals: field)
      .accessibilityLabel(field == .remote ? "Remote Port" : "Local Port")
      .onSubmit(submit).frame(maxWidth: .infinity).frame(height: 28)
      .contentShape(Rectangle()).onTapGesture { focused = field }
  }

  private func begin() {
    issue = nil
    isAdding = true
  }

  /// Escape closes the hosts, then the field, and only then the panel.
  private func stepBack() -> Bool {
    if hostsVisible {
      hostsVisible = false
      focused = .remote
      return true
    }
    guard isAdding, !starting else { return false }
    isAdding = false
    input = PortInput()
    issue = nil
    return true
  }

  private func submit() {
    guard isValid, let host, let local = localPort, let remote = input.remotePort else { return }
    hostsVisible = false
    Task {
      await add(host, local, remote)
      guard issue == nil else { return }
      input = PortInput()
      isAdding = false
    }
  }
}

// elyx: blocks/ports-popover.elyx#hostItem
private struct PortHostRow: View {
  let host: CompanionHost
  let isChosen: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        IdentityGlyph(icon: .host(local: host.local)).foregroundStyle(glass.secondary)
        Text(verbatim: host.title).font(CompanionType.label.regular).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        if isChosen { Glyph("check").foregroundStyle(glass.primary) }
      }.padding(.horizontal, 8).dropdownRow(isActive: hovered)
    }.glassControl().onHover { hovered = $0 }
      .accessibilityAddTraits(isChosen ? .isSelected : [])
  }
}

// elyx: blocks/ports-popover.elyx#portItemStarting
private struct PortStartingRow: View {
  let port: UInt16?
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: port.map(String.init) ?? "").font(CompanionType.label.medium)
        .foregroundStyle(glass.primary).frame(minWidth: 36, alignment: .leading)
      Text("Starting…").font(CompanionType.label.regular).foregroundStyle(glass.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      ActivityDot(.working)
    }.padding(.horizontal, 8).frame(height: 28)
  }
}

/// One forward. Copy and Close show up under the pointer, and Orca's own forwards can't be closed here.
// elyx: blocks/ports-popover.elyx#portItem
struct PortForwardRow: View {
  let item: PortMapping
  /// The arrow keys are on it.
  var isActive = false
  let close: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  /// The host, with the port there when it is another one.
  static func service(of item: PortMapping) -> String {
    item.local == item.remote ? item.host : item.target
  }

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: String(item.local)).font(CompanionType.label.medium)
        .foregroundStyle(glass.primary).fixedSize().frame(minWidth: 36, alignment: .leading)
      Text(verbatim: Self.service(of: item)).font(CompanionType.label.regular).lineLimit(1)
        .truncationMode(.tail).foregroundStyle(glass.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 0) {
        if hovered {
          IconAction("Copy URL", "copy", size: 12, svg: true) {
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(item.url?.absoluteString ?? item.endpoint, forType: .string)
          }
          if item.managed { IconAction("Close Port", "x-close", size: 12, svg: true, action: close) }
        }
        IconAction("Open in Browser", "external-open", size: 12, svg: true) {
          if let url = item.url { NSWorkspace.shared.open(url) }
        }.foregroundStyle(hovered ? glass.primary : glass.tertiary).disabled(item.url == nil)
      }.foregroundStyle(glass.secondary)
    }.padding(.leading, 8).padding(.trailing, 4).dropdownRow(isActive: hovered || isActive)
      .onHover { hovered = $0 }.help(item.target)
      .accessibilityElement(children: .contain).accessibilityLabel(item.target)
  }
}
