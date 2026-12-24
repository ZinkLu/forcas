import AppKit
import CoreText
import ForcasCore
import OrcaProtocol

/// A single fractional advance drives drawing, hit testing, IME placement and the PTY size.
/// Snap shared cell edges, never the advance itself. Rounding every advance accumulates drift.
struct TerminalLayout: Sendable, Equatable {
  /// Matches SF Mono 13 pt's natural 15.31 pt line height (`ceil = 16 pt`) for a ~2.0:1 cell
  /// aspect ratio (`16.0 / 8.04 = 1.99:1`) so half-block pixels render square.
  static let row: CGFloat = 16
  static let fontSize: CGFloat = 13
  static let padding: CGFloat = 16
  @MainActor static let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
  @MainActor static let cellWidth: CGFloat = {
    var character = UniChar(0x4D)
    var glyph = CGGlyph()
    CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
    return CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
  }()

  let column: CGFloat
  let size: CGSize
  var scale: CGFloat = 1

  var viewport: TerminalViewport {
    TerminalViewport(columns: Int(size.width / column), rows: Int(size.height / Self.row))
  }
  var cellSize: TerminalCellSize {
    TerminalCellSize(
      width: UInt32((column * scale).rounded()), height: UInt32((Self.row * scale).rounded()))
  }
  var fitsMinimum: Bool { size.width >= column * 20 && size.height >= Self.row * 8 }

  /// How many rows are above the visible part of a terminal that is higher than its view. A program that
  /// fills the screen has its input at the bottom. A shell shows the row with the cursor.
  static func hiddenRows(of rows: Int, showing visible: Int, cursor: Int, isFullScreen: Bool) -> Int {
    let last = isFullScreen ? rows : min(rows, cursor + 1)
    return max(0, last - max(1, visible))
  }

  func pixel(_ coordinate: CGFloat) -> CGFloat {
    let factor = max(1, scale)
    return (coordinate * factor).rounded() / factor
  }

  func cell(_ point: CGPoint) -> TerminalCell {
    let bounded = max(0, min(size.width, point.x))
    let candidate = Int(bounded / column)
    let start = pixel(CGFloat(candidate) * column)
    let end = pixel(CGFloat(candidate + 1) * column)
    let index = candidate + (bounded < start ? -1 : bounded >= end ? 1 : 0)
    return .init(
      column: max(0, min(viewport.columns - 1, index)),
      row: max(0, min(viewport.rows - 1, Int(point.y / Self.row))))
  }

  func frame(_ cell: TerminalCell, width: Int = 1) -> CGRect {
    let startX = pixel(CGFloat(cell.column) * column)
    let endX = pixel(CGFloat(cell.column + width) * column)
    let startY = pixel(CGFloat(cell.row) * Self.row)
    let endY = pixel(CGFloat(cell.row + 1) * Self.row)
    return .init(x: startX, y: startY, width: endX - startX, height: endY - startY)
  }

  @MainActor func markedLine(_ text: String, at cursor: TerminalCell, insertion: Int) -> MarkedLine {
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: text, attributes: [.font: Self.font, .ligature: 0]))
    let count = text.utf16.count
    let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
    let caret = CTLineGetOffsetForStringIndex(line, min(count, max(0, insertion)), nil)
    let rect = frame(cursor)
    // Fit preedit text to the trailing edge. Long preedits pan only as far as the insertion point.
    let x = min(max(0, min(rect.minX, size.width - advance - 1)), size.width - caret - 1)
    return MarkedLine(
      line: line,
      frame: CGRect(
        x: pixel(x), y: min(rect.minY, max(0, size.height - Self.row)), width: ceil(advance) + 1,
        height: Self.row))
  }

  struct MarkedLine {
    let line: CTLine
    let frame: CGRect
    func x(at index: Int) -> CGFloat { frame.minX + CTLineGetOffsetForStringIndex(line, index, nil) }
  }
}

extension TerminalScreen {
  /// Widen an immediate drag preview to whole graphemes. Ghostty then tracks the
  /// same endpoints in history, including when the original anchor leaves the viewport.
  func selection(from anchor: TerminalCell, to end: TerminalCell) -> TerminalSelection {
    func edge(_ cell: TerminalCell, trailing: Bool) -> TerminalCell {
      let row = cell.row - scrollOffset
      guard rows.indices.contains(row),
        let run = rows[row].first(where: {
          $0.column <= cell.column && cell.column < $0.column + $0.width
        }), run.width == 2, run.text.count == 1
      else { return cell }
      return .init(column: run.column + (trailing ? 1 : 0), row: cell.row)
    }
    return .init(edge(min(anchor, end), trailing: false), edge(max(anchor, end), trailing: true))
  }
}
