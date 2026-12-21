import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct IslandPose: Equatable {
  var frame: CGRect
  var companion: CGFloat
  var top: CGFloat
  var bottom: CGFloat
  var camera: CGFloat
  var notch: CGFloat = 0
  var viewport: CompanionViewport?

  static func expanded(_ rect: CGRect, layout: CompanionLayout? = nil) -> Self {
    Self(
      frame: rect, companion: 1, top: CompanionLayout.windowRadius, bottom: CompanionLayout.windowRadius,
      camera: 0, viewport: layout.map { CompanionViewport($0, size: rect.size) })
  }
  static func indicator(_ rect: CGRect, camera: CGFloat) -> Self {
    Self(
      frame: rect, companion: 0, top: camera > 0 ? 0 : rect.height / 2,
      bottom: camera > 0 ? 16 : rect.height / 2, camera: camera, notch: camera > 0 ? 1 : 0)
  }

  func interpolated(to next: Self, progress: Double, screen: DisplayGeometry) -> Self {
    if progress == 0 { return self }
    if progress == 1 { return next }
    let travel = MagneticSnapEngine.interpolate(frame, next.frame, progress: progress)
    // Round the two edges instead of rounding origin and width independently. This preserves
    // a fixed top-center anchor, including on non-Retina screens and negative screen origins.
    let left = screen.pixel(travel.minX)
    let topY = screen.pixel(travel.maxY)
    let size = CGSize(
      width: max(1, screen.pixel(travel.maxX) - left), height: max(1, topY - screen.pixel(travel.minY)))
    let rect = CGRect(x: left, y: topY - size.height, width: size.width, height: size.height)
    let unit = max(0, min(1, progress))
    let columns: CompanionViewport?
    if let viewport, let end = next.viewport, companion == 1, next.companion == 1 {
      columns = viewport.interpolated(to: end, size: size, progress: unit, screen: screen)
    } else {
      columns = next.viewport ?? viewport
    }
    let cameraWidth = next.camera > 0 ? next.camera : camera
    return .init(
      frame: rect, companion: companion + (next.companion - companion) * unit,
      top: top + (next.top - top) * unit, bottom: bottom + (next.bottom - bottom) * unit,
      camera: cameraWidth, notch: notch + (next.notch - notch) * unit, viewport: columns)
  }

  func local(in canvas: CGRect) -> CGRect {
    CGRect(x: frame.minX - canvas.minX, y: canvas.maxY - frame.maxY, width: frame.width, height: frame.height)
  }
}

struct IslandTransition {
  let start: IslandPose
  let destination: IslandPose
  let began: CFTimeInterval
  let response: Double
  let velocity: Double
  let display: DisplayGeometry
  let canvas: CGRect
  var includesCompanion: Bool { start.companion > 0 || destination.companion > 0 }

  init(
    from start: IslandPose, to destination: IslandPose, began: CFTimeInterval, velocity: Double,
    display: DisplayGeometry
  ) {
    self.start = start
    self.destination = destination
    self.began = began
    self.velocity = max(-2, min(8, velocity))
    self.display = display
    response = start.companion == destination.companion ? 0.28 : 0.34
    // Reserve the excursion of all four edges before presenting the first expansion frame.
    let union = start.frame.union(destination.frame)
    let margin = max(24, ceil(max(union.width, union.height) * 0.04))
    canvas = union.insetBy(dx: -margin, dy: -margin).integral
  }

  func pose(at time: CFTimeInterval) -> IslandPose? {
    let elapsed = max(0, time - began)
    guard elapsed < response * 1.65 else { return nil }
    let position = MagneticSnapEngine.progress(
      elapsed: elapsed, response: response, damping: 0.86, initialVelocity: velocity)
    return start.interpolated(to: destination, progress: position, screen: display)
  }
}

@MainActor
final class CanvasState: ObservableObject {
  struct Sample: Equatable {
    var pose: IslandPose
    var canvas: CGRect
    var pull: CGFloat = 0
    var transition = false
    var includesCompanion = false
  }
  @Published var sample: Sample
  init(_ origin: IslandPose) { sample = .init(pose: origin, canvas: origin.frame) }
}

struct PanelCanvas: View {
  @ObservedObject var state: CanvasState
  @ObservedObject var files: WorkspaceExplorer
  @ObservedObject private var store: CompanionStore
  @ObservedObject private var subscriptions: SubscriptionCenter
  let ui: CompanionUI

  init(state: CanvasState, files: WorkspaceExplorer, ui: CompanionUI) {
    self.state = state
    self.files = files
    self.ui = ui
    store = ui.store
    subscriptions = ui.store.subscriptions
  }

  var body: some View {
    let sample = state.sample
    let pose = sample.pose
    let rect = pose.local(in: sample.canvas)
    let shape = DynamicIslandShape(top: pose.top, bottom: pose.bottom)
    let profile = IndicatorProfile(store)
    ZStack {
      IslandMaterial(companion: pose.companion, notch: pose.notch, profile: profile)
      if pose.companion > 0 || files.dirty || files.saving || sample.includesCompanion {
        // During a fold the scene keeps its natural, unwarped layout. During a resize its columns
        // use the actual intermediate width, so a header or terminal glyph is never stretched.
        let opacity = fade((pose.companion - 0.40) / 0.60)
        CompanionScene(ui: ui, viewport: pose.viewport ?? CompanionViewport(ui.companion))
          .scaleEffect(0.96 + 0.04 * opacity)
          .modifier(TransitionBlur(radius: opacity < 0.999 ? (1 - opacity) * 5 : 0))
          .opacity(opacity)
          .allowsHitTesting(!sample.transition && pose.companion == 1)
          .accessibilityHidden(pose.companion < 1)
      }
      if pose.companion < 1 {
        let show = fade(1 - pose.companion / 0.40)
        let mix = min(1, pose.notch / max(0.0001, 1 - pose.companion))
        ZStack {
          if mix > 0 {
            IslandIndicator(ui: ui, notchWidth: pose.camera, hosted: true)
              .opacity(mix)
          }
          if mix < 1 {
            IslandIndicator(ui: ui, hosted: true).opacity(1 - mix)
          }
        }.frame(width: rect.width, height: rect.height)
          .opacity(show)
          .modifier(TransitionBlur(radius: show < 0.999 ? (1 - show) * 4 : 0))
          .allowsHitTesting(!sample.transition && pose.companion == 0)
          .accessibilityHidden(pose.companion > 0)
      }
    }
    .frame(width: rect.width, height: rect.height)
    .overlay {
      if sample.pull > 0 {
        shape.stroke(.white.opacity(0.68 * sample.pull), lineWidth: 2)
          .allowsHitTesting(false)
      }
    }
    .clipShape(shape)
    .offset(x: rect.minX, y: rect.minY)
    .frame(width: sample.canvas.width, height: sample.canvas.height, alignment: .topLeading)
  }

  private func fade(_ amount: CGFloat) -> CGFloat {
    let t = max(0, min(1, amount))
    return t * t * (3 - 2 * t)
  }
}

private struct TransitionBlur: ViewModifier {
  let radius: CGFloat

  func body(content: Content) -> some View {
    if radius > 0.01 {
      content.blur(radius: radius)
    } else {
      content
    }
  }
}

/// Leave transparent transition padding untouched. No hit-test surface covers the canvas.
@MainActor
final class IslandHost: NSHostingView<PanelCanvas> {
  override var isOpaque: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    rootView.state.sample.pose.companion == 0 || super.acceptsFirstMouse(for: event)
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let sample = rootView.state.sample
    let rect = sample.pose.local(in: sample.canvas)
    let location = convert(point, from: superview)
    guard
      DynamicIslandShape(top: sample.pose.top, bottom: sample.pose.bottom).path(in: rect).contains(location)
    else { return nil }
    return super.hitTest(point)
  }
}

@MainActor
final class IslandPanel: NSPanel {
  var route: ((NSEvent) -> Bool)?
  var acceptsKeyboard = true
  override var canBecomeKey: Bool { acceptsKeyboard }
  override var canBecomeMain: Bool { acceptsKeyboard }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  override func sendEvent(_ event: NSEvent) {
    if route?(event) == true { return }
    super.sendEvent(event)
  }
  /// AppKit offers a key-down to key equivalents, SwiftUI shortcuts included, before it reaches
  /// `sendEvent(_:)`. Escape must close the innermost presentation first and never fall through
  /// to a shortcut underneath it, such as Stop on a running chat.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown, isKeyWindow, route?(event) == true { return true }
    return super.performKeyEquivalent(with: event)
  }

  init(rect: CGRect) {
    super.init(
      contentRect: rect, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    isMovable = false
    isMovableByWindowBackground = false
    isFloatingPanel = true
    level = .floating
    hidesOnDeactivate = false
    hasShadow = true
    animationBehavior = .none
    acceptsMouseMovedEvents = true
    collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    title = "Forcas"
  }
}
