import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct SheetHeader: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var files: WorkspaceExplorer
  @Environment(\.colorScheme) private var scheme
  private var glass: Glass { Glass(scheme) }
  private var branch: CompanionBranch? {
    guard let selected = store.selection, case .worktree = selected else { return nil }
    return store.group?.branches.first { $0.id.groupKey == selected.groupKey }
  }

  var body: some View {
    let previewing = files.document != nil
    HStack(spacing: 12) {
      if let document = files.document {
        fileTitle(document)
        fileActions(document).fixedSize()
      } else {
        title.frame(maxWidth: .infinity, alignment: .leading)
        sessionActions.fixedSize()
      }
    }
    .foregroundStyle(glass.secondary)
    .padding(.leading, previewing ? 14 : 16)
    .padding(.trailing, previewing ? 12 : 16)
    .frame(height: CompanionLayout.header)
    .contentShape(Rectangle()).windowDrag(ui)
    .overlay(alignment: .bottom) {
      Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline).allowsHitTesting(false)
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
        .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.middle)
        .help(document.path.joined(separator: "/"))
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func fileActions(_ document: WorkspaceDocument) -> some View {
    HStack(spacing: 4) {
      IconAction("Copy Path", "copy", side: 28, size: 16, svg: true) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(document.path.joined(separator: "/"), forType: .string)
      }
      IconAction("Open Externally", "external-open", side: 28, size: 16, svg: true) {
        Task { await openExternal(document) }
      }
      drawer
    }.saveAnchor("fileActions", in: ui)
  }

  private func openExternal(_ document: WorkspaceDocument) async {
    var url = document.url
    if document.content == .binary {
      url = await files.binaryURL(for: document.id)
    } else if url == nil, case .worktree(let source, let key, _) = store.selection,
      store.source?.id == source, let scope = store.session.fileScope, scope.workspace == key,
      let file = files.visibleFiles.first(where: { $0.components == document.path })
    {
      url = try? await WorkspaceFileReader().validatedURL(scope: scope, file: file)
    }
    guard files.document?.id == document.id else { return }
    if let url {
      if !DefaultAppCard.open(url, using: { NSWorkspace.shared.open($0) }) {
        store.error = WorkspaceFileError.openFailed.localizedDescription
      }
    } else if document.text != nil {
      ui.openOrca()
    } else {
      store.error = WorkspaceFileError.unavailable.localizedDescription
    }
  }

  private var sessionActions: some View {
    HStack(spacing: 8) {
      SubscriptionTrigger(center: store.subscriptions, ui: ui)
      PortTrigger(center: store.forwards, ui: ui)
      if store.mode != .bots { drawer }
      if let id = store.selection, id.isTerminal {
        IconAction("Close Terminal", "power-off", side: 28, size: 16, svg: true) {
          Task { await store.close(id) }
        }.foregroundStyle(glass.error).disabled(store.busy)
      }
      IconAction("Open in Orca", "external-open", side: 28, size: 16, svg: true, action: ui.openOrca)
    }
  }

  private var drawer: some View {
    IconAction("Toggle File Drawer", "panel-right", side: 28, size: 16, svg: true, action: ui.toggleFiles)
      .foregroundStyle(store.showingFiles ? glass.accent : glass.secondary)
      .glassBox(store.showingFiles ? glass.subtle : .clear, stroke: store.showingFiles ? glass.focus : .clear)
      .accessibilityValue(store.showingFiles ? "Open" : "Closed")
  }

  @ViewBuilder private var title: some View {
    if let group = store.group {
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
              .foregroundStyle(glass.primary).lineLimit(1)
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
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let glass = Glass(scheme)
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
    }.lineLimit(1).truncationMode(.middle).foregroundStyle(glass.primary)
      .padding(.horizontal, 8).frame(height: 24)
      .glassBox(group.id.mode == .bots ? glass.hover : glass.sheetSubtle, stroke: glass.subtle)
  }
}

extension View {
  func headerCapsule(_ glass: Glass, active: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
    return padding(.horizontal, 8.5).frame(height: 28)
      .background(active ? glass.hover : glass.pill, in: shape)
      .overlay {
        shape.strokeBorder(active ? glass.focus : glass.strong, lineWidth: CompanionLayout.hairline)
      }
      .highlightOnHover(radius: 14).clipShape(shape)
  }
}
