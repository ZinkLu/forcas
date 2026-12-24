import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Paints the marked cells over and writes their text again, in one color that can be read there.
/// The rows below stay as they are, so a drag never redraws the grid.
// elyx: blocks/terminal-follow.elyx#terminalFindMatches.highlights
struct TerminalMarks: View {
  let marks: [TerminalMark]
  let screen: TerminalScreen
  let layout: TerminalLayout
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Canvas { context, _ in
      let environment = context.environment
      let selected = TerminalMarkColors(fill: screen.selectionBackground, ink: screen.selectionForeground)
      let found = TerminalMarkColors(
        glass.terminalMatch, glass.terminalMatchInk, on: screen.background, in: environment)
      let current = TerminalMarkColors(
        glass.terminalMatchCurrent, glass.terminalMatchCurrentInk, on: screen.background, in: environment)
      context.withCGContext { cg in
        cg.setShouldSmoothFonts(false)
        for mark in marks {
          let colors =
            switch mark.kind {
            case .match: found
            case .selection: selected
            case .currentMatch: current
            }
          let cell = TerminalCell(column: mark.columns.lowerBound, row: mark.row)
          let area = layout.frame(cell, width: mark.columns.count)
          cg.saveGState()
          cg.clip(to: area)
          cg.setShouldAntialias(false)
          cg.setFillColor(colors.fill.ink().cgColor)
          cg.fill(area)
          cg.setShouldAntialias(true)
          for run in screen.runs(in: mark.row, mark.columns) {
            let rect = layout.frame(.init(column: run.column, row: mark.row), width: run.width)
            TerminalInk.draw(run, in: cg, rect: rect, layout: layout, override: colors.ink)
          }
          cg.restoreGState()
        }
      }
    }.allowsHitTesting(false)
  }
}

struct TerminalMarkColors: Equatable {
  let fill: TerminalColor
  let ink: TerminalColor

  init(fill: TerminalColor, ink: TerminalColor) {
    self.fill = fill
    self.ink = ink
  }

  /// Two colors of the design. The fill may be translucent and a host can bring its own background, so
  /// they are mixed with that one, and the text is corrected like any other.
  init(_ fill: Color, _ ink: Color, on background: TerminalColor, in environment: EnvironmentValues) {
    let base = TerminalTint(fill, in: environment).over(background.tint)
    let text = TerminalTint(ink, in: environment).readable(on: base, floor: base.isDark ? 3 : 4.5)
    self.init(fill: TerminalColor(base), ink: TerminalColor(text))
  }
}

extension TerminalTint {
  /// A color of the design, for text that Core Text draws.
  init(_ color: Color, in environment: EnvironmentValues) {
    let value = color.resolve(in: environment)
    func channel(_ share: Float) -> UInt8 { UInt8(min(255, max(0, (share * 255).rounded()))) }
    self.init(
      red: channel(value.red), green: channel(value.green), blue: channel(value.blue),
      alpha: channel(value.opacity))
  }
}
