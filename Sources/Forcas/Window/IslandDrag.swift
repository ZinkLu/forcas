import CoreGraphics
import ForcasCore

/// Downward travel decides release. Horizontal movement alone never opens a window.
struct IslandDragSample {
  enum Release: Equatable { case returnToNotch, openWindow, moveWindow }
  let pose: IslandPose
  let target: IslandPose?
  let attraction: CGFloat
  let detached: Bool
  let free: CGRect
  let release: Release

  init(
    initial: IslandPose, docked: Bool, start: CGPoint, pointer: CGPoint, velocity: CGPoint,
    display: DisplayGeometry, profile: IndicatorProfile, reduceMotion: Bool
  ) {
    if docked {
      let travel = max(0, start.y - pointer.y)
      detached = travel >= 32
      release = travel > 84 ? .openWindow : .returnToNotch
      target = detached ? nil : initial
      let stretch = min(1, travel / 32)
      let detach = min(1, max(0, (travel - 32) / 4))
      let widen = min(1, max(0, (travel - 36) / 24))
      attraction = reduceMotion ? 0 : stretch * (1 - detach)

      // Pin the top edge through the resistance phase. The geometry keyframes here
      // never drive the clock for the glyph-to-rail transition.
      var held = initial
      let extra = max(0, 128 - initial.frame.width) * pow(stretch, 2.3)
      let width = display.pixel(initial.frame.width + extra)
      let height = display.pixel(initial.frame.height + (48 - initial.frame.height) * stretch * stretch)
      held.frame = CGRect(
        x: display.pixel(initial.frame.midX - width / 2), y: initial.frame.maxY - height,
        width: width, height: height)
      held.bottom = 12 + 4 * stretch
      var lifted = held
      lifted.frame = display.constrained(
        CGRect(x: pointer.x - 88, y: pointer.y + 6 - 64, width: 176, height: 64), in: display.frame)
      lifted.top = 16
      lifted.notch = 0.84
      lifted.preview = 0.16
      var preview = lifted
      preview.frame = display.constrained(
        CGRect(x: pointer.x - 168, y: pointer.y + 6 - 156, width: 336, height: 156), in: display.frame)
      preview.preview = 1
      preview.notch = 0
      free = preview.frame
      if reduceMotion {
        pose = initial
      } else if travel < 36 {
        pose = held.interpolated(to: lifted, progress: detach, screen: display)
      } else {
        pose = lifted.interpolated(to: preview, progress: widen, screen: display)
      }
      return
    }

    let motion = MagneticSnapEngine.drag(
      initial: initial.frame, start: start, pointer: pointer, velocity: velocity, screen: display,
      docked: false, idle: profile.idle, quota: profile.quota, needsYou: profile.attention)
    detached = true
    free = motion.frame
    target = motion.target == nil ? nil : .indicator(profile.rect(on: display))
    release = target == nil ? .moveWindow : .returnToNotch
    attraction = motion.attraction
    var moving = initial
    moving.frame.origin = CGPoint(x: display.pixel(free.minX), y: display.pixel(free.minY))
    if let target, !reduceMotion {
      pose = moving.interpolated(
        to: target, progress: max(0, (attraction - 0.16) / 0.84) * 0.1, screen: display)
    } else {
      pose = moving
    }
  }
}
