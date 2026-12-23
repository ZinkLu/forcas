import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct IslandPose: Equatable {
  var frame: CGRect
  var companion: CGFloat
  var top: CGFloat
  var bottom: CGFloat
  var sticky: CGRect?
  var reveal: CGFloat = 0
  var preview: CGFloat = 0
  var footprint: CGRect { sticky.map { frame.union($0) } ?? frame }
  func stickyLocal(in canvas: CGRect) -> CGRect? {
    guard let sticky else { return nil }
    return CGRect(
      x: sticky.minX - canvas.minX, y: canvas.maxY - sticky.maxY,
      width: sticky.width, height: sticky.height * reveal)
  }
  var notch: CGFloat = 0
  var viewport: CompanionViewport?

  static func expanded(_ rect: CGRect, layout: CompanionLayout? = nil) -> Self {
    Self(
      frame: rect, companion: 1, top: CompanionLayout.windowRadius, bottom: CompanionLayout.windowRadius,
      viewport: layout.map { CompanionViewport($0, size: rect.size) })
  }
  static func indicator(_ rect: CGRect, sticky: CGRect? = nil) -> Self {
    Self(
      frame: rect, companion: 0, top: 0, bottom: 12, sticky: sticky, reveal: sticky == nil ? 0 : 1, notch: 1)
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
    var chat = next.sticky ?? sticky
    if let from = sticky, let to = next.sticky {
      chat = MagneticSnapEngine.interpolate(from, to, progress: unit)
    }
    return .init(
      frame: rect, companion: companion + (next.companion - companion) * unit,
      top: top + (next.top - top) * unit, bottom: bottom + (next.bottom - bottom) * unit,
      sticky: chat, reveal: reveal + (next.reveal - reveal) * unit,
      preview: preview + (next.preview - preview) * unit, notch: notch + (next.notch - notch) * unit,
      viewport: columns)
  }

  func contains(_ point: CGPoint, in canvas: CGRect) -> Bool {
    if let chat = stickyLocal(in: canvas), chat.height > 0,
      DynamicIslandShape(top: 16, bottom: 16).path(in: chat).contains(point)
    {
      return true
    }
    return DynamicIslandShape(top: top, bottom: bottom).path(in: local(in: canvas)).contains(point)
  }

  func local(in canvas: CGRect) -> CGRect {
    CGRect(x: frame.minX - canvas.minX, y: canvas.maxY - frame.maxY, width: frame.width, height: frame.height)
  }
}

struct IslandTransition {
  struct Spring: Equatable {
    var response: Double
    var damping = 0.86
    /// The way to the middle of the display and back is the longest one.
    static let zoom = Self(response: 0.42, damping: 0.88)
  }

  let start: IslandPose
  let destination: IslandPose
  let began: CFTimeInterval
  let spring: Spring
  let velocity: Double
  let display: DisplayGeometry
  let canvas: CGRect
  let reduced: Bool
  var includesCompanion: Bool { start.companion > 0 || destination.companion > 0 }

  init(
    from start: IslandPose, to destination: IslandPose, began: CFTimeInterval, velocity: Double,
    display: DisplayGeometry, spring: Spring? = nil, reduced: Bool = false
  ) {
    self.reduced = reduced
    self.start = start
    self.destination = destination
    self.began = began
    self.velocity = max(-2, min(8, velocity))
    self.display = display
    self.spring = spring ?? Spring(response: start.companion == destination.companion ? 0.28 : 0.34)
    // Reserve the excursion of all four edges before presenting the first expansion frame.
    let union = start.footprint.union(destination.footprint)
    let margin = max(24, ceil(max(union.width, union.height) * 0.04))
    canvas = union.insetBy(dx: -margin, dy: -margin).integral
  }

  func pose(at time: CFTimeInterval) -> IslandPose? {
    let elapsed = max(0, time - began)
    if reduced { return elapsed < 0.16 ? destination : nil }
    guard elapsed < spring.response * 1.65 else { return nil }
    let position = MagneticSnapEngine.progress(
      elapsed: elapsed, response: spring.response, damping: spring.damping, initialVelocity: velocity)
    return start.interpolated(to: destination, progress: position, screen: display)
  }
}

@MainActor
final class CanvasState: ObservableObject {
  struct Sample: Equatable {
    var pose: IslandPose
    var canvas: CGRect
    var pull: CGFloat = 0
    var opacity: CGFloat = 1
    var moving = false
    var transition = false
    var includesCompanion = false
  }
  @Published var sample: Sample
  init(_ origin: IslandPose) { sample = .init(pose: origin, canvas: origin.footprint) }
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
    ZStack(alignment: .topLeading) {
      ZStack {
        if pose.companion < 1 {
          Color.clear.glassSurface(
            pose.top == 0 ? .notch : .panel,
            in: UnevenRoundedRectangle(
              topLeadingRadius: pose.top, bottomLeadingRadius: pose.bottom, bottomTrailingRadius: pose.bottom,
              topTrailingRadius: pose.top, style: .continuous))
        }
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
          let detached = pose.preview > 0 && (sample.moving || sample.includesCompanion)
          IslandHandoff(ui: ui, progress: detached ? 1 : 0)
            .animation(.linear(duration: 0.18), value: detached)
            .frame(width: rect.width, height: rect.height)
            .opacity(fade(1 - pose.companion / 0.40))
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
      if let chat = pose.stickyLocal(in: sample.canvas), chat.height > 0 {
        StickyChat(ui: ui, store: store, session: store.session, ready: !sample.transition)
          .frame(width: chat.width, height: chat.height, alignment: .top)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          .opacity(pose.reveal).allowsHitTesting(!sample.transition)
          .offset(x: chat.minX, y: chat.minY)
      }
    }
    .environment(\.glassTier, sample.transition || sample.moving ? .frost : .supported)
    .opacity(sample.opacity)
    .frame(width: sample.canvas.width, height: sample.canvas.height, alignment: .topLeading)
  }

  private func fade(_ amount: CGFloat) -> CGFloat {
    let t = max(0, min(1, amount))
    return t * t * (3 - 2 * t)
  }
}

/// Content follows a short, interruptible time animation, independent of mouse travel.
/// The glass is painted once by PanelCanvas and is not included in the fade.
struct IslandHandoff: View, Animatable {
  let ui: CompanionUI
  nonisolated var progress: CGFloat
  nonisolated var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }
  var glyphOpacity: Double { max(0, 1 - progress / 0.4) }
  var previewProgress: Double { max(0, (progress - 0.4) / 0.6) }

  var body: some View {
    ZStack {
      IslandIndicator(ui: ui, backed: false).opacity(glyphOpacity)
      if progress >= 0.4 {
        IslandPreview(store: ui.store)
          .scaleEffect(0.96 + 0.04 * previewProgress)
          .opacity(0.84 + 0.16 * previewProgress)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
  }
}

private struct IslandPreview: View {
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass
  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 10) {
        ForEach(CompanionMode.allCases, id: \.self) { mode in
          Glyph(mode.glyph, size: 16).frame(width: 28, height: 28)
            .glassBox(store.mode == mode ? glass.selected : .clear, radius: 14)
        }
      }.frame(width: 44, height: 156).background(glass.shell)
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: store.selected?.title ?? store.mode.rawValue).font(.chat(13, medium: true))
          .lineLimit(1).truncationMode(.tail).padding(.horizontal, 12).frame(height: 44)
        StickyHistory(items: store.session.presentedRows.suffix(3).map(\.item))
      }.frame(width: 292, height: 156).background(glass.sheet)
    }.foregroundStyle(glass.secondary).allowsHitTesting(false)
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
    guard sample.pose.contains(convert(point, from: superview), in: sample.canvas) else { return nil }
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
