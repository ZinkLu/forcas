import ForcasChatUI
import ForcasCore
import SwiftUI

/// A folder icon that opens and closes is all the tree shows for a folder. There are no arrows.
// elyx: blocks/right-drawer-tree.elyx#rightDrawerFiles
struct FileTree: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var explorer: WorkspaceExplorer
  @State private var searching = false
  @State private var query = ""
  @State private var matches: [WorkspaceFile] = []
  @State private var pending: WorkspaceFile?
  @State private var terminalRoot: (target: CompanionTarget, name: String)?
  @State private var drop = FileDropTarget()
  /// The row that is being dragged out.
  @State private var dragged: [String]?
  @State private var viewport: CGFloat = 0
  @FocusState private var focused: Bool
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.allowsRuntimeRequests) private var runtime
  private var spring: Animation? { reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.1) }

  private var remote: Bool {
    if let group = store.group, case .host(let local) = group.header.icon { return !local }
    if case .worktree(_, let key, _) = store.selection, key.host != "local" { return true }
    return store.source?.isLocal == false
  }

  private var root: String {
    guard let group = store.group else { return "Files" }
    let title = group.header.title
    if let branch = group.branches.first(where: { $0.id.groupKey == store.selection?.groupKey }) {
      return remote ? "\(branch.host) · \(title)" : "\(title) / \(branch.title)"
    }
    if let terminalRoot, terminalRoot.target == store.selection, terminalRoot.name != title {
      return title + " · " + terminalRoot.name
    }
    return title
  }

  var body: some View {
    VStack(spacing: 0) {
      listing
        .floatingGlassBar(edge: .top, spacing: 0) { header }
      if let issue = explorer.issue {
        HStack(spacing: 4) {
          Text(verbatim: issue).font(CompanionType.caption.regular).lineLimit(3)
            .foregroundStyle(glass.error)
          Spacer(minLength: 0)
          IconAction("Refresh", "refresh", size: 12, svg: true) { Task { await explorer.refresh() } }
            .foregroundStyle(glass.secondary)
        }.padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
      }
      TransferStrip(transfers: store.fileTransfers, store: store.transfers) { ui.showInFinder(.item($0)) }
    }.drawerSurface(ui)
      .onChange(of: store.selection) {
        closeSearch()
        pending = nil
      }
      .onChange(of: focused) { _, active in claimEscape(active) }
      .onChange(of: rows, initial: true) { _, rows in ui.fileRows = rows }
      .onDisappear {
        ui.fileRows = nil
        if searching, ui.overlay == nil { ui.onEscape = nil }
      }
      // Opening a preview suspends the terminal. Retain its root only for that terminal.
      .onReceive(store.session.terminal.$selection) { terminal in
        guard let target = store.selection, case .terminal(_, let handle) = target,
          let terminal, terminal.id == handle
        else { return }
        let workspace = store.session.navigation.catalog?.workspaces.first { $0.id == terminal.workspace }
        guard let path = workspace?.path ?? terminal.workingDirectory, !path.isEmpty else { return }
        let name = workspace?.repoName ?? (path as NSString).lastPathComponent
        if terminalRoot?.target != target || terminalRoot?.name != name {
          terminalRoot = (target, name)
        }
      }
      .task(id: pending) {
        guard let file = pending else { return }
        await explorer.select(file)
        if !Task.isCancelled, pending == file { pending = nil }
      }
      .task(id: query) {
        matches = []
        guard !query.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        let found = await explorer.search(query)
        if !Task.isCancelled { matches = found }
      }
      .task(id: store.selection) {
        guard runtime else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(30), tolerance: .seconds(3)) } catch { return }
          guard store.visible, store.showingFiles else { return }
          await explorer.refresh()
        }
      }
  }

  // The service sorts siblings folder-first with localizedStandardCompare. Preserve its depth-first
  // traversal and the relevance order of the separate search results.
  private var rows: FileRows { FileRows(query.isEmpty ? explorer.visibleFiles : matches) }

  private var header: some View {
    HStack(spacing: 4) {
      if searching {
        HStack(spacing: 4) {
          Glyph("search").foregroundStyle(glass.tertiary)
          TextField("Search files", text: $query).glassInput(size: 11).focused($focused)
            .onSubmit { if let first = matches.first { choose(first) } }
            .onExitCommand(perform: closeSearch)
        }.padding(.horizontal, 10).frame(height: 28)
          .liquidGlass(in: Capsule(), interactive: false, focused: focused)
          .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
          .onAppear { focused = true }
        GlassIconButton("Close Search", "x-close", side: 28, iconSize: 12, action: closeSearch)
      } else {
        HStack(spacing: 4) {
          if BotDrawerTabs.isShown(in: store) {
            BotDrawerTabs(store: store)
          } else {
            HStack(spacing: 4) {
              Glyph(remote ? "server" : "laptop").foregroundStyle(glass.tertiary)
              Text(verbatim: root).font(CompanionType.caption.medium)
                .lineLimit(1).truncationMode(.middle).foregroundStyle(glass.primary).help(root)
            }.padding(.horizontal, 10).frame(height: 28)
              .liquidGlass(in: Capsule(), interactive: false)
          }
          Spacer(minLength: 0)
        }.frame(maxHeight: .infinity).contentShape(Rectangle()).windowDrag(ui).transition(.opacity)
        drawerActions.fixedSize()
      }
    }
    .glassGroup(spacing: 6)
    .drawerHeader().animation(spring, value: searching)
    .overlay(alignment: .bottom) {
      if remote, let pending {
        LoadingLine().id(pending.id)
      }
    }
  }

  @ViewBuilder private var drawerActions: some View {
    if explorer.isBound, let action = store.fileAccess.header(searching: false) {
      HStack(spacing: 0) {
        DrawerCapsuleButton(action.title, action.icon) { ui.perform(action) }
        DrawerCapsuleButton("Search", "search") { searching = true }
      }
      .padding(.horizontal, 2).frame(height: 28)
      .liquidGlass(in: Capsule(), interactive: true)
    } else {
      GlassIconButton("Search", "search", side: 28, iconSize: 12) { searching = true }
    }
  }

  private var listing: some View {
    let rows = rows
    let access = store.fileAccess
    return ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(rows.files) { file in
          row(file, access)
            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -4)))
        }
      }.padding(FileRows.inset)
        .animation(query.isEmpty ? spring : nil, value: rows)
        .frame(minHeight: max(0, viewport - CompanionLayout.header), alignment: .top)
        .background(alignment: .top) { dropFolder(in: rows) }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], delegate: dropDelegate(rows, access))
        .saveAnchor("fileRows", in: ui)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .softScrollEdges(.top)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        viewport = $0
      }
      .background { if drop.folder?.isEmpty == true { dropSurface(radius: 12, opacity: 0.35).padding(4) } }
      .saveAnchor("fileList", in: ui)
      .overlay(alignment: .bottom) {
        if let folder = drop.folder { DropHint(folder: folder.last ?? root).padding(.bottom, 12) }
      }
  }

  private func row(_ file: WorkspaceFile, _ access: FileAccess) -> some View {
    let isShown = file.components == explorer.document?.path
    return FileRow(
      file: file, filtering: !query.isEmpty, expanded: explorer.expanded.contains(file.components),
      selected: isShown, isNew: arrived.contains(file.components),
      hasMenu: ui.fileMenuFile == file, cached: remote && isShown && explorer.document?.url != nil,
      mark: explorer.status[file.components.joined(separator: "/")]
    ) { choose(file) }
    .opacity(dragged == file.components ? 0.45 : 1)
    .overlay {
      if case .server = access {
        FileDragSource(file: file) {
          FilePromise(file, in: store)
        } click: {
          choose(file)
        } dragging: {
          dragged = $0 ? file.components : nil
        }.accessibilityHidden(true)
      }
    }
    .accessibilityAction(named: "Show Menu") {
      let index = rows.files.firstIndex(of: file)
      if let place = ui.fileMenu(for: index) { ui.show(.fileMenu(place)) }
    }
  }

  /// What an upload has just added. Its line in the strip leaves after two seconds, and this with it.
  private var arrived: Set<[String]> {
    Set(store.fileTransfers.filter { $0.isUpload && $0.state == .done }.flatMap(\.added))
  }

  /// The folder under the pointer, with everything open inside it.
  @ViewBuilder private func dropFolder(in rows: FileRows) -> some View {
    if let folder = drop.folder, !folder.isEmpty {
      let span = rows.span(of: folder)
      dropSurface(radius: 8, opacity: 0.8).frame(height: CGFloat(span.count) * FileRows.height)
        .padding(.horizontal, 8).offset(y: FileRows.inset + CGFloat(span.lowerBound) * FileRows.height)
    }
  }

  private func dropSurface(radius: CGFloat, opacity: Double) -> some View {
    Color.clear.glassBox(
      glass.selected.opacity(opacity), radius: radius, stroke: glass.accentPrimaryBorder, width: 1
    ).allowsHitTesting(false)
  }

  private func dropDelegate(_ rows: FileRows, _ access: FileAccess) -> FileDrop {
    FileDrop(
      target: drop, rows: rows, isAllowed: dragged == nil && access.takesDrops(searching: searching),
      isOpen: { explorer.expanded.contains($0) },
      toggle: { path in
        guard let folder = explorer.visibleFiles.first(where: { $0.components == path && $0.isDirectory })
        else { return }
        Task { await explorer.select(folder) }
      },
      upload: { store.upload($0, to: $1) })
  }

  private func closeSearch() {
    focused = false
    searching = false
    query = ""
    matches = []
  }

  /// Escape in the search field closes the search. It never reaches a chat shortcut beside it.
  private func claimEscape(_ active: Bool) {
    guard active else {
      ui.onEscape = nil
      return
    }
    ui.onEscape = {
      closeSearch()
      return true
    }
  }

  private func choose(_ file: WorkspaceFile) {
    guard !explorer.saving else { return }
    if file.isDirectory {
      Task { await explorer.select(file) }
    } else if explorer.dirty {
      if file.components != explorer.document?.path { ui.store.error = "Save or discard file changes" }
    } else if file.canOpen {
      pending = file
    }
  }
}

// elyx: blocks/right-drawer-tree.elyx#treeFile
struct FileRow: View {
  let file: WorkspaceFile
  let filtering: Bool
  let expanded: Bool
  let selected: Bool
  let isNew: Bool
  let hasMenu: Bool
  let cached: Bool
  let mark: String?
  let choose: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  /// Names line up at every depth, because a folder has no arrow in front.
  static func inset(depth: Int) -> CGFloat { 8 + 12 * CGFloat(min(6, max(0, depth))) }

  var body: some View {
    let path = file.components.joined(separator: "/")
    let isActive = selected || hovered || hasMenu
    Button(action: choose) {
      HStack(spacing: 6) {
        FileIcon(file, isOpen: expanded)
        HStack(spacing: 4) {
          Text(verbatim: file.name).font(CompanionType.caption.regular).truncationMode(.middle)
            .foregroundStyle(file.isDirectory || isActive ? glass.primary : glass.secondary)
            .layoutPriority(1)
          if filtering, file.components.count > 1 {
            Text(verbatim: file.components.dropLast().joined(separator: "/"))
              .font(CompanionType.micro.regular).foregroundStyle(glass.tertiary).truncationMode(.head)
          }
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if !file.isDirectory, let mark, mark == "M" || mark == "A" {
          Text(verbatim: mark).font(CompanionType.micro.medium)
            .foregroundStyle(mark == "M" ? glass.gitMarkModified : glass.gitMarkAdded)
            .accessibilityLabel(mark == "M" ? "Modified" : "Added")
        }
        if cached {
          Glyph("server", size: 10).foregroundStyle(glass.secondary).accessibilityLabel("Cached")
        }
      }.padding(.leading, Self.inset(depth: filtering ? 0 : file.components.count - 1))
        .padding(.trailing, 8).frame(height: FileRows.height).contentShape(Rectangle())
        .glassBox(
          selected ? glass.selected : isNew ? glass.active : hovered || hasMenu ? glass.hover : .clear,
          stroke: selected ? glass.subtle : .clear, width: CompanionLayout.hairline)
    }.glassControl().onHover { hovered = $0 }.help(cached ? path + " · Cached" : path)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityValue(file.isDirectory ? expanded ? "Expanded" : "Collapsed" : "")
  }
}

private struct DrawerCapsuleButton: View {
  let label: String
  let icon: String
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  init(_ label: String, _ icon: String, action: @escaping () -> Void) {
    self.label = label
    self.icon = icon
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Glyph(icon, size: 12)
        .foregroundStyle(hovered ? glass.primary : glass.secondary)
        .frame(width: 24, height: 24)
        .background(hovered ? glass.glassSegmentHover : .clear, in: Capsule())
        .contentShape(Capsule())
    }.glassControl().onHover { hovered = $0 }.help(label).accessibilityLabel(label)
  }
}
