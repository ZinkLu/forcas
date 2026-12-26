import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Inline pill strip for choosing a model's reasoning effort without opening an extra dropdown.
// elyx: blocks/new-task-panel.elyx#effortStrip
struct EffortStrip: View {
  let pick: AgentPick
  @Namespace private var track
  @State private var hovered: String?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    if !pick.takesEffort {
      placeholder("—")
    } else if pick.efforts.isEmpty {
      placeholder(pick.isLoadingModels ? "Loading…" : pick.effortLabel)
    } else {
      ViewThatFits(in: .horizontal) {
        row(stretch: true)
        ScrollView(.horizontal) { row(stretch: false).fixedSize() }
          .scrollIndicators(.never, axes: [.vertical, .horizontal])
      }
      .padding(4)
      .frame(maxWidth: .infinity)
      .frame(height: 28)
      .background(glass.track, in: Capsule(style: .continuous))
      .overlay {
        Capsule(style: .continuous)
          .strokeBorder(glass.hairline, lineWidth: CompanionLayout.hairline)
          .allowsHitTesting(false)
      }
      .animation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: pick.effort)
    }
  }

  private func row(stretch: Bool) -> some View {
    HStack(spacing: 0) {
      ForEach(pick.efforts) { effort in
        let isOn = effort.id == pick.effort
        Button {
          pick.choose(effort: effort.id)
        } label: {
          Text(verbatim: effort.label)
            .font(isOn ? CompanionType.caption.medium : CompanionType.caption.regular)
            .lineLimit(1)
            .foregroundStyle(isOn ? glass.primary : glass.secondary)
            .padding(.horizontal, stretch ? 4 : 8)
            .frame(maxWidth: stretch ? .infinity : nil, minHeight: 20, maxHeight: 20)
            .background {
              if isOn {
                ControlLens(shape: Capsule(style: .continuous), fill: glass.thumb, edge: glass.glassEdge)
                  .matchedGeometryEffect(id: "effortThumb", in: track)
              } else if hovered == effort.id {
                Capsule(style: .continuous).fill(glass.hover)
              }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .glassControl()
        .onHover { inside in
          if inside { hovered = effort.id } else if hovered == effort.id { hovered = nil }
        }
        .accessibilityLabel("Effort \(effort.label)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
      }
    }
  }

  private func placeholder(_ label: String) -> some View {
    HStack(spacing: 8) {
      Text(verbatim: label)
        .font(CompanionType.caption.regular)
        .foregroundStyle(glass.primary)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8)
    .frame(height: 28)
    .background { FieldSurface() }
    .opacity(0.45)
  }
}

/// Unified 2x2 quick-pick Agent grid shared across Bots, Projects, and row + popovers.
/// Slot 4 always opens the redesigned `AgentPickerModal`.
// elyx: blocks/new-task-panel.elyx#launchPanel.agentGrid
struct AgentQuickGrid: View {
  let pick: AgentPick
  let onOpenPicker: () -> Void
  @State private var hovered: String?
  @Environment(\.glassPalette) private var glass

  private enum Slot: Identifiable {
    case defaultAgent
    case agent(LaunchAgent)
    case allAgents

    var id: String {
      switch self {
      case .defaultAgent: "default"
      case .agent(let item): "agent:\(item.id)"
      case .allAgents: "all-agents"
      }
    }
  }

  private var slots: [Slot] {
    let limit = pick.allowsDefault ? 2 : 3
    var items: [Slot] = []
    if pick.allowsDefault { items.append(.defaultAgent) }
    items += pick.quickSlots(limit: limit).map { .agent($0) }
    items.append(.allAgents)
    return items
  }

  var body: some View {
    let cells = slots
    VStack(spacing: 4) {
      ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { index in
        HStack(spacing: 4) {
          cell(cells[index])
          if index + 1 < cells.count {
            cell(cells[index + 1])
          } else {
            Color.clear.frame(maxWidth: .infinity).frame(height: 28)
          }
        }
      }
    }
  }

  @ViewBuilder private func cell(_ slot: Slot) -> some View {
    switch slot {
    case .defaultAgent:
      let isActive = pick.agent == nil
      button(
        id: slot.id, title: "Default", icon: .asset("bot"), tint: glass.secondary, isActive: isActive,
        isEnabled: true, note: nil, mark: nil, help: "Use host default Agent"
      ) { pick.choose(agent: nil) }
    case .agent(let agent):
      let isActive = pick.agent == agent.id
      let isEnabled = pick.agents == nil ? isActive || pick.allowsDefault : pick.canStart(agent)
      button(
        id: slot.id, title: AgentLabel.name(agent.id, short: true), icon: AgentLabel.icon(agent.id),
        tint: nil, isActive: isActive, isEnabled: isEnabled, note: nil, mark: nil,
        help: isEnabled ? nil : agent.note
      ) { pick.choose(agent: agent.id) }
    case .allAgents:
      let count = pick.agents == nil ? nil : String(pick.availableCount)
      button(
        id: slot.id, title: "All Agents", icon: .asset("plug"), tint: glass.secondary, isActive: false,
        isEnabled: true, note: count, mark: "chevron-right", help: "Browse all Agents"
      ) { onOpenPicker() }
    }
  }

  private func button(
    id: String, title: String, icon: CompanionIcon, tint: Color?, isActive: Bool, isEnabled: Bool,
    note: String?, mark: String?, help: String?, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      MenuRow(
        title: title, icon: icon, tint: tint, isActive: isActive, isHovered: hovered == id,
        note: note, mark: mark, isEnabled: isEnabled || isActive)
    }
    .buttonStyle(.plain)
    .focusEffectDisabled()
    .allowsHitTesting(isEnabled)
    .onHover { inside in
      if inside { hovered = id } else if hovered == id { hovered = nil }
    }
    .help(help ?? "")
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }
}

/// Redesigned unified Agent picker modal/drill-in shared across Bots, Projects, and row + popovers.
// elyx: blocks/new-task-panel.elyx#agentPickerModal
struct AgentPickerModal: View {
  enum Filter: Hashable, CaseIterable {
    case all, chat, tui

    var title: String {
      switch self {
      case .all: "All"
      case .chat: "Chat"
      case .tui: "TUI"
      }
    }
  }

  enum RowID: Hashable {
    case defaultAgent
    case agent(String)
  }

  let ui: CompanionUI
  let pick: AgentPick
  var title = "Agents"
  var host: LaunchHost?
  let isLocked: Bool
  let onClose: () -> Void

  @FocusState private var searchFocused: Bool
  @State private var query = ""
  @State private var filter: Filter = .all
  @State private var cursor: RowID?
  @State private var keyboardPointer: CGPoint?
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  static let maxVisibleRows = 6

  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var showsFilterStrip: Bool {
    guard !pick.allowsDefault, let agents = pick.agents else { return false }
    let hasChat = agents.contains { $0.canStart(in: .chat) }
    let hasTUI = agents.contains { $0.canStart(in: .terminal) }
    return hasChat && hasTUI
  }

  private var showsDefaultRow: Bool {
    guard pick.allowsDefault else { return false }
    guard !trimmedQuery.isEmpty else { return true }
    return FuzzySearch.score(trimmedQuery, in: "Default Agent Host") != nil
  }

  private func matchesQuery(_ agent: LaunchAgent) -> Bool {
    guard !trimmedQuery.isEmpty else { return true }
    let haystack = "\(AgentLabel.name(agent.id, short: false)) \(agent.id) \(agent.note)"
    return FuzzySearch.score(trimmedQuery, in: haystack) != nil
  }

  private func matchesFilter(_ agent: LaunchAgent) -> Bool {
    switch filter {
    case .all: true
    case .chat: agent.canStart(in: .chat)
    case .tui: agent.canStart(in: .terminal)
    }
  }

  private var availableAgents: [LaunchAgent] {
    pick.allAgents.filter { pick.canStart($0) && matchesFilter($0) && matchesQuery($0) }
  }

  private var unavailableAgents: [LaunchAgent] {
    guard filter == .all else { return [] }
    return pick.allAgents.filter { !pick.canStart($0) && matchesQuery($0) }
  }

  private var selectableRows: [RowID] {
    (showsDefaultRow ? [RowID.defaultAgent] : []) + availableAgents.map { .agent($0.id) }
  }

  private var activeRow: RowID? {
    let rows = selectableRows
    if let cursor, rows.contains(cursor) { return cursor }
    if let chosen = pick.agent, rows.contains(.agent(chosen)) { return .agent(chosen) }
    if pick.allowsDefault && pick.agent == nil && rows.contains(.defaultAgent) { return .defaultAgent }
    return rows.first
  }

  /// Keeps the list steady while filtering so typing never jumps the popover vertically.
  private var listHeight: CGFloat {
    let baseCount = (pick.allowsDefault ? 1 : 0) + max(pick.allAgents.count, 1)
    let hasUnavailable = pick.allAgents.contains { !pick.canStart($0) }
    let visible = min(Self.maxVisibleRows, max(3, baseCount))
    return CGFloat(visible) * 40 - 4 + (hasUnavailable && baseCount <= Self.maxVisibleRows ? 8 : 0)
  }

  var body: some View {
    let available = availableAgents
    let unavailable = unavailableAgents
    let active = activeRow
    VStack(spacing: 8) {
      header
      PanelRule()
      searchBar
      if showsFilterStrip {
        Segments(
          values: Filter.allCases, selection: filter, height: 24, title: \.title
        ) { filter = $0 }
      }
      agentList(available: available, unavailable: unavailable, active: active)
      PanelRule()
      footer(availableCount: available.count)
    }
    .onAppear {
      installKeys()
      if isLocked && runtime { searchFocused = true }
    }
    .onChange(of: isLocked) { _, locked in
      if locked && runtime { searchFocused = true }
    }
    .onChange(of: searchFocused) { _, focused in
      if focused { ui.hover.lock() }
    }
    .onChange(of: query) { cursor = nil }
    .onChange(of: filter) { cursor = nil }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Button(action: onClose) {
        HStack(spacing: 4) {
          Glyph("arrow-left").foregroundStyle(glass.primary)
          Text("Back").font(CompanionType.label.medium).foregroundStyle(glass.primary).fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .highlightOnHover()
      }
      .glassControl()
      .accessibilityLabel("Back")
      Text(verbatim: title)
        .font(CompanionType.caption.medium)
        .foregroundStyle(glass.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: host == nil ? .trailing : .center)
      if let host {
        TagWidth(limit: 96) { HostTag(title: host.title, inPanel: true) }.layoutPriority(1)
      }
    }
    .frame(height: 28)
  }

  private var searchBar: some View {
    HStack(spacing: 8) {
      Glyph("search").foregroundStyle(glass.secondary)
      TextField("", text: $query, prompt: Text("Filter agents…").foregroundColor(glass.secondary))
        .glassInput()
        .font(CompanionType.caption.regular)
        .foregroundStyle(glass.primary)
        .autocorrectionDisabled()
        .focused($searchFocused)
        .accessibilityLabel("Filter agents")
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Glyph("x-close").foregroundStyle(glass.secondary).frame(width: 20, height: 20)
            .highlightOnHover(radius: 4)
        }
        .glassControl()
        .accessibilityLabel("Clear filter")
      } else {
        Button(action: onClose) {
          Text("Esc")
            .font(CompanionType.micro.medium)
            .foregroundStyle(glass.inkOnGlass)
            .frame(width: 26, height: 16)
            .glassBox(glass.sheetSubtle, radius: 4, stroke: glass.subtle)
        }
        .glassControl()
        .accessibilityLabel("Back")
      }
    }
    .padding(.horizontal, 8)
    .frame(height: 28)
    .background { FieldSurface(isActive: searchFocused) }
    .contentShape(Rectangle())
    .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
  }

  @ViewBuilder
  private func agentList(available: [LaunchAgent], unavailable: [LaunchAgent], active: RowID?) -> some View {
    if pick.agents == nil {
      VStack {
        MenuRow(title: "Loading agents…", isEnabled: false)
        Spacer(minLength: 0)
      }
      .frame(height: listHeight)
    } else if !showsDefaultRow && available.isEmpty && unavailable.isEmpty {
      VStack {
        MenuRow(title: "No matching agents", isEnabled: false)
        Spacer(minLength: 0)
      }
      .frame(height: listHeight)
    } else {
      ScrollViewReader { reader in
        ScrollView {
          VStack(spacing: 4) {
            if showsDefaultRow {
              pickerRow(
                id: .defaultAgent, title: "Default Agent", icon: .asset("bot"), badge: "Host",
                isSelected: pick.agent == nil, isActive: active == .defaultAgent, isEnabled: true
              ) { select(.defaultAgent) }
              .id(RowID.defaultAgent)
            }
            ForEach(available) { agent in
              pickerRow(
                id: .agent(agent.id), title: AgentLabel.name(agent.id, short: false),
                icon: AgentLabel.icon(agent.id), badge: pick.allowsDefault ? nil : agent.note,
                isSelected: pick.agent == agent.id, isActive: active == .agent(agent.id), isEnabled: true
              ) { select(.agent(agent.id)) }
              .id(RowID.agent(agent.id))
            }
            if !unavailable.isEmpty {
              if showsDefaultRow || !available.isEmpty { PanelRule() }
              ForEach(unavailable) { agent in
                pickerRow(
                  id: .agent(agent.id), title: AgentLabel.name(agent.id, short: false),
                  icon: AgentLabel.icon(agent.id), badge: agent.note, isSelected: false, isActive: false,
                  isEnabled: false
                ) {}
                .id(RowID.agent(agent.id))
              }
            }
          }
        }
        .scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: listHeight)
        .onChange(of: cursor) { _, next in
          if keyboardPointer != nil, let next { reader.scrollTo(next) }
        }
      }
    }
  }

  private func pickerRow(
    id: RowID, title: String, icon: CompanionIcon, badge: String?, isSelected: Bool, isActive: Bool,
    isEnabled: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        ZStack {
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(glass.sheetHover)
            .overlay {
              RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(glass.subtle, lineWidth: CompanionLayout.hairline)
            }
          IdentityGlyph(icon: icon, size: 14)
            .foregroundStyle(id == .defaultAgent ? glass.secondary : glass.agent)
        }
        .frame(width: 24, height: 24)
        Text(verbatim: title)
          .font(isActive || isSelected ? CompanionType.label.medium : CompanionType.label.regular)
          .foregroundStyle(glass.primary)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let badge {
          Text(verbatim: badge)
            .font(CompanionType.micro.regular)
            .foregroundStyle(isActive ? glass.inkOnGlass : glass.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(isEnabled ? glass.hover : glass.sheetSubtle, in: Capsule(style: .continuous))
            .layoutPriority(1)
        }
        if isSelected {
          Glyph("check").foregroundStyle(glass.primary)
        } else if isActive {
          Text(verbatim: "↩")
            .font(CompanionType.micro.regular)
            .foregroundStyle(glass.inkOnGlass)
            .accessibilityHidden(true)
        }
      }
      .opacity(isEnabled ? 1 : 0.45)
      .padding(.horizontal, 8)
      .frame(height: 36)
      .contentShape(Rectangle())
      .rowSurface(selected: isActive, hovered: false, inPanel: true)
    }
    .buttonStyle(.plain)
    .focusEffectDisabled()
    .allowsHitTesting(isEnabled)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .onContinuousHover(coordinateSpace: .global) { phase in
      guard isEnabled, case .active = phase, keyboardPointer != NSEvent.mouseLocation, cursor != id
      else { return }
      keyboardPointer = nil
      cursor = id
    }
  }

  private func footer(availableCount: Int) -> some View {
    let summary: String =
      if pick.agents == nil {
        "Loading…"
      } else if pick.allowsDefault {
        "\(availableCount) chat \(availableCount == 1 ? "agent" : "agents")"
      } else {
        "\(availableCount) available"
      }
    return HStack(spacing: 8) {
      Text(verbatim: summary)
        .font(CompanionType.micro.regular)
        .foregroundStyle(glass.secondary)
        .fixedSize()
      Spacer(minLength: 0)
      Text("↑↓ · ↩ · Esc")
        .font(CompanionType.micro.regular)
        .foregroundStyle(glass.tertiary)
        .fixedSize()
    }
    .padding(.horizontal, 4)
    .frame(height: 16)
  }

  private func installKeys() {
    ui.onNavigate = { step in
      let rows = selectableRows
      guard !rows.isEmpty else { return }
      keyboardPointer = NSEvent.mouseLocation
      let current = activeRow
      let index = current.flatMap { rows.firstIndex(of: $0) } ?? 0
      cursor = rows[(index + step + rows.count) % rows.count]
    }
    ui.onConfirm = {
      if let active = activeRow { select(active) }
    }
    ui.onBack = {
      if !query.isEmpty {
        query = ""
        return true
      }
      onClose()
      return true
    }
  }

  private func select(_ row: RowID) {
    switch row {
    case .defaultAgent: pick.choose(agent: nil)
    case .agent(let id): pick.choose(agent: id)
    }
    onClose()
  }
}
