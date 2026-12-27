import CoreGraphics
import Foundation

/// The side or the corner of the window that a person pulls. The window has no frame of its own, and its
/// round corners are clear, so the system alone would let a press there through to the app behind it.
public struct WindowGrip: Equatable, Sendable {
  /// In AppKit's coordinates low is the left or the lower side.
  public enum Side: Sendable { case low, high }
  /// How far a grip reaches into the window, and out of it.
  public static let reach: CGFloat = 5

  public let x: Side?
  public let y: Side?

  public init?(x: Side?, y: Side?) {
    guard x != nil || y != nil else { return nil }
    self.x = x
    self.y = y
  }

  /// - Parameter radius: Of the corners. A corner is as long as its curve, so it is easy to meet.
  public init?(at point: CGPoint, of frame: CGRect, radius: CGFloat, attachedTo edge: DockEdge? = nil) {
    guard frame.insetBy(dx: -Self.reach, dy: -Self.reach).contains(point) else { return nil }
    let sideways = min(point.x - frame.minX, frame.maxX - point.x)
    let upright = min(point.y - frame.minY, frame.maxY - point.y)
    let x: Side = point.x < frame.midX ? .low : .high
    let y: Side = point.y < frame.midY ? .low : .high
    // An attached edge has flat corners. Only its adjoining sides can move.
    if edge == (x == .low ? .left : .right) {
      self.init(x: nil, y: upright <= Self.reach ? y : nil)
      return
    }
    if edge == (y == .low ? .bottom : .top) {
      self.init(x: sideways <= Self.reach ? x : nil, y: nil)
      return
    }
    if sideways < radius, upright < radius {
      guard hypot(radius - sideways, radius - upright) >= radius - Self.reach else { return nil }
      self.init(x: x, y: y)
    } else {
      self.init(x: sideways <= Self.reach ? x : nil, y: upright <= Self.reach ? y : nil)
    }
  }

  /// The opposite side stays where it is. The window stays on its display.
  public func pull(
    _ frame: CGRect, by way: CGVector, smallest: CGSize, on display: DisplayGeometry
  ) -> CGRect {
    let room = display.visible.union(frame)
    let least = CGSize(width: min(smallest.width, frame.width), height: min(smallest.height, frame.height))
    var (left, right, bottom, top) = (frame.minX, frame.maxX, frame.minY, frame.maxY)
    switch x {
    case .low: left = display.pixel(min(right - least.width, max(room.minX, left + way.dx)))
    case .high: right = display.pixel(max(left + least.width, min(room.maxX, right + way.dx)))
    case nil: break
    }
    switch y {
    case .low: bottom = display.pixel(min(top - least.height, max(room.minY, bottom + way.dy)))
    case .high: top = display.pixel(max(bottom + least.height, min(room.maxY, top + way.dy)))
    case nil: break
    }
    return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
  }
}
