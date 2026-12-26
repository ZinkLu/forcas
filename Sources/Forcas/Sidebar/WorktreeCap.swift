import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Where a worktree lives. Displayed for remote hosts or when local disambiguates a remote sibling.
// elyx: controls/sidebar-subrow.elyx#worktreeRailCap.trailingCluster.hostTag
struct HostTag: View {
  let title: String
  /// On a panel it has more room and no edge.
  var inPanel = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isLocal = title == "Local"
    HStack(spacing: 4) {
      Glyph(isLocal ? "laptop" : "server")
      Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        .font(isLocal ? CompanionType.micro.regular : CompanionType.micro.mono)
    }.foregroundStyle(glass.inkGlassCaption).padding(.horizontal, inPanel ? 8 : 4).frame(height: 16)
      .background(glass.hover, in: Capsule())
      .overlay { Capsule().strokeBorder(isLocal || inPanel ? .clear : glass.subtle, lineWidth: 0.5) }
  }
}

/// Compact linked pull request chip shown on worktree rows when Orca reports a linked PR.
// elyx: controls/sidebar-subrow.elyx#worktreeRailCapPR
struct PullRequestTag: View {
  let pr: OrcaLinkedPR
  @Environment(\.glassPalette) private var glass

  private var muted: Bool { pr.state == .merged || pr.state == .closed }

  var body: some View {
    HStack(spacing: 2) {
      Glyph("git-pr", size: 10)
      Text(verbatim: pr.label).font(CompanionType.micro.mono).lineLimit(1)
    }
    .foregroundStyle(glass.inkGlassCaption)
    .opacity(muted ? 0.68 : 1)
    .padding(.horizontal, 4)
    .frame(height: 16)
    .background(glass.hover, in: Capsule())
  }
}

/// The header row of a worktree. Clicking folds/expands active worktrees or opens idle worktrees;
/// hovering reveals `+` to launch a session or terminal directly in this worktree.
// elyx: controls/sidebar-subrow.elyx#worktreeRailCap
struct WorktreeCap: View {
  let ui: CompanionUI
  let branch: CompanionBranch
  var folded = false
  var selected = false
  var isIdle = false
  /// It floats under the pointer. Its place in the list is a slot meanwhile.
  var lifted = false
  var onToggle: (() -> Void)?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hovered = false
  @ObservedObject private var hover: RailHover

  init(
    ui: CompanionUI, branch: CompanionBranch, folded: Bool = false, selected: Bool = false,
    isIdle: Bool = false, lifted: Bool = false, onToggle: (() -> Void)? = nil
  ) {
    self.ui = ui
    self.branch = branch
    self.folded = folded
    self.selected = selected
    self.isIdle = isIdle
    self.lifted = lifted
    self.onToggle = onToggle
    hover = ui.hover
  }

  private var active: Bool { hovered || hover.launch?.place == .row(branch.id) }
  private var activity: CompanionActivity { branch.activity }

  var body: some View {
    if lifted {
      content(active: false)
        .padding(.leading, 8).padding(.trailing, 8)
        .frame(height: SidebarMetrics.row)
        .background { LiftedSurface() }
    } else {
      content(active: active)
        .padding(.leading, 8).padding(.trailing, active ? 28 : 4)
        .frame(height: SidebarMetrics.cap)
        .rowSurface(selected: selected, hovered: active)
        .overlay(alignment: .trailing) {
          LaunchButton(
            ui: ui, target: branch.id, isShown: active, lit: true, tint: glass.primary,
            anchorName: "worktreeAction"
          ).padding(.trailing, 4)
        }
        .animation(reduce ? nil : .spring(duration: 0.2, bounce: 0.08), value: active)
        .opacity((isIdle || branch.isEmpty) && !active && !selected ? 0.72 : 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .sidebarAnchor(branch.id)
    }
  }

  private func content(active: Bool) -> some View {
    HStack(spacing: 8) {
      Button {
        if !branch.isEmpty, let onToggle {
          onToggle()
        } else {
          ui.selectSidebarGroup(branch.id)
        }
      } label: {
        HStack(spacing: 8) {
          leadingIcon(active: active)
          Text(verbatim: branch.title)
            .font(titleFont)
            .foregroundStyle(titleColor(active: active))
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: SidebarMetrics.cap)
      }.glassControl()
        .help(tooltip)
        .accessibilityLabel(branch.title)
        .accessibilityValue(spoken)
        .accessibilityAddTraits(selected ? .isSelected : [])
      trailing(active: active)
    }
  }

  private func leadingIcon(active: Bool) -> some View {
    let iconName = folded ? "chevron-right" : (branch.isMain ? "repo" : "branch")
    let tint: Color =
      if folded {
        active ? glass.primary : glass.tertiary
      } else if isIdle && !selected && !active {
        glass.tertiary
      } else {
        glass.rail(branch.rail, line: true)
      }
    return Glyph(iconName).foregroundStyle(tint)
  }

  private var titleFont: Font {
    let emphasized = lifted || selected || (folded && activity == .unread)
    if branch.isBranchTitle {
      return emphasized ? CompanionType.caption.monoBold : CompanionType.caption.mono
    }
    return emphasized ? CompanionType.caption.medium : CompanionType.caption.regular
  }

  private func titleColor(active: Bool) -> Color {
    if lifted || active || selected || (folded && activity != .idle) { return glass.primary }
    return glass.secondary
  }

  @ViewBuilder private func trailing(active: Bool) -> some View {
    HStack(spacing: 4) {
      if let pr = branch.pullRequest, !(active && branch.showsHost) {
        PullRequestTag(pr: pr).fixedSize()
      }
      if branch.showsHost {
        TagWidth(limit: 72) { HostTag(title: branch.host) }.layoutPriority(2).help(branch.host)
      }
      if !active, folded {
        if branch.sessionCount > 0 {
          Text(verbatim: String(branch.sessionCount))
            .font(CompanionType.micro.regular)
            .foregroundStyle(glass.inkGlassCaption)
            .fixedSize()
        }
        if activity != .idle {
          ActivityDot(activity.mark).saveAnchor("status", in: ui)
        }
      }
    }.fixedSize()
  }

  private var tooltip: String {
    var parts: [String] = [branch.title]
    if let gitBranch = branch.baseBranch?.label,
      gitBranch.caseInsensitiveCompare(branch.title) != .orderedSame
    {
      parts.append(gitBranch)
    }
    if branch.isMain { parts.append("Main checkout") }
    if let pr = branch.pullRequest {
      parts.append("\(pr.label) · \(pr.state.rawValue.capitalized)")
    }
    parts.append(branch.host)
    return parts.joined(separator: " · ")
  }

  private var spoken: String {
    var parts: [String] = []
    if branch.isMain { parts.append("Main checkout") }
    if let label = activity.label, folded { parts.append(label) }
    if !branch.isEmpty { parts.append(folded ? "Collapsed" : "Expanded") }
    if branch.showsHost { parts.append(branch.host) }
    return parts.joined(separator: ", ")
  }
}

/// Compact disclosure row tucking idle/empty worktrees below active worktrees inside a project.
// elyx: controls/sidebar-subrow.elyx#worktreeIdleToggle
struct IdleWorktreesToggle: View {
  let count: Int
  let expanded: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Glyph(expanded ? "chevron-down" : "chevron-right")
          .foregroundStyle(hovered ? glass.secondary : glass.tertiary)
        Text(verbatim: "\(count) idle")
          .font(CompanionType.micro.regular)
          .foregroundStyle(hovered ? glass.secondary : glass.tertiary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .frame(height: SidebarMetrics.idleToggle)
      .rowSurface(selected: false, hovered: hovered)
      .contentShape(Rectangle())
    }
    .glassControl()
    .onHover { hovered = $0 }
    .accessibilityLabel(count == 1 ? "1 idle worktree" : "\(count) idle worktrees")
    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
  }
}
