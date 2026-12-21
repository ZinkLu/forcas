import Foundation

public enum LineMarkers {
  /// Return only new-side positions. Removed lines and diff context never enter the editor document.
  public static func calculate(original: String?, latest: String, status: String?) -> [Int: String] {
    guard let status, latest.utf8.count <= 2_097_152 else { return [:] }
    let lines = latest.components(separatedBy: "\n")
    if status == "A" {
      return Dictionary(
        uniqueKeysWithValues: lines.indices.compactMap { i in
          i == lines.count - 1 && lines[i].isEmpty ? nil : (i + 1, "A")
        })
    }
    guard let original, original != latest, original.utf8.count <= 2_097_152 else { return [:] }
    let old = original.components(separatedBy: "\n")
    var result: [Int: String] = [:]
    var prefix = 0
    while prefix < min(lines.count, old.count), lines[prefix] == old[prefix] { prefix += 1 }
    var tail = 0
    while tail < min(lines.count, old.count) - prefix,
      lines[lines.count - tail - 1] == old[old.count - tail - 1]
    { tail += 1 }
    let removed = old[prefix..<(old.count - tail)]
    let added = lines[prefix..<(lines.count - tail)]
    guard !added.isEmpty else { return [:] }
    // Bound the quadratic worst case of CollectionDifference on generated files.
    guard removed.count * added.count <= 4_000_000 else { return [:] }
    let difference = added.difference(from: removed)
    var deletions: [Int: Int] = [:]
    for (order, change) in difference.removals.enumerated() {
      if case .remove(let offset, _, _) = change { deletions[offset - order, default: 0] += 1 }
    }
    for (order, change) in difference.insertions.enumerated() {
      if case .insert(let offset, _, _) = change {
        let location = offset - order
        let replaces = deletions[location, default: 0] > 0
        result[prefix + offset + 1] = replaces ? "M" : "A"
        if replaces { deletions[location, default: 0] -= 1 }
      }
    }
    return result
  }
}
