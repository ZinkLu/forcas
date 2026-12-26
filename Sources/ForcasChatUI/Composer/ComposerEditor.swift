import AppKit
import OrcaProtocol
import SwiftUI

private enum ComposerKeyCode {
  static let returnKey: UInt16 = 36
  static let tab: UInt16 = 48
  static let delete: UInt16 = 51
  static let escape: UInt16 = 53
  static let enter: UInt16 = 76
  static let downArrow: UInt16 = 125
  static let upArrow: UInt16 = 126
}

enum ComposerKey: Equatable {
  case up, down, tab, escape, steerHead
  case submit(command: Bool)
}

enum ComposerMotion {
  /// Matches `ChatLayout.insetAnimation` and the WebView's `--fx-inset` (`230ms cubic-bezier(0.22, 1, 0.36, 1)`)
  /// so the composer glass shell, docked summaries, "Latest message" button, and chat stream move in lockstep.
  static let growth: Animation = .timingCurve(0.22, 1, 0.36, 1, duration: 0.23)
}

/// The editor owns selection, undo and input method state. Suggestions never replace an unrelated draft.
@MainActor
final class ComposerEditorHandle {
  weak var view: ComposerTextView?

  func focus() {
    guard let view, view.isEditable else { return }
    view.window?.makeFirstResponder(view)
  }

  enum FocusAttempt: Equatable { case taken, declined, unavailable }

  /// Take the keyboard for the host's focus request, but never from another text field, such as a
  /// question's answer or a search field. A composer that's leaving the window doesn't count.
  func claimFocus() -> FocusAttempt {
    guard let view, view.isEditable, let window = view.window else { return .unavailable }
    if window.firstResponder === view { return .taken }
    if let other = window.firstResponder as? NSTextView, !(other is ComposerTextView) { return .declined }
    return window.makeFirstResponder(view) ? .taken : .declined
  }

  func insert(_ command: OrcaComposerCommand, for token: ComposerToken) -> Bool {
    guard let view, view.isEditable, !view.hasMarkedText(), view.token == token else { return false }
    focus()
    let replacement = token.insertion(command)
    view.insertText(replacement, replacementRange: token.replacementRange)
    if let separator = token.remainder.first, !separator.isNewline {
      let next = token.replacementRange.location + replacement.utf16.count + separator.utf16.count
      if next <= view.string.utf16.count { view.setSelectedRange(NSRange(location: next, length: 0)) }
    }
    return true
  }
}

extension ComposerFocus {
  /// Act on the host's focus request once. Take the keyboard while the chat is writable, wait while it may
  /// still become writable, and retire the request when it lapses or a question owns the keyboard.
  /// - Returns: Whether the request is settled. A cancelled one is not.
  @MainActor
  static func settle(
    _ request: ChatFocusRequest, handled: Int?, writable: Bool, promptOwnsFocus: Bool,
    editor: ComposerEditorHandle
  ) async -> Bool {
    var tries = 0
    while true {
      let decision = decide(request, handled: handled, writable: writable, promptOwnsFocus: promptOwnsFocus)
      if decision == .idle { return false }
      if decision == .wait {
        // A chat that becomes writable after the request lapses leaves the keyboard alone.
        do {
          try await Task.sleep(until: request.issued + ChatFocusRequest.lifetime, clock: .continuous)
        } catch { return false }
        continue
      }
      if decision == .claim, editor.claimFocus() == .unavailable, tries < 6 {
        // The editor can join the window a frame after the chat appears.
        tries += 1
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return false }
        continue
      }
      return true
    }
  }
}

struct ComposerEditor: NSViewRepresentable {
  @Binding var text: String
  let handle: ComposerEditorHandle
  let editable: Bool
  let placeholder: String
  var maxLines = 6
  var onFocus: (Bool) -> Void = { _ in }
  var onToken: (ComposerToken?) -> Void = { _ in }
  var onKey: (ComposerKey) -> Bool = { _ in false }
  var onPaste: ((NSPasteboard, NSRange) -> Bool)?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    let clip = ComposerClipView()
    clip.drawsBackground = false
    scroll.contentView = clip
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.automaticallyAdjustsContentInsets = false
    scroll.focusRingType = .none
    let view = ComposerTextView(frame: .zero)
    view.configure()
    scroll.documentView = view
    handle.view = view
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? ComposerTextView else { return }
    view.update(self, glass: glass, reduceMotion: reduceMotion)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite,
      let view = nsView.documentView as? ComposerTextView
    else { return nil }
    let height = view.height(for: width, lines: maxLines)
    view.recordMeasuredHeight(height)
    return .init(width: width, height: height)
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
    (scroll.documentView as? ComposerTextView)?.editor = nil
  }
}

/// Pins the clip origin to `(0, 0)` whenever the draft fits without scrolling so animating the scroll
/// view's height upward never scrolls the top line out of view or introduces bounds jitter.
private final class ComposerClipView: NSClipView {
  override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
    if let view = documentView as? ComposerTextView, view.fitsWithoutScrolling {
      return NSRect(origin: .zero, size: proposedBounds.size)
    }
    return super.constrainBoundsRect(proposedBounds)
  }
}

/// Style only committed references. The backing string, clipboard and host payload stay plain text.
enum ComposerPills {
  private static let expression = try? NSRegularExpression(
    pattern: #"(?<!\S)(?:@"(?:\\.|[^"\\\r\n])+"|[@$](?![$("])[^\s\x60]+|^/[\w:-]+)(?=[ \t])"#)

  static func ranges(in text: String) -> [NSRange] {
    guard text.contains("@") || text.contains("$") || text.contains("/") else { return [] }
    return expression?.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range) ?? []
  }
}

final class ComposerTextView: NSTextView, NSTextViewDelegate {
  private static let bodyFont = NSFont.systemFont(ofSize: 13, weight: .regular)
  var editor: ComposerEditor?
  private var glass = Glass(.light)
  private var reduceMotion = false
  private var pills: [NSRange] = []
  private var updating = false
  private let lineHeight: CGFloat = 18
  private var lastMeasuredHeight: CGFloat = 18
  private let history = UndoManager()
  private var focused: Bool { window?.firstResponder === self }
  private var effectiveWidth: CGFloat {
    bounds.width > 1 ? bounds.width : (enclosingScrollView?.contentSize.width ?? 0)
  }
  var fitsWithoutScrolling: Bool {
    let width = effectiveWidth
    guard width > 1 else { return true }
    let lines = editor?.maxLines ?? 6
    return contentHeight(for: width, lines: lines) <= lineHeight * CGFloat(lines)
  }
  var token: ComposerToken? {
    guard selectedRange().length == 0, !hasMarkedText() else { return nil }
    return ComposerToken(string, caret: selectedRange().location)
  }

  func configure() {
    isRichText = false
    importsGraphics = false
    drawsBackground = false
    focusRingType = .none
    isHorizontallyResizable = false
    isVerticallyResizable = true
    autoresizingMask = [.width]
    maxSize = .init(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textContainerInset = .zero
    textContainer?.lineFragmentPadding = 0
    textContainer?.widthTracksTextView = true
    allowsUndo = true
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isContinuousSpellCheckingEnabled = false
    isGrammarCheckingEnabled = false
    isAutomaticTextCompletionEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
    smartInsertDeleteEnabled = false
    font = Self.bodyFont
    defaultParagraphStyle = baseParagraphStyle()
    typingAttributes = baseAttributes()
    delegate = self
    setAccessibilityLabel("Message")
  }

  func undoManager(for view: NSTextView) -> UndoManager? { history }

  func recordMeasuredHeight(_ height: CGFloat) { lastMeasuredHeight = height }

  func update(_ input: ComposerEditor, glass: Glass, reduceMotion: Bool = false) {
    updating = true
    defer { updating = false }
    let restyle =
      editor == nil || self.glass.dark != glass.dark || self.glass.increased != glass.increased
      || editor?.placeholder != input.placeholder
    editor = input
    self.glass = glass
    self.reduceMotion = reduceMotion
    if isEditable != input.editable { isEditable = input.editable }
    guard !hasMarkedText() else { return }
    if string != input.text {
      history.removeAllActions()
      string = input.text
      setSelectedRange(.init(location: string.utf16.count, length: 0))
      restyleText()
      let width = effectiveWidth
      if width > 1 { lastMeasuredHeight = height(for: width, lines: input.maxLines) }
      if fitsWithoutScrolling {
        if let clip = enclosingScrollView?.contentView, clip.bounds.origin != .zero {
          clip.setBoundsOrigin(.zero)
        }
      } else {
        scrollRangeToVisible(selectedRange())
      }
    } else if restyle {
      restyleText()
    }
  }

  private func baseParagraphStyle() -> NSMutableParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.firstLineHeadIndent = 0
    paragraph.headIndent = 0
    return paragraph
  }

  private func baseAttributes() -> [NSAttributedString.Key: Any] {
    [
      .font: Self.bodyFont,
      .foregroundColor: NSColor(glass.primary),
      .paragraphStyle: baseParagraphStyle()
    ]
  }

  private func restyleText() {
    guard let storage = textStorage, !hasMarkedText() else { return }
    let paragraph = baseParagraphStyle()
    let ink = NSColor(glass.primary)
    let base: [NSAttributedString.Key: Any] = [
      .font: Self.bodyFont,
      .foregroundColor: ink,
      .paragraphStyle: paragraph
    ]
    font = Self.bodyFont
    textColor = ink
    defaultParagraphStyle = paragraph
    insertionPointColor = ink
    pills = ComposerPills.ranges(in: string)
    storage.beginEditing()
    storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
    for (index, range) in pills.enumerated() {
      storage.addAttributes(
        [
          .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
          .foregroundColor: NSColor(glass.accent), .baselineOffset: 1.0
        ], range: range)
      // Keep real spaces as the insertion and selection boundaries. The kerning pays for both insets.
      storage.addAttribute(.kern, value: 10, range: .init(location: NSMaxRange(range), length: 1))
      let startsLine =
        range.location == 0 || (storage.string as NSString).character(at: range.location - 1) == 10
      if startsLine {
        let leading = paragraph.mutableCopy() as? NSMutableParagraphStyle
        leading?.firstLineHeadIndent = 6
        if let leading { storage.addAttribute(.paragraphStyle, value: leading, range: range) }
      } else if (storage.string as NSString).character(at: range.location - 1) == 32 {
        let adjacent = index > 0 && NSMaxRange(pills[index - 1]) + 1 == range.location
        storage.addAttribute(
          .kern, value: adjacent ? 14 : 10, range: .init(location: range.location - 1, length: 1))
      }
    }
    storage.endEditing()
    typingAttributes = base
    needsDisplay = true
  }

  func contentHeight(for width: CGFloat, lines: Int) -> CGFloat {
    guard let storage = textStorage, storage.length > 0 else { return lineHeight }
    // `boundingRect` with `.usesLineFragmentOrigin` already includes the extra line for a trailing
    // newline; adding `lineHeight` on top would jump 1 -> 3 lines on Return and snap back to 2 on typing.
    let bounds = storage.boundingRect(
      with: NSSize(width: max(1, width), height: lineHeight * CGFloat(max(lines, 1) + 2)),
      options: [.usesLineFragmentOrigin])
    return max(lineHeight, ceil(bounds.height))
  }

  func height(for width: CGFloat, lines: Int) -> CGFloat {
    min(lineHeight * CGFloat(lines), contentHeight(for: width, lines: lines))
  }

  override func scrollToVisible(_ rect: NSRect) -> Bool {
    if fitsWithoutScrolling {
      if let clip = enclosingScrollView?.contentView, clip.bounds.origin != .zero {
        clip.setBoundsOrigin(.zero)
      }
      return false
    }
    return super.scrollToVisible(rect)
  }

  override func draw(_ dirtyRect: NSRect) {
    if !hasMarkedText(), let manager = layoutManager, let container = textContainer {
      for range in pills where NSMaxRange(range) <= string.utf16.count {
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        manager.enumerateEnclosingRects(
          forGlyphRange: glyphs, withinSelectedGlyphRange: .init(location: NSNotFound, length: 0),
          in: container
        ) { [self] rect, _ in
          let box = rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            .insetBy(dx: -5.5, dy: 0.25).intersection(bounds.insetBy(dx: 0.25, dy: 0))
          guard box.intersects(dirtyRect) else { return }
          let shape = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
          NSColor(glass.accent.opacity(0.055)).setFill()
          shape.fill()
          NSColor(glass.accent.opacity(0.14)).setStroke()
          shape.lineWidth = 0.5
          shape.stroke()
        }
      }
    }
    super.draw(dirtyRect)
    guard let editor, !hasMarkedText() else { return }
    var offset: CGFloat = 0
    if !string.isEmpty {
      guard let last = pills.last, NSMaxRange(last) + 1 == string.utf16.count,
        pills.reduce(0, { $0 + $1.length + 1 }) == string.utf16.count,
        let manager = layoutManager, let container = textContainer
      else { return }
      let glyphs = manager.glyphRange(forCharacterRange: last, actualCharacterRange: nil)
      let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
      guard box.maxY <= lineHeight else { return }
      offset = box.maxX + 19
    }
    guard bounds.width - offset > 60 else { return }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: Self.bodyFont,
      .foregroundColor: NSColor(glass.secondary)
    ]
    let hint = NSAttributedString(string: editor.placeholder, attributes: attributes)
    hint.draw(
      in: .init(
        x: offset, y: floor((lineHeight - hint.size().height) / 2), width: bounds.width - offset,
        height: lineHeight))
  }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    editor?.onFocus(true)
    reportToken()
    return true
  }

  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    editor?.onFocus(false)
    editor?.onToken(nil)
    return true
  }

  func textViewDidChangeSelection(_ notification: Notification) {
    if !hasMarkedText() { typingAttributes = baseAttributes() }
    reportToken()
  }

  private func reportToken() {
    guard !updating, focused else { return }
    editor?.onToken(token)
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    guard let editor else { return }
    let width = effectiveWidth
    guard width > 1 else { return }
    let nextHeight = height(for: width, lines: editor.maxLines)
    if abs(nextHeight - lastMeasuredHeight) > 0.5 {
      lastMeasuredHeight = nextHeight
      enclosingScrollView?.invalidateIntrinsicContentSize()
    }
  }

  override func didChangeText() {
    super.didChangeText()
    guard !updating, let editor else { return }
    if !hasMarkedText() { restyleText() }
    let width = effectiveWidth
    let nextHeight = width > 1 ? height(for: width, lines: editor.maxLines) : lastMeasuredHeight
    let heightChanged = abs(nextHeight - lastMeasuredHeight) > 0.5
    lastMeasuredHeight = nextHeight
    if fitsWithoutScrolling, let clip = enclosingScrollView?.contentView, clip.bounds.origin != .zero {
      clip.setBoundsOrigin(.zero)
    }
    if editor.text != string {
      if heightChanged, !reduceMotion {
        withAnimation(ComposerMotion.growth) {
          editor.text = string
        }
      } else {
        editor.text = string
      }
    }
    reportToken()
  }

  override func paste(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else { return }
    if editor?.onPaste?(.general, selectedRange()) != true { super.pasteAsPlainText(sender) }
  }

  /// NSTextView answers an unhandled Escape (and F5) with its word-completion window. Escape
  /// belongs to the composer's own menus, so that native popup never appears in a chat.
  override func complete(_ sender: Any?) {}

  private func insertPlainNewline() {
    guard isEditable, !hasMarkedText() else { return }
    insertText("\n", replacementRange: selectedRange())
    if !fitsWithoutScrolling { scrollRangeToVisible(selectedRange()) }
  }

  override func insertNewline(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else {
      super.insertNewline(sender)
      return
    }
    insertPlainNewline()
  }

  override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else {
      super.insertNewlineIgnoringFieldEditor(sender)
      return
    }
    insertPlainNewline()
  }

  override func insertLineBreak(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else {
      super.insertLineBreak(sender)
      return
    }
    insertPlainNewline()
  }

  override func insertParagraphSeparator(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else {
      super.insertParagraphSeparator(sender)
      return
    }
    insertPlainNewline()
  }

  static func steersHead(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    return (event.keyCode == ComposerKeyCode.returnKey || event.keyCode == ComposerKeyCode.enter)
      && (flags == [.command, .shift] || flags == [.control, .shift])
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if isEditable, focused, !hasMarkedText(), Self.steersHead(event) {
      return event.isARepeat || editor?.onKey(.steerHead) == true
    }
    guard isEditable, focused, !hasMarkedText(),
      event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    else { return super.performKeyEquivalent(with: event) }
    if event.keyCode == ComposerKeyCode.returnKey || event.keyCode == ComposerKeyCode.enter {
      return event.isARepeat || editor?.onKey(.submit(command: true)) == true
    }
    if event.charactersIgnoringModifiers == "v" {
      paste(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    // Never intercept confirmation, candidate navigation or cancellation owned by the IME.
    guard isEditable, !hasMarkedText(), let editor else {
      super.keyDown(with: event)
      return
    }
    let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    let enter = event.keyCode == ComposerKeyCode.returnKey || event.keyCode == ComposerKeyCode.enter
    if Self.steersHead(event) {
      if !event.isARepeat { _ = editor.onKey(.steerHead) }
      return
    }
    if enter,
      modifiers == .shift || modifiers == .option || modifiers == .control || modifiers == [.option, .shift]
    {
      insertPlainNewline()
      return
    }
    if enter, modifiers == .command || modifiers.isEmpty {
      if event.isARepeat || editor.onKey(.submit(command: modifiers == .command)) { return }
    }
    if modifiers.isEmpty {
      switch event.keyCode {
      case ComposerKeyCode.escape: if editor.onKey(.escape) { return }
      case ComposerKeyCode.upArrow: if editor.onKey(.up) { return }
      case ComposerKeyCode.downArrow: if editor.onKey(.down) { return }
      case ComposerKeyCode.tab: if editor.onKey(.tab) { return }
      case ComposerKeyCode.delete:
        let caret = selectedRange()
        if caret.length == 0, let pill = pills.last(where: { NSMaxRange($0) + 1 == caret.location }) {
          insertText("", replacementRange: .init(location: pill.location, length: pill.length + 1))
          return
        }
      default: break
      }
    }
    super.keyDown(with: event)
  }
}
