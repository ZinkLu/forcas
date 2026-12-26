import AppKit
import ForcasChatUI
import SwiftUI

extension PaneFind {
  /// Catch these before AppKit offers the chord to a WebView, editor or the composer.
  func shortcut(_ event: NSEvent, canOpen: @autoclosure () -> Bool) -> Bool {
    guard event.modifierFlags.contains(.command) else { return false }
    let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if flags == .command, key == "f", canOpen() {
      open()
      return true
    }
    if isOpen, key == "g", flags == .command || flags == [.command, .shift] {
      step(backwards: flags.contains(.shift))
      return true
    }
    return false
  }
}

// elyx: blocks/terminal-follow.elyx#terminalFind.findBar
struct PaneFindBar: View {
  @Bindable var find: PaneFind
  @FocusState private var focused: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 4) {
      Button(action: find.open) {
        Glyph("search").foregroundStyle(glass.secondary)
      }.glassControl().help("Find ⌘F").accessibilityLabel("Find")
      TextField("Find", text: $find.query)
        .glassInput(size: 12).focused($focused).frame(minWidth: 36, maxWidth: .infinity)
        .onSubmit { find.step(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true) }
        .onExitCommand { find.close() }
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { key in
          if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
          if key.key == .return && !key.modifiers.contains(.shift) { return .ignored }
          find.step(backwards: key.key != .downArrow)
          return .handled
        }
      if !find.query.isEmpty {
        Text(verbatim: "\(find.position)/\(find.count)")
          .font(CompanionType.caption.regular.monospacedDigit()).foregroundStyle(glass.secondary)
          .lineLimit(1).fixedSize()
      }
      navigation(backwards: true)
      navigation(backwards: false)
      IconAction("Close Find", "x-close", side: 28, size: 12, svg: true) { find.close() }
    }
    .foregroundStyle(glass.primary).padding(4).padding(.leading, 8).frame(width: 288, height: 36)
    .panelSurface()
    .task(id: find.focus) {
      await Task.yield()
      guard !Task.isCancelled, find.isOpen else { return }
      if focused, let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.isFieldEditor {
        field.selectAll(nil)
      } else {
        focused = true
      }
    }
  }

  private func navigation(backwards: Bool) -> some View {
    let label = backwards ? "Previous Match" : "Next Match"
    return Button {
      find.step(backwards: backwards)
    } label: {
      Glyph("chevron-down").rotationEffect(.degrees(backwards ? 180 : 0))
        .frame(width: 28, height: 28).highlightOnHover()
    }
    .glassControl(disabled: 0.32).help(label).accessibilityLabel(label)
    .disabled(find.count == 0)
  }
}
