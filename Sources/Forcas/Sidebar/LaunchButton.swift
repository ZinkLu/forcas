import ForcasChatUI
import ForcasCore
import SwiftUI

/// The + of a row. In a project or a worktree its panel opens as soon as the pointer rests on it. A Bot's
/// opens with a click, and a host starts a terminal at once.
// elyx: controls/sidebar-row.elyx#sidebarRowHover
struct LaunchButton: View {
  let ui: CompanionUI
  let target: CompanionTarget
  let label: String
  /// Its place is measured before it shows, so a quick first click opens the panel beside the row too.
  var isShown = true
  let lit: Bool
  let tint: Color
  let anchorName: String
  @ObservedObject private var hover: RailHover
  @State private var anchor: CGRect = .zero

  init(
    ui: CompanionUI, target: CompanionTarget, label: String = "New", isShown: Bool = true, lit: Bool,
    tint: Color, anchorName: String
  ) {
    self.ui = ui
    self.target = target
    self.label = label
    self.isShown = isShown
    self.lit = lit
    self.tint = tint
    self.anchorName = anchorName
    hover = ui.hover
  }

  private var place: LaunchPlace { .row(target) }

  var body: some View {
    ZStack {
      if isShown {
        RowButton(
          label, "plus", lit: lit, active: hover.launch?.place == place, tint: tint, action: click
        ).transition(.opacity.combined(with: .scale(scale: 0.8)))
      }
    }.frame(width: 24, height: 24)
      .frameInCompanion { box in
        anchor = box
        if isShown { ui.anchors[anchorName] = box }
        hover.updateLaunchAnchor(place, to: box)
      }
      .onChange(of: isShown) { _, visible in
        if visible { ui.anchors[anchorName] = anchor }
      }
      .contentShape(Rectangle())
      .onHover { inside in
        guard target.mode == .projects else { return }
        if inside && ui.overlay == nil && ui.rowDrag == nil {
          hover.enterLaunch(place, anchor: anchor)
        } else {
          hover.leaveLaunch(place)
        }
      }
  }

  private func click() {
    // A kept empty group goes with the next action elsewhere.
    if let kept = ui.store.retention.retained, kept != target.groupKey { ui.store.sidebarAction() }
    // From a list above the window the panel still opens beside the sidebar.
    if target.mode == .term || ui.overlay != nil {
      ui.create(target)
    } else {
      ui.launch(place, beside: anchor)
    }
  }
}

/// The + at the end of the rail. It has a panel in every mode.
// elyx: blocks/icon-rail.elyx#iconRailBots.addBtn
struct RailLaunchButton: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject private var hover: RailHover
  @State private var anchor: CGRect = .zero

  init(ui: CompanionUI, store: CompanionStore) {
    self.ui = ui
    self.store = store
    hover = ui.hover
  }

  private var place: LaunchPlace { .add(store.mode) }
  /// Without a project there is nothing to start in yet.
  private var opensDialog: Bool {
    store.mode == .projects && !store.snapshot.projects.contains { $0.id.mode == .projects }
  }

  var body: some View {
    LensButton(store.mode.railAddition, "plus", active: hover.launch?.place == place) {
      store.sidebarAction()
      if opensDialog { ui.show(.addProject) } else { ui.launch(place, beside: anchor) }
    }
    .frameInCompanion { box in
      anchor = box
      ui.anchors["sidebarAdd"] = box
      hover.updateLaunchAnchor(place, to: box)
    }
    .onHover { inside in
      if inside && ui.overlay == nil && !opensDialog {
        hover.enterLaunch(place, anchor: anchor)
      } else {
        hover.leaveLaunch(place)
      }
    }
  }
}

extension CompanionMode {
  /// What the + of a rail popup makes, for its tooltip.
  var addition: String {
    switch self {
    case .bots: "New Chat"
    case .projects: "New Task"
    case .term: "New Terminal"
    }
  }

  /// The same for the + of the rail itself.
  var railAddition: String {
    switch self {
    case .bots: "New Bot"
    case .projects: "New Project Task"
    case .term: "New Terminal"
    }
  }
}
