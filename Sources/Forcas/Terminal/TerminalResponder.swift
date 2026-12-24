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

  var menu: Binding<TerminalMenu?> = .constant(nil)
  var onFind: () -> Void = {}
  var closeFind: (() -> Void)?
  var focusRequest = 0
  var hoveredLink: Binding<TerminalLink?> = .constant(nil)
  var openLink: @MainActor (TerminalLink) -> Void = TerminalLinkOpener.open
  var surfaceID: SurfaceID? = nil

  func makeNSView(context: Context) -> InputView { InputView(parent: self) }
  func updateNSView(_ view: InputView, context: Context) {
    view.update(self)
  }

  final class InputView: NSView, @MainActor NSTextInputClient {
    var parent: TerminalResponder
    private var marked = NSAttributedString(string: "")
    private var insertion = NSRange(location: 0, length: 0)
    private var interpreting: NSEvent?
    private var pressed: [UInt16: TerminalKeystroke] = [:]
    private var pressedOn: UUID?
    private var anchor: TerminalCell?
    private var unit: TerminalSelectionUnit = .cells
    private var dragPoint: CGPoint?
    private var dragScroll: Task<Void, Never>?
    private var wheel = TerminalWheel()
    private var horizontalWheel = TerminalWheel()
    private var scrollTarget: Int?
    private var active = false
    private var tracking: NSTrackingArea?
    var hoverTask: Task<Void, Never>?
    var hoverCell: TerminalCell?
    private var commandClick = false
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
      let surfaceChanged = parent.surfaceID != next.surfaceID || parent.terminal !== next.terminal
      let hadHover = hoverCell != nil
      if surfaceChanged {
        hoverTask?.cancel()
        hoverTask = nil
        hoverCell = nil
        stopDrag()
        pressed.removeAll()
        pressedOn = nil
        wheel = TerminalWheel()
        horizontalWheel = TerminalWheel()
        scrollTarget = nil
        commandClick = false
        if hasMarkedText() {
          marked = NSAttributedString(string: "")
          insertion = NSRange(location: 0, length: 0)
          inputContext?.discardMarkedText()
        }
      }
      if parent.focusRequest != next.focusRequest {
        Task { @MainActor [weak self] in
          guard let self, self.parent.focusRequest == next.focusRequest else { return }
          self.window?.makeFirstResponder(self)
        }
      }
      let geometryChanged =
        parent.layout != next.layout || parent.screen.inputCursor != next.screen.inputCursor
        || parent.screen.scrollOffset != next.screen.scrollOffset
      if hoverCell != nil && (geometryChanged || parent.screen.rows != next.screen.rows) {
        Task { @MainActor [weak self] in self?.clearHover() }
      }
      if next.screen.scrollOffset == scrollTarget || parent.screen.totalRows != next.screen.totalRows
        || parent.screen.viewport != next.screen.viewport || parent.screen.alternate != next.screen.alternate
      {
        scrollTarget = nil
      }
      parent = next
      if surfaceChanged {
        if hadHover, window?.isKeyWindow == true { NSCursor.iBeam.set() }
        windowFocused()
      }
      if hasMarkedText() && geometryChanged { inputContext?.invalidateCharacterCoordinates() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window, window !== newWindow {
        clearHover()
        stopDrag()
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
      if !value {
        // AppKit may send the matching keyUp to another responder or another app.
        for code in pressed.keys.sorted() { release(code, modifiers: []) }
      }
      guard value != active else { return }
      active = value
      if !value {
        clearHover()
        stopDrag()
        if parent.menu.wrappedValue != nil { parent.menu.wrappedValue = nil }
      }
      if parent.screen.focusEvents { parent.terminal.input(.focus(value)) }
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
        rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      tracking = area
    }

    @objc func copy(_ sender: Any?) {
      guard parent.selection != nil else { return }
      let session = parent.terminal
      let board = NSPasteboard.general
      let count = board.changeCount
      Task { @MainActor in
        guard let text = await session.selectedText(), !text.isEmpty, count == board.changeCount else {
          return
        }
        board.clearContents()
        board.setString(text, forType: .string)
      }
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
      parent.terminal.input(.paste(text))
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
      let start = TerminalCell(column: 0, row: 0)
      parent.terminal.selectText(.init(start, start), unit: .all)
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
        if event.keyCode == 125 || event.keyCode == 126 {
          scrollTarget = nil
          parent.terminal.jumpToPrompt(event.keyCode == 126 ? -1 : 1)
          return true
        }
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
        case "f":
          parent.onFind()
          return true
        default: break
        }
      }
      return false
    }
    private func ownsKeys() -> Bool {
      let generation = parent.terminal.inputGeneration
      if generation != pressedOn {
        pressed.removeAll()
        pressedOn = generation
      }
      return generation != nil
    }

    private func sendKey(_ event: NSEvent, text: String? = nil) {
      guard ownsKeys() else { return }
      let stroke = TerminalKeys.stroke(event, text: text)
      pressed[event.keyCode] = stroke
      parent.terminal.input(.key(stroke))
    }

    override func keyDown(with event: NSEvent) {
      if var menu = parent.menu.wrappedValue {
        switch event.keyCode {
        case 125, 126:
          menu.move(event.keyCode == 125 ? 1 : -1)
          parent.menu.wrappedValue = menu
        case 36, 76:
          parent.menu.wrappedValue = nil
          if let active = menu.active { menu.perform(active) }
        default: parent.menu.wrappedValue = nil
        }
        return
      }
      if event.modifierFlags.contains(.command) {
        if shortcut(event) { return }
        // AppKit already offered this chord to the menu via performKeyEquivalent.
        // Preserve Super for unclaimed combinations in enhanced keyboard mode.
        if parent.screen.kittyKeyboardFlags != 0, !hasMarkedText() {
          parent.selection = nil
          sendKey(event)
        } else {
          super.keyDown(with: event)
        }
        return
      }
      if event.keyCode == 53, !hasMarkedText(), let close = parent.closeFind {
        close()
        return
      }
      parent.selection = nil
      if hasMarkedText() {
        interpretKeyEvents([event])
        return
      }
      let flags = TerminalKeys.modifiers(event)
      if let key = TerminalKeys.special[event.keyCode] {
        if event.modifierFlags.intersection([.shift, .option, .control]) == .shift,
          parent.screen.kittyKeyboardFlags == 0, !parent.screen.alternate
        {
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
        sendKey(event)
      } else if flags.contains(.control) || (flags.contains(.option) && !flags.contains(.rightOption)) {
        sendKey(event)
      } else {
        // Let the text system arbitrate dead keys and IME. Only an ordinary one-key
        // commit is encoded as a key. A composition is committed exactly once as text.
        interpreting = event
        defer { interpreting = nil }
        interpretKeyEvents([event])
      }
    }

    override func keyUp(with event: NSEvent) {
      release(event.keyCode, modifiers: TerminalKeys.modifiers(event))
    }

    private func release(_ code: UInt16, modifiers: TerminalModifiers) {
      guard ownsKeys(), let stroke = pressed.removeValue(forKey: code) else { return }
      parent.terminal.input(
        .key(
          .init(
            stroke.key, action: .release, modifiers: modifiers,
            consumed: stroke.consumed, unshifted: stroke.unshifted)))
    }

    override func flagsChanged(with event: NSEvent) {
      if event.modifierFlags.contains(.command), let window {
        updateHover(window.convertPoint(fromScreen: NSEvent.mouseLocation))
      } else {
        clearHover()
      }
      guard let (modifier, right) = TerminalKeys.modifierKeys[event.keyCode],
        !hasMarkedText(), parent.screen.kittyKeyboardFlags != 0, ownsKeys()
      else { return }
      let flags = TerminalKeys.modifiers(event)
      let down = flags.contains(modifier) && pressed[event.keyCode] == nil
      let stroke = TerminalKeystroke(
        .modifier(modifier, right: right),
        action: down ? .press : .release, modifiers: flags)
      if down {
        pressed[event.keyCode] = stroke
      } else if pressed.removeValue(forKey: event.keyCode) == nil {
        return
      }
      parent.terminal.input(.key(stroke))
    }

    private func string(_ value: Any) -> String {
      (value as? NSAttributedString)?.string ?? value as? String ?? ""
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
      let fromIME = hasMarkedText()
      var text = self.string(string)
      if hasMarkedText(), replacementRange.location != NSNotFound,
        let range = Range(replacementRange, in: marked.string)
      {
        text = marked.string.replacingCharacters(in: range, with: text)
      }
      unmarkText()
      parent.selection = nil
      if !fromIME, let event = interpreting, text.count == 1, replacementRange.location == NSNotFound {
        sendKey(event, text: text)
      } else {
        parent.terminal.type(text)
      }
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      interpreting = nil
      if !hasMarkedText(), !parent.screen.atBottom { parent.terminal.scroll(to: parent.screen.totalRows) }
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
    var gridOrigin: CGPoint {
      CGPoint(
        x: max(0, (bounds.width - parent.layout.size.width) / 2),
        y: max(0, (bounds.height - parent.layout.size.height) / 2))
    }

    private var markedLine: TerminalLayout.MarkedLine {
      parent.layout.markedLine(marked.string, at: parent.screen.inputCursor, insertion: insertion.location)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
      guard let window else { return .zero }
      let line = markedLine
      let start = range.location > marked.length ? insertion.location : max(0, range.location)
      let length = max(0, min(marked.length - start, range.length))
      let proposed = NSRange(location: start, length: length)
      let actual =
        length > 0 ? (marked.string as NSString).rangeOfComposedCharacterSequences(for: proposed) : proposed
      actualRange?.pointee = actual
      let width = max(1, parent.layout.size.width)
      let x = min(width - 1, max(0, line.x(at: actual.location)))
      let rect = NSRect(
        x: x + gridOrigin.x, y: line.frame.minY + gridOrigin.y,
        width: max(1, min(width, line.x(at: NSMaxRange(actual))) - x), height: TerminalLayout.row)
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
      case #selector(insertNewline(_:)): parent.terminal.input(.key(.init(.enter)))
      case #selector(insertTab(_:)): parent.terminal.input(.key(.init(.tab)))
      case #selector(deleteBackward(_:)): parent.terminal.input(.key(.init(.backspace)))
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
    private func report(
      _ event: NSEvent, _ action: TerminalPointer.Action, button: TerminalPointer.Button?
    ) -> Bool {
      guard parent.screen.mouseMode > 0, !event.modifierFlags.contains(.shift),
        !event.modifierFlags.contains(.command)
      else { return false }
      let point = convert(event.locationInWindow, from: nil)
      let layout = parent.layout
      let scale = layout.scale
      let pointer = TerminalPointer(
        action, button: button, modifiers: TerminalKeys.modifiers(event), cell: cell(event),
        pixelX: Float((point.x - gridOrigin.x) * scale), pixelY: Float((point.y - gridOrigin.y) * scale),
        cellWidth: layout.cellSize.width, cellHeight: layout.cellSize.height)
      parent.terminal.input(.pointer(pointer))
      return true
    }
    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      stopDrag()
      commandClick = event.modifierFlags.contains(.command)
      if commandClick {
        openLink(at: event.locationInWindow)
        return
      }
      if event.modifierFlags.contains(.control), parent.screen.mouseMode == 0 {
        showMenu(event)
        return
      }
      guard !report(event, .press, button: .left) else { return }
      let cell = cell(event).offset(rows: parent.screen.scrollOffset)
      anchor = cell
      if event.clickCount >= 3 {
        unit = .lines
        parent.terminal.selectText(.init(cell, cell), unit: .lines)
      } else if event.clickCount == 2 {
        unit = .words
        parent.terminal.selectText(.init(cell, cell), unit: .words)
      } else if event.modifierFlags.contains(.shift), let selection = parent.selection {
        anchor = cell < selection.start ? selection.end : selection.start
        if let anchor { parent.selection = parent.screen.selection(from: anchor, to: cell) }
      } else {
        parent.selection = nil
      }
    }

    private func stopDrag() {
      dragScroll?.cancel()
      dragScroll = nil
      dragPoint = nil
      anchor = nil
      unit = .cells
    }

    /// Use buffer coordinates throughout. The last pointer location remains valid while
    /// AppKit is no longer delivering events because the mouse stopped beyond an edge.
    private func extendDrag() {
      guard let anchor, let dragPoint, let screen = parent.terminal.screen else { return }
      let local = parent.layout.cell(dragPoint)
      let end = TerminalCell(
        column: min(local.column, screen.viewport.columns - 1),
        row: screen.scrollOffset + min(local.row, screen.viewport.rows - 1))
      let range = screen.selection(from: anchor, to: end)
      if unit != .cells || range != parent.selection { parent.terminal.selectText(range, unit: unit) }
    }

    private var dragStep: Int {
      guard let point = dragPoint else { return 0 }
      let height = parent.layout.size.height
      let edge: CGFloat = 5
      if point.y < edge { return -min(8, 1 + Int((edge - point.y) / TerminalLayout.row)) }
      if point.y > height - edge { return min(8, 1 + Int((point.y - height + edge) / TerminalLayout.row)) }
      return 0
    }

    private func trackDragScroll() {
      if dragStep == 0 {
        dragScroll?.cancel()
        dragScroll = nil
        return
      }
      guard dragScroll == nil else { return }
      dragScroll = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
          guard let self, self.window != nil, self.anchor != nil,
            let screen = self.parent.terminal.screen, !screen.alternate
          else { return }
          self.extendDrag()
          let bottom = max(0, screen.totalRows - screen.viewport.rows)
          let next = min(bottom, max(0, screen.scrollOffset + self.dragStep))
          if next != screen.scrollOffset { self.parent.terminal.scroll(to: next) }
        }
      }
    }

    override func mouseDragged(with event: NSEvent) {
      guard !commandClick else { return }
      if anchor != nil {
        let point = convert(event.locationInWindow, from: nil)
        dragPoint = CGPoint(x: point.x - gridOrigin.x, y: point.y - gridOrigin.y)
        extendDrag()
        trackDragScroll()
      } else if parent.screen.mouseMode >= 1002 {
        _ = report(event, .motion, button: .left)
      }
    }
    override func mouseMoved(with event: NSEvent) {
      if event.modifierFlags.contains(.command) {
        updateHover(event.locationInWindow)
        return
      }
      clearHover()
      if parent.screen.mouseMode == 1003 { _ = report(event, .motion, button: nil) }
    }
    override func mouseExited(with event: NSEvent) { clearHover() }
    override func mouseUp(with event: NSEvent) {
      if commandClick {
        commandClick = false
        return
      }
      if anchor == nil { _ = report(event, .release, button: .left) }
      if dragPoint != nil { extendDrag() }
      stopDrag()
    }
    override func rightMouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      if !report(event, .press, button: .right) { showMenu(event) }
    }

    func terminalMenu(at origin: CGPoint = .zero) -> TerminalMenu {
      TerminalMenu(
        origin: origin, canCopy: parent.selection != nil,
        canPaste: parent.terminal.canControl && parent.terminal.controlling
      ) { [weak self] command in
        switch command {
        case .copy: self?.copy(nil)
        case .paste: self?.paste(nil)
        case .selectAll: self?.selectAll(nil)
        case .clear: self?.clearScrollback(nil)
        }
      }
    }
    private func showMenu(_ event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      parent.menu.wrappedValue = terminalMenu(
        at: .init(
          x: point.x - gridOrigin.x, y: point.y - gridOrigin.y))
    }
    override func rightMouseDragged(with event: NSEvent) { _ = report(event, .motion, button: .right) }
    override func otherMouseDragged(with event: NSEvent) { _ = report(event, .motion, button: .middle) }
    override func rightMouseUp(with event: NSEvent) { _ = report(event, .release, button: .right) }
    override func otherMouseDown(with event: NSEvent) { _ = report(event, .press, button: .middle) }
    override func otherMouseUp(with event: NSEvent) { _ = report(event, .release, button: .middle) }
    override func scrollWheel(with event: NSEvent) {
      let tracking =
        parent.screen.mouseMode != 0 && event.modifierFlags.intersection([.shift, .command]).isEmpty
      if tracking, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
        let step = horizontalWheel.lines(
          delta: event.scrollingDeltaX, precise: event.hasPreciseScrollingDeltas,
          began: event.phase.contains(.began))
        for _ in 0..<abs(step) { _ = report(event, .press, button: step > 0 ? .wheelLeft : .wheelRight) }
        return
      }
      let step = wheel.lines(
        delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
        began: event.phase.contains(.began))
      guard step != 0 else { return }
      if tracking {
        for _ in 0..<abs(step) { _ = report(event, .press, button: step > 0 ? .wheelUp : .wheelDown) }
      } else if parent.screen.alternate {
        guard parent.screen.alternateScroll else { return }
        for _ in 0..<abs(step) { parent.terminal.input(.key(.init(step > 0 ? .up : .down))) }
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
