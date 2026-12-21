import AppKit
import CoreText
import ForcasCore
import OrcaProtocol

/// A single fractional advance drives drawing, hit testing, IME placement and the PTY size.
/// Snap shared cell edges, never the advance itself. Rounding every advance accumulates drift.
struct TerminalLayout: Sendable, Equatable {
  static let row: CGFloat = 16
  static let fontSize: CGFloat = 11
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
  var fitsMinimum: Bool { size.width >= column * 20 && size.height >= Self.row * 8 }

  func pixel(_ coordinate: CGFloat) -> CGFloat { (coordinate * scale).rounded() / scale }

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
    let start = pixel(CGFloat(cell.column) * column)
    let end = pixel(CGFloat(cell.column + width) * column)
    return .init(x: start, y: CGFloat(cell.row) * Self.row, width: end - start, height: Self.row)
  }

  @MainActor func markedLine(_ text: String, at cursor: TerminalCursor?, insertion: Int) -> MarkedLine {
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: text, attributes: [.font: Self.font, .ligature: 0]))
    let count = text.utf16.count
    let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
    let caret = CTLineGetOffsetForStringIndex(line, min(count, max(0, insertion)), nil)
    let rect = frame(.init(column: cursor?.column ?? 0, row: cursor?.row ?? 0))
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
  /// Runs are split at ANSI style changes. A word can span many runs and wide graphemes.
  func word(at cell: TerminalCell) -> TerminalSelection? {
    guard rows.indices.contains(cell.row) else { return nil }
    var segments: [(columns: Range<Int>, space: Bool)] = []
    for run in rows[cell.row] {
      if run.text.utf8.count == run.width && run.text.utf8.allSatisfy({ $0 < 128 }) {
        for (i, character) in run.text.enumerated() {
          let column = run.column + i
          segments.append((column..<(column + 1), character.isWhitespace))
        }
      } else {
        segments.append((run.column..<(run.column + run.width), run.text.allSatisfy(\.isWhitespace)))
      }
    }
    guard let i = segments.firstIndex(where: { $0.columns.contains(cell.column) }) else { return nil }
    var left = i
    var right = i
    while left > 0, segments[left - 1].space == segments[i].space,
      segments[left - 1].columns.upperBound == segments[left].columns.lowerBound
    { left -= 1 }
    while right + 1 < segments.count, segments[right + 1].space == segments[i].space,
      segments[right].columns.upperBound == segments[right + 1].columns.lowerBound
    { right += 1 }
    return .init(
      .init(column: segments[left].columns.lowerBound, row: cell.row),
      .init(column: segments[right].columns.upperBound - 1, row: cell.row))
  }

  func selection(from anchor: TerminalCell, to end: TerminalCell) -> TerminalSelection {
    func edge(_ cell: TerminalCell, trailing: Bool) -> TerminalCell {
      guard rows.indices.contains(cell.row),
        let run = rows[cell.row].first(where: {
          $0.column <= cell.column && cell.column < $0.column + $0.width
        }), run.width == 2, run.text.count == 1
      else { return cell }
      return .init(column: run.column + (trailing ? 1 : 0), row: cell.row)
    }
    return .init(edge(min(anchor, end), trailing: false), edge(max(anchor, end), trailing: true))
  }
}
