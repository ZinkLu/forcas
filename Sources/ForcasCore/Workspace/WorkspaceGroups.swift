import Foundation
import OrcaProtocol

@MainActor
public struct SourcedBot: Identifiable {
  public struct ID: Hashable, Sendable {
    let source: String
    let bot: String
  }
  public let id: ID
  public let bot: OrcaBot
  public let source: WorkspaceSource
}

@MainActor
public struct WorkspaceProjectGroup: Identifiable {
  public enum ID: Hashable, Sendable {
    case shared(String)
    case scoped(source: String, project: String)

    init(source: String, project: String) {
      // Only the canonical project IDs issued for Git remotes are portable.
      if (project.hasPrefix("github:") && project.count > 7)
        || (project.hasPrefix("git:") && project.count > 4)
      {
        self = .shared(project)
      } else {
        self = .scoped(source: source, project: project)
      }
    }
  }

  public struct Tree: Identifiable {
    public struct ID: Hashable, Sendable {
      let source: String
      let key: OrcaWorkspace.Key
    }
    public let id: ID
    public let source: WorkspaceSource
    public let project: OrcaProject
    public let workspace: OrcaWorkspace
    public let title: String
    public var baseBranch: OrcaBranch? { workspace.branch.map(OrcaBranch.init) }
  }

  /// The project on one of its hosts. It can be there without any worktree.
  public struct Setup {
    public let source: WorkspaceSource
    public let project: OrcaProject
  }

  public let id: ID
  public let title: String
  public let labels: [String]
  public let trees: [Tree]
  public let setups: [Setup]
}

extension WorkspaceDirectory {
  public var allBots: [SourcedBot] {
    sources.flatMap { source in
      source.session.bots.map {
        SourcedBot(id: .init(source: source.id, bot: $0.id), bot: $0, source: source)
      }
    }.sorted { lhs, rhs in
      let a = lhs.bot.sidebarOrder ?? .max
      let b = rhs.bot.sidebarOrder ?? .max
      if a != b { return a < b }
      let order = lhs.bot.name.localizedStandardCompare(rhs.bot.name)
      if order != .orderedSame { return order == .orderedAscending }
      return (lhs.source.id, lhs.bot.id) < (rhs.source.id, rhs.bot.id)
    }
  }

  public var projects: [WorkspaceProjectGroup] {
    typealias Group = WorkspaceProjectGroup
    var setups: [Group.ID: [Group.Setup]] = [:]
    var order: [Group.ID] = []
    for source in sources where source.isShown {
      for project in source.session.navigation.catalog?.projects ?? [] {
        let id = Group.ID(source: source.id, project: project.id)
        if setups[id] == nil { order.append(id) }
        setups[id, default: []].append(.init(source: source, project: project))
      }
    }
    let counts = Dictionary(grouping: order) { id -> String in
      guard let item = setups[id]?.first else { return "" }
      return item.source.id + "\0" + item.project.name
    }
    var groups: [Group] = []
    for id in order {
      guard let list = setups[id], let first = list.first else { continue }
      let label = first.project.name
      let siblings = counts[first.source.id + "\0" + label] ?? []
      let title = Self.distinctTitle(label, index: siblings.firstIndex(of: id), count: siblings.count)
      var rows: [Group.Tree] = []
      for setup in list {
        let (source, project) = (setup.source, setup.project)
        // Disambiguate only peers on the same host; cross-host duplicates disambiguate via host tags.
        let sameName = Dictionary(grouping: project.workspaces) { $0.id.host + "\0" + $0.name }
        for tree in project.workspaces {
          let peers = sameName[tree.id.host + "\0" + tree.name] ?? []
          let name = Self.distinctTitle(
            tree.name, index: peers.firstIndex { $0.id == tree.id }, count: peers.count)
          rows.append(
            .init(
              id: .init(source: source.id, key: tree.id), source: source, project: project, workspace: tree,
              title: name))
        }
      }
      groups.append(
        .init(id: id, title: title, labels: list.map(\.source.label), trees: rows, setups: list))
    }
    // Interleave projects, preserving Orca's own workspace order within a setup.
    return groups.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  private static func distinctTitle(_ title: String, index: Int?, count: Int) -> String {
    guard count > 1, let index else { return title }
    return "\(title) (\(index + 1))"
  }
}
