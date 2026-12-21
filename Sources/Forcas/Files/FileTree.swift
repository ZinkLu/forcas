import ForcasChatUI
import ForcasCore
import SwiftUI

struct FileTree: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var explorer: WorkspaceExplorer
  @State private var searching = false
  @State private var query = ""
  @State private var matches: [WorkspaceFile] = []
  @State private var pending: WorkspaceFile?
  @State private var terminalRoot: (target: CompanionTarget, name: String)?
  @FocusState private var focused: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.allowsRuntimeRequests) private var runtime
  private var glass: Glass { Glass(scheme) }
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
    if let terminalRoot, terminalRoot.target == store.selection { return title + " · " + terminalRoot.name }
    return title
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      listing
      if let issue = explorer.issue {
        HStack(spacing: 4) {
          Text(verbatim: issue).font(.system(size: 11)).lineLimit(3).foregroundStyle(glass.error)
          Spacer(minLength: 0)
          IconAction("Refresh", "refresh", size: 12, svg: true) { Task { await explorer.refresh() } }
        }.padding(8)
      }
    }.frame(width: CompanionLayout.drawer).background(glass.sheetSubtle)
      .saveAnchor("drawer", in: ui)
      .overlay(alignment: .leading) { Rectangle().fill(glass.subtle).frame(width: 0.5) }
      // The parent interpolates the viewport and window on the same display link.
      // Keep the tree at its final width and slide it with the trailing window edge.
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing).clipped()
      .onChange(of: store.selection) {
        closeSearch()
        pending = nil
      }
      .onChange(of: focused) { _, active in claimEscape(active) }
      .onDisappear { if ui.overlay == nil { ui.onEscape = nil } }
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

  private var header: some View {
    HStack(spacing: 8) {
      if searching {
        HStack(spacing: 6) {
          Glyph("search", size: 11).foregroundStyle(glass.tertiary)
          TextField("Search files", text: $query).glassInput(size: 11).focused($focused)
            .onSubmit { if let first = matches.first { choose(first) } }
            .onExitCommand(perform: closeSearch)
        }.padding(.horizontal, 8).frame(height: 28)
          .glassBox(glass.sheet, stroke: glass.strong)
          .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
          .onAppear { focused = true }
      } else {
        HStack(spacing: 4) {
          Glyph(remote ? "server" : "laptop", size: 11).foregroundStyle(glass.tertiary)
          Text(verbatim: root).font(CompanionType.micro.mono.weight(.semibold))
            .lineLimit(1).truncationMode(.middle).foregroundStyle(glass.primary).help(root)
          Spacer(minLength: 0)
        }.frame(maxHeight: .infinity).contentShape(Rectangle()).windowDrag(ui).transition(.opacity)
      }
      IconAction(
        searching ? "Close Search" : "Search", searching ? "x-close" : "search", size: 12, svg: true
      ) {
        if searching { closeSearch() } else { searching = true }
      }.foregroundStyle(glass.secondary)
    }.padding(.horizontal, 12).frame(height: CompanionLayout.header)
      .animation(spring, value: searching)
      .overlay(alignment: .bottom) {
        Rectangle().fill(glass.subtle).frame(height: 0.5)
        if remote, let pending {
          FileLoadingBar().id(pending.id)
        }
      }
  }

  private var listing: some View {
    // The service sorts siblings folder-first with localizedStandardCompare. Preserve its
    // depth-first traversal and the relevance order of the separate search results.
    let rows = query.isEmpty ? explorer.visibleFiles : matches
    return ScrollView {
      LazyVStack(spacing: 1) {
        ForEach(rows) { file in
          FileRow(
            file: file, filtering: !query.isEmpty,
            expanded: explorer.expanded.contains(file.components),
            selected: file.components == explorer.document?.path,
            binary: file.components == explorer.document?.path && explorer.document?.content == .binary,
            remote: remote,
            cached: file.components == explorer.document?.path && explorer.document?.url != nil,
            mark: explorer.status[file.components.joined(separator: "/")]
          ) { choose(file) }
          .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -4)))
        }
      }.padding(8)
        .animation(query.isEmpty ? spring : nil, value: rows)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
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

private struct FileRow: View {
  let file: WorkspaceFile
  let filtering: Bool
  let expanded: Bool
  let selected: Bool
  let binary: Bool
  let remote: Bool
  let cached: Bool
  let mark: String?
  let choose: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var glass: Glass { Glass(scheme) }
  private var amber: Color { glass.ink(0xBA6D12, 0xE8A854) }
  private var nameColor: Color {
    if selected { return glass.primary }
    return mark == "M" && !file.isDirectory ? amber : glass.secondary
  }
  private var icon: String {
    if file.isDirectory { return expanded ? "folder-open" : "folder" }
    if binary { return "file" }
    switch (file.name as NSString).pathExtension.lowercased() {
    case "png", "tif", "tiff", "jpg", "jpeg", "heif", "heic", "gif", "webp", "bmp", "icns", "avif", "pdf":
      return "file-media"
    case "mov", "mp4", "m4v", "mpg", "webm": return "file-video"
    case "mp3", "m4a", "wav", "flac", "aac", "aiff", "caf": return "file-audio"
    case "zip", "gz", "tar", "dmg", "bin", "7z": return "file"
    default: return "file-text"
    }
  }

  var body: some View {
    let path = file.components.joined(separator: "/")
    let depth = filtering ? 0 : file.components.count - 1
    let inset = min(72, CGFloat(depth) * 8 + (depth >= 2 && !file.isDirectory ? 12 : 8))
    Button(action: choose) {
      HStack(spacing: file.isDirectory ? 4 : 8) {
        if file.isDirectory {
          Glyph("chevron-right", size: 9).frame(width: 10)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.06), value: expanded)
        }
        Glyph(icon, size: 12).foregroundStyle(selected ? glass.primary : glass.tertiary)
        Text(verbatim: filtering ? path : file.name)
          .font(selected ? CompanionType.caption.medium : CompanionType.caption.regular)
          .lineLimit(1).truncationMode(.middle).foregroundStyle(nameColor)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !file.isDirectory {
          if let mark, mark == "M" || mark == "A" {
            Text(verbatim: mark).font(CompanionType.micro.mono.weight(.semibold))
              .foregroundStyle(mark == "M" ? amber : glass.secondary)
              .accessibilityLabel(mark == "M" ? "Modified" : "Added")
          } else if remote && (cached || icon == "file-media" || icon == "file-audio" || icon == "file-video")
          {
            Glyph("server", size: 10).accessibilityLabel(cached ? "Cached" : "Remote file")
          }
        }
      }.foregroundStyle(glass.tertiary)
        .padding(.leading, inset).padding(.trailing, 8).frame(height: file.isDirectory ? 24 : 28)
        .background {
          if selected {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(glass.selected)
              .shadow(color: .black.opacity(glass.dark ? 0.08 : 0.04), radius: 2, y: 1)
          }
        }.highlightOnHover()
    }.glassControl().help(remote && cached ? path + " · Cached" : path)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Delay the indeterminate indicator so cache hits don't flash a progress bar.
struct FileLoadingBar: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = false
  @State private var moving = false

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      let glass = Glass(scheme)
      Capsule().fill(glass.track)
        .overlay(alignment: .leading) {
          Capsule().fill(glass.tertiary.opacity(0.75))
            .frame(width: width * 0.35)
            .offset(x: width * (reduceMotion ? 0.325 : moving ? 1 : -0.35))
        }.clipped()
    }.frame(height: 2).opacity(visible ? 1 : 0)
      .accessibilityLabel("Loading file").allowsHitTesting(false)
      .task {
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        visible = true
        if !reduceMotion {
          withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { moving = true }
        }
      }
  }
}
