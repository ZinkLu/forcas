import Foundation

/// A repo ID can be registered on multiple execution hosts. Match Orca's
/// indexHiddenProjects and repoIconFeedKey without conflating those copies.
struct RepoIndex {
  struct Entry {
    let host: String
    let visible: Bool
    let icon: OrcaProjectIcon?
    let color: String?
    let id: String?
  }
  private var copies: [String: [Entry]] = [:]

  init(_ result: JSONValue?) {
    let ids = result?["repoIconIds"]
    for row in result?["repos"]?.arrayValue ?? [] {
      guard let repo = row["id"]?.stringValue else { continue }
      let ssh = row["connectionId"]?.stringValue?.addingPercentEncoding(
        withAllowedCharacters: CharacterSet.alphanumerics.union(.init(charactersIn: "-_.!~*'()")))
      let host = row["executionHostId"]?.stringValue ?? ssh.map { "ssh:" + $0 } ?? "local"
      let identity = ids?[host + "|" + repo]?.stringValue
      copies[repo, default: []].append(
        .init(
          host: host, visible: OrcaSidebarIndex.isOpen(row),
          icon: OrcaProjectIcon(row["repoIcon"]), color: row["badgeColor"]?.stringValue,
          id: identity.flatMap { !$0.isEmpty && $0.count <= 64 ? $0 : nil }))
    }
  }

  func hidden(_ repo: String) -> Bool {
    guard let entries = copies[repo] else { return false }
    return !entries.contains(where: \.visible)
  }

  /// Whether the computer Orca runs on has a visible copy. One id can also belong to its SSH hosts.
  func isHere(_ repo: String) -> Bool {
    guard let entries = copies[repo] else { return true }
    return entries.contains { $0.host == "local" && $0.visible }
  }

  func hidden(_ tree: OrcaWorkspace) -> Bool {
    guard let repo = tree.repoId, let entries = copies[repo] else { return false }
    let host = tree.id.host == "unknown" ? (entries.count == 1 ? entries[0].host : "local") : tree.id.host
    return entries.contains { $0.host == host && !$0.visible }
  }

  func appearance(for row: JSONValue?, trees: [OrcaWorkspace])
    -> (icon: OrcaProjectIcon?, color: String?, id: String?)
  {
    let projectIcon = OrcaProjectIcon(row?["repoIcon"] ?? row?["avatar"] ?? row?["icon"])
    let candidates = (row?["sourceRepoIds"]?.stringArrayValue ?? trees.compactMap(\.repoId))
      .flatMap { copies[$0] ?? [] }.filter(\.visible)
    let repo = candidates.first { $0.icon != nil || $0.id != nil } ?? candidates.first
    let icon = projectIcon ?? repo?.icon
    if let icon, case .image = icon {
      return (icon, repo?.color, candidates.first { $0.icon == icon && $0.id != nil }?.id ?? repo?.id)
    }
    return (icon, repo?.color, icon == nil ? repo?.id : nil)
  }
}
