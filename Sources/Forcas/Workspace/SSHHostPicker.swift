import ForcasChatUI
import ForcasCore
import SwiftUI

/// Every host a terminal can open on, with a search.
// elyx: blocks/new-task-panel.elyx#sshHostPickerPopover
struct SSHHostPicker: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  /// It was clicked, so its search takes the keyboard.
  let isLocked: Bool
  @FocusState private var focused: Bool
  @State private var query = ""
  @State private var cursor: QuickDestination.ID?
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  private var matches: [QuickDestination] {
    store.quickJump(query.trimmingCharacters(in: .whitespacesAndNewlines), hostsOnly: true)
  }

  private func current(in rows: [QuickDestination]) -> QuickDestination? {
    rows.first { $0.id == cursor } ?? rows.first
  }

  /// The search, two rules and the footer around the list.
  static func height(rows: Int) -> CGFloat { 88 + listHeight(rows: rows) }
  static func listHeight(rows: Int) -> CGFloat {
    max(0, CGFloat(min(rows, ChoiceList.limit)) * 36 - 4)
  }

  var body: some View {
    let rows = matches
    let active = current(in: rows)
    let host = store.hosts.first { .start($0.id) == active?.id }
    VStack(spacing: 4) {
      search
      PanelRule()
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(rows) { item in row(item, isActive: item.id == active?.id).id(item.id) }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: Self.listHeight(rows: rows.count))
          .onChange(of: cursor) { _, next in if let next { reader.scrollTo(next) } }
      }
      PanelRule()
      HStack(spacing: 8) {
        Text(verbatim: "\(rows.count { $0.isHost }) of \(store.hosts.count) hosts").fixedSize()
        Text(verbatim: Self.preview(active, host: host)).font(CompanionType.micro.mono)
          .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .trailing)
      }.font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        .padding(.horizontal, 8).frame(height: 16)
    }.padding(8).frame(width: 256).panelSurface(radius: 16)
      .onAppear {
        ui.onNavigate = { step in
          let rows = matches
          guard let active = current(in: rows), let index = rows.firstIndex(of: active) else { return }
          cursor = rows[(index + step + rows.count) % rows.count].id
        }
        ui.onConfirm = { if let active = current(in: matches) { ui.navigate(active) } }
      }
      .onChange(of: isLocked, initial: true) { _, locked in if locked && runtime { focused = true } }
      .onChange(of: focused) { _, now in if now { ui.hover.lock() } }
      .onChange(of: query) { cursor = nil }
      .task { if runtime { await store.refreshHosts() } }
  }

  private var search: some View {
    HStack(spacing: 8) {
      Glyph("search").foregroundStyle(glass.secondary)
      TextField("", text: $query, prompt: Text("Host").foregroundColor(glass.secondary)).glassInput()
        .font(CompanionType.caption.regular).foregroundStyle(glass.primary).autocorrectionDisabled()
        .focused($focused).accessibilityLabel("Host")
      Button {
        ui.hover.cancelLaunch()
      } label: {
        Text("Esc").font(CompanionType.micro.medium).foregroundStyle(glass.inkOnGlass)
          .frame(width: 26, height: 16).glassBox(glass.sheetSubtle, radius: 4, stroke: glass.subtle)
      }.glassControl().accessibilityLabel("Close")
    }.padding(.horizontal, 8).frame(height: 32).background { FieldSurface(isActive: focused) }
      .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { focused = true })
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
    }.glassControl().onHover { if $0 { cursor = item.id } }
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
