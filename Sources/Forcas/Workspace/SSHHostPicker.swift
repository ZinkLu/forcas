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

  private var results: (rows: [QuickDestination], total: Int) {
    QuickDestination.hostPicker(query.trimmingCharacters(in: .whitespacesAndNewlines), hosts: store.hosts)
  }

  private func current(in rows: [QuickDestination]) -> QuickDestination? {
    guard let cursor else { return rows.first }
    // A refresh may promote a newly connected pairing above the selected SSH alias.
    return rows.first { $0.id == cursor || $0.hostChoices.contains { .start($0.id) == cursor } } ?? rows.first
  }

  /// The search, two rules and the footer around the list.
  static func height(rows: Int) -> CGFloat { 88 + listHeight(rows: rows) }
  static func listHeight(rows: Int) -> CGFloat {
    max(0, CGFloat(min(rows, ChoiceList.limit)) * 36 - 4)
  }

  var body: some View {
    let (rows, total) = results
    let active = current(in: rows)
    VStack(spacing: 4) {
      search
      PanelRule()
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(rows) { item in
              HostPickerRow(ui: ui, item: item, isActive: item.id == active?.id)
                .onHover { if $0 { cursor = item.id } }.id(item.id)
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: Self.listHeight(rows: rows.count))
          .onChange(of: cursor) { _, next in if let next { reader.scrollTo(next) } }
      }
      PanelRule()
      HStack(spacing: 8) {
        Text(verbatim: "\(rows.count { $0.isHost }) of \(total) hosts").fixedSize()
        Text(verbatim: Self.preview(active, host: active?.hostChoices.first)).font(CompanionType.micro.mono)
          .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .trailing)
      }.font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        .padding(.horizontal, 8).frame(height: 16)
    }.padding(8).frame(width: 256).panelSurface(radius: 16)
      .onAppear {
        ui.onNavigate = { step in
          let rows = results.rows
          guard let active = current(in: rows), let index = rows.firstIndex(of: active) else { return }
          cursor = rows[(index + step + rows.count) % rows.count].id
        }
        ui.onConfirm = { if let active = current(in: results.rows) { ui.navigate(active) } }
      }
      .onChange(of: isLocked, initial: true) { _, locked in if locked && runtime { focused = true } }
      .onChange(of: focused) { _, now in if now { ui.hover.lock() } }
      .onChange(of: query) {
        cursor = nil
        ui.choices.close()
      }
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

  /// Where the terminal really goes, because a name can hide that. Else what can be typed here too.
  static func preview(_ active: QuickDestination?, host: CompanionHost?) -> String {
    if let active, case .ssh(let address) = active.id { return address }
    if let host, host.isSSH {
      if let alias = host.sshAlias, alias.contains("@") { return alias }
      if let name = host.hostname, !name.isEmpty, name != host.title { return name }
    }
    return "user@host"
  }

  static func connections(
    for item: QuickDestination, in hosts: [CompanionHost], open: @escaping @MainActor (String) -> Void
  ) -> [ChoiceItem] {
    let routes = item.hostChoices.map { host in
      let kind = host.sshAlias != nil ? "SSH" : host.isSSH ? "Orca SSH" : "Orca"
      let source = hosts.first { $0.id == host.source }
      return (host: host, kind: kind, note: host.hostname ?? host.sshAlias ?? source?.title ?? host.title)
    }
    return routes.map { host, kind, note in
      // Only show IDs if the connection type and address or source still look identical.
      let same = routes.filter { $0.kind == kind && $0.note == note }
      let sameSource = same.allSatisfy { $0.host.source == host.source }
      let identity = sameSource && host.executionHost != "local" ? host.executionHost : host.id
      return ChoiceItem(
        id: host.id, title: kind, note: same.count > 1 ? identity : note, isNoteMono: true,
        isSelected: item.id == .start(host.id)
      ) { open(host.id) }
    }
  }
}

/// The name and Return open the preferred connection. The disclosure keeps other routes explicit.
private struct HostPickerRow: View {
  let ui: CompanionUI
  let item: QuickDestination
  let isActive: Bool
  @State private var box: CGRect = .zero
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let host = item.hostChoices.first
    let isLocal = host?.local == true
    let kind =
      host?.isOffline == true ? "Offline" : isLocal ? "This Mac" : host?.isSSH == false ? "Orca" : "SSH"
    let type = CompanionType.caption
    let menu = "host." + (host?.id ?? item.title)
    HStack(spacing: 0) {
      Button {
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
      }.glassControl()
      if item.hostChoices.count > 1 {
        let open = ui.choices.active == menu
        RowButton("Choose Connection", "chevron-down", active: open, tint: glass.secondary) {
          if open {
            ui.choices.close()
          } else {
            ui.choices.open(menu, at: box) {
              SSHHostPicker.connections(for: item, in: ui.store.hosts) { ui.create(.host($0)) }
            }
          }
        }.padding(.trailing, 4)
      }
    }.rowSurface(selected: isActive, hovered: false, inPanel: true)
      .frameInCompanion {
        box = $0
        ui.choices.move(menu, to: $0)
      }
      .onChange(of: item.hostChoices) { ui.choices.close(menu) }
      .onDisappear { ui.choices.close(menu) }
  }
}

private extension QuickDestination {
  var isHost: Bool { if case .start = id { true } else { false } }
}
