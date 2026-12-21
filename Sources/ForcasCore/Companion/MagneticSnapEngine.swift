import CoreGraphics
import Foundation

public enum MagneticSnapEngine {
  public struct Sample: Sendable, Equatable {
    public let frame: CGRect
    public let target: CGRect?
    public let attraction: CGFloat
    public let detached: Bool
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

  public static func drag(
    initial: CGRect, start: CGPoint, pointer: CGPoint, velocity: CGPoint,
    screen: DisplayGeometry, docked: Bool, idle: Bool, quota: Bool, needsYou: Bool = false
  ) -> Sample {
    let dx = pointer.x - start.x
    let dy = pointer.y - start.y
    let distance = hypot(dx, dy)
    if docked && distance < 32 {
      let resistance = 0.5 / (1 + distance / 16)
      return Sample(
        frame: initial.offsetBy(dx: screen.pixel(dx * resistance), dy: screen.pixel(min(0, dy) * resistance)),
        target: initial, attraction: 1 - distance / 40, detached: false)
    }
    let notch = screen.notch
    let projectedX = pointer.x + max(-56, min(56, velocity.x * 0.04))
    let projectedY = pointer.y + max(-32, min(32, velocity.y * 0.04))
    let nearNotch = notch.map { abs(projectedX - $0.midX) <= $0.width / 2 + 104 } ?? false
    let zone = nearNotch ? 96.0 : 64.0
    let vertical = max(0, screen.frame.maxY - projectedY)
    let strength = pow(max(0, 1 - vertical / zone), 2)
    var free = initial.offsetBy(dx: dx, dy: dy)
    var target = screen.indicator(idle: idle, quota: quota, floating: !nearNotch, needsYou: needsYou)
    if !nearNotch {
      target.origin.x = projectedX - target.width / 2
      target = screen.constrained(target)
    }
    if docked {
      let floating = screen.indicator(idle: idle, quota: quota, floating: true, needsYou: needsYou)
      free = CGRect(
        x: pointer.x - floating.width / 2, y: pointer.y - floating.height / 2,
        width: floating.width, height: floating.height)
    }
    let centerPull = (target.midX - free.midX) * strength * 0.38
    let rise = (target.maxY - free.maxY) * strength * 0.48
    let preview = free.offsetBy(dx: screen.pixel(centerPull), dy: screen.pixel(rise))
    let capture = vertical < (nearNotch ? 64 : 40) && velocity.y > -550
    return Sample(frame: preview, target: capture ? target : nil, attraction: strength, detached: true)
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
