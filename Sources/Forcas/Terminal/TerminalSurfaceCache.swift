import ForcasCore
import Foundation
import OrcaProtocol

/// Bounded LRU cache of the most recent painted `TerminalScreen` per terminal surface.
///
/// Switching terminals unbinds `TerminalSession` synchronously before the next terminal attaches,
/// leaving `terminal.screen == nil` across the selection and RPC handoff. Serving the target's
/// cached frame immediately keeps switches crisp and direct without a blank gap, while live output
/// updates the same mounted terminal view in place once attached.
@MainActor
final class TerminalSurfaceCache {
  static let shared = TerminalSurfaceCache()
  static let defaultCapacity = 16

  private struct Entry {
    let screen: TerminalScreen
    let connectionID: UUID
    let mode: TerminalPalette.Mode
    var lastUsed: UInt64
  }

  private let capacity: Int
  private var entries: [SurfaceID: Entry] = [:]
  private var clock: UInt64 = 0

  init(capacity: Int = TerminalSurfaceCache.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  func screen(for surface: SurfaceID, connectionID: UUID, mode: TerminalPalette.Mode) -> TerminalScreen? {
    guard let entry = entries[surface] else { return nil }
    guard entry.connectionID == connectionID, entry.mode == mode else { return nil }
    return entry.screen
  }

  func store(
    _ screen: TerminalScreen, for surface: SurfaceID, connectionID: UUID, mode: TerminalPalette.Mode
  ) {
    clock &+= 1
    if entries[surface] == nil, entries.count >= capacity {
      if let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
        entries.removeValue(forKey: oldest)
      }
    }
    entries[surface] = Entry(screen: screen, connectionID: connectionID, mode: mode, lastUsed: clock)
  }

  func remove(_ surface: SurfaceID) {
    entries.removeValue(forKey: surface)
  }
}
