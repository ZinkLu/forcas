import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

// elyx: blocks/terminal-follow.elyx#terminalFind.findBar
struct TerminalFindBar: View {
  @Binding var query: String
  let matches: TerminalMatches?
  let focus: Int
  let step: (TerminalSearchStep) -> Void
  let close: () -> Void
  @FocusState private var focused: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 4) {
      Glyph("search").foregroundStyle(glass.terminalMuted)
      TextField("Find", text: $query, prompt: Text(verbatim: "Find").foregroundStyle(glass.terminalMuted))
        .glassInput(size: 12).focused($focused)
        .frame(minWidth: 30, maxWidth: .infinity)
        .onSubmit { step(.older) }
        .onExitCommand(perform: close)
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { key in
          if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
          if key.key == .return && !key.modifiers.contains(.shift) { return .ignored }
          step(key.key == .upArrow ? .older : .newer)
          return .handled
        }
      if !query.isEmpty {
        Text(verbatim: "\(matches?.position ?? 0)/\(matches?.count ?? 0)")
          .font(CompanionType.caption.regular.monospacedDigit()).lineLimit(1).fixedSize()
      }
      navigation(.older, label: "Previous Match", up: true)
      navigation(.newer, label: "Next Match", up: false)
      IconAction("Close Find", "x-close", side: 28, size: 12, svg: true, action: close)
    }
    .foregroundStyle(glass.terminalInk).padding(4).padding(.leading, 8).frame(width: 288, height: 36)
    .panelSurface(.terminal, radius: 12)
    .task(id: focus) {
      await Task.yield()
      if !Task.isCancelled { focused = true }
    }
  }

  private func navigation(_ direction: TerminalSearchStep, label: String, up: Bool) -> some View {
    Button {
      step(direction)
    } label: {
      Glyph("chevron-down").rotationEffect(.degrees(up ? 180 : 0))
        .frame(width: 28, height: 28).highlightOnHover()
    }
    .glassControl(disabled: 0.32).help(label).accessibilityLabel(label)
    .keyboardShortcut("g", modifiers: up ? .command : [.command, .shift])
    .disabled(matches?.count ?? 0 == 0)
  }
}
