import AppKit
import CoreText
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

extension TerminalColor {
  var color: Color {
    Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
  }

  var scheme: ColorScheme { tint.isDark ? .dark : .light }

  func ink(alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: alpha)
  }
}

/// Use the same SF Mono metrics as the responder. Core Text handles fallback fonts for CJK and emoji.
/// A VT run is already positioned, so never kern, wrap, or substitute ligatures across grid cells.
@MainActor
enum TerminalInk {
  private struct LineKey: Hashable {
    let text: String
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let bold: Bool
    let italic: Bool
    let faint: Bool
  }

  private struct CachedLine {
    let line: CTLine
    let advance: CGFloat
  }

  static let regular = TerminalLayout.font
  static let bold = NSFont.monospacedSystemFont(ofSize: TerminalLayout.fontSize, weight: .bold)
  static let italic = NSFontManager.shared.convert(regular, toHaveTrait: .italicFontMask)
  static let boldItalic = NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
  private static var lineCache: [LineKey: CachedLine] = [:]
  private static let maxCacheEntries = 2_048
  private static var evictionOrder: [LineKey] = []
  private static var oldest = 0

  private static func line(for run: TerminalRun, color: TerminalColor, faint: Bool) -> CachedLine {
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
    let entry = CachedLine(
      line: created, advance: CGFloat(CTLineGetTypographicBounds(created, nil, nil, nil)))
    // Evict incrementally so a stream of changing line numbers cannot flush every hot glyph.
    if evictionOrder.count == maxCacheEntries {
      lineCache.removeValue(forKey: evictionOrder[oldest])
      evictionOrder[oldest] = key
      oldest = (oldest + 1) % maxCacheEntries
    } else {
      evictionOrder.append(key)
    }
    lineCache[key] = entry
    return entry
  }

  static func draw(
    _ run: TerminalRun, in context: CGContext, rect: CGRect, layout: TerminalLayout,
    override: TerminalColor? = nil
  ) {
    let color = override ?? run.foreground
    let faint = run.faint && override == nil
    let alpha: CGFloat = faint ? 0.56 : 1
    let baseline = layout.pixel(rect.midY + (regular.ascender + regular.descender) * 0.5)

    if TerminalGlyphs.draw(run, in: context, rect: rect, layout: layout, color: color, alpha: alpha) {
      drawDecorations(
        run, in: context, rect: rect, layout: layout, baseline: baseline, color: color, alpha: alpha)
      return
    }

    if !run.text.utf8.allSatisfy({ $0 == 0x20 }) {
      let entry = line(for: run, color: color, faint: faint)
      let expectedWidth = CGFloat(run.width) * layout.column
      let isSingleNonASCII =
        run.text.unicodeScalars.first.map { $0.value >= 0x80 } == true && run.text.count == 1
      let fit: CGFloat
      let drawX: CGFloat
      if isSingleNonASCII && entry.advance > expectedWidth * 1.05 {
        fit = min(1, rect.width / entry.advance)
        drawX = layout.pixel(rect.minX + (rect.width - entry.advance * fit) * 0.5)
      } else if isSingleNonASCII && entry.advance > 0 && abs(entry.advance - expectedWidth) > 0.25 {
        fit = 1
        drawX = layout.pixel(rect.minX + (rect.width - entry.advance) * 0.5)
      } else {
        fit = 1
        drawX = rect.minX
      }
      let drawBaseline =
        fit == 1 ? baseline : layout.pixel(rect.midY + (regular.ascender + regular.descender) * 0.5 * fit)
      context.textMatrix = CGAffineTransform(scaleX: fit, y: -fit)
      context.textPosition = CGPoint(x: drawX, y: drawBaseline)
      CTLineDraw(entry.line, context)
    }

    drawDecorations(
      run, in: context, rect: rect, layout: layout, baseline: baseline, color: color, alpha: alpha)
  }

  private static func drawDecorations(
    _ run: TerminalRun, in context: CGContext, rect: CGRect, layout: TerminalLayout,
    baseline: CGFloat, color: TerminalColor, alpha: CGFloat
  ) {
    guard run.underline || run.strike else { return }
    context.saveGState()
    context.setShouldAntialias(false)
    context.setFillColor(color.ink(alpha: alpha).cgColor)
    let thickness = layout.pixel(1)
    if run.underline {
      let y = min(rect.maxY - thickness, layout.pixel(baseline + 1))
      context.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: thickness))
    }
    if run.strike {
      let y = layout.pixel(rect.midY - thickness * 0.5)
      context.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: thickness))
    }
    context.restoreGState()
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
        cg.saveGState()
        cg.setShouldAntialias(false)
        var spanStart: Int?
        var spanEnd = 0
        var spanColor: TerminalColor?
        func flushBackground() {
          guard let start = spanStart, let color = spanColor else { return }
          let rect = layout.frame(.init(column: start, row: 0), width: spanEnd - start)
          if rect.minX < size.width {
            cg.setFillColor(color.ink().cgColor)
            cg.fill(rect)
          }
          spanStart = nil
          spanColor = nil
        }
        for run in runs {
          guard run.background != background else {
            flushBackground()
            continue
          }
          if let color = spanColor, color == run.background, spanEnd == run.column {
            spanEnd = run.column + run.width
          } else {
            flushBackground()
            spanStart = run.column
            spanEnd = run.column + run.width
            spanColor = run.background
          }
        }
        flushBackground()
        cg.restoreGState()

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
  @Environment(\.glassPalette) private var glass

  var body: some View {
    GeometryReader { geometry in
      let layout = TerminalLayout(column: TerminalLayout.cellWidth, size: geometry.size, scale: scale)
      let count = min(screen.rows.count, layout.viewport.rows)
      VStack(spacing: 0) {
        ForEach(0..<count, id: \.self) { index in
          TerminalRow(runs: screen.rows[index], background: screen.background, layout: layout).equatable()
        }
      }
      let marks = screen.marks(selection: selection, matches: matches)
      if !marks.isEmpty { TerminalMarks(marks: marks, screen: screen, layout: layout) }
      if let hoveredLink { TerminalLinkUnderline(range: hoveredLink.range, screen: screen, layout: layout) }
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
    let ink = screen.foreground.color
    return ZStack(alignment: .topLeading) {
      Rectangle().fill(screen.background.color)
      Rectangle().fill(glass.terminalComposing)
        .frame(width: max(0, end - start)).offset(x: start - line.frame.minX)
      Text(verbatim: composition).font(Font(TerminalLayout.font)).underline().foregroundStyle(ink)
        .fixedSize().frame(height: TerminalLayout.row)
      Rectangle().fill(ink).frame(width: 1).offset(x: end - line.frame.minX)
    }.frame(width: line.frame.width, height: line.frame.height).offset(x: line.frame.minX, y: line.frame.minY)
  }
}

private struct TerminalCaret: View {
  let cursor: TerminalCursor
  let focused: Bool
  let layout: TerminalLayout
  let background: TerminalColor
  let run: TerminalRun?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var dimmed = false

  var body: some View {
    let cell = TerminalCell(column: cursor.column, row: cursor.row)
    let rect = layout.frame(cell, width: run?.width == 2 && run?.text.count == 1 ? 2 : 1)
    let blink = focused && cursor.blinks && !reduce
    Canvas { context, _ in
      let ink = GraphicsContext.Shading.color(cursor.color.color)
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

/// A terminal in its own appearance. What lies on it follows the background on screen, not the window:
/// a host can use a dark theme in light mode, and a program can change the background.
struct TerminalBackdrop<Content: View>: View {
  let background: TerminalColor
  @ViewBuilder var content: () -> Content
  var body: some View {
    content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(
      TerminalLayout.padding
    )
    .background(background.color).clipped()
    .environment(\.colorScheme, background.scheme)
  }
}

/// A terminal that somebody else may be using. It keeps its own size, so the part around the cursor shows.
private struct WatchedTerminal: View {
  let screen: TerminalScreen
  let layout: TerminalLayout
  let claim: () -> Void

  var body: some View {
    let size = screen.viewport
    let hidden = TerminalLayout.hiddenRows(
      of: size.rows, showing: layout.viewport.rows, cursor: screen.inputCursor.row,
      isFullScreen: screen.alternate)
    Color.clear
      .overlay(alignment: .topLeading) {
        TerminalCanvas(screen: screen, focused: false)
          .frame(
            width: ceil(CGFloat(size.columns) * TerminalLayout.cellWidth),
            height: CGFloat(size.rows) * TerminalLayout.row
          )
          .offset(y: -CGFloat(hidden) * TerminalLayout.row)
          .allowsHitTesting(false)
      }
      .clipped().contentShape(Rectangle()).onTapGesture(perform: claim).help("Click to Type")
      .accessibilityAction(named: "Take Control", claim)
  }
}

/// Draws the header above a terminal as part of it.
// elyx: screens/companion-terminal.elyx#companionTerminal.projectTitle
struct TerminalHeader: ViewModifier {
  @ObservedObject var terminal: TerminalSession
  /// The header can also belong to a chat or a file.
  let isOn: Bool
  var surfaceID: SurfaceID? = nil
  var connectionID: UUID? = nil
  var hasNavigationError = false
  var cache: TerminalSurfaceCache? = nil
  @State private var heldBackground: TerminalColor?
  @Environment(\.colorScheme) private var window

  private var paletteMode: TerminalPalette.Mode { window == .dark ? .dark : .light }

  private var cachedBackground: TerminalColor? {
    guard let cache, let surfaceID, let connectionID else { return nil }
    return cache.screen(for: surfaceID, connectionID: connectionID, mode: paletteMode)?.background
  }

  private var canHoldPlaceholder: Bool {
    isOn && surfaceID != nil && terminal.finalFrame == nil && terminal.issue == nil
      && terminal.listError == nil && !hasNavigationError
  }

  private var background: TerminalColor {
    if let live = terminal.screen { return live.background }
    if let last = terminal.finalFrame { return last.background }
    if canHoldPlaceholder {
      if let cached = cachedBackground { return cached }
      if let held = heldBackground { return held }
    }
    return terminal.background
  }

  private struct Snapshot: Equatable {
    let isOn: Bool
    let surfaceID: SurfaceID?
    let fill: TerminalColor
    let canHold: Bool
    let recordable: Bool
  }

  private struct ColdHandoff: Equatable {
    let surfaceID: SurfaceID?
    let waiting: Bool
  }

  func body(content: Content) -> some View {
    let fill = background
    let cached = cachedBackground
    let canHold = canHoldPlaceholder
    let snapshot = Snapshot(
      isOn: isOn, surfaceID: surfaceID, fill: fill, canHold: canHold,
      recordable: isOn && (terminal.screen != nil || (canHold && cached != nil)))
    let waiting = canHold && terminal.screen == nil && cached == nil && heldBackground != nil
    content.background { if isOn { fill.color } }
      .environment(\.colorScheme, isOn ? fill.scheme : window)
      .onChange(of: snapshot, initial: true) { _, next in
        if !next.isOn || !next.canHold {
          heldBackground = nil
        } else if next.recordable {
          heldBackground = next.fill
        }
      }
      .task(id: ColdHandoff(surfaceID: surfaceID, waiting: waiting)) {
        guard waiting else { return }
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        heldBackground = nil
      }
  }
}

struct LiveTerminal: View {
  @ObservedObject var terminal: TerminalSession
  var openLink: @MainActor (TerminalLink) -> Void = TerminalLinkOpener.open
  /// Its context menu opened, with what closes it. Nil: it is closed.
  var menuChanged: ((@MainActor () -> Void)?) -> Void = { _ in }
  /// Only looks on until the person clicks into it. Control would give the terminal the size of this view.
  var watches = false
  /// Identifies the active terminal target so switching terminals reuses this view in place instead
  /// of destroying and rebuilding it across the unbind/attach handoff.
  var surfaceID: SurfaceID? = nil
  var connectionID: UUID? = nil
  var hasTerminalIdentity = false
  var hasNavigationError = false
  var cache: TerminalSurfaceCache? = nil
  @State private var isClaimed = false
  @State private var heldScreen: TerminalScreen?
  private var takesControl: Bool { !watches || isClaimed || terminal.controlling }
  private var isSurfaceAligned: Bool { hasTerminalIdentity && terminal.selection != nil }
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
  @Environment(\.colorScheme) private var scheme
  let retry: () -> Void

  private struct Attachment: Equatable {
    let session: ObjectIdentifier
    let viewport: TerminalViewport?
    let cellSize: TerminalCellSize
    let ready: Bool
  }

  private struct ColdHandoff: Equatable {
    let surfaceID: SurfaceID?
    let waiting: Bool
  }

  private var paletteMode: TerminalPalette.Mode { scheme == .dark ? .dark : .light }

  private var cachedScreen: TerminalScreen? {
    guard let cache, let surfaceID, let connectionID else { return nil }
    return cache.screen(for: surfaceID, connectionID: connectionID, mode: paletteMode)
  }

  private var canHoldPlaceholder: Bool {
    surfaceID != nil && terminal.finalFrame == nil && terminal.issue == nil
      && terminal.listError == nil && !hasNavigationError
  }

  private var displayedScreen: TerminalScreen? {
    if let live = terminal.screen { return live }
    guard canHoldPlaceholder else { return nil }
    if let cached = cachedScreen { return cached }
    return heldScreen
  }

  private var displayedBackground: TerminalColor {
    if let screen = displayedScreen { return screen.background }
    return terminal.background
  }

  private func syncCacheAndHeld() {
    if let live = terminal.screen {
      if isSurfaceAligned, let cache, let surfaceID, let connectionID {
        cache.store(live, for: surfaceID, connectionID: connectionID, mode: paletteMode)
      }
      if heldScreen != live { heldScreen = live }
      return
    }
    if !canHoldPlaceholder {
      if heldScreen != nil { heldScreen = nil }
      if let cache, let surfaceID, terminal.issue == .ended || terminal.issue == .mismatch {
        cache.remove(surfaceID)
      }
      return
    }
    if let cached = cachedScreen, heldScreen != cached {
      heldScreen = cached
    }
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

  private var matches: TerminalMatches? {
    searching && terminal.screen?.matches?.query == query ? terminal.screen?.matches : nil
  }

  @ViewBuilder private func surface(_ screen: TerminalScreen, layout: TerminalLayout) -> some View {
    let isLive = terminal.screen != nil
    let cancel: (() -> Void)? = searching ? { closeFind() } : nil
    TerminalCanvas(
      screen: screen,
      selection: isLive ? terminal.textSelection : nil,
      matches: isLive ? matches : nil,
      hoveredLink: isLive ? hoveredLink : nil,
      composition: isLive ? composition : "",
      markedSelection: isLive ? markedSelection : NSRange(location: 0, length: 0),
      focused: focused
    )
    .allowsHitTesting(false)
    TerminalResponder(
      terminal: terminal, screen: screen, layout: layout, selection: selection,
      composition: $composition, focused: $focused, markedSelection: $markedSelection, menu: $menu,
      onFind: { find() }, closeFind: cancel, focusRequest: terminalFocus, hoveredLink: $hoveredLink,
      openLink: openLink, surfaceID: surfaceID
    )
    .padding(-TerminalLayout.padding)
    if isLive, let hoveredLink { TerminalLinkLine(link: hoveredLink, screen: screen, layout: layout) }
  }

  /// They share the corner, 12 pt below the header.
  private var corner: some View {
    VStack(alignment: .trailing, spacing: 8) {
      if searching, terminal.screen != nil {
        TerminalFindBar(
          query: $query, matches: matches, focus: searchFocus,
          step: { terminal.find(query, step: $0) }, close: closeFind
        )
        .onChange(of: query) { _, value in terminal.find(value) }
      }
      if let notice = terminal.notice {
        TerminalNoticeView(notice: notice, retry: retry).id(surfaceID)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .offset(y: 12 - TerminalLayout.padding)
  }

  var body: some View {
    let screen = displayedScreen
    let waitingForColdFrame =
      canHoldPlaceholder && terminal.screen == nil && cachedScreen == nil && heldScreen != nil
    TerminalBackdrop(background: displayedBackground) {
      GeometryReader { geometry in
        let layout = TerminalLayout(column: TerminalLayout.cellWidth, size: geometry.size, scale: scale)
        let attachment = Attachment(
          session: ObjectIdentifier(terminal),
          viewport: layout.fitsMinimum ? layout.viewport : nil,
          cellSize: layout.cellSize,
          ready: takesControl && terminal.canControl && !terminal.controlling)
        ZStack {
          if let screen {
            if takesControl {
              surface(screen, layout: layout)
              corner
              TerminalMenuView(menu: $menu)
            } else {
              WatchedTerminal(screen: screen, layout: layout) { isClaimed = true }
              corner
            }
          } else if let last = terminal.finalFrame {
            TerminalCanvas(screen: last, focused: false).allowsHitTesting(false)
            corner
          } else if let notice = terminal.notice {
            TerminalNoticeView(notice: notice, hasFrame: false, retry: retry).id(surfaceID)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .onChange(of: attachment, initial: true) { _, value in
            guard let viewport = value.viewport else { return }
            terminal.updateViewport(viewport, cellSize: value.cellSize)
            if value.ready && !terminal.controlling { terminal.setControl(true) }
          }
      }
    }
    .onChange(of: surfaceID, initial: true) { old, next in
      if old != next {
        isClaimed = false
        menu = nil
        hoveredLink = nil
        if searching {
          searching = false
          query = ""
        }
        composition = ""
        markedSelection = NSRange(location: 0, length: 0)
      }
      syncCacheAndHeld()
    }
    .onChange(of: terminal.screen, initial: true) { _, _ in syncCacheAndHeld() }
    .onChange(of: isSurfaceAligned) { _, _ in syncCacheAndHeld() }
    .onChange(of: canHoldPlaceholder) { _, _ in syncCacheAndHeld() }
    .onChange(of: connectionID) { _, _ in syncCacheAndHeld() }
    .onChange(of: scheme) { _, _ in syncCacheAndHeld() }
    .task(id: ColdHandoff(surfaceID: surfaceID, waiting: waitingForColdFrame)) {
      guard waitingForColdFrame else { return }
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      heldScreen = nil
    }
    .onChange(of: menu != nil) { _, isOpen in
      if isOpen { menuChanged { menu = nil } } else { menuChanged(nil) }
    }
    // Whoever loses control looks on again. A folding panel must not take it back.
    .onChange(of: terminal.controlling) { _, isControlling in
      if !isControlling { isClaimed = false }
    }
    .onDisappear { menuChanged(nil) }
  }
}
