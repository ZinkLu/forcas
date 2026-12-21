import AppKit
import ForcasCore

/// Physical ANSI position, unshifted layout scalar and the text produced by the input
/// source are distinct in the Kitty protocol (including non-US keyboard layouts).
enum TerminalKeys {
  static let special: [UInt16: TerminalInput.Key] = [
    36: .enter, 48: .tab, 51: .backspace, 53: .escape, 114: .insert, 115: .home, 116: .pageUp,
    117: .delete, 119: .end, 121: .pageDown, 123: .left, 124: .right, 125: .down, 126: .up,
    122: .function(1), 120: .function(2), 99: .function(3), 118: .function(4), 96: .function(5),
    97: .function(6), 98: .function(7), 100: .function(8), 101: .function(9), 109: .function(10),
    103: .function(11), 111: .function(12), 105: .function(13), 107: .function(14), 113: .function(15),
    106: .function(16), 64: .function(17), 79: .function(18), 80: .function(19), 90: .function(20),
    65: .keypad(46), 67: .keypad(42), 69: .keypad(43), 71: .keypad(0), 75: .keypad(47),
    76: .keypad(13), 78: .keypad(45), 81: .keypad(61), 82: .keypad(48), 83: .keypad(49),
    84: .keypad(50), 85: .keypad(51), 86: .keypad(52), 87: .keypad(53), 88: .keypad(54),
    89: .keypad(55), 91: .keypad(56), 92: .keypad(57), 95: .keypad(44)
  ]

  static let modifierKeys: [UInt16: (TerminalModifiers, Bool)] = [
    54: (.command, true), 55: (.command, false), 56: (.shift, false), 58: (.option, false),
    59: (.control, false), 60: (.shift, true), 61: (.option, true), 62: (.control, true)
  ]

  private static let physical: [UInt16: UInt32] = {
    let rows: [(String, [UInt16])] = [
      ("1234567890-=", [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]),
      ("qwertyuiop[]\\", [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42]),
      ("asdfghjkl;'", [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39]),
      ("zxcvbnm,./", [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]),
      (" \u{60}", [49, 50])
    ]
    return Dictionary(uniqueKeysWithValues: rows.flatMap { zip($0.1, $0.0.unicodeScalars.map(\.value)) })
  }()

  static func modifiers(_ event: NSEvent) -> TerminalModifiers {
    let flags = event.modifierFlags
    var result = TerminalModifiers()
    if flags.contains(.shift) { result.insert(.shift) }
    if flags.contains(.control) { result.insert(.control) }
    if flags.contains(.option) { result.insert(.option) }
    if flags.contains(.command) { result.insert(.command) }
    if flags.contains(.capsLock) { result.insert(.capsLock) }
    if flags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { result.insert(.rightOption) }
    if flags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0 { result.insert(.rightControl) }
    if flags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { result.insert(.rightShift) }
    if flags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 { result.insert(.rightCommand) }
    return result
  }

  static func stroke(_ event: NSEvent, text: String? = nil) -> TerminalKeystroke {
    let flags = modifiers(event)
    let layout = event.charactersIgnoringModifiers ?? ""
    let raw = event.characters(byApplyingModifiers: []) ?? layout.lowercased()
    let code = raw.unicodeScalars.first?.value ?? 0
    let key = special[event.keyCode] ?? .printable(physical[event.keyCode] ?? code)
    let logical: UInt32
    let typed: String
    switch key {
    case .printable, .keypad:
      logical = (0xf700...0xf8ff).contains(code) || code == 127 || code < 32 ? 0 : code
      typed = text ?? layout
    default:
      logical = 0
      typed = ""
    }
    var consumed = TerminalModifiers()
    if text != nil && flags.contains(.rightOption) { consumed.formUnion([.option, .rightOption]) }
    if flags.contains(.shift) && typed != raw && !typed.isEmpty { consumed.insert(.shift) }
    return TerminalKeystroke(
      key, action: event.isARepeat ? .repeated : .press, modifiers: flags, consumed: consumed,
      text: typed, unshifted: logical)
  }
}
