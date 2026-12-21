import Foundation
import GhosttyVt
import OrcaProtocol

/// xterm's serialized text can omit OSC 8. Orca publishes these ranges separately.
final class TerminalSavedLink {
  private let start: GhosttyTrackedGridRef
  private let end: GhosttyTrackedGridRef
  private let screen: GhosttyTerminalScreen
  private let label: String
  private let uri: String

  init?(_ link: TerminalMetadata.Link, grid: TerminalGrid) {
    func track(_ column: Int) -> GhosttyTrackedGridRef? {
      var point = GhosttyPoint()
      point.tag = GHOSTTY_POINT_TAG_SCREEN
      point.value.coordinate = .init(x: UInt16(column), y: UInt32(link.row))
      var tracked: GhosttyTrackedGridRef?
      guard ghostty_terminal_grid_ref_track(grid.terminal, point, &tracked) == GHOSTTY_SUCCESS
      else { return nil }
      return tracked
    }
    guard let left = grid.reference(.init(column: link.columns.lowerBound, row: link.row)),
      let right = grid.reference(.init(column: link.columns.upperBound - 1, row: link.row)),
      let label = grid.format(.init(start: left, end: right, rectangle: false)), !label.isEmpty,
      let start = track(link.columns.lowerBound)
    else { return nil }
    guard let end = track(link.columns.upperBound - 1) else {
      ghostty_tracked_grid_ref_free(start)
      return nil
    }
    self.start = start
    self.end = end
    self.screen = grid.activeScreen
    self.label = label
    self.uri = link.uri
  }

  deinit {
    ghostty_tracked_grid_ref_free(start)
    ghostty_tracked_grid_ref_free(end)
  }

  func match(_ cell: TerminalCell, screen: GhosttyTerminalScreen, grid: TerminalGrid)
    -> TerminalLinkCandidate?
  {
    guard self.screen == screen else { return nil }
    var first = GhosttyPointCoordinate()
    var last = GhosttyPointCoordinate()
    guard ghostty_tracked_grid_ref_point(start, GHOSTTY_POINT_TAG_SCREEN, &first) == GHOSTTY_SUCCESS,
      first.y <= cell.row,
      ghostty_tracked_grid_ref_point(end, GHOSTTY_POINT_TAG_SCREEN, &last) == GHOSTTY_SUCCESS,
      last.y >= cell.row
    else { return nil }
    var native = GhosttySelection()
    guard ghostty_tracked_grid_ref_snapshot(start, &native.start) == GHOSTTY_SUCCESS,
      ghostty_tracked_grid_ref_snapshot(end, &native.end) == GHOSTTY_SUCCESS,
      let range = grid.coordinates(native), range.start <= cell, cell <= range.end,
      grid.format(native) == label
    else { return nil }
    return .init(text: uri, range: range, explicit: true)
  }
}

extension TerminalGrid {
  var activeScreen: GhosttyTerminalScreen {
    var active = GHOSTTY_TERMINAL_SCREEN_PRIMARY
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &active)
    return active
  }

  func link(at cell: TerminalCell) -> TerminalLinkCandidate? {
    guard let glyph = span(at: cell, unit: .cells), let range = coordinates(glyph) else { return nil }
    if let uri = hyperlink(at: range.start) {
      var left = range.start
      var right = range.end
      let logical = span(at: cell, unit: .lines).flatMap(coordinates)
      for _ in 0..<8192 {
        let before =
          left.column > 0
          ? TerminalCell(column: left.column - 1, row: left.row)
          : TerminalCell(column: viewport.columns - 1, row: left.row - 1)
        guard before.row >= (logical?.start.row ?? cell.row),
          let native = span(at: before, unit: .cells), let slice = coordinates(native),
          hyperlink(at: slice.start) == uri
        else { break }
        left = slice.start
      }
      for _ in 0..<8192 {
        let after =
          right.column < viewport.columns - 1
          ? TerminalCell(column: right.column + 1, row: right.row)
          : TerminalCell(column: 0, row: right.row + 1)
        guard after.row <= (logical?.end.row ?? cell.row),
          let native = span(at: after, unit: .cells), let slice = coordinates(native),
          hyperlink(at: slice.start) == uri
        else { break }
        right = slice.end
      }
      return .init(text: uri, range: .init(left, right), explicit: true)
    }
    if !savedLinks.isEmpty {
      let screen = activeScreen
      for link in savedLinks {
        if let found = link.match(cell, screen: screen, grid: self) { return found }
      }
    }
    return plainLink(at: cell)
  }

  private func hyperlink(at cell: TerminalCell) -> String? {
    guard var ref = reference(cell) else { return nil }
    var length = 0
    guard ghostty_grid_ref_hyperlink_uri(&ref, nil, 0, &length) == GHOSTTY_OUT_OF_SPACE,
      (1...8192).contains(length)
    else { return nil }
    var buffer = [UInt8](repeating: 0, count: length)
    guard ghostty_grid_ref_hyperlink_uri(&ref, &buffer, buffer.count, &length) == GHOSTTY_SUCCESS
    else { return nil }
    return String(bytes: buffer, encoding: .utf8)
  }

  /// Reconstruct only the logical line under Command-hover, mapping UTF-16 regex ranges
  /// back to cells even across combining sequences, CJK, emoji, styles and soft wraps.
  private func plainLink(at cell: TerminalCell) -> TerminalLinkCandidate? {
    guard let native = span(at: cell, unit: .lines), let line = coordinates(native),
      (line.end.row - line.start.row) * viewport.columns < 16_384
    else { return nil }
    var result = TerminalLinkLine()
    var buffer = [UInt32](repeating: 0, count: 16)
    for row in line.start.row...line.end.row {
      for column in 0..<viewport.columns {
        let start = TerminalCell(column: column, row: row)
        guard var ref = reference(start) else { return nil }
        var raw = GhosttyCell()
        var width = GHOSTTY_CELL_WIDE_NARROW
        ghostty_grid_ref_cell(&ref, &raw)
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &width)
        if width == GHOSTTY_CELL_WIDE_SPACER_TAIL || width == GHOSTTY_CELL_WIDE_SPACER_HEAD { continue }
        var count = 0
        let status = ghostty_grid_ref_graphemes(&ref, &buffer, buffer.count, &count)
        let text: String
        if status == GHOSTTY_SUCCESS, count > 0 {
          text = String(decoding: buffer.prefix(count), as: UTF32.self)
        } else {
          text = " "
        }
        let end = TerminalCell(column: column + (width == GHOSTTY_CELL_WIDE_WIDE ? 1 : 0), row: row)
        result.append(text, start: start, end: end)
      }
    }
    return result.candidate(at: cell)
  }
}
