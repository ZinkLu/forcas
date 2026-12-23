import ForcasChatUI
import ForcasCore
import SwiftUI

struct SheetHeader: View {
  enum Action: String {
    case locate = "Locate in sidebar"
    case wrap = "Toggle line wrap"
    case drawer = "Toggle File Drawer"
  }

  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var files: WorkspaceExplorer
  @Environment(\.glassPalette) private var glass
  private var branch: CompanionBranch? {
    guard let selected = store.selection, case .worktree = selected else { return nil }
    return store.group?.branches.first { $0.id.groupKey == selected.groupKey }
  }

  var actions: [Action] {
    if let document = files.document { return document.text == nil ? [.drawer] : [.wrap, .drawer] }
    var items: [Action] = store.mode == .bots ? [] : [.drawer]
    if store.selection != nil { items.append(.locate) }
    return items
  }

  var body: some View {
    let previewing = files.document != nil
    HStack(spacing: 12) {
      if let document = files.document {
        fileTitle(document)
        HStack(spacing: 4) { buttons }.fixedSize().saveAnchor("fileActions", in: ui)
      } else {
        title.frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 8) {
          SubscriptionTrigger(center: store.subscriptions, ui: ui)
          PortTrigger(center: store.forwards, ui: ui)
          buttons
        }.fixedSize()
          .backgroundPreferenceValue(HeaderPlates.self) { anchors in
            GeometryReader { proxy in
              ZStack(alignment: .topLeading) {
                ForEach(anchors.indices, id: \.self) { index in
                  let frame = proxy[anchors[index]]
                  Color.clear.frame(width: frame.width, height: frame.height)
                    .glassSurface(.control, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .position(x: frame.midX, y: frame.midY)
                }
              }.glassGroup(spacing: 4)
            }.allowsHitTesting(false)
          }
      }
    }
    .foregroundStyle(glass.secondary)
    .padding(.leading, previewing ? 14 : 16)
    .padding(.trailing, previewing ? 12 : 16)
    .frame(height: CompanionLayout.header)
    .background {
      if !previewing, store.showsTerminal {
        TerminalHeaderBackground(terminal: store.session.terminal)
      }
    }
    .contentShape(Rectangle()).windowDrag(ui)
    .overlay(alignment: .bottom) {
      if previewing || !store.showsTerminal {
        Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline).allowsHitTesting(false)
      }
    }
    .saveAnchor("sheetHeader", in: ui)
  }

  private func fileTitle(_ document: WorkspaceDocument) -> some View {
    HStack(spacing: 8) {
      IconAction("Back to Session", "arrow-left", side: 24, size: 13, svg: true, action: ui.dismissFile)
      Glyph(
        document.content == .binary ? "file" : document.text == nil ? "file-media" : "file-text", size: 13
      )
      .foregroundStyle(glass.accent)
      Text(verbatim: document.name).font(.system(size: 14, weight: .medium, design: .monospaced))
        .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.tail)
        .help(document.path.joined(separator: "/"))
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private var buttons: some View {
    ForEach(actions, id: \.self) { action in
      switch action {
      case .locate:
        IconAction(action.rawValue, "scope", side: 28, size: 14, action: ui.locateInSidebar)
          .disabled(store.group == nil)
      case .drawer:
        IconAction(action.rawValue, "panel-right", side: 28, size: 16, svg: true, action: ui.toggleFiles)
          .foregroundStyle(store.showingFiles ? glass.accent : glass.secondary)
          .glassBox(
            store.showingFiles ? glass.subtle : .clear, stroke: store.showingFiles ? glass.focus : .clear
          )
          .accessibilityValue(store.showingFiles ? "Open" : "Closed")
      case .wrap:
        Button {
          ui.wrapLines.toggle()
        } label: {
          wrapGlyph.frame(width: 28, height: 28).highlightOnHover()
        }.glassControl()
          .foregroundStyle(ui.wrapLines ? glass.accent : glass.secondary)
          .glassBox(ui.wrapLines ? glass.active : .clear, stroke: ui.wrapLines ? glass.focus : .clear)
          .accessibilityLabel(action.rawValue).accessibilityValue(ui.wrapLines ? "On" : "Off")
          .help(action.rawValue)
      }
    }
  }

  private var wrapGlyph: some View {
    Path { path in
      path.move(to: .init(x: 1.5, y: 3))
      path.addLine(to: .init(x: 14.5, y: 3))
      path.move(to: .init(x: 1.5, y: 7.5))
      path.addLine(to: .init(x: 12, y: 7.5))
      path.addArc(
        center: .init(x: 12, y: 10), radius: 2.5, startAngle: .degrees(-90),
        endAngle: .degrees(90), clockwise: false)
      path.addLine(to: .init(x: 8, y: 12.5))
      path.move(to: .init(x: 10, y: 10.5))
      path.addLine(to: .init(x: 8, y: 12.5))
      path.addLine(to: .init(x: 10, y: 14.5))
      path.move(to: .init(x: 1.5, y: 12.5))
      path.addLine(to: .init(x: 4.5, y: 12.5))
    }.stroke(style: .init(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
      .frame(width: 16, height: 16)
  }

  @ViewBuilder private var title: some View {
    if let worker = store.workerView {
      HStack(spacing: 8) {
        IconAction("Back", "arrow-left", side: 24, size: 13, svg: true) {
          Task { await store.closeWorker() }
        }
        Text(verbatim: worker.title).font(.system(size: 14, weight: .medium))
          .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.tail)
        if worker.isReadOnly {
          Text(verbatim: "Read-only · " + worker.host).font(CompanionType.micro.regular)
            .foregroundStyle(glass.tertiary).lineLimit(1)
        }
      }
    } else if let group = store.group {
      Button {
        ui.toggle(.sessionList)
      } label: {
        HStack(spacing: 8) {
          ContextChip(group: group, branch: branch)
          if let selected = store.selected, selected.id.isLeaf {
            if store.mode != .bots { IdentityGlyph(icon: selected.icon).foregroundStyle(glass.agent) }
            Text(verbatim: selected.title)
              .font(
                selected.id.isTerminal
                  ? .system(size: 13, weight: .medium, design: .monospaced)
                  : .system(size: 14, weight: .medium)
              )
              .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.tail)
          }
          if store.mode == .bots {
            Glyph("chevron-down").foregroundStyle(glass.tertiary)
              .rotationEffect(.degrees(ui.overlay == .sessionList ? 180 : 0))
          }
        }.frame(height: 28).highlightOnHover()
      }.glassControl().help("Switch Session").saveAnchor("sessions", in: ui)
    } else {
      Text(verbatim: store.mode.rawValue).font(CompanionType.title.medium).foregroundStyle(glass.primary)
    }
  }
}

struct ContextChip: View {
  let group: CompanionGroup
  var branch: CompanionBranch?
  @Environment(\.glassPalette) private var glass
  var body: some View {
    HStack(spacing: 4) {
      if let branch {
        Circle().fill(glass.rail(branch.rail)).frame(width: 6, height: 6)
        Text(verbatim: group.header.title + " / " + branch.title).font(CompanionType.micro.mono)
        Text(verbatim: "· " + branch.host).font(CompanionType.micro.regular).foregroundStyle(glass.tertiary)
      } else {
        IdentityGlyph(icon: group.header.icon).foregroundStyle(
          group.id.mode == .term ? glass.secondary : glass.accent)
        Text(verbatim: group.header.title)
          .font(group.id.mode == .term ? CompanionType.micro.mono : CompanionType.micro.medium)
      }
    }.lineLimit(1).truncationMode(.tail).foregroundStyle(glass.primary)
      .padding(.horizontal, 8).frame(height: 24)
      .glassBox(group.id.mode == .bots ? glass.hover : glass.sheetSubtle, stroke: glass.subtle)
  }
}

/// The container groups just the two empty lenses. Its filter must never sample labels or icons.
private struct HeaderPlates: PreferenceKey {
  static var defaultValue: [Anchor<CGRect>] { [] }
  static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  func headerCapsule(_ glass: ForcasChatUI.Glass, active: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    return padding(.horizontal, 8).frame(height: 28)
      .background(active ? glass.hover : .clear, in: shape)
      .highlightOnHover(radius: 14).clipShape(shape)
      .anchorPreference(key: HeaderPlates.self, value: .bounds) { [$0] }
  }
}
