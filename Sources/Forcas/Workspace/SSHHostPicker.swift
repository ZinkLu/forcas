import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// Unified Term + creation popover: search hosts or enter a direct SSH target inside the 288 pt shell.
// elyx: blocks/new-task-panel.elyx#sshHostPickerPopover
struct SSHHostPicker: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  /// It was clicked, so its search takes the keyboard.
  let isLocked: Bool
  var maxRows = ChoiceList.limit
  @FocusState private var focused: Bool
  @State private var query = ""
  @State private var cursor: QuickDestination.ID?
  @State private var keyboardPointer: CGPoint?
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  static let width: CGFloat = 288

  private var matches: [QuickDestination] {
    store.quickJump(query.trimmingCharacters(in: .whitespacesAndNewlines), hostsOnly: true)
  }

  private func current(in rows: [QuickDestination]) -> QuickDestination? {
    rows.first { $0.id == cursor } ?? rows.first
  }

  /// Header, search, rules, footer, CTA, padding and spacing around the host list.
  static func height(rows: Int, limit: Int = ChoiceList.limit) -> CGFloat {
    184 + listHeight(rows: rows, limit: limit)
  }

  static func listHeight(rows: Int, limit: Int = ChoiceList.limit) -> CGFloat {
    guard rows > 0 else { return 28 }
    return CGFloat(min(rows, limit)) * 36 - 4
  }

  var body: some View {
    let rows = matches
    let active = current(in: rows)
    let host = store.hosts.first { .start($0.id) == active?.id }
    let isSSHDirect: Bool = {
      if case .ssh? = active?.id { return true }
      return false
    }()
    VStack(spacing: 8) {
      header
      PanelRule()
      search
      list(rows: rows, active: active)
      PanelRule()
      HStack(spacing: 8) {
        Text(verbatim: "\(rows.count { $0.isHost }) of \(store.hosts.count) hosts").fixedSize()
        Text(verbatim: Self.preview(active, host: host)).font(CompanionType.micro.mono)
          .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .trailing)
      }.font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        .padding(.horizontal, 4).frame(height: 16)
      ActionButton(title: isSSHDirect ? "Connect" : "Open Terminal", showsReturn: active != nil) {
        if let active { ui.navigate(active) }
      }
      .disabled(active == nil)
    }.padding(12).frame(width: Self.width).panelSurface(radius: 16)
      .onAppear { installKeys() }
      .onChange(of: isLocked, initial: true) { _, locked in if locked && runtime { focused = true } }
      .onChange(of: focused) { _, now in if now { ui.hover.lock() } }
      .onChange(of: query) { cursor = nil }
      .task { if runtime { await store.refreshHosts() } }
  }

  private var header: some View {
    let total = store.hosts.count
    return HStack(spacing: 8) {
      Glyph("terminal").foregroundStyle(glass.secondary)
      Text("New Terminal")
        .font(CompanionType.label.medium)
        .foregroundStyle(glass.primary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(verbatim: total == 1 ? "1 host" : "\(total) hosts")
        .font(CompanionType.micro.regular)
        .foregroundStyle(glass.inkGlassCaption)
        .padding(.horizontal, 6)
        .frame(height: 16)
        .background(glass.hover, in: Capsule(style: .continuous))
        .fixedSize()
    }
    .padding(.horizontal, 4)
    .frame(height: 28)
  }

  private var search: some View {
    HStack(spacing: 8) {
      Glyph("search").foregroundStyle(glass.secondary)
      TextField("", text: $query, prompt: Text("Host or user@host").foregroundColor(glass.secondary))
        .glassInput()
        .font(CompanionType.caption.regular).foregroundStyle(glass.primary).autocorrectionDisabled()
        .focused($focused).accessibilityLabel("Host")
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Glyph("x-close").foregroundStyle(glass.secondary).frame(width: 20, height: 20)
            .highlightOnHover(radius: 4)
        }.glassControl().accessibilityLabel("Clear")
      } else {
        Button {
          ui.hover.cancelLaunch()
        } label: {
          Text("Esc").font(CompanionType.micro.medium).foregroundStyle(glass.inkOnGlass)
            .frame(width: 26, height: 16).glassBox(glass.sheetSubtle, radius: 4, stroke: glass.subtle)
        }.glassControl().accessibilityLabel("Close")
      }
    }.padding(.horizontal, 8).frame(height: 28).background { FieldSurface(isActive: focused) }
      .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { focused = true })
  }

  @ViewBuilder
  private func list(rows: [QuickDestination], active: QuickDestination?) -> some View {
    if rows.isEmpty {
      MenuRow(title: "No matching hosts", isEnabled: false)
        .frame(height: Self.listHeight(rows: 0, limit: maxRows))
    } else {
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(rows) { item in row(item, isActive: item.id == active?.id).id(item.id) }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: Self.listHeight(rows: rows.count, limit: maxRows))
          .onChange(of: cursor) { _, next in
            if keyboardPointer != nil, let next { reader.scrollTo(next) }
          }
      }
    }
  }

  private func row(_ item: QuickDestination, isActive: Bool) -> some View {
    let host = store.hosts.first { .start($0.id) == item.id }
    let isLocal = host?.local == true
    let kind =
      host?.connected == false
      ? "Offline" : isLocal ? "This Mac" : host?.isSSH == false ? "Orca" : "SSH"
    let type = CompanionType.caption
    return Button {
      ui.navigate(item)
    } label: {
      HStack(spacing: 8) {
        IdentityGlyph(icon: item.icon)
        Text(verbatim: item.title)
          .font(isLocal ? isActive ? type.medium : type.regular : isActive ? type.monoBold : type.mono)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: isActive ? kind + "  ↩" : kind).font(CompanionType.micro.regular)
          .foregroundStyle(isActive ? glass.inkOnGlass : glass.secondary).fixedSize()
      }.foregroundStyle(isActive ? glass.primary : glass.secondary)
        .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
        .rowSurface(selected: isActive, hovered: false, inPanel: true)
    }.glassControl()
      .onContinuousHover(coordinateSpace: .global) { phase in
        guard case .active = phase, keyboardPointer != NSEvent.mouseLocation, cursor != item.id else {
          return
        }
        keyboardPointer = nil
        cursor = item.id
      }
  }

  private func installKeys() {
    ui.onNavigate = { step in
      let rows = matches
      guard let active = current(in: rows), let index = rows.firstIndex(of: active) else { return }
      keyboardPointer = NSEvent.mouseLocation
      cursor = rows[(index + step + rows.count) % rows.count].id
    }
    ui.onConfirm = { if let active = current(in: matches) { ui.navigate(active) } }
    ui.onBack = {
      guard !query.isEmpty else { return false }
      query = ""
      return true
    }
  }

  /// Where the terminal really goes, because a name can hide that. Else what can be typed here too.
  static func preview(_ active: QuickDestination?, host: CompanionHost?) -> String {
    if let active, case .ssh(let address) = active.id { return address }
    if let host, host.isSSH {
      if let alias = host.sshAlias, alias.contains("@") { return alias }
      if let name = host.hostname, !name.isEmpty, name != host.title { return name }
    }
    return "user@host"
  }
}

private extension QuickDestination {
  var isHost: Bool { if case .start = id { true } else { false } }
}
