import CoreGraphics
import ForcasCore

/// The engine decides where the magnet is. The shell controls the presentation of its preview and
/// the hand-off from a stationary camera housing to a movable pill.
struct IslandDragSample {
  let pose: IslandPose
  let target: IslandPose?
  let attraction: CGFloat
  let detached: Bool
  let free: CGRect

  init(
    initial: IslandPose, docked: Bool, start: CGPoint, pointer: CGPoint, velocity: CGPoint,
    display: DisplayGeometry, profile: IndicatorProfile, reduceMotion: Bool
  ) {
    func sample(_ point: CGPoint) -> MagneticSnapEngine.Sample {
      MagneticSnapEngine.drag(
        initial: initial.frame, start: start, pointer: point, velocity: velocity, screen: display,
        docked: docked, idle: profile.idle, quota: profile.quota, needsYou: profile.attention)
    }
    let motion = sample(pointer)
    detached = motion.detached
    free = motion.frame
    if !motion.detached {
      var held = initial
      held.frame = motion.frame
      pose = held
      target = initial
      attraction = motion.attraction
      return
    }

    let dx = pointer.x - start.x
    let dy = pointer.y - start.y
    let distance = hypot(dx, dy)
    var moving = initial
    if docked {
      moving = .indicator(motion.frame, camera: 0)
      if distance < 84 && !reduceMotion {
        // Continue from the resisted position at the breakaway edge. Switching straight from
        // 464 to 268 points on the threshold makes the window jump out from under the pointer.
        var held = initial
        held.frame =
          sample(.init(x: start.x + dx * 31.99 / distance, y: start.y + dy * 31.99 / distance)).frame
        let t = min(1, max(0, (distance - 32) / 52))
        moving = held.interpolated(to: moving, progress: t * t * (3 - 2 * t), screen: display)
      }
    } else {
      moving.frame.origin = CGPoint(x: display.pixel(motion.frame.minX), y: display.pixel(motion.frame.minY))
    }

    // A deliberate downward pull should not immediately re-capture the same notch.
    let releasing = docked && display.frame.contains(start) && dy <= -32 && pointer.y < display.visible.maxY
    if let capture = motion.target, !releasing {
      if let notch = display.notch, capture.maxY == display.frame.maxY {
        target = .indicator(capture, camera: notch.width)
      } else {
        var frame = capture
        frame.origin.y = display.visible.maxY - frame.height
        target = .indicator(display.constrained(frame), camera: 0)
      }
    } else {
      target = nil
    }
    attraction = releasing ? 0 : motion.attraction
    if let target, !reduceMotion {
      let pull = max(0, (attraction - 0.16) / 0.84)
      let fraction: CGFloat = initial.companion == 1 ? 0.10 : 0.42
      pose = moving.interpolated(to: target, progress: pull * fraction, screen: display)
    } else {
      pose = moving
    }
  }
}
