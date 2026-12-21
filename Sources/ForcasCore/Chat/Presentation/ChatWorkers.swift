import Foundation
import OrcaProtocol

public struct ChatWorkers: Equatable, Sendable {
  public let label: String?
  public let tokens: Int?

  public init(_ entries: [OrcaChatItem]) {
    var seen = Set<String>()
    var labels: [String] = []
    var count: Int?
    for row in entries.reversed() {
      for part in row.blocks.reversed() {
        guard let card = part.card, card.name == "subagent", let key = card.body["id"]?.stringValue,
          seen.insert(key).inserted, card.state == "working", let title = card.title
        else { continue }
        labels.append(title)
        if let value = card.body["tokens"]?.intValue, value >= 0, value <= Int.max - (count ?? 0) {
          count = (count ?? 0) + value
        }
      }
    }
    label = labels.count == 1 ? "1 worker · " + labels[0] : labels.isEmpty ? nil : "\(labels.count) workers"
    tokens = count
  }
}
