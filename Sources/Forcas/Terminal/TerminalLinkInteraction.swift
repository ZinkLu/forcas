import AppKit
import ForcasChatUI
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
    let surface = parent.surfaceID
    let selection = terminal.selection
    // Re-read at click time. A TUI can replace a link while leaving its label untouched.
    Task { @MainActor [weak self] in
      guard let self, self.parent.surfaceID == surface, terminal.selection == selection,
        let link = await terminal.link(at: cell), self.window != nil,
        self.parent.terminal === terminal, self.parent.surfaceID == surface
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

/// A line in the color of the text above it.
struct TerminalLinkUnderline: View {
  let range: TerminalSelection
  let screen: TerminalScreen
  let layout: TerminalLayout

  var body: some View {
    Canvas { context, _ in
      for row in screen.rows.indices {
        guard let cells = range.columns(in: screen.scrollOffset + row, width: screen.viewport.columns)
        else { continue }
        for run in screen.runs(in: row, cells) {
          let part = cells.clamped(to: run.column..<run.column + run.width)
          let frame = layout.frame(.init(column: part.lowerBound, row: row), width: part.count)
          let thickness = layout.pixel(1)
          let underline = CGRect(
            x: frame.minX, y: layout.pixel(frame.maxY - 1.5), width: frame.width, height: thickness)
          context.fill(Path(underline), with: .color(run.foreground.color))
        }
      }
    }.allowsHitTesting(false)
  }
}

/// Where a click with the Command key leads.
// elyx: blocks/terminal-follow.elyx#terminalOSC8.destination
struct TerminalLinkLine: View {
  let link: TerminalLink
  let screen: TerminalScreen
  let layout: TerminalLayout
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isFile = link.url.isFileURL
    BesideLink(link: Self.frame(of: link.range, on: screen, layout: layout)) {
      HStack(spacing: 8) {
        Glyph(isFile ? "file-text" : "external-open")
        Text(verbatim: isFile ? link.url.path : link.url.absoluteString)
          .font(CompanionType.caption.mono).truncationMode(.middle)
        Text(verbatim: "⌘-click").font(CompanionType.caption.regular)
          .foregroundStyle(glass.terminalMuted).fixedSize()
      }
      .foregroundStyle(glass.terminalInk).lineLimit(1).padding(.horizontal, 12).frame(height: 32)
      .panelSurface(.terminal, radius: 12)
    }.allowsHitTesting(false)
  }

  /// The visible part of a link. It starts where its last row does.
  static func frame(of range: TerminalSelection, on screen: TerminalScreen, layout: TerminalLayout) -> CGRect
  {
    let first = max(0, range.start.row - screen.scrollOffset)
    let last = min(screen.viewport.rows - 1, range.end.row - screen.scrollOffset)
    let cells = range.columns(in: last + screen.scrollOffset, width: screen.viewport.columns) ?? 0..<1
    let end = layout.frame(.init(column: cells.lowerBound, row: last), width: cells.count)
    return end.union(CGRect(x: end.minX, y: CGFloat(first) * TerminalLayout.row, width: 0, height: 0))
  }
}

/// Puts the line below the pointer, or above the link when there is no room.
struct BesideLink: Layout {
  let link: CGRect

  static func origin(of size: CGSize, link: CGRect, in room: CGSize) -> CGPoint {
    let below = link.maxY + 20
    return CGPoint(
      x: max(0, min(link.minX, room.width - size.width)),
      y: below + size.height <= room.height ? below : max(0, link.minY - 8 - size.height))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for line in subviews {
      let size = line.sizeThatFits(.init(width: bounds.width, height: nil))
      let origin = Self.origin(of: size, link: link, in: bounds.size)
      line.place(at: .init(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .init(size))
    }
  }
}
