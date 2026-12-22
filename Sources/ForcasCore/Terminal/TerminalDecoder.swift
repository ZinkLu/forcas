import Foundation
import OrcaProtocol

/// A stream has one owner. A replacement snapshot stays private until SnapshotEnd,
/// so a slow connection never shows half the old screen mixed with half the new one.
actor TerminalDecoder {
  struct Output: Sendable {
    var changed = false
    var credit = 0
    var replies = Data()
    var state: TerminalLiveState?
  }

  private var stream: UInt32
  private var streamToken: String?
  private var appliedUnits: Int64 = 0
  private var restoreOffset: Int?
  private var previousState: TerminalLiveState?
  private var grid: TerminalGrid?
  private var incoming: TerminalGrid?
  private var snapshotMetadata: TerminalMetadata?
  private var pendingMetadata: TerminalMetadata?
  private var tail = Data()
  private var keyboardFlags: Int?
  private var received = 0
  private var creditBytes = Data()
  private var queryOrder = TerminalQueryOrder()
  private var heldSince: ContinuousClock.Instant?
  private var cellSize: TerminalCellSize
  private var palette: TerminalPalette
  private var geometry = TerminalGeometry()
  private var deferredSize: TerminalViewport?

  init(
    stream: UInt32, token: String? = nil, scrollOffset: Int? = nil,
    cellSize: TerminalCellSize = .fallback, palette: TerminalPalette = .dark,
    previousState: TerminalLiveState? = nil
  ) {
    self.stream = stream
    self.cellSize = cellSize
    self.palette = palette
    self.previousState = previousState
    streamToken = token
    restoreOffset = scrollOffset
  }

  /// Read the cursor on the decoder actor after the old reader has stopped. Acknowledged
  /// units still count towards resume. Never spend a token twice or resume a partial scalar.
  func takeResume() -> JSONValue? {
    defer { streamToken = nil }
    guard let streamToken, !streamToken.isEmpty, grid != nil, incoming == nil, creditBytes.isEmpty,
      !queryOrder.holdingBell
    else { return nil }
    return ["streamToken": .string(streamToken), "units": .int(appliedUnits)]
  }

  func resume(stream: UInt32, token: String?, size: TerminalViewport?) throws -> TerminalLiveState {
    try Task.checkCancellation()
    guard let grid, incoming == nil, creditBytes.isEmpty, !queryOrder.holdingBell
    else { throw OrcaRpcError.invalidResponse }
    if let size { try grid.resize(size) }
    self.stream = stream
    streamToken = token
    queryOrder = TerminalQueryOrder()
    appliedUnits = 0
    geometry = TerminalGeometry()
    return grid.state
  }

  func preview(_ size: TerminalViewport, cellSize: TerminalCellSize) throws -> Output {
    try Task.checkCancellation()
    self.cellSize = cellSize
    if incoming != nil { deferredSize = size }
    guard let grid, grid.viewport != size || grid.cellSize != cellSize else { return Output() }
    geometry.preview(from: grid.viewport, to: size)
    if incoming != nil {
      try grid.resize(size, cellSize: cellSize)
      return Output(changed: true)
    }
    return try Output(changed: true, replies: grid.resizeLive(size, cellSize: cellSize))
  }

  /// Draws with other colours from now on, also while a new snapshot is on its way.
  func use(_ next: TerminalPalette) throws -> (screen: TerminalScreen, notice: Data)? {
    palette = next
    _ = incoming?.use(next)
    guard let grid else { return nil }
    let notice = grid.use(next)
    return (try grid.screen(), notice)
  }

  func consume(_ packet: TerminalFrame) throws -> Output {
    try Task.checkCancellation()
    guard packet.streamID == stream else { return Output() }
    switch packet.opcode {
    case .snapshotStart:
      let meta = try JSONValue.decode(from: packet.payload)
      guard incoming == nil, let size = TerminalViewport(meta),
        meta["unavailable"]?.boolValue != true, meta["unavailable"]?.stringValue == nil
      else {
        throw OrcaRpcError.invalidResponse
      }
      // A recovery snapshot replaces part of the output ledger and cannot be resumed.
      if grid != nil { streamToken = nil }
      queryOrder = TerminalQueryOrder(through: meta["seq"]?.intValue.flatMap(UInt64.init(exactly:)))
      incoming = try TerminalGrid(size, cellSize: cellSize, palette: palette)
      if let prior = grid?.state ?? previousState { try incoming?.inheritMetadata(prior) }
      previousState = nil
      snapshotMetadata = TerminalMetadata(meta)
      keyboardFlags = meta["kittyKeyboardFlags"]?.intValue
      tail = Data((meta["pendingEscapeTailAnsi"]?.stringValue ?? "").utf8)
      received = 0
    case .snapshotChunk:
      received += packet.payload.count
      guard let incoming, received <= 8 * 1024 * 1024 else { throw OrcaRpcError.invalidResponse }
      incoming.write(packet.payload)
    case .snapshotEnd:
      guard let incoming else { throw OrcaRpcError.invalidResponse }
      if let snapshotMetadata { try incoming.apply(snapshotMetadata, from: .snapshot) }
      if let pendingMetadata { try incoming.apply(pendingMetadata, from: .metadata) }
      snapshotMetadata = nil
      pendingMetadata = nil
      if let keyboardFlags, (0...31).contains(keyboardFlags) {
        // Restore serialized modes on the active screen before restoring any split ESC sequence.
        incoming.write(Data("\u{1b}[=\(keyboardFlags)u".utf8))
      }
      keyboardFlags = nil
      incoming.write(tail)
      if let deferredSize { try incoming.resize(deferredSize, cellSize: cellSize) }
      deferredSize = nil
      if let restoreOffset { incoming.scroll(to: restoreOffset) }
      restoreOffset = nil
      tail = Data()
      grid = incoming
      self.incoming = nil
      heldSince = nil
      creditBytes = Data()
      return Output(changed: true, state: incoming.state)
    case .metadata:
      let metadata = TerminalMetadata(try JSONValue.decode(from: packet.payload), retaining: pendingMetadata)
      guard let grid, incoming == nil else {
        pendingMetadata = metadata
        return Output()
      }
      let prior = grid.state
      try grid.apply(metadata, from: .metadata)
      if grid.state != prior { return Output(changed: true, state: grid.state) }
    case .output, .outputSpan:
      guard let grid, incoming == nil else { throw OrcaRpcError.invalidResponse }
      let bytes: Data
      let rawLength: Int?
      if packet.opcode == .outputSpan {
        // Multiplex wraps transformed display text, including fully stripped spans, in JSON.
        // Only display bytes enter Ghostty. The mux credits the entire encoded payload separately.
        let span = try JSONValue.decode(from: packet.payload)
        guard let data = span["data"]?.stringValue, let length = span["rawLength"]?.intValue, length >= 0
        else { throw OrcaRpcError.invalidResponse }
        bytes = Data(data.utf8)
        rawLength = length
      } else {
        bytes = packet.payload
        rawLength = nil
      }
      let prior = grid.state
      let replies = queryOrder.write(bytes, sequence: packet.sequence, rawLength: rawLength, grid: grid)
      let units = countUTF16(bytes)
      appliedUnits += Int64(units)
      return Output(
        changed: !bytes.isEmpty, credit: units, replies: replies,
        state: grid.state == prior ? nil : grid.state)
    case .resized:
      let value = try JSONValue.decode(from: packet.payload)
      guard let size = TerminalViewport(value) else {
        throw OrcaRpcError.invalidResponse
      }
      guard geometry.accept(size, layout: value) else { return Output() }
      if incoming != nil {
        deferredSize = size
        return Output()
      }
      guard let grid, grid.viewport != size else { return Output() }
      return try Output(changed: true, replies: grid.resizeLive(size, cellSize: cellSize))
    case .error:
      throw OrcaRpcError.closed
    case .writeUnavailable:
      throw TerminalIssue.readOnly
    default:
      break
    }
    return Output()
  }

  func encode(_ input: TerminalInput) -> [Data] {
    guard !Task.isCancelled, let grid else { return [] }
    return grid.encode(input)
  }

  func select(_ range: TerminalSelection?, unit: TerminalSelectionUnit, id: UUID) -> TerminalSelection? {
    guard !Task.isCancelled else { return nil }
    return grid?.select(range, unit: unit, id: id)
  }

  func copySelection(id: UUID) -> String? {
    guard grid?.selectionID == id else { return nil }
    return grid?.copySelection()
  }

  func find(_ query: String, step: TerminalSearchStep = .initial) async throws -> TerminalScreen? {
    try Task.checkCancellation()
    guard let grid else { return nil }
    try grid.search.start(query, in: grid)
    while try !grid.search.advance() {
      await Task.yield()
      try Task.checkCancellation()
      guard self.grid === grid, grid.search.query == query else { return nil }
    }
    try Task.checkCancellation()
    grid.search.move(step)
    return try grid.screen()
  }

  func clearSearch() { grid?.search.clear() }

  func link(at cell: TerminalCell) -> TerminalLinkCandidate? {
    guard !Task.isCancelled else { return nil }
    return grid?.link(at: cell)
  }

  func jumpToPrompt(_ delta: Int) throws -> TerminalScreen? {
    try Task.checkCancellation()
    grid?.jumpToPrompt(delta)
    return try grid?.screen()
  }

  private func countUTF16(_ data: Data) -> Int {
    // Orca credits decoded UTF-16 units. Keep incomplete UTF-8 tails out of the count.
    if creditBytes.isEmpty, let valid = String(data: data, encoding: .utf8) { return valid.utf16.count }
    creditBytes.append(data)
    for n in 0...min(3, creditBytes.count) {
      if let valid = String(data: creditBytes.dropLast(n), encoding: .utf8) {
        creditBytes = Data(creditBytes.suffix(n))
        return valid.utf16.count
      }
    }
    defer { creditBytes = Data() }
    return String(decoding: creditBytes, as: UTF8.self).utf16.count
  }

  func screen() throws -> TerminalScreen? {
    guard let grid else { return nil }
    if grid.mode(2026) {
      if heldSince == nil { heldSince = .now }
      if let heldSince, heldSince.duration(to: .now) < .milliseconds(150) { return nil }
    } else {
      heldSince = nil
    }
    return try grid.screen()
  }

  /// Cancel a pending escape, clear the display and saved lines, and home the local cursor.
  /// A pre-clear cursor must never resurrect discarded output on a later resume.
  func clearScrollback() throws -> TerminalScreen? {
    guard let grid else { return nil }
    streamToken = nil
    queryOrder = TerminalQueryOrder()
    try grid.clearScrollback()
    return try grid.screen()
  }

  func scroll(to row: Int) throws -> TerminalScreen? {
    grid?.scroll(to: row)
    return try grid?.screen()
  }
}

/// Orca's PTY ingress can release a held echo before a torn colour query. The owner
/// consumes one or more seven-unit queries, then emits the final BEL before the
/// six-byte OSC prefix. The gap is implicit in subscribe and explicit in mux.
/// Hold that byte for one frame only. Never infer a response from a prefix alone.
private struct TerminalQueryOrder {
  private var previous: UInt64?
  private var bell: (sequence: UInt64, time: ContinuousClock.Instant)?
  var holdingBell: Bool { bell != nil }

  init(through sequence: UInt64? = nil) { previous = sequence }

  mutating func write(_ bytes: Data, sequence: UInt64, rawLength: Int?, grid: TerminalGrid) -> Data {
    let prior = previous
    if bytes.isEmpty, rawLength == 7, sequence >= 7 {
      // Reuse the same check for a fully stripped OutputSpan, even right after attach.
      previous = sequence - 7
    } else {
      previous = sequence > 0 ? sequence : nil
    }
    var ordered = bytes
    if let bell {
      self.bell = nil
      if sequence > bell.sequence, sequence - bell.sequence == 6, bytes.count == 6,
        bell.time.duration(to: .now) < .milliseconds(150),
        bytes.elementsEqual("\u{1b}]11;?".utf8) || bytes.elementsEqual("\u{1b}]10;?".utf8)
      {
        ordered.append(7)
      } else {
        ordered.insert(7, at: ordered.startIndex)
      }
    } else if bytes.count == 1, bytes.first == 7, let prior, sequence > prior,
      sequence - prior >= 8, (sequence - prior - 1).isMultiple(of: 7)
    {
      bell = (sequence, .now)
      return Data()
    }
    return grid.writeLive(ordered)
  }
}

public enum TerminalIssue: Error, LocalizedError, Sendable {
  case readOnly
  case noStream
  case mismatch
  case ended
  case overloaded
  case timedOut
  case unavailable

  var retryable: Bool {
    switch self {
    case .overloaded, .timedOut, .unavailable: true
    case .readOnly, .noStream, .mismatch, .ended: false
    }
  }

  static func failure(_ error: any Error) -> Self {
    if let issue = error as? Self { return issue }
    if case OrcaRpcError.rpcError(let code, _, _) = error {
      return failure(code: code)
    }
    return error as? OrcaRpcError == .timeout ? .timedOut : .unavailable
  }

  static func failure(code: String?) -> Self {
    switch code?.lowercased() {
    case "unauthorized", "forbidden", "permission_denied", "terminal_write_unavailable": .readOnly
    case "terminal_not_found", "pty_not_found", "terminal_exited", "no_connected_pty": .ended
    case "terminal_incarnation_mismatch", "terminal_handle_stale": .mismatch
    default: .unavailable
    }
  }

  public var errorDescription: String? {
    switch self {
    case .readOnly: return "Orca refused terminal input."
    case .noStream: return "Connect to the live stream to view this PTY."
    case .mismatch: return "This terminal changed. Select it again."
    case .ended: return "Terminal closed"
    case .overloaded: return "Output interrupted. Reconnect for a fresh screen."
    case .timedOut: return "Terminal connection timed out."
    case .unavailable: return "Couldn’t connect to the terminal."
    }
  }
}
