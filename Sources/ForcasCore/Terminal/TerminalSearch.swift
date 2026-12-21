import Foundation
import GhosttyVt
import OrcaProtocol

public enum TerminalSearchStep: Sendable { case initial, older, newer }

public struct TerminalMatches: Sendable, Equatable {
  public let query: String
  public let count: Int
  /// One-based, newest first, zero when nothing is selected.
  public let position: Int
  public let current: TerminalSelection?
  public let visible: [TerminalSelection]
}

/// Search owns tracked positions in a single terminal, including its primary and alternate
/// screens. Never retain borrowed GhosttySelection values across a terminal mutation.
final class TerminalSearch {
  private var handle: GhosttySearch?
  private(set) var query = ""

  deinit { ghostty_search_free(handle) }

  func clear() {
    ghostty_search_free(handle)
    handle = nil
    query = ""
  }

  func start(_ needle: String, in grid: TerminalGrid) throws {
    guard !needle.isEmpty, needle.utf8.count <= 4096 else {
      clear()
      return
    }
    if handle == nil {
      guard ghostty_search_new(nil, &handle, grid.terminal) == GHOSTTY_SUCCESS
      else { throw OrcaRpcError.invalidResponse }
    }
    var text = needle
    let result = text.withUTF8 { bytes in
      var value = GhosttyString(ptr: bytes.baseAddress, len: bytes.count)
      return ghostty_search_set(handle, GHOSTTY_SEARCH_OPT_NEEDLE, &value)
    }
    guard result == GHOSTTY_SUCCESS, ghostty_search_feed(handle) == GHOSTTY_SUCCESS else {
      clear()
      throw OrcaRpcError.invalidResponse
    }
    query = needle
  }

  /// Yield to the PTY reader between small batches, even for a high-frequency needle.
  func advance() throws -> Bool {
    guard let handle else { return true }
    for _ in 0..<8 {
      var status = GHOSTTY_SEARCH_STATUS_RUNNING
      guard ghostty_search_tick(handle, &status) == GHOSTTY_SUCCESS else {
        throw OrcaRpcError.invalidResponse
      }
      if status == GHOSTTY_SEARCH_STATUS_COMPLETE { return true }
      if status == GHOSTTY_SEARCH_STATUS_FEED_REQUIRED {
        guard ghostty_search_feed(handle) == GHOSTTY_SUCCESS else { throw OrcaRpcError.invalidResponse }
      }
    }
    return false
  }

  func move(_ step: TerminalSearchStep) {
    guard let handle else { return }
    var index = 0
    if step == .initial,
      ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS
    {
      return
    }
    if step == .newer { ghostty_search_select_prev(handle) } else { ghostty_search_select_next(handle) }
  }

  /// A feed refreshes the viewport after a scroll, selection jump, resize or PTY output.
  /// Only visible hits cross the actor boundary, never the whole scrollback match list.
  func refresh() {
    guard let handle, ghostty_search_feed(handle) == GHOSTTY_SUCCESS else { return }
    if (try? advance()) == true {
      var count = 0
      var index = 0
      ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &count)
      if count > 0, ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_NO_VALUE
      {
        ghostty_search_select_next(handle)
        ghostty_search_feed(handle)
      }
    }
  }

  func snapshot(in grid: TerminalGrid, offset: Int) -> TerminalMatches? {
    guard let handle else { return nil }
    var count = 0
    var index = 0
    var selected = GhosttySelection()
    ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &count)
    let hasIndex = ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS
    let hasMatch =
      ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &selected) == GHOSTTY_SUCCESS
    var batch = GhosttySelectionBuffer()
    var matches: [TerminalSelection] = []
    if ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &batch) == GHOSTTY_OUT_OF_SPACE,
      batch.len > 0
    {
      var items = [GhosttySelection](repeating: GhosttySelection(), count: batch.len)
      items.withUnsafeMutableBufferPointer { storage in
        var page = GhosttySelectionBuffer(ptr: storage.baseAddress, cap: storage.count, len: 0)
        guard ghostty_search_get(handle, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &page) == GHOSTTY_SUCCESS
        else { return }
        for match in storage.prefix(page.len) {
          guard let range = grid.coordinates(match), range.end.row >= offset,
            range.start.row < offset + grid.viewport.rows
          else { continue }
          matches.append(range)
        }
      }
    }
    return TerminalMatches(
      query: query, count: count, position: hasIndex ? index + 1 : 0,
      current: hasMatch ? grid.coordinates(selected) : nil, visible: matches)
  }
}
