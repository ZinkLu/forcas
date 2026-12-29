import OrcaProtocol
import SwiftUI

enum ComposerMenu: Equatable {
  case permission, harness, context

  var title: String {
    switch self {
    case .permission: "Permission mode"
    case .harness: "Agent, model and effort"
    case .context: "Context usage"
    }
  }
}

func permissionLabel(_ mode: String) -> String {
  switch mode {
  case "own": OrcaPermissionMode.own.label
  case "ask": "Ask"
  case "auto": "Auto"
  case "full-access": "Full access"
  case "accept-edits": "Accept edits"
  default: mode
  }
}

extension OrcaPermissionState {
  func title(for mode: String) -> String {
    let label = permissionLabel(mode)
    if mode == configured { return label }
    if reported != nil { return "Agent · " + label }
    return "Running · " + label
  }

  var observations: [String] {
    var lines: [String] = []
    if let reported, reported != configured || (running != nil && running != reported) {
      lines.append("Agent · " + permissionLabel(reported))
    }
    if let running, running != configured || (reported != nil && running != reported) {
      lines.append("Running · " + permissionLabel(running))
    }
    if let launched, launched != running, launched != configured {
      lines.append("Launched · " + permissionLabel(launched))
    }
    return lines
  }
}

func permissionIcon(_ mode: String) -> String {
  switch mode {
  case "accept-edits": "checkmark.shield"
  case "full-access": "lock.open"
  default: "shield"
  }
}

/// The panel of the permission control, or of the context ring.
struct ComposerChoices: View {
  let menu: ComposerMenu
  let state: ChatComposerState
  let actions: ChatComposerActions
  let dismiss: () -> Void
  @State private var hover: String?
  @Environment(\.glassPalette) private var glass
  private var options: OrcaComposerOptions { state.currentOptions }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        Text(verbatim: menu.title).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
        Spacer(minLength: 0)
        Button(action: dismiss) {
          DesignIcon("x-close").foregroundStyle(glass.secondary).frame(width: 24, height: 24)
        }.composerControl().help("Close").accessibilityLabel("Close")
      }.padding(.leading, 8).frame(height: 24)
      switch menu {
      case .permission: permissions
      case .harness: EmptyView()
      case .context: context
      }
    }.composerPopup().onExitCommand(perform: dismiss)
  }

  private var permissions: some View {
    let modes = state.permissionChoices
    return VStack(spacing: 0) {
      ForEach(state.permissions.observations, id: \.self) { line in
        Text(verbatim: line).font(.chat(11, medium: true)).foregroundStyle(glass.secondary)
          .padding(.horizontal, 8).padding(.vertical, 4)
      }
      if let configured = state.permissions.configured, !modes.contains(configured) {
        Text(verbatim: "Configured · " + permissionLabel(configured))
          .font(.chat(11)).foregroundStyle(glass.secondary).padding(.horizontal, 8).padding(.vertical, 4)
      }
      ForEach(modes, id: \.self) { value in
        option(
          permissionLabel(value), icon: permissionIcon(value),
          selected: state.permissions.configured == value,
          enabled: state.writablePermissions.contains(value)
        ) {
          await actions.change("permissionMode", value)
        }
      }
      if let interaction = options.interaction {
        separator.frame(height: 8)
        option("Plan mode", icon: "checklist", selected: interaction == "plan", enabled: state.changeOptions)
        {
          await actions.change("interactionMode", interaction == "plan" ? "default" : "plan")
        }
      }
    }
  }

  @ViewBuilder
  private var context: some View {
    if let usage = state.contextUsage {
      let percent = usage.percent
      let tint = ComposerContextRing.tint(percent, glass)
      let rows = usage.categories.filter { $0.tokens > 0 }.sorted { $0.tokens > $1.tokens }
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 4) {
          if let used = usage.tokens {
            if let window = usage.window, window > 0 {
              Text("\(used) / \(window) tokens")
            } else {
              Text("Used · \(used) tokens")
            }
          } else {
            Text("Used")
          }
          Spacer(minLength: 0)
          Text(verbatim: "\(max(0, percent))%").foregroundStyle(tint).fontWeight(.medium)
        }.font(.system(size: 11)).monospacedDigit().foregroundStyle(glass.primary)
        Capsule(style: .continuous).fill(glass.strong).frame(height: 4)
          .overlay(alignment: .leading) {
            GeometryReader { proxy in
              Capsule(style: .continuous).fill(tint).frame(
                width: proxy.size.width * ComposerContextRing.fraction(percent))
            }
          }
        if !rows.isEmpty {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                  Text(verbatim: row.name).lineLimit(1).truncationMode(.tail)
                  if row.deferred { Text("Deferred").font(.system(size: 10)).foregroundStyle(glass.tertiary) }
                  Spacer(minLength: 0)
                  Text("\(row.tokens)").foregroundStyle(glass.primary).monospacedDigit()
                }.font(.system(size: 11)).foregroundStyle(glass.secondary).frame(height: 24)
              }
            }
          }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: CGFloat(min(6, rows.count) * 24))
        }
      }.padding(.horizontal, 8).padding(.vertical, 8)
    }
    if state.supportsCompact {
      separator
      option(
        "Compact", icon: "arrow.down.right.and.arrow.up.left", selected: false,
        enabled: state.canSend || state.canQueue
      ) {
        await actions.compact()
      }
    }
  }

  private var separator: some View {
    Rectangle().fill(glass.strong).frame(height: 0.5).padding(.horizontal, 8)
  }

  private func option(
    _ title: String, icon: String, selected: Bool, enabled: Bool,
    _ action: @escaping @MainActor () async -> Void
  ) -> some View {
    Button {
      dismiss()
      Task { await action() }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: icon).frame(width: 14).foregroundStyle(glass.secondary)
        Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)) }
      }.font(.chat(12, medium: selected)).foregroundStyle(glass.primary)
        .padding(.horizontal, 8).frame(height: 28).glassBox(
          hover == title ? glass.hover : selected ? glass.active : .clear,
          radius: 6, stroke: selected && hover != title ? glass.subtle : .clear)
    }.composerControl().disabled(!enabled).onHover { hover = $0 ? title : nil }
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
