/// Cells in one row that stand out from the text around them.
public struct TerminalMark: Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case match, selection, currentMatch }

  public let kind: Kind
  /// Counted from the top of the screen.
  public let row: Int
  public let columns: Range<Int>
}

extension TerminalScreen {
  /// What was found and what is selected, from back to front.
  public func marks(selection: TerminalSelection?, matches: TerminalMatches?) -> [TerminalMark] {
    func marks(_ kind: TerminalMark.Kind, _ range: TerminalSelection) -> [TerminalMark] {
      let first = max(0, range.start.row - scrollOffset)
      let last = min(viewport.rows - 1, range.end.row - scrollOffset)
      guard first <= last else { return [] }
      return (first...last).compactMap { row in
        range.columns(in: row + scrollOffset, width: viewport.columns).map {
          TerminalMark(kind: kind, row: row, columns: $0)
        }
      }
    }
    let current = matches?.current
    let others = matches?.visible.filter { $0 != current } ?? []
    return others.flatMap { marks(.match, $0) } + (selection.map { marks(.selection, $0) } ?? [])
      + (current.map { marks(.currentMatch, $0) } ?? [])
  }

  /// The runs that reach into these cells. A run can be wider than the part that is marked.
  public func runs(in row: Int, _ columns: Range<Int>) -> [TerminalRun] {
    guard rows.indices.contains(row) else { return [] }
    return rows[row].filter { $0.column < columns.upperBound && $0.column + $0.width > columns.lowerBound }
  }
}
