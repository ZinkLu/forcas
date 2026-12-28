import CoreGraphics
import Foundation

public enum MagneticSnapEngine {
  /// State of the main window's top edge on one display, for the duration of one drag.
  public enum Capture: Sendable, Equatable {
    case free
    case waiting(until: TimeInterval)
    case shared
    case exposed
  }

  public struct Sample: Sendable, Equatable {
    public let frame: CGRect
    public let capture: Capture
    /// Where the window becomes the notch when it is let go.
    public let target: CGRect?
    public let placement: DockPlacement?
    public var attraction: CGFloat { target == nil ? 0 : 1 }
  }

  public static func screen(at point: CGPoint, on displays: [DisplayGeometry]) -> DisplayGeometry? {
    if let display = displays.first(where: { $0.frame.contains(point) }) { return display }
    func distance(_ frame: CGRect) -> CGFloat {
      hypot(
        max(0, frame.minX - point.x, point.x - frame.maxX),
        max(0, frame.minY - point.y, point.y - frame.maxY))
    }
    return displays.min { distance($0.frame) < distance($1.frame) }
  }

  /// CGRect.contains assigns the exact seam to the upper display. For a window drag the lower
  /// menu bar includes its top pixel, even if most of the window is on another display.
  public static func windowScreen(at point: CGPoint, on displays: [DisplayGeometry]) -> DisplayGeometry? {
    displays.first {
      $0.frame.maxY == point.y && ($0.frame.minX..<$0.frame.maxX).contains(point.x)
    } ?? screen(at: point, on: displays)
  }

  private static func capture(
    at pointer: CGPoint, on metrics: DockMetrics, previous: Capture, time: TimeInterval
  ) -> Capture {
    let display = metrics.display
    let depth = display.frame.maxY - pointer.y
    guard depth >= 0, (display.frame.minX...display.frame.maxX).contains(pointer.x) else { return .free }
    guard metrics.isShared(.top, along: pointer.x) else {
      return depth <= (previous == .exposed ? 6 : 2) ? .exposed : .free
    }

    // Only a continuous stay in the band counts. The extra 6 pt apply after capture only.
    let band = display.barHeight > 0 ? display.barHeight : 28
    if previous == .shared { return depth <= band + 6 ? .shared : .free }
    guard depth <= band else { return .free }
    if case .waiting(let deadline) = previous { return time >= deadline ? .shared : previous }
    return .waiting(until: time + 0.25)
  }

  /// A single sample without dwell history. Only an exposed edge can arm immediately.
  public static func drag(
    initial: CGRect, start: CGPoint, pointer: CGPoint, velocity: CGPoint, on metrics: DockMetrics,
    extent: NotchExtent, wasCaptured: Bool = false
  ) -> Sample {
    drag(
      initial: initial, start: start, pointer: pointer, velocity: velocity, on: metrics, extent: extent,
      previous: wasCaptured ? .exposed : .free, at: 0)
  }

  /// - Parameter previous: The last capture state on this display. Reset when crossing displays.
  public static func drag(
    initial: CGRect, start: CGPoint, pointer: CGPoint, velocity: CGPoint, on metrics: DockMetrics,
    extent: NotchExtent, previous: Capture = .free, at time: TimeInterval
  ) -> Sample {
    let screen = metrics.display
    let free = initial.offsetBy(dx: pointer.x - start.x, dy: pointer.y - start.y)
    let capture = capture(at: pointer, on: metrics, previous: previous, time: time)
    guard capture == .exposed || capture == .shared else {
      return Sample(frame: free, capture: capture, target: nil, placement: nil)
    }

    // Horizontal motion still helps choose the housing.
    let projectedX = pointer.x + max(-56, min(56, velocity.x * 0.04))
    let nearHousing = screen.notch.map { abs(projectedX - $0.midX) <= $0.width / 2 + 104 } ?? false
    let placement =
      nearHousing ? DockPlacement.first(on: screen) : metrics.placement(.top, middle: pointer.x)
    let target = metrics.rest(extent, at: placement)
    return Sample(
      frame: free, capture: capture, target: target,
      placement: metrics.placement(.top, middle: target.midX, onHousing: nearHousing))
  }

  /// Closed-form, under-damped spring in real seconds. Frame rate does not change travel or settling time.
  public static func progress(
    elapsed: Double, response: Double = 0.38, damping: Double = 0.86,
    initialVelocity: Double = 0
  ) -> Double {
    let frequency = 2 * Double.pi / max(0.01, response)
    let decay = min(0.999, max(0.01, damping)) * frequency
    let angular = sqrt(frequency * frequency - decay * decay)
    let time = max(0, elapsed)
    return 1 - exp(-decay * time)
      * (cos(angular * time) + ((decay - initialVelocity) / angular) * sin(angular * time))
  }

  public static func interpolate(_ from: CGRect, _ to: CGRect, progress: Double) -> CGRect {
    CGRect(
      x: from.minX + (to.minX - from.minX) * progress,
      y: from.minY + (to.minY - from.minY) * progress,
      width: from.width + (to.width - from.width) * progress,
      height: from.height + (to.height - from.height) * progress)
  }

  /// Retain the submenu while the pointer moves through the triangle from the parent to its near edge.
  public static func inCorridor(origin: CGPoint, point: CGPoint, destination: CGRect) -> Bool {
    let width = destination.minX - origin.x
    guard width > 0, point.x >= origin.x - 4, point.x <= destination.minX + 4 else { return false }
    let t = min(1, max(0, (point.x - origin.x) / width))
    return point.y >= origin.y + (destination.minY - origin.y) * t - 8
      && point.y <= origin.y + (destination.maxY - origin.y) * t + 8
  }
}
