import AppKit
import ForcasCore
import OrcaProtocol
import SwiftUI

/// The transparent responder owns only AppKit text services, shortcuts and pointer events.
/// SwiftUI paints the cells from the exact same viewport and selection coordinates.
struct TerminalResponder: NSViewRepresentable {
  let terminal: TerminalSession
  let screen: TerminalScreen
  let layout: TerminalLayout
  @Binding var selection: TerminalSelection?
  @Binding var composition: String
  @Binding var focused: Bool
  var markedSelection: Binding<NSRange> = .constant(.init(location: 0, length: 0))

  func makeNSView(context: Context) -> InputView { InputView(parent: self) }
  func updateNSView(_ view: InputView, context: Context) {
    view.update(self)
  }

  final class InputView: NSView, @MainActor NSTextInputClient {
    var parent: TerminalResponder
    private var marked = NSAttributedString(string: "")
    private var insertion = NSRange(location: 0, length: 0)
    private var anchor: TerminalCell?
    private var wheel = TerminalWheel()
    private var scrollTarget: Int?
    private var active = false
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init(parent: TerminalResponder) {
      self.parent = parent
      super.init(frame: .zero)
      focusRingType = .none
    }
    required init?(coder: NSCoder) { nil }

    func update(_ next: TerminalResponder) {
      let geometryChanged = parent.layout != next.layout || parent.screen.cursor != next.screen.cursor
      if next.screen.scrollOffset == scrollTarget || parent.screen.totalRows != next.screen.totalRows
        || parent.screen.viewport != next.screen.viewport || parent.screen.alternate != next.screen.alternate
      {
        scrollTarget = nil
      }
      parent = next
      if hasMarkedText() && geometryChanged { inputContext?.invalidateCharacterCoordinates() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window, window !== newWindow {
        NotificationCenter.default.removeObserver(self, name: nil, object: window)
        setActive(false)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(windowFocused), name: NSWindow.didBecomeKeyNotification, object: window)
      center.addObserver(
        self, selector: #selector(windowBlurred), name: NSWindow.didResignKeyNotification, object: window)
      windowFocused()
    }

    @objc private func windowFocused() {
      Task { @MainActor [weak self] in
        guard let self, let window = self.window, window.isVisible, window.isKeyWindow,
          !isHiddenOrHasHiddenAncestor
        else { return }
        if window.firstResponder === self {
          setActive(true)
        } else if !(window.firstResponder is NSTextView) {
          window.makeFirstResponder(self)
        }
      }
    }

    @objc private func windowBlurred() { setActive(false) }

    private func setActive(_ value: Bool) {
      guard value != active else { return }
      active = value
      if parent.screen.focusEvents && parent.screen.atBottom {
        parent.terminal.type(value ? "\u{1b}[I" : "\u{1b}[O")
      }
      Task { @MainActor [weak self] in
        guard let self, active == value else { return }
        parent.focused = value
      }
    }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      setActive(window?.isKeyWindow == true)
      return true
    }
    override func resignFirstResponder() -> Bool {
      guard super.resignFirstResponder() else { return false }
      setActive(false)
      inputContext?.discardMarkedText()
      unmarkText()
      return true
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    @objc func copy(_ sender: Any?) {
      guard let text = parent.selection?.text(from: parent.screen), !text.isEmpty else { return }
      let board = NSPasteboard.general
      board.clearContents()
      board.setString(text, forType: .string)
    }
    @objc func paste(_ sender: Any?) {
      guard let text = NSPasteboard.general.string(forType: .string), text.utf8.count <= 1_048_576 else {
        NSSound.beep()
        return
      }
      pasteText(text)
    }
    func pasteText(_ text: String) {
      if hasMarkedText() {
        inputContext?.discardMarkedText()
        unmarkText()
      }
      parent.selection = nil
      for chunk in TerminalInput.paste(text, bracketed: parent.screen.bracketedPaste) {
        parent.terminal.type(chunk)
      }
    }
    @objc func clearScrollback(_ sender: Any?) {
      parent.selection = nil
      scrollTarget = nil
      let session = parent.terminal
      let selection = session.selection
      Task { @MainActor in
        guard selection == session.selection else { return }
        await session.clearScrollback()
      }
    }
    override func selectAll(_ sender: Any?) {
      parent.selection = .init(
        .init(column: 0, row: 0),
        .init(column: parent.screen.viewport.columns - 1, row: parent.screen.viewport.rows - 1))
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
      return shortcut(event) || super.performKeyEquivalent(with: event)
    }
    private func shortcut(_ event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let key = event.charactersIgnoringModifiers?.lowercased()
      if flags == [.command, .option], key == "k" {
        clearScrollback(nil)
        return true
      }
      if flags == .command {
        switch key {
        case "c":
          copy(nil)
          return true
        case "v":
          paste(nil)
          return true
        case "a":
          selectAll(nil)
          return true
        default: break
        }
      }
      return false
    }
    private func modifiers(_ e: NSEvent) -> TerminalModifiers {
      var value = TerminalModifiers()
      if e.modifierFlags.contains(.shift) { value.insert(.shift) }
      if e.modifierFlags.contains(.option) { value.insert(.option) }
      if e.modifierFlags.contains(.control) { value.insert(.control) }
      return value
    }
    private static let keys: [UInt16: TerminalInput.Key] = [
      36: .enter, 76: .enter, 48: .tab, 51: .backspace, 53: .escape, 114: .insert, 115: .home, 116: .pageUp,
      117: .delete,
      119: .end, 121: .pageDown, 123: .left, 124: .right, 125: .down, 126: .up, 122: .function(1),
      120: .function(2),
      99: .function(3), 118: .function(4), 96: .function(5), 97: .function(6), 98: .function(7),
      100: .function(8),
      101: .function(9), 109: .function(10), 103: .function(11), 111: .function(12), 105: .function(13),
      107: .function(14), 113: .function(15), 106: .function(16), 64: .function(17), 79: .function(18),
      80: .function(19), 90: .function(20)
    ]

    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.contains(.command) {
        if !shortcut(event) { super.keyDown(with: event) }
        return
      }
      parent.selection = nil
      if hasMarkedText() {
        interpretKeyEvents([event])
        return
      }
      let flags = modifiers(event)
      if let key = Self.keys[event.keyCode] {
        if flags == .shift && !parent.screen.alternate {
          switch key {
          case .pageUp:
            scroll(lines: parent.screen.viewport.rows)
            return
          case .pageDown:
            scroll(lines: -parent.screen.viewport.rows)
            return
          default: break
          }
        }
        parent.terminal.type(
          TerminalInput.encode(key, modifiers: flags, application: parent.screen.applicationCursor))
        return
      }
      if flags.contains(.control), let raw = event.charactersIgnoringModifiers,
        let value = TerminalInput.control(raw)
      {
        parent.terminal.type((flags.contains(.option) ? "\u{1b}" : "") + value)
        return
      }
      if flags.contains(.option), let raw = event.charactersIgnoringModifiers, !raw.isEmpty {
        parent.terminal.type("\u{1b}" + raw)
        return
      }
      interpretKeyEvents([event])
    }

    private func string(_ value: Any) -> String {
      (value as? NSAttributedString)?.string ?? value as? String ?? ""
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
      var text = self.string(string)
      if hasMarkedText(), replacementRange.location != NSNotFound,
        let range = Range(replacementRange, in: marked.string)
      {
        text = marked.string.replacingCharacters(in: range, with: text)
      }
      unmarkText()
      parent.selection = nil
      parent.terminal.type(text)
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      let value = string as? NSAttributedString ?? NSAttributedString(string: self.string(string))
      if hasMarkedText(), replacementRange.location != NSNotFound,
        Range(replacementRange, in: marked.string) != nil
      {
        let next = NSMutableAttributedString(attributedString: marked)
        next.replaceCharacters(in: replacementRange, with: value)
        marked = next
      } else {
        marked = value
      }
      let index = min(marked.length, max(0, selectedRange.location))
      insertion = NSRange(location: index, length: min(marked.length - index, max(0, selectedRange.length)))
      parent.markedSelection.wrappedValue = insertion
      parent.composition = marked.string
      inputContext?.invalidateCharacterCoordinates()
    }
    func unmarkText() {
      guard hasMarkedText() || !parent.composition.isEmpty else { return }
      marked = NSAttributedString(string: "")
      insertion = NSRange(location: 0, length: 0)
      parent.markedSelection.wrappedValue = insertion
      parent.composition = ""
    }
    func markedRange() -> NSRange { .init(location: hasMarkedText() ? 0 : NSNotFound, length: marked.length) }
    func selectedRange() -> NSRange { insertion }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
      [.underlineStyle, .markedClauseSegment]
    }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
      -> NSAttributedString?
    {
      guard hasMarkedText(), range.location != NSNotFound, range.location < marked.length else { return nil }
      let visible = NSIntersectionRange(range, NSRange(location: 0, length: marked.length))
      actualRange?.pointee = visible
      return marked.attributedSubstring(from: visible)
    }
    private var gridOrigin: CGPoint {
      CGPoint(
        x: max(0, (bounds.width - parent.layout.size.width) / 2),
        y: max(0, (bounds.height - parent.layout.size.height) / 2))
    }

    private var markedLine: TerminalLayout.MarkedLine {
      parent.layout.markedLine(marked.string, at: parent.screen.cursor, insertion: insertion.location)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
      guard let window else { return .zero }
      let line = markedLine
      let start = range.location > marked.length ? insertion.location : max(0, range.location)
      let length = max(0, min(marked.length - start, range.length))
      actualRange?.pointee = .init(location: start, length: length)
      let x = line.x(at: start)
      let rect = NSRect(
        x: x + gridOrigin.x, y: line.frame.minY + gridOrigin.y,
        width: max(1, line.x(at: start + length) - x), height: TerminalLayout.row)
      return window.convertToScreen(convert(rect, to: nil))
    }
    func characterIndex(for point: NSPoint) -> Int {
      guard let window, hasMarkedText() else { return NSNotFound }
      let local = convert(window.convertPoint(fromScreen: point), from: nil)
      let line = markedLine
      let offset = CGPoint(x: local.x - gridOrigin.x, y: local.y - gridOrigin.y)
      guard line.frame.contains(offset) else { return NSNotFound }
      return CTLineGetStringIndexForPosition(line.line, CGPoint(x: offset.x - line.frame.minX, y: 0))
    }
    override func doCommand(by selector: Selector) {
      switch selector {
      case #selector(insertNewline(_:)): parent.terminal.type("\r")
      case #selector(insertTab(_:)): parent.terminal.type("\t")
      case #selector(deleteBackward(_:)): parent.terminal.type("\u{7f}")
      case #selector(cancelOperation(_:)): unmarkText()
      default: break
      }
    }

    private func cell(_ event: NSEvent) -> TerminalCell {
      let point = convert(event.locationInWindow, from: nil)
      let cell = parent.layout.cell(CGPoint(x: point.x - gridOrigin.x, y: point.y - gridOrigin.y))
      return .init(
        column: min(cell.column, parent.screen.viewport.columns - 1),
        row: min(cell.row, parent.screen.viewport.rows - 1))
    }
    private func report(_ event: NSEvent, button: Int, release: Bool = false) -> Bool {
      guard parent.screen.mouseMode > 0, !event.modifierFlags.contains(.shift),
        !event.modifierFlags.contains(.option)
      else { return false }
      if release && parent.screen.mouseMode == 9 { return true }
      if let data = TerminalInput.mouse(
        button: button, at: cell(event), release: release, sgr: parent.screen.sgrMouse,
        modifiers: modifiers(event))
      {
        parent.terminal.type(data)
      }
      return true
    }
    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      anchor = nil
      if event.modifierFlags.contains(.control), parent.screen.mouseMode == 0 {
        showMenu(event)
        return
      }
      guard !report(event, button: 0) else { return }
      let cell = cell(event)
      anchor = cell
      if event.clickCount >= 3 {
        parent.selection = .init(
          .init(column: 0, row: cell.row), .init(column: parent.screen.viewport.columns - 1, row: cell.row))
      } else if event.clickCount == 2 {
        parent.selection = parent.screen.word(at: cell)
      } else if event.modifierFlags.contains(.shift), let selection = parent.selection {
        anchor = cell < selection.start ? selection.end : selection.start
        if let anchor { parent.selection = parent.screen.selection(from: anchor, to: cell) }
      } else {
        parent.selection = nil
      }
    }
    override func mouseDragged(with event: NSEvent) {
      if let anchor {
        parent.selection = parent.screen.selection(from: anchor, to: cell(event))
      } else if parent.screen.mouseMode >= 1002 {
        _ = report(event, button: 32)
      }
    }
    override func mouseMoved(with event: NSEvent) {
      if parent.screen.mouseMode == 1003 { _ = report(event, button: 35) }
    }
    override func mouseUp(with event: NSEvent) {
      if anchor == nil { _ = report(event, button: 0, release: true) }
      anchor = nil
    }
    override func rightMouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      if !report(event, button: 2) { showMenu(event) }
    }

    func terminalMenu() -> NSMenu {
      let menu = NSMenu()
      menu.autoenablesItems = false
      func add(_ label: String, _ action: Selector, key: String, enabled: Bool = true) -> NSMenuItem {
        let item = menu.addItem(withTitle: label, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = enabled
        return item
      }
      _ = add("Copy", #selector(copy(_:)), key: "c", enabled: parent.selection != nil)
      _ = add("Paste", #selector(paste(_:)), key: "v", enabled: parent.terminal.canControl)
      _ = add("Select All", #selector(selectAll(_:)), key: "a")
      menu.addItem(.separator())
      add("Clear", #selector(clearScrollback(_:)), key: "k").keyEquivalentModifierMask = [.option, .command]
      return menu
    }
    private func showMenu(_ event: NSEvent) {
      NSMenu.popUpContextMenu(terminalMenu(), with: event, for: self)
    }
    override func rightMouseUp(with event: NSEvent) { _ = report(event, button: 2, release: true) }
    override func otherMouseDown(with event: NSEvent) { _ = report(event, button: 1) }
    override func otherMouseUp(with event: NSEvent) { _ = report(event, button: 1, release: true) }
    override func scrollWheel(with event: NSEvent) {
      let step = wheel.lines(
        delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
        began: event.phase.contains(.began))
      guard step != 0 else { return }
      if parent.screen.mouseMode != 0, event.modifierFlags.intersection([.shift, .option]).isEmpty {
        for _ in 0..<abs(step) { _ = report(event, button: step > 0 ? 64 : 65) }
      } else if parent.screen.alternate {
        let arrow = TerminalInput.encode(step > 0 ? .up : .down, application: parent.screen.applicationCursor)
        parent.terminal.type(String(repeating: arrow, count: abs(step)))
      } else {
        scroll(lines: step)
      }
    }
    private func scroll(lines: Int) {
      let screen = parent.screen
      let bottom = max(0, screen.totalRows - screen.viewport.rows)
      let current = scrollTarget ?? screen.scrollOffset
      let target = min(bottom, max(0, current - lines))
      guard target != current else { return }
      scrollTarget = target
      parent.terminal.scroll(to: target)
    }
  }
}

/// Coalesce sub-row movement without losing momentum between trackpad events.
struct TerminalWheel {
  private var remainder: CGFloat = 0
  mutating func lines(delta: CGFloat, precise: Bool, began: Bool) -> Int {
    if began || (delta != 0 && delta.sign != remainder.sign) { remainder = 0 }
    remainder += precise ? delta / TerminalLayout.row : delta
    let count = Int(remainder)
    remainder -= CGFloat(count)
    return max(-32, min(32, count))
  }
}
