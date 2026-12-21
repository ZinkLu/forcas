import Foundation
import GhosttyVt

public enum TerminalSelectionUnit: Sendable { case cells, words, lines, all }

extension TerminalGrid {
  /// SCREEN includes both history and the active area. A grid ref is borrowed only until
  /// the next mutation, so translate values here and let Ghostty own the tracked selection.
  func reference(_ cell: TerminalCell) -> GhosttyGridRef? {
    guard let x = UInt16(exactly: cell.column), let y = UInt32(exactly: cell.row) else { return nil }
    var point = GhosttyPoint()
    point.tag = GHOSTTY_POINT_TAG_SCREEN
    point.value.coordinate = .init(x: x, y: y)
    var result = GhosttyGridRef()
    guard ghostty_terminal_grid_ref(terminal, point, &result) == GHOSTTY_SUCCESS else { return nil }
    return result
  }

  func coordinate(_ ref: GhosttyGridRef) -> TerminalCell? {
    var ref = ref
    var point = GhosttyPointCoordinate()
    guard
      ghostty_terminal_point_from_grid_ref(terminal, &ref, GHOSTTY_POINT_TAG_SCREEN, &point)
        == GHOSTTY_SUCCESS
    else { return nil }
    return .init(column: Int(point.x), row: Int(point.y))
  }

  func coordinates(_ selection: GhosttySelection) -> TerminalSelection? {
    guard let start = coordinate(selection.start), var end = coordinate(selection.end) else { return nil }
    // Search reports the leading cell of the final wide glyph. Highlight its trailing cell too.
    var ref = selection.end
    var value = GhosttyCell()
    var width = GHOSTTY_CELL_WIDE_NARROW
    if ghostty_grid_ref_cell(&ref, &value) == GHOSTTY_SUCCESS,
      ghostty_cell_get(value, GHOSTTY_CELL_DATA_WIDE, &width) == GHOSTTY_SUCCESS,
      width == GHOSTTY_CELL_WIDE_WIDE, end.column + 1 < viewport.columns
    {
      end = .init(column: end.column + 1, row: end.row)
    }
    return TerminalSelection(start, end)
  }

  private var nativeSelection: GhosttySelection? {
    var value = GhosttySelection()
    guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &value) == GHOSTTY_SUCCESS
    else { return nil }
    return value
  }

  var selectedRange: TerminalSelection? { nativeSelection.flatMap(coordinates) }

  func span(at cell: TerminalCell, unit: TerminalSelectionUnit) -> GhosttySelection? {
    guard var ref = reference(cell) else { return nil }
    var selection = GhosttySelection(start: ref, end: ref, rectangle: false)
    switch unit {
    case .cells:
      var value = GhosttyCell()
      var width = GHOSTTY_CELL_WIDE_NARROW
      guard ghostty_grid_ref_cell(&ref, &value) == GHOSTTY_SUCCESS,
        ghostty_cell_get(value, GHOSTTY_CELL_DATA_WIDE, &width) == GHOSTTY_SUCCESS
      else { return nil }
      if width == GHOSTTY_CELL_WIDE_SPACER_TAIL {
        selection.start = reference(.init(column: cell.column - 1, row: cell.row)) ?? ref
      } else if width == GHOSTTY_CELL_WIDE_WIDE {
        selection.end = reference(.init(column: cell.column + 1, row: cell.row)) ?? ref
      }
    case .words:
      var options = GhosttyTerminalSelectWordOptions()
      options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.size
      options.ref = ref
      if ghostty_terminal_select_word(terminal, &options, &selection) != GHOSTTY_SUCCESS {
        return span(at: cell, unit: .cells)
      }
    case .lines:
      var options = GhosttyTerminalSelectLineOptions()
      options.size = MemoryLayout<GhosttyTerminalSelectLineOptions>.size
      options.ref = ref
      // Include indentation and follow soft wraps. The formatter trims only trailing whitespace.
      let status = ghostty_terminal_select_line(terminal, &options, &selection)
      let first = status == GHOSTTY_SUCCESS ? coordinate(selection.start)?.row ?? cell.row : cell.row
      let last = status == GHOSTTY_SUCCESS ? coordinate(selection.end)?.row ?? cell.row : cell.row
      guard let left = reference(.init(column: 0, row: first)),
        let right = reference(.init(column: viewport.columns - 1, row: last))
      else { return nil }
      selection = GhosttySelection(start: left, end: right, rectangle: false)
    case .all:
      guard ghostty_terminal_select_all(terminal, &selection) == GHOSTTY_SUCCESS else { return nil }
    }
    return selection
  }

  @discardableResult
  func select(_ range: TerminalSelection?, unit: TerminalSelectionUnit, id: UUID = UUID())
    -> TerminalSelection?
  {
    selectionID = id
    guard let range, var start = span(at: range.start, unit: unit) else {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
      return nil
    }
    if range.start != range.end, unit != .all {
      guard let end = span(at: range.end, unit: unit) else {
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        return nil
      }
      start.end = end.end
    }
    guard ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &start) == GHOSTTY_SUCCESS else {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
      return nil
    }
    return selectedRange
  }

  func copySelection() -> String? {
    nativeSelection.flatMap(format)
  }

  func format(_ selection: GhosttySelection) -> String? {
    var range = selection
    var formatter: GhosttyFormatter?
    guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS else { return nil }
    defer { ghostty_formatter_free(formatter) }
    var enabled = true
    guard ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &range) == GHOSTTY_SUCCESS,
      ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &enabled) == GHOSTTY_SUCCESS,
      ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &enabled) == GHOSTTY_SUCCESS
    else { return nil }
    var bytes: UnsafeMutablePointer<UInt8>?
    var count = 0
    guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS else {
      return nil
    }
    defer { ghostty_free(nil, bytes, count) }
    return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
  }
}
