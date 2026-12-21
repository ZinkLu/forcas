import Foundation

public struct TerminalModifiers: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let shift = Self(rawValue: 1)
  public static let option = Self(rawValue: 2)
  public static let control = Self(rawValue: 4)
}

/// VT keys are independent from AppKit so keyboard behavior can be tested without a first responder.
public enum TerminalInput {
  public enum Key: Sendable {
    case up, down, left, right, home, end, pageUp, pageDown, insert, delete, backspace, escape, tab, enter
    case function(Int)
  }
  public static func encode(_ key: Key, modifiers: TerminalModifiers = [], application: Bool = false)
    -> String
  {
    let parameter = modifiers.rawValue + 1
    let meta = modifiers.contains(.option) ? "\u{1B}" : ""
    func cursor(_ final: String, ss3: Bool) -> String {
      if parameter > 1 { return "\u{1B}[1;\(parameter)" + final }
      return (ss3 ? "\u{1B}O" : "\u{1B}[") + final
    }
    func tilde(_ number: Int) -> String {
      "\u{1B}[\(number)" + (parameter > 1 ? ";\(parameter)" : "") + "~"
    }
    switch key {
    case .up: return cursor("A", ss3: application)
    case .down: return cursor("B", ss3: application)
    case .left: return cursor("D", ss3: application)
    case .right: return cursor("C", ss3: application)
    case .home: return cursor("H", ss3: application)
    case .end: return cursor("F", ss3: application)
    case .insert: return tilde(2)
    case .delete: return tilde(3)
    case .pageUp: return tilde(5)
    case .pageDown: return tilde(6)
    case .backspace: return meta + (modifiers.contains(.control) ? "\u{8}" : "\u{7F}")
    case .escape: return meta + "\u{1B}"
    case .tab: return modifiers.contains(.shift) ? "\u{1B}[Z" : meta + "\t"
    case .enter: return meta + (modifiers.contains(.shift) ? "\n" : "\r")
    case .function(let key):
      if (1...4).contains(key) { return cursor(["P", "Q", "R", "S"][key - 1], ss3: true) }
      let fn = [15, 17, 18, 19, 20, 21, 23, 24, 25, 26, 28, 29, 31, 32, 33, 34]
      return (5...20).contains(key) ? tilde(fn[key - 5]) : ""
    }
  }
  public static func control(_ raw: String) -> String? {
    guard raw.utf8.count == 1, let value = raw.uppercased().utf8.first else { return nil }
    switch value {
    case 64...95: return String(UnicodeScalar(value - 64))
    case 32, 50: return "\0"
    case 51...55: return String(UnicodeScalar(value - 24))
    case 56, 63: return "\u{7F}"
    case 47: return "\u{1F}"
    default: return nil
    }
  }
  public static func paste(_ raw: String, bracketed: Bool) -> [String] {
    let clean = raw.replacingOccurrences(of: "\0", with: "").replacingOccurrences(of: "\u{1b}", with: "")
      .replacingOccurrences(of: "\u{9b}", with: "").replacingOccurrences(of: "\r\n", with: "\n")
    let payload =
      bracketed ? "\u{1B}[200~" + clean + "\u{1B}[201~" : clean.replacingOccurrences(of: "\n", with: "\r")
    var chunks: [String] = []
    var current = ""
    for scalar in payload.unicodeScalars {
      if current.utf8.count + scalar.utf8.count > 32_768 {
        chunks.append(current)
        current = ""
      }
      current.unicodeScalars.append(scalar)
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks
  }

  public static func mouse(
    button: Int, at cell: TerminalCell, release: Bool, sgr: Bool, modifiers: TerminalModifiers = []
  ) -> String? {
    guard cell.column >= 0, cell.row >= 0 else { return nil }
    let mask = modifiers.rawValue * 4
    if sgr { return "\u{1B}[<\(button+mask);\(cell.column+1);\(cell.row+1)" + (release ? "m" : "M") }
    guard cell.row < 95, cell.column < 95 else { return nil }
    let values = [32 + (release ? 3 : button) + mask, 33 + cell.column, 33 + cell.row]
    return "\u{1B}[M" + String(decoding: values.map { UInt8(clamping: $0) }, as: UTF8.self)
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
}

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
      guard let range = columns(in: i, width: screen.viewport.columns) else { continue }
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
      while line.last == " " { line.removeLast() }
      lines.append(line)
    }
    return lines.joined(separator: "\n")
  }
}
