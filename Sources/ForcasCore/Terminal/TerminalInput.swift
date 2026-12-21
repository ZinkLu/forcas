import Foundation
import GhosttyVt

public struct TerminalModifiers: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let shift = Self(rawValue: 1)
  public static let option = Self(rawValue: 2)
  public static let control = Self(rawValue: 4)
  public static let command = Self(rawValue: 8)
  public static let capsLock = Self(rawValue: 16)
  public static let rightOption = Self(rawValue: 32)
  public static let rightShift = Self(rawValue: 64)
  public static let rightControl = Self(rawValue: 128)
  public static let rightCommand = Self(rawValue: 256)
}

public struct TerminalKeystroke: Equatable, Sendable {
  public enum Action: Sendable { case press, repeated, release }
  public let key: TerminalInput.Key
  public let action: Action
  public let modifiers: TerminalModifiers
  public let consumed: TerminalModifiers
  public let text: String
  public let unshifted: UInt32

  public init(
    _ key: TerminalInput.Key, action: Action = .press, modifiers: TerminalModifiers = [],
    consumed: TerminalModifiers = [], text: String = "", unshifted: UInt32 = 0
  ) {
    self.key = key
    self.action = action
    self.modifiers = modifiers
    self.consumed = consumed
    self.text = text
    self.unshifted = unshifted
  }
}

public struct TerminalPointer: Sendable {
  public enum Action: Sendable { case press, release, motion }
  public enum Button: Sendable { case left, right, middle, wheelUp, wheelDown, wheelLeft, wheelRight }
  public let action: Action
  public let button: Button?
  public let modifiers: TerminalModifiers
  public let cell: TerminalCell
  public let pixelX: Float
  public let pixelY: Float
  public let cellWidth: UInt32
  public let cellHeight: UInt32

  public init(
    _ action: Action, button: Button?, modifiers: TerminalModifiers = [],
    cell: TerminalCell, pixelX: Float = 0, pixelY: Float = 0,
    cellWidth: UInt32 = 1, cellHeight: UInt32 = 1
  ) {
    self.action = action
    self.button = button
    self.modifiers = modifiers
    self.cell = cell
    self.pixelX = pixelX
    self.pixelY = pixelY
    self.cellWidth = max(1, min(4096, cellWidth))
    self.cellHeight = max(1, min(4096, cellHeight))
  }
}

public enum TerminalInput: Sendable {
  case key(TerminalKeystroke)
  case pointer(TerminalPointer)
  case focus(Bool)
  case paste(String)

  public enum Key: Equatable, Sendable {
    case up, down, left, right, home, end, pageUp, pageDown, insert, delete, backspace, escape, tab, enter
    case function(Int)
    case printable(UInt32)
    case keypad(UInt32)
    case modifier(TerminalModifiers, right: Bool)
  }

  /// Stateless conveniences for callers without a live terminal. Live input always reads the
  /// active grid's modes in the same actor that parses the PTY.
  public static func encode(_ key: Key, modifiers: TerminalModifiers = [], application: Bool = false)
    -> String
  {
    let bytes = TerminalEventEncoder().key(.init(key, modifiers: modifiers), application: application)
    return String(decoding: bytes, as: UTF8.self)
  }

  public static func control(_ raw: String) -> String? {
    guard raw.utf8.count == 1, let code = raw.unicodeScalars.first?.value else { return nil }
    let event = TerminalKeystroke(.printable(code), modifiers: .control, text: raw, unshifted: code)
    let bytes = TerminalEventEncoder().key(event)
    guard bytes.count == 1, let byte = bytes.first, byte < 32 || byte == 127 else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  public static func paste(_ raw: String, bracketed: Bool) -> [String] {
    guard !raw.isEmpty, raw.utf8.count <= 1_048_576 else { return [] }
    let clean = raw.replacingOccurrences(of: "\0", with: "").replacingOccurrences(of: "\u{1b}", with: "")
      .replacingOccurrences(of: "\u{9b}", with: "").replacingOccurrences(of: "\r\n", with: "\n")
    guard !clean.isEmpty else { return [] }
    var source = clean.utf8CString
    var result = [UInt8](repeating: 0, count: source.count + 12)
    var length = 0
    let count = source.count - 1
    let capacity = result.count
    let status = source.withUnsafeMutableBufferPointer { bytes in
      ghostty_paste_encode(bytes.baseAddress, count, bracketed, &result, capacity, &length)
    }
    guard status == GHOSTTY_SUCCESS else { return [] }
    var chunks: [String] = []
    var offset = 0
    while offset < length {
      var end = min(offset + 32_768, length)
      while end < length && result[end] & 0xc0 == 0x80 { end -= 1 }
      chunks.append(String(decoding: result[offset..<end], as: UTF8.self))
      offset = end
    }
    return chunks
  }

  public static func mouse(
    button: Int, at cell: TerminalCell, release: Bool, sgr: Bool, modifiers: TerminalModifiers = []
  ) -> String? {
    let buttons: [Int: TerminalPointer.Button] = [
      0: .left, 1: .middle, 2: .right, 64: .wheelUp, 65: .wheelDown, 66: .wheelLeft, 67: .wheelRight
    ]
    let motion = button & 32 != 0
    let pointer = TerminalPointer(
      motion ? .motion : release ? .release : .press, button: buttons[button & ~32],
      modifiers: modifiers, cell: cell)
    let bytes = TerminalEventEncoder().pointer(pointer, sgr: sgr)
    return bytes.isEmpty ? nil : String(data: bytes, encoding: .utf8)
  }
}

public struct TerminalCell: Equatable, Comparable, Sendable {
  public let column: Int
  public let row: Int
  public init(column: Int, row: Int) {
    self.column = column
    self.row = row
  }
  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.row, lhs.column) < (rhs.row, rhs.column) }

  public func offset(rows: Int) -> Self { .init(column: column, row: row + rows) }
}

/// Both endpoints are inclusive and measured from the start of the full scrollback buffer.
public struct TerminalSelection: Equatable, Sendable {
  public let start: TerminalCell
  public let end: TerminalCell
  public init(_ a: TerminalCell, _ b: TerminalCell) {
    start = min(a, b)
    end = max(a, b)
  }
  public func columns(in row: Int, width: Int) -> Range<Int>? {
    guard row >= start.row, row <= end.row, width > 0 else { return nil }
    let low = row == start.row ? max(0, start.column) : 0
    let high = row == end.row ? min(width, end.column + 1) : width
    return high > low ? low..<high : nil
  }

  public func text(from screen: TerminalScreen) -> String {
    var lines: [String] = []
    for (i, runs) in screen.rows.enumerated() {
      guard let range = columns(in: i + screen.scrollOffset, width: screen.viewport.columns) else { continue }
      var line = ""
      var column = range.lowerBound
      for run in runs {
        let upper = run.column + run.width
        guard run.column < range.upperBound, upper > range.lowerBound else { continue }
        if run.column > column { line += String(repeating: " ", count: run.column - column) }
        if run.text.utf8.count == run.width && run.text.utf8.allSatisfy({ $0 < 128 }) {
          let lo = max(0, range.lowerBound - run.column)
          let hi = min(run.width, range.upperBound - run.column)
          line += run.text.dropFirst(lo).prefix(hi - lo)
        } else {
          line += run.text
        }
        column = upper
      }
      if !screen.wrappedRows.contains(i) || i + screen.scrollOffset == end.row {
        while line.last == " " { line.removeLast() }
      }
      if i > 0, screen.wrappedRows.contains(i - 1), !lines.isEmpty {
        lines[lines.count - 1] += line
      } else {
        lines.append(line)
      }
    }
    return lines.joined(separator: "\n")
  }
}
