import AppKit
import ForcasCore

/// The window under the pointer. At the top edge it leans towards the notch it would become.
/// A drag of the notch itself is a `DockDrag`.
struct WindowDragSample {
  /// The end of the drag spring, independent of where the current frame is in its travel.
  let pose: IslandPose
  /// The notch it becomes when it is let go here.
  let target: IslandPose?
  let placement: DockPlacement?
  let capture: MagneticSnapEngine.Capture
  /// Where the window follows the hand, without the pull of the edge.
  let free: CGRect

  init(
    initial: IslandPose, start: CGPoint, pointer: CGPoint, velocity: CGPoint, metrics: DockMetrics,
    extent: NotchExtent, reduceMotion: Bool, previous: MagneticSnapEngine.Capture = .free,
    at time: TimeInterval
  ) {
    let display = metrics.display
    let motion = MagneticSnapEngine.drag(
      initial: initial.frame, start: start, pointer: pointer, velocity: velocity, on: metrics, extent: extent,
      previous: previous, at: time)
    capture = motion.capture
    placement = motion.placement
    if let rect = motion.target, let placement {
      target = .notch(rect, on: placement.host(on: display, bar: metrics.bar))
    } else {
      target = nil
    }
    var moving = initial
    moving.frame.origin = CGPoint(x: display.pixel(motion.frame.minX), y: display.pixel(motion.frame.minY))
    free = moving.frame
    if let target, !reduceMotion {
      moving = moving.interpolated(to: target, progress: 0.1, screen: display)
    }
    moving.pull = motion.attraction
    pose = moving
  }
}

extension WindowGrip {
  @MainActor var cursor: NSCursor {
    if #available(macOS 15, *) {
      let position: NSCursor.FrameResizePosition =
        switch (x, y) {
        case (.low, .high): .topLeft
        case (.high, .high): .topRight
        case (.low, .low): .bottomLeft
        case (.high, .low): .bottomRight
        case (.low, nil): .left
        case (.high, nil): .right
        case (nil, .high): .top
        case (nil, _): .bottom
        }
      return .frameResize(position: position, directions: [.inward, .outward])
    }
    // There is no public cursor for a corner before that.
    return x == nil ? .resizeUpDown : .resizeLeftRight
  }
}
