import Foundation
import GhosttyVt
import OrcaProtocol

/// Owned by the grid. Mouse encoders keep the last cell for motion deduplication.
final class TerminalEventEncoder {
  private var keyboard: GhosttyKeyEncoder?
  private var mouse: GhosttyMouseEncoder?

  deinit {
    ghostty_key_encoder_free(keyboard)
    ghostty_mouse_encoder_free(mouse)
  }

  func key(_ stroke: TerminalKeystroke, terminal: GhosttyTerminal? = nil, application: Bool = false) -> Data {
    if keyboard == nil, ghostty_key_encoder_new(nil, &keyboard) != GHOSTTY_SUCCESS { return Data() }
    if let terminal {
      guard ghostty_key_encoder_set_from_terminal(keyboard, terminal) == GHOSTTY_SUCCESS else {
        return Data()
      }
    } else {
      var cursor = application
      var prefix = true
      ghostty_key_encoder_set(keyboard, GHOSTTY_KEY_ENCODER_OPT_CURSOR_KEY_APPLICATION, &cursor)
      ghostty_key_encoder_set(keyboard, GHOSTTY_KEY_ENCODER_OPT_ALT_ESC_PREFIX, &prefix)
    }
    // Keep right Option available for macOS layouts and dead keys. Left Option is Meta.
    var option = GHOSTTY_OPTION_AS_ALT_LEFT
    ghostty_key_encoder_set(keyboard, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &option)
    var event: GhosttyKeyEvent?
    guard ghostty_key_event_new(nil, &event) == GHOSTTY_SUCCESS else { return Data() }
    defer { ghostty_key_event_free(event) }
    let action: GhosttyKeyAction =
      switch stroke.action {
      case .press: GHOSTTY_KEY_ACTION_PRESS
      case .repeated: GHOSTTY_KEY_ACTION_REPEAT
      case .release: GHOSTTY_KEY_ACTION_RELEASE
      }
    ghostty_key_event_set_action(event, action)
    ghostty_key_event_set_key(event, stroke.key.ghostty)
    ghostty_key_event_set_mods(event, stroke.modifiers.ghostty)
    ghostty_key_event_set_consumed_mods(event, stroke.consumed.ghostty)
    ghostty_key_event_set_unshifted_codepoint(event, stroke.unshifted)
    var text = stroke.text
    if text.unicodeScalars.contains(where: {
      $0.value < 32 || $0.value == 127 || (0xf700...0xf8ff).contains($0.value)
    }) {
      text = ""
    }
    guard text.utf8.count <= 4096 else { return Data() }
    return text.withUTF8 { bytes in
      ghostty_key_event_set_utf8(event, .init(ptr: bytes.baseAddress, len: bytes.count))
      defer { ghostty_key_event_set_utf8(event, GhosttyString()) }
      var buffer = [UInt8](repeating: 0, count: max(128, bytes.count * 8 + 64))
      var written = 0
      let capacity = buffer.count
      guard ghostty_key_encoder_encode(keyboard, event, &buffer, capacity, &written) == GHOSTTY_SUCCESS
      else { return Data() }
      return Data(buffer.prefix(written))
    }
  }

  func pointer(
    _ input: TerminalPointer, terminal: GhosttyTerminal? = nil,
    viewport: TerminalViewport = .init(columns: 1024, rows: 500), pixels: Bool = false, sgr: Bool = false
  ) -> Data {
    guard (0..<viewport.columns).contains(input.cell.column), (0..<viewport.rows).contains(input.cell.row)
    else { return Data() }
    if mouse == nil, ghostty_mouse_encoder_new(nil, &mouse) != GHOSTTY_SUCCESS { return Data() }
    if let terminal {
      guard ghostty_mouse_encoder_set_from_terminal(mouse, terminal) == GHOSTTY_SUCCESS else { return Data() }
    } else {
      var tracking = GHOSTTY_MOUSE_TRACKING_ANY
      var format = sgr ? GHOSTTY_MOUSE_FORMAT_SGR : GHOSTTY_MOUSE_FORMAT_X10
      ghostty_mouse_encoder_set(mouse, GHOSTTY_MOUSE_ENCODER_OPT_EVENT, &tracking)
      ghostty_mouse_encoder_set(mouse, GHOSTTY_MOUSE_ENCODER_OPT_FORMAT, &format)
    }
    var size = GhosttyMouseEncoderSize()
    size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
    size.cell_width = input.cellWidth
    size.cell_height = input.cellHeight
    size.screen_width = size.cell_width * UInt32(viewport.columns)
    size.screen_height = size.cell_height * UInt32(viewport.rows)
    var pressed = input.button != nil && input.action != .release
    var track = true
    ghostty_mouse_encoder_set(mouse, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
    ghostty_mouse_encoder_set(mouse, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &pressed)
    ghostty_mouse_encoder_set(mouse, GHOSTTY_MOUSE_ENCODER_OPT_TRACK_LAST_CELL, &track)
    var event: GhosttyMouseEvent?
    guard ghostty_mouse_event_new(nil, &event) == GHOSTTY_SUCCESS else { return Data() }
    defer { ghostty_mouse_event_free(event) }
    let action: GhosttyMouseAction =
      switch input.action {
      case .press: GHOSTTY_MOUSE_ACTION_PRESS
      case .release: GHOSTTY_MOUSE_ACTION_RELEASE
      case .motion: GHOSTTY_MOUSE_ACTION_MOTION
      }
    ghostty_mouse_event_set_action(event, action)
    if let button = input.button { ghostty_mouse_event_set_button(event, button.ghostty) }
    ghostty_mouse_event_set_mods(event, input.modifiers.ghostty)
    let x = pixels ? input.pixelX : Float(input.cell.column) * Float(size.cell_width)
    let y = pixels ? input.pixelY : Float(input.cell.row) * Float(size.cell_height)
    guard x.isFinite, y.isFinite else { return Data() }
    ghostty_mouse_event_set_position(
      event,
      .init(
        x: min(max(0, x), Float(size.screen_width - 1)), y: min(max(0, y), Float(size.screen_height - 1))))
    var buffer = [UInt8](repeating: 0, count: 96)
    var written = 0
    guard ghostty_mouse_encoder_encode(mouse, event, &buffer, 96, &written) == GHOSTTY_SUCCESS else {
      return Data()
    }
    return Data(buffer.prefix(written))
  }

  static func focus(_ active: Bool) -> Data {
    var bytes = [UInt8](repeating: 0, count: 8)
    var written = 0
    guard
      ghostty_focus_encode(active ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST, &bytes, 8, &written)
        == GHOSTTY_SUCCESS
    else { return Data() }
    return Data(bytes.prefix(written))
  }
}

private extension TerminalModifiers {
  var ghostty: GhosttyMods {
    var mods: GhosttyMods = 0
    if contains(.shift) { mods |= GhosttyMods(GHOSTTY_MODS_SHIFT) }
    if contains(.control) { mods |= GhosttyMods(GHOSTTY_MODS_CTRL) }
    if contains(.option) { mods |= GhosttyMods(GHOSTTY_MODS_ALT) }
    if contains(.command) { mods |= GhosttyMods(GHOSTTY_MODS_SUPER) }
    if contains(.capsLock) { mods |= GhosttyMods(GHOSTTY_MODS_CAPS_LOCK) }
    if contains(.rightOption) { mods |= GhosttyMods(GHOSTTY_MODS_ALT_SIDE) }
    if contains(.rightControl) { mods |= GhosttyMods(GHOSTTY_MODS_CTRL_SIDE) }
    if contains(.rightShift) { mods |= GhosttyMods(GHOSTTY_MODS_SHIFT_SIDE) }
    if contains(.rightCommand) { mods |= GhosttyMods(GHOSTTY_MODS_SUPER_SIDE) }
    return mods
  }
}

private extension TerminalPointer.Button {
  var ghostty: GhosttyMouseButton {
    switch self {
    case .left: GHOSTTY_MOUSE_BUTTON_LEFT
    case .middle: GHOSTTY_MOUSE_BUTTON_MIDDLE
    case .right: GHOSTTY_MOUSE_BUTTON_RIGHT
    case .wheelUp: GHOSTTY_MOUSE_BUTTON_FOUR
    case .wheelDown: GHOSTTY_MOUSE_BUTTON_FIVE
    case .wheelLeft: GHOSTTY_MOUSE_BUTTON_SIX
    case .wheelRight: GHOSTTY_MOUSE_BUTTON_SEVEN
    }
  }
}

private extension TerminalInput.Key {
  var ghostty: GhosttyKey {
    switch self {
    case .up: GHOSTTY_KEY_ARROW_UP
    case .down: GHOSTTY_KEY_ARROW_DOWN
    case .left: GHOSTTY_KEY_ARROW_LEFT
    case .right: GHOSTTY_KEY_ARROW_RIGHT
    case .home: GHOSTTY_KEY_HOME
    case .end: GHOSTTY_KEY_END
    case .pageUp: GHOSTTY_KEY_PAGE_UP
    case .pageDown: GHOSTTY_KEY_PAGE_DOWN
    case .insert: GHOSTTY_KEY_INSERT
    case .delete: GHOSTTY_KEY_DELETE
    case .backspace: GHOSTTY_KEY_BACKSPACE
    case .escape: GHOSTTY_KEY_ESCAPE
    case .tab: GHOSTTY_KEY_TAB
    case .enter: GHOSTTY_KEY_ENTER
    case .modifier(.option, let right): right ? GHOSTTY_KEY_ALT_RIGHT : GHOSTTY_KEY_ALT_LEFT
    case .modifier(.shift, let right): right ? GHOSTTY_KEY_SHIFT_RIGHT : GHOSTTY_KEY_SHIFT_LEFT
    case .modifier(.control, let right): right ? GHOSTTY_KEY_CONTROL_RIGHT : GHOSTTY_KEY_CONTROL_LEFT
    case .modifier(.command, let right): right ? GHOSTTY_KEY_META_RIGHT : GHOSTTY_KEY_META_LEFT
    case .modifier: GHOSTTY_KEY_UNIDENTIFIED
    case .function(let n) where (1...25).contains(n):
      GhosttyKey(rawValue: GHOSTTY_KEY_F1.rawValue + .init(n - 1))
    case .function: GHOSTTY_KEY_UNIDENTIFIED
    case .keypad(let code):
      switch code {
      case 48...57: GhosttyKey(rawValue: GHOSTTY_KEY_NUMPAD_0.rawValue + .init(code - 48))
      case 13: GHOSTTY_KEY_NUMPAD_ENTER
      case 42: GHOSTTY_KEY_NUMPAD_MULTIPLY
      case 43: GHOSTTY_KEY_NUMPAD_ADD
      case 44: GHOSTTY_KEY_NUMPAD_COMMA
      case 45: GHOSTTY_KEY_NUMPAD_SUBTRACT
      case 46: GHOSTTY_KEY_NUMPAD_DECIMAL
      case 47: GHOSTTY_KEY_NUMPAD_DIVIDE
      case 61: GHOSTTY_KEY_NUMPAD_EQUAL
      default: GHOSTTY_KEY_NUMPAD_CLEAR
      }
    case .printable(let code):
      switch code {
      case 65...90: GhosttyKey(rawValue: GHOSTTY_KEY_A.rawValue + .init(code - 65))
      case 97...122: GhosttyKey(rawValue: GHOSTTY_KEY_A.rawValue + .init(code - 97))
      case 48...57: GhosttyKey(rawValue: GHOSTTY_KEY_DIGIT_0.rawValue + .init(code - 48))
      case 32: GHOSTTY_KEY_SPACE
      case 39: GHOSTTY_KEY_QUOTE
      case 44: GHOSTTY_KEY_COMMA
      case 45: GHOSTTY_KEY_MINUS
      case 46: GHOSTTY_KEY_PERIOD
      case 47, 63: GHOSTTY_KEY_SLASH
      case 59: GHOSTTY_KEY_SEMICOLON
      case 61: GHOSTTY_KEY_EQUAL
      case 91: GHOSTTY_KEY_BRACKET_LEFT
      case 92: GHOSTTY_KEY_BACKSLASH
      case 93: GHOSTTY_KEY_BRACKET_RIGHT
      case 96: GHOSTTY_KEY_BACKQUOTE
      default: GHOSTTY_KEY_UNIDENTIFIED
      }
    }
  }
}
