import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// Everything that one frame of the panel needs. The notch, the small panel and the window are the same
/// outline in different sizes.
struct IslandPose: Equatable {
  /// What is drawn and what takes clicks.
  var frame: CGRect
  var corners: RectangleCornerRadii
  /// 1 is the main window.
  var companion: CGFloat = 0
  /// 1 is the small panel.
  var panel: CGFloat = 0
  /// The panel is laid out in its final size while it unfolds.
  var panelSize: CGSize = .zero
  /// 1 is the small picture of the window that a drag shows.
  var preview: CGFloat = 0
  /// What it rests on. Nil off the edges, and for the window.
  var host: DockHost?
  /// 1 is the black around the camera housing.
  var black: CGFloat = 0
  /// 1 is a notch in a menu bar. Only its lower edge has a material.
  var borrowed: CGFloat = 0
  /// The content of a notch in a menu bar. It stays there while its panel hangs below it.
  var anchor: CGRect?
  /// The black strip beside the camera, above the small panel.
  var band: CGFloat = 0
  var viewport: CompanionViewport?

  var outline: DynamicIslandShape { .init(corners: corners, isChin: borrowed == 1) }

  var footprint: CGRect {
    let whole = anchor.map { frame.union($0) } ?? frame
    return host == .hardware ? whole.insetBy(dx: -BezelFillet.radius, dy: 0) : whole
  }

  /// How far the content of the notch reaches into the display.
  var depth: CGFloat { host == .hardware ? band : DockMetrics.thickness }
  /// How little is left of the notch's own content.
  var openness: CGFloat { max(companion, panel, preview) }

  static func expanded(_ rect: CGRect, layout: CompanionLayout? = nil) -> Self {
    Self(
      frame: rect, corners: .all(CompanionLayout.windowRadius), companion: 1,
      viewport: layout.map { CompanionViewport($0, size: rect.size) })
  }

  static func notch(_ rect: CGRect, on host: DockHost) -> Self {
    switch host {
    case .hardware:
      return Self(
        frame: rect, corners: .flat(.top, radius: 12), host: host, black: 1, band: rect.height)
    case .menuBar:
      let chin = DockMetrics.chin
      let shoulder = DockMetrics.shoulder
      return Self(
        frame: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: chin),
        corners: .flat(.top, radius: chin), host: host, borrowed: 1,
        anchor: CGRect(
          x: rect.minX + shoulder, y: rect.minY + chin, width: rect.width - 2 * shoulder,
          height: rect.height - chin))
    case .glass(let edge):
      return Self(frame: rect, corners: .flat(edge, radius: 16), host: host)
    }
  }

  /// - Parameter notch: Where the notch rests that this panel unfolds from.
  static func small(_ rect: CGRect, from notch: CGRect, on host: DockHost) -> Self {
    let rest = Self.notch(notch, on: host)
    return Self(
      frame: rect, corners: .flat(host.edge, radius: CompanionLayout.windowRadius), panel: 1,
      panelSize: rect.size, host: host, anchor: rest.anchor, band: rest.band)
  }

  static func dragged(_ sample: DockDrag.Sample) -> Self {
    switch sample.stage {
    case .attached(let edge): .notch(sample.frame, on: sample.host ?? .glass(edge))
    case .capsule: Self(frame: sample.frame, corners: .all(sample.frame.height / 2))
    case .preview: Self(frame: sample.frame, corners: .all(CompanionLayout.windowRadius), preview: 1)
    }
  }

  /// The small panel and the window take a little longer than a change of the notch itself.
  func unfolds(into next: Self) -> Bool { companion != next.companion || panel != next.panel }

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
    func mix(_ value: KeyPath<Self, CGFloat>) -> CGFloat {
      self[keyPath: value] + (next[keyPath: value] - self[keyPath: value]) * unit
    }
    let columns: CompanionViewport?
    if let viewport, let end = next.viewport, companion == 1, next.companion == 1 {
      columns = viewport.interpolated(to: end, size: size, progress: unit, screen: screen)
    } else {
      columns = next.viewport ?? viewport
    }
    // On the way to the window the notch fades out where it was.
    let opens = next.companion > 0
    return .init(
      frame: rect, corners: corners.interpolated(to: next.corners, progress: unit),
      companion: mix(\.companion), panel: mix(\.panel),
      panelSize: next.panel > 0 ? next.panelSize : panelSize, preview: mix(\.preview),
      host: next.host ?? (opens ? host : nil), black: mix(\.black), borrowed: mix(\.borrowed),
      anchor: next.anchor ?? (opens ? anchor : nil), band: max(band, next.band), viewport: columns)
  }

  func contains(_ point: CGPoint, in canvas: CGRect) -> Bool {
    if let anchor, Self.local(anchor, in: canvas).contains(point) { return true }
    return outline.path(in: local(in: canvas)).contains(point)
  }

  func local(in canvas: CGRect) -> CGRect { Self.local(frame, in: canvas) }

  /// From AppKit's coordinates of the displays to SwiftUI's in the panel.
  static func local(_ rect: CGRect, in canvas: CGRect) -> CGRect {
    CGRect(x: rect.minX - canvas.minX, y: canvas.maxY - rect.maxY, width: rect.width, height: rect.height)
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
    self.spring = spring ?? Spring(response: start.unfolds(into: destination) ? 0.34 : 0.28)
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
  /// The dashed place on the nearest edge.
  struct Landing: Equatable {
    let frame: CGRect
    let edge: DockEdge
  }
  struct Sample: Equatable {
    var pose: IslandPose
    var canvas: CGRect
    var pull: CGFloat = 0
    var opacity: CGFloat = 1
    var moving = false
    var transition = false
    var includesCompanion = false
    var landing: Landing?

    /// The notch at its place, also while its length changes.
    var isNotch: Bool { pose.openness == 0 && !moving && !includesCompanion }
  }
  @Published var sample: Sample
  @Published var look = NotchLook()
  init(_ origin: IslandPose) { sample = .init(pose: origin, canvas: origin.footprint) }
}

struct PanelCanvas: View {
  @ObservedObject var state: CanvasState
  @ObservedObject var files: WorkspaceExplorer
  @ObservedObject private var store: CompanionStore
  let ui: CompanionUI

  init(state: CanvasState, files: WorkspaceExplorer, ui: CompanionUI) {
    self.state = state
    self.files = files
    self.ui = ui
    store = ui.store
  }

  var body: some View {
    let sample = state.sample
    let pose = sample.pose
    let rect = pose.local(in: sample.canvas)
    ZStack(alignment: .topLeading) {
      if let landing = sample.landing {
        let slot = IslandPose.local(landing.frame, in: sample.canvas)
        LandingSlot(edge: landing.edge).frame(width: slot.width, height: slot.height)
          .offset(x: slot.minX, y: slot.minY)
      }
      if pose.host == .hardware { fillets(beside: rect, opacity: max(pose.black, pose.panel)) }
      ZStack {
        IslandSurface(pose: pose)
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
        if pose.panel > 0 { smallPanel(sample, rect.size) }
        if pose.preview > 0 {
          let opacity = fade((pose.preview - 0.40) / 0.60)
          IslandPreview(store: store, session: store.session)
            .scaleEffect(0.96 + 0.04 * opacity).opacity(opacity)
        }
        if pose.anchor == nil, pose.openness < 1 { notch(sample, rect.size) }
      }
      .frame(width: rect.width, height: rect.height)
      .overlay {
        if sample.pull > 0 {
          pose.outline.stroke(.white.opacity(0.68 * sample.pull), lineWidth: 2)
            .allowsHitTesting(false)
        }
      }
      .clipShape(pose.outline)
      .offset(x: rect.minX, y: rect.minY)
      if let anchor = pose.anchor {
        let bar = IslandPose.local(anchor, in: sample.canvas)
        NotchView(ui: ui, host: .menuBar, look: state.look, isOpen: pose.panel > 0)
          .frame(width: bar.width, height: bar.height)
          .opacity(min(1, pose.borrowed + pose.panel))
          .allowsHitTesting(!sample.transition && pose.companion == 0)
          .accessibilityHidden(pose.companion > 0)
          .offset(x: bar.minX, y: bar.minY)
      }
    }
    .environment(\.glassTier, sample.transition || sample.moving ? .frost : .supported)
    .opacity(sample.opacity)
    .frame(width: sample.canvas.width, height: sample.canvas.height, alignment: .topLeading)
  }

  /// It is gone before anything else appears.
  private func notch(_ sample: CanvasState.Sample, _ size: CGSize) -> some View {
    let pose = sample.pose
    let isVertical = pose.host?.edge.isVertical == true
    // The outline grows away from the edge. The content stays on it.
    let depth = pose.openness > 0 && pose.host != nil ? pose.depth : nil
    return NotchView(ui: ui, host: pose.host, look: state.look)
      .frame(width: isVertical ? depth : nil, height: isVertical ? nil : depth)
      .frame(width: size.width, height: size.height, alignment: pose.host?.edge.alignment ?? .center)
      .opacity(fade(1 - pose.openness / 0.40))
      .allowsHitTesting(!sample.transition && pose.openness == 0)
      .accessibilityHidden(pose.openness > 0)
  }

  private func smallPanel(_ sample: CanvasState.Sample, _ size: CGSize) -> some View {
    let pose = sample.pose
    let opacity = fade((pose.panel - 0.40) / 0.60)
    let isReady = !sample.transition && pose.panel == 1
    let band = StickyChat.Band(height: pose.band, housing: state.look.housing)
    return StickyChat(
      ui: ui, store: store, session: store.session, band: pose.host == .hardware ? band : nil,
      ready: isReady
    )
    .frame(width: pose.panelSize.width, height: pose.panelSize.height)
    .scaleEffect(0.96 + 0.04 * opacity)
    .frame(width: size.width, height: size.height, alignment: pose.host?.edge.alignment ?? .center)
    .opacity(opacity).allowsHitTesting(isReady).accessibilityHidden(!isReady)
  }

  private func fillets(beside rect: CGRect, opacity: CGFloat) -> some View {
    let side = BezelFillet.radius
    return ZStack(alignment: .topLeading) {
      BezelFillet().fill(.black).frame(width: side, height: side).offset(x: rect.minX - side, y: rect.minY)
      BezelFillet().fill(.black).frame(width: side, height: side).scaleEffect(x: -1)
        .offset(x: rect.maxX, y: rect.minY)
    }.opacity(opacity).allowsHitTesting(false)
  }

  private func fade(_ amount: CGFloat) -> CGFloat {
    let t = max(0, min(1, amount))
    return t * t * (3 - 2 * t)
  }
}

/// The material behind everything, painted once. The content above it fades by itself.
private struct IslandSurface: View {
  let pose: IslandPose
  @Environment(\.glassPalette) private var glass

  /// The panel and the preview already have the glass of the window.
  private var isLarge: Bool { pose.panel > 0 || pose.preview > 0 }

  var body: some View {
    let shape = UnevenRoundedRectangle(cornerRadii: pose.corners, style: .continuous)
    // The glass runs past the edge of the display, so its flat side has no rim.
    let bleed = pose.host == nil ? 0 : 8 * (1 - pose.companion)
    ZStack(alignment: .top) {
      if pose.companion < 1, pose.borrowed < 1, pose.black < 1 {
        Color.clear.glassSurface(isLarge ? .sidebar : .notch, in: shape)
          .overlay {
            if isLarge {
              shape.strokeBorder(glass.glassEdge, lineWidth: glass.increased ? 1 : CompanionLayout.hairline)
            }
          }
          .padding(pose.host?.edge.side ?? [], -bleed)
          .opacity(1 - pose.borrowed)
      }
      if pose.borrowed > 0 {
        Color.clear.frame(height: DockMetrics.chin).glassSurface(.menuBar, in: MenuBarChin())
          .opacity(pose.borrowed)
      }
      if pose.black > 0 {
        // Off the housing it turns into glass early, while the shape is still changing.
        Color.black.opacity(pose.panel > 0 ? pose.black : max(0, (pose.black - 0.6) / 0.4))
      }
      if pose.panel > 0, pose.host == .hardware { Color.black.frame(height: pose.band) }
    }.allowsHitTesting(false)
  }
}

/// The window in small: its rail, its title and what runs. It opens where this is let go.
// elyx: blocks/notch-dock.elyx#windowPreview
private struct IslandPreview: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 8) {
        ForEach(store.notch.avatars) { row in
          SidebarAvatar(row: row, size: 18, mark: row.activity.mark)
        }
      }.padding(.vertical, 12).frame(width: CompanionLayout.rail).frame(maxHeight: .infinity, alignment: .top)
      VStack(alignment: .leading, spacing: 0) {
        PanelTitle(store: store).padding(.horizontal, 16)
          .frame(maxWidth: .infinity, alignment: .leading).frame(height: 40)
          .overlay(alignment: .bottom) {
            Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline)
          }
        Spacer(minLength: 0)
        if session.isActiveSessionWorking, let step = session.liveTurn.activity {
          Text(verbatim: step).font(.chatMono(11)).foregroundStyle(glass.secondary).lineLimit(1)
            .truncationMode(.tail).padding(16)
        }
      }.background(glass.sheet)
    }.frame(width: DockDrag.preview.width, height: DockDrag.preview.height)
      .allowsHitTesting(false).accessibilityHidden(true)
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
  /// The pointer came, moved or left.
  var onPointer: () -> Void = {} {
    didSet { sensor.report = onPointer }
  }
  var onTurn: () -> Void = {}
  private let sensor = PointerSensor()
  private var area: NSTrackingArea?
  private var pager = SlotPager()

  override var isOpaque: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    rootView.state.sample.pose.companion == 0 || super.acceptsFirstMouse(for: event)
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let sample = rootView.state.sample
    guard sample.pose.contains(convert(point, from: superview), in: sample.canvas) else { return nil }
    return super.hitTest(point)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area, trackingAreas.contains(area) { return }
    // At rest another app is active, so nothing here may ask for a key window.
    let next = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: sensor)
    addTrackingArea(next)
    area = next
  }

  /// Over the notch a gesture turns its slot. The panel and the window scroll as ever.
  override func scrollWheel(with event: NSEvent) {
    guard rootView.state.sample.isNotch else {
      super.scrollWheel(with: event)
      return
    }
    if pager.turns(
      dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, phase: .init(event),
      precise: event.hasPreciseScrollingDeltas, time: event.timestamp)
    {
      onTurn()
    }
  }
}

extension SlotPager.Phase {
  init(_ event: NSEvent) {
    self.init(phase: event.phase, momentum: event.momentumPhase)
  }

  init(phase: NSEvent.Phase, momentum: NSEvent.Phase) {
    if !momentum.isEmpty {
      self = .momentum
    } else if phase.isEmpty {
      self = .unphased
    } else if phase.contains(.began) {
      self = .began
    } else if phase.contains(.ended) || phase.contains(.cancelled) {
      self = .ended
    } else {
      self = .changed
    }
  }
}

/// A tracking area of its own. SwiftUI's hover depends on the state of the window.
@MainActor
private final class PointerSensor: NSResponder {
  var report: () -> Void = {}
  override func mouseEntered(with event: NSEvent) { report() }
  override func mouseExited(with event: NSEvent) { report() }
  override func mouseMoved(with event: NSEvent) { report() }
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
    // The exact usage is only in the tooltip of a ring, and at rest another app is active.
    allowsToolTipsWhenApplicationIsInactive = true
    collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    title = "Forcas"
  }

  /// Nil takes the resizing away. The notch and the small panel have sizes of their own.
  func allowSizes(from smallest: CGSize?, to largest: CGSize) {
    if (smallest != nil) != styleMask.contains(.resizable) {
      let responder = firstResponder
      if smallest != nil { styleMask.insert(.resizable) } else { styleMask.remove(.resizable) }
      if let responder, firstResponder !== responder { makeFirstResponder(responder) }
    }
    guard let smallest else {
      let free = CGFloat.greatestFiniteMagnitude
      minSize = .zero
      maxSize = CGSize(width: free, height: free)
      return
    }
    minSize = CGSize(
      width: min(smallest.width, largest.width), height: min(smallest.height, largest.height))
    maxSize = largest
  }
}
