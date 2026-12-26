import Foundation
import GhosttyVt
import OrcaProtocol

/// Native backing pixels, independent of the row/column-only Orca viewport contract.
public struct TerminalCellSize: Equatable, Sendable {
  public let width: UInt32
  public let height: UInt32

  public init(width: UInt32, height: UInt32) {
    self.width = min(4096, max(1, width))
    self.height = min(4096, max(1, height))
  }

  static let fallback = TerminalCellSize(width: 8, height: 16)
}

public struct TerminalColor: Equatable, Sendable {
  public let red: UInt8
  public let green: UInt8
  public let blue: UInt8

  fileprivate init(_ rgb: GhosttyColorRgb) {
    red = rgb.r
    green = rgb.g
    blue = rgb.b
  }

  public init(_ tint: TerminalTint) {
    red = tint.red
    green = tint.green
    blue = tint.blue
  }

  public var tint: TerminalTint { TerminalTint(red: red, green: green, blue: blue) }
}

private extension GhosttyColorRgb {
  init(_ tint: TerminalTint) { self.init(r: tint.red, g: tint.green, b: tint.blue) }
}

public struct TerminalRun: Equatable, Sendable {
  public let column: Int
  public fileprivate(set) var width: Int
  public fileprivate(set) var text: String
  public let foreground: TerminalColor
  public let background: TerminalColor
  public let bold: Bool
  public let italic: Bool
  public let faint: Bool
  public let underline: Bool
  public let strike: Bool
  fileprivate let ascii: Bool

  fileprivate func canAppend(_ next: Self) -> Bool {
    ascii && next.ascii && column + width == next.column && foreground == next.foreground
      && background == next.background && bold == next.bold && italic == next.italic
      && faint == next.faint && underline == next.underline && strike == next.strike
  }
}

public struct TerminalCursor: Equatable, Sendable {
  public enum Shape: Equatable, Sendable { case block, bar, underline, hollow }
  public let column: Int
  public let row: Int
  public let shape: Shape
  public let color: TerminalColor
  public let blinks: Bool
}

public struct TerminalScreen: Equatable, Sendable {
  public let viewport: TerminalViewport
  public let rows: [[TerminalRun]]
  public let wrappedRows: IndexSet
  public let matches: TerminalMatches?
  let selectionID: UUID?
  let selectedRange: TerminalSelection?
  public let foreground: TerminalColor
  public let background: TerminalColor
  public let selectionBackground: TerminalColor
  public let selectionForeground: TerminalColor
  public let cursor: TerminalCursor?
  /// Composition remains anchored to the PTY even when a TUI hides the painted cursor.
  public let inputCursor: TerminalCell
  public let scrollOffset: Int
  public let totalRows: Int
  public let applicationCursor: Bool
  public let kittyKeyboardFlags: UInt8
  public let bracketedPaste: Bool
  public let alternate: Bool
  public let alternateScroll: Bool
  public let mouseMode: Int
  public let sgrMouse: Bool
  public let focusEvents: Bool
  public let state: TerminalLiveState
  public var title: String? { state.title }
  public var workingDirectory: String? { state.workingDirectory }

  public static func decode(
    _ bytes: Data, viewport: TerminalViewport, palette: TerminalPalette = .dark
  ) throws -> Self {
    let grid = try TerminalGrid(viewport, palette: palette)
    grid.write(bytes)
    return try grid.screen()
  }
  public var atBottom: Bool { scrollOffset + viewport.rows >= totalRows }

  public var visibleText: String {
    rows.map { runs in
      var column = 0
      var text = ""
      for run in runs {
        text += String(repeating: " ", count: max(0, run.column - column))
        text += run.text
        column = run.column + run.width
      }
      return text
    }.joined(separator: "\n")
  }
}

/// Non-Sendable native handles are confined to a TerminalDecoder actor.
/// Only live output and live geometry changes open a reply window. Replay is always silent.
final class TerminalGrid {
  private static let historyBytes = 12 * 1024 * 1024
  private(set) var terminal: GhosttyTerminal?
  var selectionID: UUID?
  private var renderState: GhosttyRenderState?
  private var iterator: GhosttyRenderStateRowIterator?
  private var cells: GhosttyRenderStateRowCells?
  private var cachedRows: [[TerminalRun]] = []
  private var wrappedRows = IndexSet()
  private var graphemeBytes = [UInt8](repeating: 0, count: 128)
  private var replies: Data?
  private let encoder = TerminalEventEncoder()
  let search = TerminalSearch()
  var savedLinks: [TerminalSavedLink] = []
  private var didReset = false
  private(set) var state = TerminalLiveState()
  private(set) var viewport: TerminalViewport
  private(set) var cellSize: TerminalCellSize
  private(set) var palette: TerminalPalette
  /// Text colours already checked against their background, so a run costs one lookup.
  private var inks: [UInt64: TerminalColor] = [:]

  init(
    _ viewport: TerminalViewport, cellSize: TerminalCellSize = .fallback, palette: TerminalPalette = .dark
  ) throws {
    self.viewport = viewport
    self.cellSize = cellSize
    self.palette = palette
    guard
      ghostty_terminal_new(nil, &terminal, UInt16(viewport.columns), UInt16(viewport.rows))
        == GHOSTTY_SUCCESS,
      ghostty_render_state_new(nil, &renderState) == GHOSTTY_SUCCESS,
      ghostty_render_state_row_iterator_new(nil, &iterator) == GHOSTTY_SUCCESS,
      ghostty_render_state_row_cells_new(nil, &cells) == GHOSTTY_SUCCESS
    else { throw OrcaRpcError.invalidResponse }
    var bytes = Self.historyBytes
    var lines = 5000
    var noImages: UInt64 = 0
    applyPalette()
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &noImages)
    guard
      ghostty_terminal_resize(
        terminal, UInt16(viewport.columns), UInt16(viewport.rows), cellSize.width, cellSize.height
      ) == GHOSTTY_SUCCESS
    else { throw OrcaRpcError.invalidResponse }
    try installCallbacks()
  }

  /// Draws with other colours. The text, the scroll position and every colour a program set itself stay.
  /// - Returns: The notice for a program that asked to hear about light and dark, if it is due.
  func use(_ next: TerminalPalette) -> Data {
    guard next != palette else { return Data() }
    let switched = next.mode != palette.mode
    palette = next
    applyPalette()
    cachedRows = []
    inks = [:]
    guard switched, mode(2031) else { return Data() }
    return Data("\u{1b}[?997;\(next.mode == .dark ? 1 : 2)n".utf8)
  }

  private func applyPalette() {
    var foreground = GhosttyColorRgb(palette.foreground)
    var background = GhosttyColorRgb(palette.background)
    var cursor = GhosttyColorRgb(palette.cursor)
    var base = [GhosttyColorRgb](repeating: foreground, count: 256)
    ghostty_color_palette_default(&base)
    for (index, tint) in palette.ansi.prefix(16).enumerated() { base[index] = GhosttyColorRgb(tint) }
    var table = base
    // Programs count on greys that run from dark to light, also on a light background.
    ghostty_color_palette_generate(base, nil, &background, &foreground, false, &table)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &foreground)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &background)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, table)
  }

  /// The colour to write text with. Lines, blocks and Powerline shapes are artwork that has to meet the
  /// background beside it, so they keep theirs. Orca's terminal leaves out the same ones.
  private func ink(_ color: GhosttyColorRgb, on background: GhosttyColorRgb, point: UInt32) -> TerminalColor {
    if (0x2500...0x259F).contains(point) || (0xE0A4...0xE0D6).contains(point) { return TerminalColor(color) }
    var key: UInt64 = 0
    for part in [color.r, color.g, color.b, background.r, background.g, background.b] {
      key = key << 8 | UInt64(part)
    }
    if let known = inks[key] { return known }
    let tint = palette.text(
      TerminalTint(red: color.r, green: color.g, blue: color.b),
      on: TerminalTint(red: background.r, green: background.g, blue: background.b))
    let next = TerminalColor(GhosttyColorRgb(tint))
    // A picture drawn in text can use thousands of colours.
    if inks.count >= 4096 { inks = [:] }
    inks[key] = next
    return next
  }

  // Ghostty invokes these synchronously. The grid owns the terminal and outlives every callback.
  // Never re-enter the VT parser or retain Ghostty's borrowed byte pointer.
  private func installCallbacks() throws {
    let write: GhosttyTerminalWritePtyFn = { _, context, bytes, count in
      guard let context, let bytes, count > 0 else { return }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      guard let used = grid.replies?.count, count <= 65_536 - used else { return }
      grid.replies?.append(bytes, count: count)
    }
    let color: GhosttyTerminalColorSchemeFn = { _, context, scheme in
      guard let context, let scheme else { return false }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      scheme.pointee = grid.palette.mode == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
      return true
    }
    let size: GhosttyTerminalSizeFn = { _, context, result in
      guard let context, let result else { return false }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      result.pointee = .init(
        rows: UInt16(grid.viewport.rows), columns: UInt16(grid.viewport.columns),
        cell_width: grid.cellSize.width, cell_height: grid.cellSize.height)
      return true
    }
    let title: GhosttyTerminalTitleChangedFn = { terminal, context in
      guard let context else { return }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      var value = GhosttyString()
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &value)
      grid.state.title = TerminalGrid.plain(value)
      grid.state.titleSource = .osc
    }
    let pwd: GhosttyTerminalPwdChangedFn = { terminal, context in
      guard let context else { return }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      var value = GhosttyString()
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &value)
      grid.state.workingDirectory = TerminalGrid.plain(value)
      grid.state.directorySource = .osc
    }
    let semantic: GhosttyTerminalSemanticPromptFn = { _, context, event in
      guard let context, let event = event?.pointee else { return }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      switch event.kind {
      case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START:
        if event.prompt_kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_PRIMARY { grid.state.prompt() }
      case GHOSTTY_SEMANTIC_PROMPT_INPUT_START: grid.state.prompt()
      case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START: grid.state.startCommand(TerminalGrid.plain(event.command))
      case GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
        grid.state.finishCommand(event.has_exit_code ? Int(event.exit_code) : nil)
      default: break
      }
    }
    let reset: GhosttyTerminalResetFn = { _, context in
      guard let context else { return }
      let grid = Unmanaged<TerminalGrid>.fromOpaque(context).takeUnretainedValue()
      grid.state = TerminalLiveState()
      grid.didReset = true
    }
    // The built-in VT220 DA1/DA2 defaults advertise ANSI colour without clipboard or image support.
    let options: [(GhosttyTerminalOption, UnsafeRawPointer)] = [
      (GHOSTTY_TERMINAL_OPT_USERDATA, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())),
      (GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(write, to: UnsafeRawPointer.self)),
      (GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, unsafeBitCast(color, to: UnsafeRawPointer.self)),
      (GHOSTTY_TERMINAL_OPT_SIZE, unsafeBitCast(size, to: UnsafeRawPointer.self)),
      (GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(title, to: UnsafeRawPointer.self)),
      (GHOSTTY_TERMINAL_OPT_PWD_CHANGED, unsafeBitCast(pwd, to: UnsafeRawPointer.self)),
      (GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, unsafeBitCast(semantic, to: UnsafeRawPointer.self)),
      (GHOSTTY_TERMINAL_OPT_RESET, unsafeBitCast(reset, to: UnsafeRawPointer.self))
    ]
    for (option, pointer) in options {
      guard ghostty_terminal_set(terminal, option, pointer) == GHOSTTY_SUCCESS else {
        throw OrcaRpcError.invalidResponse
      }
    }
  }

  private static func plain(_ field: GhosttyString) -> String? {
    guard let bytes = field.ptr, (1...4096).contains(field.len),
      let text = String(bytes: UnsafeBufferPointer(start: bytes, count: field.len), encoding: .utf8),
      text.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return text
  }

  private func set(_ option: GhosttyTerminalOption, _ text: String) throws {
    var value = text
    let result = value.withUTF8 { bytes in
      var input = GhosttyString(ptr: bytes.baseAddress, len: bytes.count)
      return ghostty_terminal_set(terminal, option, &input)
    }
    guard result == GHOSTTY_SUCCESS else { throw OrcaRpcError.invalidResponse }
  }

  /// A snapshot can omit title or cwd. Seed those fields for the same incarnation before
  /// replay so fresh OSC, snapshot metadata and explicit clears can supersede them in order.
  func inheritMetadata(_ prior: TerminalLiveState) throws {
    if let title = prior.title { try set(GHOSTTY_TERMINAL_OPT_TITLE, title) }
    if let cwd = prior.workingDirectory { try set(GHOSTTY_TERMINAL_OPT_PWD, cwd) }
    state.title = prior.title
    state.titleSource = prior.titleSource
    state.workingDirectory = prior.workingDirectory
    state.directorySource = prior.directorySource
    state.exitCode = prior.exitCode
  }

  func apply(_ metadata: TerminalMetadata, from source: TerminalLiveState.Source) throws {
    if source == .snapshot {
      savedLinks = metadata.links.compactMap { TerminalSavedLink($0, grid: self) }
    }
    if let title = metadata.lastTitle {
      try set(GHOSTTY_TERMINAL_OPT_TITLE, title)
      state.title = title.isEmpty ? nil : title
      state.titleSource = source
    }
    if let directory = metadata.workingDirectory {
      try set(GHOSTTY_TERMINAL_OPT_PWD, directory)
      state.workingDirectory = directory.isEmpty ? nil : directory
      state.directorySource = source
    }
  }

  deinit {
    savedLinks.removeAll()
    search.clear()
    ghostty_render_state_row_cells_free(cells)
    ghostty_render_state_row_iterator_free(iterator)
    ghostty_render_state_free(renderState)
    ghostty_terminal_free(terminal)
  }

  func write(_ bytes: Data) {
    bytes.withUnsafeBytes { buffer in
      if let base = buffer.bindMemory(to: UInt8.self).baseAddress {
        ghostty_terminal_vt_write(terminal, base, buffer.count)
      }
    }
    if didReset {
      // Tracked grid refs may only be released after the parser has returned.
      savedLinks.removeAll()
      selectionID = nil
      didReset = false
    }
    state.alternate = activeScreen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
  }

  func writeLive(_ bytes: Data) -> Data {
    replies = Data()
    defer { replies = nil }
    write(bytes)
    return replies ?? Data()
  }

  func clearScrollback() throws {
    select(nil, unit: .cells)
    savedLinks = []
    // ED 3 only targets the active screen. Ghostty's byte limit always applies to
    // the primary buffer, so it can purge history without switching out of a TUI.
    if activeScreen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE {
      var zero = 0
      var restored = Self.historyBytes
      guard
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &zero) == GHOSTTY_SUCCESS,
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &restored)
          == GHOSTTY_SUCCESS
      else { throw OrcaRpcError.invalidResponse }
    }
    write(Data("\u{18}\u{1B}[2J\u{1B}[3J\u{1B}[H".utf8))
    scroll(to: 0)
  }

  func encode(_ input: TerminalInput) -> [Data] {
    let packet: Data
    switch input {
    case .key(let event): packet = encoder.key(event, terminal: terminal)
    case .pointer(let event):
      packet = encoder.pointer(event, terminal: terminal, viewport: viewport, pixels: mode(1016))
    case .focus(let active):
      guard mode(1004) else { return [] }
      packet = TerminalEventEncoder.focus(active)
    case .paste(let text):
      return TerminalInput.paste(text, bracketed: mode(2004)).map { Data($0.utf8) }
    }
    return packet.isEmpty ? [] : [packet]
  }

  func resizeLive(_ size: TerminalViewport, cellSize: TerminalCellSize) throws -> Data {
    // DEC mode 2048 asks for an in-band size report when the native grid changes.
    replies = Data()
    defer { replies = nil }
    try resize(size, cellSize: cellSize)
    return replies ?? Data()
  }

  func resize(_ size: TerminalViewport, cellSize next: TerminalCellSize? = nil) throws {
    let metrics = next ?? cellSize
    guard viewport != size || metrics != cellSize else { return }
    guard
      ghostty_terminal_resize(
        terminal, UInt16(size.columns), UInt16(size.rows), metrics.width, metrics.height
      ) == GHOSTTY_SUCCESS
    else { throw OrcaRpcError.invalidResponse }
    if viewport != size { cachedRows = [] }
    viewport = size
    cellSize = metrics
  }

  func scroll(to offset: Int) {
    var behavior = GhosttyTerminalScrollViewport()
    behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW
    behavior.value.row = max(0, offset)
    ghostty_terminal_scroll_viewport(terminal, behavior)
  }

  func jumpToPrompt(_ delta: Int) {
    var behavior = GhosttyTerminalScrollViewport()
    behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA_PROMPT
    behavior.value.delta_prompt = delta
    ghostty_terminal_scroll_viewport(terminal, behavior)
  }

  func mode(_ code: UInt16) -> Bool {
    var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(code, false), value: false)
    return ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS
      && config.value
  }

  func screen() throws -> TerminalScreen {
    search.refresh()
    var colors = GhosttyRenderStateColors()
    colors.size = MemoryLayout<GhosttyRenderStateColors>.size
    var cursor = GhosttyRenderStateCursor()
    cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
    var bar = GhosttyTerminalScrollbar()
    guard ghostty_render_state_update(renderState, terminal) == GHOSTTY_SUCCESS,
      ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors) == GHOSTTY_SUCCESS,
      ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor) == GHOSTTY_SUCCESS,
      ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterator)
        == GHOSTTY_SUCCESS,
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar) == GHOSTTY_SUCCESS
    else { throw OrcaRpcError.invalidResponse }

    let rebuild = cachedRows.count != viewport.rows
    if rebuild {
      cachedRows = Array(repeating: [], count: viewport.rows)
      wrappedRows = []
    }
    var row: UInt16 = 0
    while rebuild
      ? ghostty_render_state_row_iterator_next(iterator)
      : ghostty_render_state_row_iterator_next_dirty(iterator, &row)
    {
      guard Int(row) < cachedRows.count,
        ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells) == GHOSTTY_SUCCESS
      else { throw OrcaRpcError.invalidResponse }
      cachedRows[Int(row)] = try readRow(foreground: colors.foreground, background: colors.background)
      var raw = GhosttyRow()
      var wraps = false
      ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_RAW, &raw)
      ghostty_row_get(raw, GHOSTTY_ROW_DATA_WRAP, &wraps)
      if wraps { wrappedRows.insert(Int(row)) } else { wrappedRows.remove(Int(row)) }
      if rebuild { row += 1 }
    }
    ghostty_render_state_clean(renderState)

    var caret: TerminalCursor?
    if cursor.viewport_has_value && cursor.visible {
      let shape: TerminalCursor.Shape
      switch cursor.visual_style {
      case GHOSTTY_CURSOR_STYLE_BAR: shape = .bar
      case GHOSTTY_CURSOR_STYLE_UNDERLINE: shape = .underline
      case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: shape = .hollow
      default: shape = .block
      }
      caret = .init(
        column: Int(cursor.viewport_x), row: Int(cursor.viewport_y), shape: shape,
        color: TerminalColor(colors.cursor_has_value ? colors.cursor : colors.foreground),
        blinks: cursor.blinking
      )
    }
    var inputX: UInt16 = 0
    var inputY: UInt16 = 0
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &inputX)
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &inputY)
    var flags: GhosttyKittyKeyFlags = 0
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &flags)
    // A program can change both colours, so the selection is mixed from the ones on screen.
    let foreground = TerminalColor(colors.foreground)
    let background = TerminalColor(colors.background)
    let selection = palette.selection.over(background.tint)
    let selected = palette.text(palette.selectionText ?? foreground.tint, on: selection)
    return TerminalScreen(
      viewport: viewport, rows: cachedRows, wrappedRows: wrappedRows,
      matches: search.snapshot(in: self, offset: Int(clamping: bar.offset)),
      selectionID: selectionID, selectedRange: selectionID == nil ? nil : selectedRange,
      foreground: foreground, background: background, selectionBackground: TerminalColor(selection),
      selectionForeground: TerminalColor(selected), cursor: caret,
      inputCursor: .init(column: Int(inputX), row: Int(inputY)),
      scrollOffset: Int(clamping: bar.offset), totalRows: Int(clamping: bar.total),
      applicationCursor: mode(1), kittyKeyboardFlags: flags, bracketedPaste: mode(2004),
      alternate: activeScreen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE, alternateScroll: mode(1007),
      mouseMode: [1003, 1002, 1000, 9].first(where: { mode(UInt16($0)) }) ?? 0,
      sgrMouse: mode(1006), focusEvents: mode(1004), state: state
    )
  }

  /// Borrow an entire row for this render update. Never retain a native cell or assume its
  /// bit layout. Most terminal rows end with many unstyled empty cells and begin with a few
  /// long ASCII runs; only resolve colours and allocate a String once per run.
  private func readRow(foreground: GhosttyColorRgb, background: GhosttyColorRgb) throws -> [TerminalRun] {
    var view = GhosttyCellsView()
    guard
      ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS_RAW, &view)
        == GHOSTTY_SUCCESS, let base = view.ptr, view.len == viewport.columns
    else { throw OrcaRpcError.invalidResponse }
    let raw = UnsafeBufferPointer(start: base, count: view.len)
    var runs: [TerminalRun] = []
    var column = 0
    while column < raw.count {
      let cell = raw[column]
      var tag = GHOSTTY_CELL_CONTENT_CODEPOINT
      var point: UInt32 = 0
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CONTENT_TAG, &tag)
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CODEPOINT, &point)
      if tag == GHOSTTY_CELL_CONTENT_CODEPOINT && point == 0 {
        var styled = false
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_HAS_STYLING, &styled)
        if !styled {
          column += 1
          continue
        }
      }
      var width = GHOSTTY_CELL_WIDE_NARROW
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &width)
      if width == GHOSTTY_CELL_WIDE_SPACER_TAIL || width == GHOSTTY_CELL_WIDE_SPACER_HEAD {
        column += 1
        continue
      }
      guard ghostty_render_state_row_cells_select(cells, UInt16(column)) == GHOSTTY_SUCCESS else {
        throw OrcaRpcError.invalidResponse
      }
      var style = GhosttyStyle()
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
      var fg = foreground
      var bg = background
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg)
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg)
      let flags = style.flags
      if flags & 0x10 != 0 { swap(&fg, &bg) }
      let start = column
      let content: String
      if flags & 0x20 != 0 {
        column += 1
        content = ""
      } else if tag == GHOSTTY_CELL_CONTENT_CODEPOINT, width == GHOSTTY_CELL_WIDE_NARROW,
        (32...126).contains(point)
      {
        var styleID: UInt16 = 0
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_STYLE_ID, &styleID)
        content = asciiSpan(raw, column: &column, first: UInt8(point), styleID: styleID)
      } else {
        column += 1
        content = grapheme()
      }
      guard !content.isEmpty || TerminalColor(bg) != TerminalColor(background) else { continue }
      let text = content.isEmpty ? " " : content
      let span = width == GHOSTTY_CELL_WIDE_WIDE ? 2 : column - start
      let run = TerminalRun(
        column: start, width: span,
        text: text, foreground: ink(fg, on: bg, point: point), background: TerminalColor(bg),
        bold: flags & 1 != 0, italic: flags & 2 != 0, faint: flags & 4 != 0,
        underline: flags & 0x700 != 0, strike: flags & 0x40 != 0,
        ascii: text.utf8.count == span && width == GHOSTTY_CELL_WIDE_NARROW
      )
      if runs.last?.canAppend(run) == true {
        runs[runs.count - 1].text += text
        runs[runs.count - 1].width += span
      } else {
        runs.append(run)
      }
    }
    return runs
  }

  private func asciiSpan(
    _ raw: UnsafeBufferPointer<GhosttyCell>, column: inout Int, first: UInt8, styleID: UInt16
  ) -> String {
    let start = column
    graphemeBytes[0] = first
    column += 1
    while column < raw.count, column - start < graphemeBytes.count {
      let cell = raw[column]
      var point: UInt32 = 0
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CODEPOINT, &point)
      guard (32...126).contains(point) else { break }
      var id: UInt16 = 0
      var tag = GHOSTTY_CELL_CONTENT_CODEPOINT
      var width = GHOSTTY_CELL_WIDE_NARROW
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_STYLE_ID, &id)
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CONTENT_TAG, &tag)
      ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &width)
      guard id == styleID, tag == GHOSTTY_CELL_CONTENT_CODEPOINT, width == GHOSTTY_CELL_WIDE_NARROW else {
        break
      }
      graphemeBytes[column - start] = UInt8(point)
      column += 1
    }
    return String(decoding: graphemeBytes.prefix(column - start), as: UTF8.self)
  }

  private func grapheme() -> String {
    let handle = cells
    return graphemeBytes.withUnsafeMutableBufferPointer { scratch in
      var buffer = GhosttyBuffer(ptr: scratch.baseAddress, cap: scratch.count, len: 0)
      let result = ghostty_render_state_row_cells_get(
        handle, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &buffer)
      if result == GHOSTTY_SUCCESS { return String(decoding: scratch.prefix(buffer.len), as: UTF8.self) }
      guard result == GHOSTTY_OUT_OF_SPACE, buffer.len <= 8192 else { return "�" }
      var storage = [UInt8](repeating: 0, count: buffer.len)
      return storage.withUnsafeMutableBufferPointer { extra in
        var retry = GhosttyBuffer(ptr: extra.baseAddress, cap: extra.count, len: 0)
        guard
          ghostty_render_state_row_cells_get(
            handle, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &retry) == GHOSTTY_SUCCESS
        else { return "�" }
        return String(decoding: extra.prefix(retry.len), as: UTF8.self)
      }
    }
  }
}
