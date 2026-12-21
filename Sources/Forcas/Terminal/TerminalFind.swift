import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct TerminalFindBar: View {
  @Binding var query: String
  let matches: TerminalMatches?
  let focus: Int
  let step: (TerminalSearchStep) -> Void
  let close: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 1) {
      TextField("Find", text: $query)
        .glassInput(size: 12).focused($focused)
        .frame(minWidth: 30, maxWidth: 152).padding(.horizontal, 6)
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
          .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.68))
          .lineLimit(1).fixedSize().padding(.horizontal, 4)
      }
      navigation(.older, label: "Previous Match", up: true)
      navigation(.newer, label: "Next Match", up: false)
      IconAction("Close Find", "x-close", side: 22, size: 12, svg: true, action: close)
    }
    .foregroundStyle(.white).padding(5)
    .glassBox(Color(white: 0.12), radius: 9, stroke: .white.opacity(0.19))
    .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
    .environment(\.colorScheme, .dark)
    .task(id: focus) {
      await Task.yield()
      if !Task.isCancelled { focused = true }
    }
  }

  private func navigation(_ direction: TerminalSearchStep, label: String, up: Bool) -> some View {
    Button {
      step(direction)
    } label: {
      Glyph("chevron-down", size: 12).rotationEffect(.degrees(up ? 180 : 0))
        .frame(width: 22, height: 22).highlightOnHover(radius: 5)
    }
    .glassControl().help(label).accessibilityLabel(label)
    .keyboardShortcut("g", modifiers: up ? .command : [.command, .shift])
    .disabled(matches?.count ?? 0 == 0)
  }
}

struct TerminalMatchHighlights: View {
  let matches: TerminalMatches
  let layout: TerminalLayout
  let screen: TerminalScreen

  var body: some View {
    Canvas { context, _ in
      func draw(_ range: TerminalSelection, current: Bool) {
        let lower = max(0, range.start.row - screen.scrollOffset)
        let upper = min(screen.viewport.rows - 1, range.end.row - screen.scrollOffset)
        guard lower <= upper else { return }
        for row in lower...upper {
          guard let columns = range.columns(in: row + screen.scrollOffset, width: screen.viewport.columns)
          else { continue }
          let rect = layout.frame(.init(column: columns.lowerBound, row: row), width: columns.count)
          let path = Path(roundedRect: rect, cornerRadius: 2)
          context.fill(path, with: .color(current ? .orange.opacity(0.52) : .yellow.opacity(0.24)))
          if current {
            context.stroke(path, with: .color(.orange.opacity(0.95)), lineWidth: 1 / layout.scale)
          }
        }
      }
      for match in matches.visible where match != matches.current { draw(match, current: false) }
      if let match = matches.current { draw(match, current: true) }
    }.allowsHitTesting(false)
  }
}
