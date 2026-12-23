import CoreGraphics
import Foundation

public enum MagneticSnapEngine {
  public struct Sample: Sendable, Equatable {
    public let frame: CGRect
    /// Where the window becomes the notch when it is let go.
    public let target: CGRect?
    public let placement: DockPlacement?
    public let attraction: CGFloat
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

  /// The main window on its way back into the notch. Only the top edge takes it. macOS tiles windows at the
  /// other three.
  public static func drag(
    initial: CGRect, start: CGPoint, pointer: CGPoint, velocity: CGPoint, on metrics: DockMetrics,
    extent: NotchExtent
  ) -> Sample {
    let screen = metrics.display
    let projectedX = pointer.x + max(-56, min(56, velocity.x * 0.04))
    let projectedY = pointer.y + max(-32, min(32, velocity.y * 0.04))
    let nearHousing = screen.notch.map { abs(projectedX - $0.midX) <= $0.width / 2 + 104 } ?? false
    // Near the physical housing, snap around the camera bezel at screen.frame.maxY. Elsewhere along the
    // top edge, snap around the real macOS Menu Bar lower edge (visibleFrame.maxY) so docking feels
    // immediate and natural without forcing the pointer past the Menu Bar.
    let dockReferenceY =
      nearHousing ? screen.frame.maxY : (metrics.hasMenuBar ? screen.visible.maxY : screen.frame.maxY)
    let reach = nearHousing ? max(64, screen.barHeight + 24) : 44
    let zone = nearHousing ? max(96, reach + 24) : 80
    let vertical = max(0, dockReferenceY - projectedY)
    let isOpen = metrics.accepts(.top, at: pointer)
    let strength: CGFloat = isOpen ? pow(max(0, 1 - vertical / zone), 2) : 0
    let free = initial.offsetBy(dx: pointer.x - start.x, dy: pointer.y - start.y)
    let placement =
      nearHousing ? DockPlacement.first(on: screen) : metrics.placement(.top, middle: pointer.x)
    let target = metrics.rest(extent, at: placement)
    let centerPull = (target.midX - free.midX) * strength * 0.38
    let rise = (target.maxY - free.maxY) * strength * 0.48
    let preview = free.offsetBy(dx: screen.pixel(centerPull), dy: screen.pixel(rise))
    let capture = isOpen && vertical < reach && velocity.y > -550
    return Sample(
      frame: preview, target: capture ? target : nil,
      placement: capture ? metrics.placement(.top, middle: target.midX, onHousing: nearHousing) : nil,
      attraction: strength)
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
