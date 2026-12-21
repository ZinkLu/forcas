import AppKit
import ForcasCore
import SwiftUI

extension TerminalResponder.InputView {
  func clearHover() {
    hoverTask?.cancel()
    hoverTask = nil
    hoverCell = nil
    if parent.hoveredLink.wrappedValue != nil {
      parent.hoveredLink.wrappedValue = nil
      if window?.isKeyWindow == true { NSCursor.iBeam.set() }
    }
  }

  func updateHover(_ windowPoint: NSPoint) {
    guard let cell = linkCell(at: windowPoint) else {
      clearHover()
      return
    }
    guard cell != hoverCell else { return }
    clearHover()
    hoverCell = cell
    let terminal = parent.terminal
    hoverTask = Task { @MainActor [weak self] in
      guard let link = await terminal.link(at: cell), !Task.isCancelled,
        let self, self.hoverCell == cell, self.window != nil
      else { return }
      self.parent.hoveredLink.wrappedValue = link
      if self.window?.isKeyWindow == true { NSCursor.pointingHand.set() }
    }
  }

  func openLink(at windowPoint: NSPoint) {
    guard let cell = linkCell(at: windowPoint) else { return }
    let terminal = parent.terminal
    // Re-read at click time. A TUI can replace a link while leaving its label untouched.
    Task { @MainActor [weak self] in
      guard let link = await terminal.link(at: cell), let self, self.window != nil,
        self.parent.terminal === terminal
      else { return }
      self.parent.openLink(link)
    }
  }

  private func linkCell(at windowPoint: NSPoint) -> TerminalCell? {
    let point = convert(windowPoint, from: nil)
    let local = CGPoint(x: point.x - gridOrigin.x, y: point.y - gridOrigin.y)
    guard CGRect(origin: .zero, size: parent.layout.size).contains(local) else { return nil }
    let cell = parent.layout.cell(local)
    guard cell.row < parent.screen.viewport.rows, cell.column < parent.screen.viewport.columns else {
      return nil
    }
    return cell.offset(rows: parent.screen.scrollOffset)
  }
}

enum TerminalLinkOpener {
  @MainActor static func open(_ link: TerminalLink) {
    if link.reveal {
      NSWorkspace.shared.activateFileViewerSelecting([link.url])
    } else {
      NSWorkspace.shared.open(link.url)
    }
  }
}

struct TerminalLinkUnderline: View {
  let range: TerminalSelection
  let offset: Int
  let layout: TerminalLayout

  var body: some View {
    Canvas { context, _ in
      for row in 0..<layout.viewport.rows {
        guard let selected = range.columns(in: offset + row, width: layout.viewport.columns) else { continue }
        let frame = layout.frame(.init(column: selected.lowerBound, row: row), width: selected.count)
        let underline = CGRect(x: frame.minX, y: frame.maxY - 1.5, width: frame.width, height: 1)
        context.fill(Path(underline), with: .color(.white.opacity(0.82)))
      }
    }.allowsHitTesting(false)
  }
}
