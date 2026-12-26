import Foundation
import OrcaProtocol

/// What became of a file that a Bot linked.
public enum LinkedFile: Equatable, Sendable {
  case opened
  /// It is not in the Bot's folder. Orca can still show it.
  case outside
  case failed(String)

  public var problem: String? {
    switch self {
    case .opened: nil
    case .outside: "This file is outside the Bot’s folder"
    case .failed(let text): text
    }
  }
}

/// The right column of a Bot's chat: the Bot's folder, or its items.
extension CompanionStore {
  /// Nil in a Worker's chat. That has a folder of its own, and no items.
  public var drawerBot: (source: WorkspaceSource, bot: OrcaBot)? {
    guard workerView == nil, case .bot(let id, let bot, _)? = selection, let host = source(id),
      let row = host.session.bots.first(where: { $0.id == bot })
    else { return nil }
    return (host, row)
  }

  public var drawerPane: BotItemsStore.Pane {
    drawerBot.map { $0.source.session.botItems.pane(of: $0.bot.id) } ?? .files
  }

  public func showDrawer(_ pane: BotItemsStore.Pane) async {
    guard let drawer = drawerBot else { return }
    drawer.source.session.botItems.setPane(pane, of: drawer.bot.id)
    followItems()
    if pane == .files { await refreshDrawerFiles() }
  }

  /// Keep expanded folders on a simple fold. A selection change in the panel unbinds the old tree.
  func refreshDrawerFiles() async {
    guard drawerVisible, selection != nil, drawerPane == .files else { return }
    if files.isBound { await files.refresh() } else { await bindFiles() }
  }

  /// Only the items on screen are read, on the host they belong to.
  func followItems() {
    let drawer = drawerVisible ? drawerBot : nil
    for source in directory.sources {
      let items = source.session.botItems
      let bot = drawer?.source.id == source.id ? drawer?.bot.id : nil
      items.watch(bot.flatMap { items.pane(of: $0) == .items ? $0 : nil })
    }
  }

  /// Opens a file by the path the Bot wrote. A link is no permission to read the rest of the host.
  @discardableResult
  public func openLinkedFile(_ path: String) async -> LinkedFile {
    let unavailable = LinkedFile.failed("File access unavailable")
    guard canNavigate else { return .failed(error ?? "Save or discard file changes") }
    guard let drawer = drawerBot,
      let service = drawer.source.session.explorer(for: drawer.bot, source: drawer.source.id)
    else { return unavailable }
    let route = routeID
    let parts: [String]
    switch BotItemPath(path) {
    case .outside: return .outside
    case .inside(let names): parts = names
    case .ask(let absolute):
      do {
        guard let names = try await service.locate(absolute) else { return .outside }
        parts = names
      } catch {
        return .failed((error as? OrcaFileProblem)?.errorDescription ?? "Couldn’t open file")
      }
    }
    guard route == routeID, !Task.isCancelled else { return unavailable }
    // The items are on screen, so nobody asked for the folder itself.
    if !files.isBound { await files.bind(service, listing: false) }
    guard route == routeID, !Task.isCancelled else { return unavailable }
    await files.select(.init(components: parts, isDirectory: false, canOpen: true))
    guard files.document?.path == parts else { return .failed(files.issue ?? "Couldn’t open file") }
    return .opened
  }
}
