import Foundation
import OrcaProtocol

/// Layout seq is independent of the output cursor. Ignore reordered host frames and recent
/// intermediate sizes from an ongoing drag, while accepting a different viewer's geometry.
struct TerminalGeometry {
  private var lastSequence: Int?
  private var recent: [TerminalViewport] = []
  private var expires: ContinuousClock.Instant?

  mutating func preview(from old: TerminalViewport, to new: TerminalViewport) {
    guard old != new else { return }
    if let expires, expires < .now { recent.removeAll(keepingCapacity: true) }
    recent.removeAll { $0 == new }
    recent.append(old)
    if recent.count > 32 { recent.removeFirst() }
    expires = .now + .milliseconds(500)
  }

  mutating func accept(_ size: TerminalViewport, layout: JSONValue) -> Bool {
    if let sequence = layout["seq"]?.intValue {
      if let lastSequence, sequence < lastSequence { return false }
      lastSequence = sequence
    }
    if let expires, expires >= .now, recent.contains(size), layout["reason"] != "mode-change" {
      return false
    }
    recent.removeAll(keepingCapacity: true)
    expires = nil
    return true
  }
}
