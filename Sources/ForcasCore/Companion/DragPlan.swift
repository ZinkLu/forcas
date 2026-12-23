import CoreGraphics

/// The places that a held row can land in. They are those of its siblings, which can differ in height.
/// Every height is known, so nothing has to be measured and rows can be out of sight.
public struct DragPlan<ID: Hashable & Sendable>: Equatable, Sendable {
  public let id: ID
  /// The place that it has now.
  public let home: Int
  private let siblings: [ID]
  /// The top of every place, measured in the list.
  private let tops: [CGFloat]
  private let gap: CGFloat
  /// How high the row's empty place is.
  private let slot: CGFloat

  /// - Parameters:
  ///   - rows: The row and its siblings, from the top down.
  ///   - top: Where the first of them begins.
  ///   - slot: The height of the row while it is held, if that differs from its height in the list.
  public init?(
    _ id: ID, among rows: [(id: ID, height: CGFloat)], from top: CGFloat = 0, gap: CGFloat,
    slot: CGFloat? = nil
  ) {
    guard let home = rows.firstIndex(where: { $0.id == id }) else { return nil }
    self.id = id
    self.home = home
    self.gap = gap
    self.slot = slot ?? rows[home].height
    siblings = rows.map(\.id)
    var others = rows
    others.remove(at: home)
    tops = others.reduce(into: [top]) { $0.append($0[$0.count - 1] + $1.height + gap) }
  }

  /// The place closest to a row that floats with its top at `top`.
  public func place(at top: CGFloat) -> Int {
    tops.indices.min { abs(tops[$0] - top) < abs(tops[$1] - top) } ?? home
  }

  public func top(of place: Int) -> CGFloat { tops[place] }

  /// The sibling whose place this is, for `CompanionStore.reorder(_:onto:)`.
  public func sibling(at place: Int) -> ID { siblings[place] }

  /// The sibling that comes right after the row at `place`. Nil when the row is the last one there.
  public func follower(at place: Int) -> ID? {
    let others = siblings.filter { $0 != id }
    return others.indices.contains(place) ? others[place] : nil
  }

  /// The rows as they would be with the held one at `place`.
  public func arranged<Row: Identifiable>(_ rows: [Row], at place: Int) -> [Row] where Row.ID == ID {
    guard rows.count == siblings.count, let from = rows.firstIndex(where: { $0.id == id }) else {
      return rows
    }
    var next = rows
    next.insert(next.remove(at: from), at: place)
    return next
  }

  /// The next sibling above or below what the list shows, to scroll to while the row is held at the edge.
  public func sibling(beyond shown: ClosedRange<CGFloat>, above: Bool, at place: Int) -> ID? {
    let others = siblings.filter { $0 != id }
    func top(_ index: Int) -> CGFloat { tops[index] + (index < place ? 0 : slot + gap) }
    if above { return others.indices.last { top($0) < shown.lowerBound - 1 }.map { others[$0] } }
    return others.indices.first {
      top($0) + tops[$0 + 1] - tops[$0] - gap > shown.upperBound + 1
    }.map { others[$0] }
  }
}
