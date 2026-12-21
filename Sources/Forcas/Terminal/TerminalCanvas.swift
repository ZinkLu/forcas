import AppKit
import CoreText
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

private extension TerminalColor {
  var color: Color {
    Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
  }

  func ink(alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: alpha)
  }
}

/// Use the same SF Mono metrics as the responder. Core Text handles fallback fonts for CJK and emoji.
/// A VT run is already positioned, so never kern, wrap, or substitute ligatures across grid cells.
@MainActor
private enum TerminalInk {
  private struct LineKey: Hashable {
    let text: String
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let bold: Bool
    let italic: Bool
    let faint: Bool
  }

  static let regular = TerminalLayout.font
  static let bold = NSFont.monospacedSystemFont(ofSize: TerminalLayout.fontSize, weight: .bold)
  static let italic = NSFontManager.shared.convert(regular, toHaveTrait: .italicFontMask)
  static let boldItalic = NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
  private static var lineCache: [LineKey: CTLine] = [:]
  private static let maxCacheEntries = 2_048
  private static var evictionOrder: [LineKey] = []
  private static var oldest = 0

  private static func line(for run: TerminalRun, color: TerminalColor, faint: Bool) -> CTLine {
    let key = LineKey(
      text: run.text, red: color.red, green: color.green, blue: color.blue,
      bold: run.bold, italic: run.italic, faint: faint)
    if let cached = lineCache[key] { return cached }
    let font = run.italic ? (run.bold ? boldItalic : italic) : (run.bold ? bold : regular)
    let ink = color.ink(alpha: faint ? 0.56 : 1)
    let string = NSAttributedString(
      string: run.text,
      attributes: [.font: font, .foregroundColor: ink, .ligature: 0, .kern: 0])
    let created = CTLineCreateWithAttributedString(string)
    // Evict incrementally so a stream of changing line numbers cannot flush every hot glyph.
    if evictionOrder.count == maxCacheEntries {
      lineCache.removeValue(forKey: evictionOrder[oldest])
      evictionOrder[oldest] = key
      oldest = (oldest + 1) % maxCacheEntries
    } else {
      evictionOrder.append(key)
    }
    lineCache[key] = created
    return created
  }

  static func draw(
    _ run: TerminalRun, in context: CGContext, rect: CGRect, layout: TerminalLayout,
    override: TerminalColor? = nil
  ) {
    let color = override ?? run.foreground
    let faint = run.faint && override == nil
    let line = line(for: run, color: color, faint: faint)
    let baseline = layout.pixel(rect.midY + (regular.ascender + regular.descender) * 0.5)
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = CGPoint(x: rect.minX, y: baseline)
    CTLineDraw(line, context)
    if run.underline || run.strike {
      let ink = color.ink(alpha: faint ? 0.56 : 1)
      context.setFillColor(ink.cgColor)
      if run.underline {
        context.fill(CGRect(x: rect.minX, y: baseline + 1, width: rect.width, height: 1))
      }
      if run.strike {
        context.fill(CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: 1))
      }
    }
  }
}

/// Ghostty caches unchanged rows. Isolate each line so blinking or dragging never redraws the grid.
private struct TerminalRow: View, Equatable {
  let runs: [TerminalRun]
  let background: TerminalColor
  let layout: TerminalLayout

  var body: some View {
    Canvas { context, size in
      context.withCGContext { cg in
        cg.setShouldSmoothFonts(false)
        for run in runs where run.background != background {
          let rect = layout.frame(.init(column: run.column, row: 0), width: run.width)
          cg.setFillColor(run.background.ink().cgColor)
          cg.fill(rect)
        }
        for run in runs {
          let rect = layout.frame(.init(column: run.column, row: 0), width: run.width)
          if rect.minX >= size.width { break }
          TerminalInk.draw(run, in: cg, rect: rect, layout: layout)
        }
      }
    }.frame(height: TerminalLayout.row)
  }
}

struct TerminalCanvas: View {
  let screen: TerminalScreen
  var selection: TerminalSelection?
  var matches: TerminalMatches?
  var hoveredLink: TerminalLink?
  var composition = ""
  var markedSelection = NSRange(location: 0, length: 0)
  var focused = true
  @Environment(\.displayScale) private var scale

  var body: some View {
    GeometryReader { geometry in
      let layout = TerminalLayout(column: TerminalLayout.cellWidth, size: geometry.size, scale: scale)
      let count = min(screen.rows.count, layout.viewport.rows)
      VStack(spacing: 0) {
        ForEach(0..<count, id: \.self) { index in
          TerminalRow(runs: screen.rows[index], background: screen.background, layout: layout).equatable()
        }
      }
      if let matches { TerminalMatchHighlights(matches: matches, layout: layout, screen: screen) }
      if let hoveredLink {
        TerminalLinkUnderline(range: hoveredLink.range, offset: screen.scrollOffset, layout: layout)
      }
      if let selection {
        Canvas { context, _ in
          for row in 0..<count {
            if let selected = selection.columns(in: row + screen.scrollOffset, width: screen.viewport.columns)
            {
              let area = layout.frame(.init(column: selected.lowerBound, row: row), width: selected.count)
              context.fill(
                Path(area), with: .color(Color(.sRGB, red: 0.39, green: 0.65, blue: 1, opacity: 0.32)))
            }
          }
        }
      }
      if !composition.isEmpty {
        markedText(layout)
      } else if let cursor = screen.cursor, screen.atBottom, cursor.row < count {
        TerminalCaret(
          cursor: cursor, focused: focused, layout: layout, background: screen.background,
          run: screen.rows[cursor.row].first {
            $0.column <= cursor.column && cursor.column < $0.column + $0.width
          })
      }
    }.background(screen.background.color).clipped()
      .accessibilityElement().accessibilityLabel("Terminal")
      .accessibilityValue(NSWorkspace.shared.isVoiceOverEnabled ? screen.visibleText : "")
  }

  private func markedText(_ layout: TerminalLayout) -> some View {
    let line = layout.markedLine(composition, at: screen.inputCursor, insertion: markedSelection.location)
    let limit = composition.utf16.count
    let start = layout.pixel(line.x(at: min(markedSelection.location, limit)))
    let end = layout.pixel(line.x(at: min(NSMaxRange(markedSelection), limit)))
    return ZStack(alignment: .topLeading) {
      Rectangle().fill(screen.background.color)
      Rectangle().fill(Color.white.opacity(0.2))
        .frame(width: max(0, end - start)).offset(x: start - line.frame.minX)
      Text(verbatim: composition).font(Font(TerminalLayout.font)).underline().foregroundStyle(.white)
        .fixedSize().frame(height: TerminalLayout.row)
      Rectangle().fill(.white).frame(width: 1).offset(x: end - line.frame.minX)
    }.frame(width: line.frame.width, height: line.frame.height).offset(x: line.frame.minX, y: line.frame.minY)
  }
}

private struct TerminalCaret: View {
  let cursor: TerminalCursor
  let focused: Bool
  let layout: TerminalLayout
  let background: TerminalColor
  let run: TerminalRun?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var dimmed = false

  private var tint: Color {
    let color = cursor.color
    if color.red == 245 && color.green == 247 && color.blue == 250 {
      return glass.ink(0x0BA16A, 0x30D158)
    }
    return color.color
  }

  var body: some View {
    let cell = TerminalCell(column: cursor.column, row: cursor.row)
    let rect = layout.frame(cell, width: run?.width == 2 && run?.text.count == 1 ? 2 : 1)
    let blink = focused && cursor.blinks && !reduce
    Canvas { context, _ in
      let ink = GraphicsContext.Shading.color(tint)
      switch focused ? cursor.shape : .hollow {
      case .hollow:
        context.stroke(
          Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 1), with: ink, lineWidth: 1)
      case .block:
        context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: ink)
        if let run {
          context.withCGContext { cg in
            cg.clip(to: rect)
            cg.setShouldSmoothFonts(false)
            let line = layout.frame(.init(column: run.column, row: cursor.row), width: run.width)
            TerminalInk.draw(run, in: cg, rect: line, layout: layout, override: background)
          }
        }
      case .bar:
        context.fill(
          Path(CGRect(x: rect.minX, y: rect.minY, width: layout.pixel(1.5), height: rect.height)), with: ink)
      case .underline:
        context.fill(Path(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2)), with: ink)
      }
    }.opacity(blink && dimmed ? 0.18 : 1)
      .task(id: blink ? cursor : nil) {
        dimmed = false
        guard blink else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(560)) } catch { return }
          withAnimation(.easeInOut(duration: 0.12)) { dimmed.toggle() }
        }
      }
  }
}

private extension Optional where Wrapped == TerminalScreen {
  var terminalBackground: Color {
    self?.background.color ?? Color(.sRGB, red: 7 / 255, green: 8 / 255, blue: 11 / 255)
  }
}

struct TerminalHeaderBackground: View {
  @ObservedObject var terminal: TerminalSession
  var body: some View { (terminal.screen ?? terminal.finalFrame).terminalBackground }
}

struct TerminalBackdrop<Content: View>: View {
  let screen: TerminalScreen?
  @ViewBuilder var content: () -> Content
  var body: some View {
    content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(
      TerminalLayout.padding
    )
    .background(screen.terminalBackground).clipped()
  }
}

struct LiveTerminal: View {
  @ObservedObject var terminal: TerminalSession
  var openLink: @MainActor (TerminalLink) -> Void = TerminalLinkOpener.open
  private var selection: Binding<TerminalSelection?> {
    Binding(get: { terminal.textSelection }, set: { terminal.selectText($0) })
  }
  @State private var menu: TerminalMenu?
  @State private var hoveredLink: TerminalLink?
  @State private var searching = false
  @State private var query = ""
  @State private var searchFocus = 0
  @State private var terminalFocus = 0
  @State private var composition = ""
  @State private var markedSelection = NSRange(location: 0, length: 0)
  @State private var focused = false
  @Environment(\.displayScale) private var scale
  let retry: () -> Void

  private struct Attachment: Equatable {
    let viewport: TerminalViewport?
    let cellSize: TerminalCellSize
    let ready: Bool
  }

  private func find() {
    menu = nil
    searching = true
    searchFocus += 1
    terminal.find(query)
  }

  private func closeFind() {
    searching = false
    terminal.find("")
    terminalFocus += 1
  }

  @ViewBuilder private func surface(_ screen: TerminalScreen, layout: TerminalLayout) -> some View {
    let cancel: (() -> Void)? = searching ? { closeFind() } : nil
    let matches: TerminalMatches? = searching && screen.matches?.query == query ? screen.matches : nil
    TerminalCanvas(
      screen: screen, selection: terminal.textSelection, matches: matches, hoveredLink: hoveredLink,
      composition: composition,
      markedSelection: markedSelection,
      focused: focused
    )
    .allowsHitTesting(false)
    TerminalResponder(
      terminal: terminal, screen: screen, layout: layout, selection: selection,
      composition: $composition, focused: $focused, markedSelection: $markedSelection, menu: $menu,
      onFind: { find() }, closeFind: cancel, focusRequest: terminalFocus, hoveredLink: $hoveredLink,
      openLink: openLink
    )
    .padding(-TerminalLayout.padding)
    if searching {
      TerminalFindBar(
        query: $query, matches: matches, focus: searchFocus,
        step: { terminal.find(query, step: $0) }, close: closeFind
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .offset(y: -4)
      .onChange(of: query) { _, value in terminal.find(value) }
    }
    if let hoveredLink {
      Text(verbatim: hoveredLink.url.isFileURL ? hoveredLink.url.path : hoveredLink.url.absoluteString)
        .font(.chatMono(11)).lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 12).frame(height: 28).panelSurface()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .allowsHitTesting(false)
    }
    TerminalMenuView(menu: $menu)
  }

  var body: some View {
    TerminalBackdrop(screen: terminal.screen ?? terminal.finalFrame) {
      GeometryReader { geometry in
        let layout = TerminalLayout(column: TerminalLayout.cellWidth, size: geometry.size, scale: scale)
        let attachment = Attachment(
          viewport: layout.fitsMinimum ? layout.viewport : nil,
          cellSize: layout.cellSize,
          ready: terminal.canControl && !terminal.controlling)
        ZStack {
          if let screen = terminal.screen {
            surface(screen, layout: layout)
          }
          if let last = terminal.finalFrame, terminal.screen == nil {
            TerminalCanvas(screen: last, focused: false).allowsHitTesting(false)
          }
          if let status {
            HStack(spacing: 8) {
              Text(verbatim: status).font(.chat(11)).foregroundStyle(.white.opacity(0.86)).lineLimit(1)
              if terminal.issue != nil && !terminal.reconnecting && terminal.issue != .ended
                && terminal.issue != .readOnly
              {
                Button("Reconnect", action: retry).buttonStyle(ChatActionStyle(.compact))
              }
            }.padding(.horizontal, 12).frame(height: 32).panelSurface()
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .onChange(of: attachment, initial: true) { _, value in
            guard let viewport = value.viewport else { return }
            terminal.updateViewport(viewport, cellSize: value.cellSize)
            if value.ready && !terminal.controlling { terminal.setControl(true) }
          }
      }
    }
    .environment(\.colorScheme, .dark)
  }

  private var status: String? {
    if terminal.syncingSnapshot { return "Snapshot sync" }
    if terminal.reconnecting { return "Reconnecting…" }
    if terminal.issue == .ended { return "Process exited" }
    if terminal.issue == .readOnly || terminal.selection?.writable == false { return "Read-only" }
    return terminal.issue?.errorDescription ?? terminal.listError
  }
}
