import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI
import WebKit

/// Everything that one frame of the panel needs. The notch, the small panel and the window are the same
/// outline in different sizes.
struct IslandPose: Equatable {
  /// The content box in display coordinates. The shoulders extend outside it.
  var frame: CGRect
  var outline: DynamicIslandShape
  var corners: RectangleCornerRadii { outline.corners }
  /// 1 is the main window.
  var companion: CGFloat = 0
  /// The edge highlight follows the shape through preview, reversal and release.
  var pull: CGFloat = 0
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
  /// How much of the menu bar's translucency to keep as the notch unfolds.
  var borrowed: CGFloat = 0
  /// The notch's content stays here while its panel unfolds along the edge.
  var anchor: CGRect?
  /// The black strip beside the camera, above the small panel.
  var band: CGFloat = 0
  var viewport: CompanionViewport?

  var footprint: CGRect { outline.footprint(around: frame) }

  /// How far the content of the notch reaches into the display.
  var depth: CGFloat { host == .hardware ? band : DockMetrics.thickness }
  /// How little is left of the notch's own content.
  var openness: CGFloat { max(companion, panel, preview) }

  static func expanded(_ rect: CGRect, layout: CompanionLayout? = nil) -> Self {
    Self(
      frame: rect, outline: .init(corners: .all(CompanionLayout.windowRadius)), companion: 1,
      viewport: layout.map { CompanionViewport($0, size: rect.size) })
  }

  static func notch(_ rect: CGRect, on host: DockHost) -> Self {
    switch host {
    case .hardware:
      return Self(
        frame: rect, outline: .attached(to: host, radius: 12), host: host, black: 1, band: rect.height)
    case .menuBar, .glass:
      return Self(
        frame: rect, outline: .attached(to: host, radius: 16), host: host, borrowed: host == .menuBar ? 1 : 0)
    }
  }

  /// - Parameter notch: Where the notch rests that this panel unfolds from.
  static func small(_ rect: CGRect, from notch: CGRect, on host: DockHost) -> Self {
    Self(
      frame: rect,
      outline: .init(
        corners: .flat(host.edge, radius: CompanionLayout.windowRadius), edge: host.edge,
        shoulder: DockMetrics.shoulder),
      panel: 1, panelSize: rect.size, host: host, anchor: notch)
  }

  static func dragged(_ sample: DockDrag.Sample) -> Self {
    switch sample.stage {
    case .attached(let edge): .notch(sample.frame, on: sample.host ?? .glass(edge))
    case .capsule: Self(frame: sample.frame, outline: .init(corners: .all(sample.frame.height / 2)))
    case .preview:
      Self(frame: sample.frame, outline: .init(corners: .all(CompanionLayout.windowRadius)), preview: 1)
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
    // The number of avatars or rings may have changed while the chat was open.
    let pinned = panel > 0 && next.openness == 0 ? next.frame : next.anchor
    return .init(
      frame: rect, outline: outline.interpolated(to: next.outline, progress: unit),
      companion: mix(\.companion), pull: mix(\.pull), panel: mix(\.panel),
      panelSize: next.panel > 0 ? next.panelSize : panelSize, preview: mix(\.preview),
      host: next.host ?? (opens ? host : nil), black: mix(\.black), borrowed: mix(\.borrowed),
      anchor: pinned, band: max(band, next.band), viewport: columns)
  }

  func contains(_ point: CGPoint, in canvas: CGRect) -> Bool {
    // The collapsed black fillets next to the physical housing stay clear of system menu items.
    if host == .hardware, openness == 0, !local(in: canvas).contains(point) { return false }
    return outline.path(in: Self.local(footprint, in: canvas)).contains(point)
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
  struct Sample: Equatable {
    var pose: IslandPose
    var canvas: CGRect
    var opacity: CGFloat = 1
    var moving = false
    var transition = false
    var includesCompanion = false
    var landing: IslandPose?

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
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.displayScale) private var scale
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
    let rect = IslandPose.local(pose.footprint, in: sample.canvas)
    // Only the collapsed Menu Bar notch adapts to Menu Bar wallpaper ink; expanded panels
    // (StickyChat, drag preview, and the main window) always follow the system color scheme.
    let notchInk = pose.host == .menuBar ? state.look.bar ?? scheme : scheme
    let frostScheme = pose.openness < 0.40 ? notchInk : scheme
    let chromeGlass = ForcasChatUI.Glass(frostScheme, contrast: contrast)
    let panelOpacity = fade((pose.panel - 0.40) / 0.60)
    let windowOpacity = fade((pose.companion - 0.40) / 0.60)
    let sheetOpacity = max(windowOpacity, panelOpacity)
    ZStack(alignment: .topLeading) {
      if let landing = sample.landing {
        let slot = IslandPose.local(landing.footprint, in: sample.canvas)
        LandingSlot(outline: landing.outline)
          .frame(width: slot.width, height: slot.height)
          .offset(x: slot.minX, y: slot.minY)
      }
      // Keep the AppKit backdrop outside the glass group. Changing tiers for the window's controls
      // must never replace the notch material while the display link is running.
      if pose.companion < 1, pose.panel < 1 || sample.transition, pose.black < 1 {
        IslandFrost(pose: pose)
          .frame(width: rect.width, height: rect.height)
          .environment(\.colorScheme, frostScheme)
          .opacity(1 - sheetOpacity)
          .offset(x: rect.minX, y: rect.minY)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      ZStack(alignment: .top) {
        if pose.companion < 1 {
          shell(sample, size: rect.size, notchInk: notchInk)
            .opacity(1 - windowOpacity)
        }
        // Below 0.42 the scene is under 1% opaque. Unmounting there hands its web view to the page
        // pool (DOM and scroll kept, rendering suspended) instead of holding it alive invisibly.
        // Its frame stays at the fixed window size while mounted, so WebKit never re-lays out mid-fold.
        if pose.companion > 0.42 || files.dirty || files.saving {
          // During a fold the scene keeps its natural, unwarped layout and fades by opacity alone:
          // blur and scale on a live WKWebView force offscreen compositing on every spring frame.
          CompanionScene(ui: ui, viewport: pose.viewport ?? CompanionViewport(ui.companion))
            .environment(\.isCanvasSlotActive, pose.companion >= pose.panel && pose.companion > 0.42)
            .opacity(windowOpacity)
            .allowsHitTesting(!sample.transition && pose.companion == 1)
            .accessibilityHidden(pose.companion < 1)
        }
      }
      .frame(width: rect.width, height: rect.height)
      // Do not wrap the entire window in a GlassEffectContainer: each toolbar already scopes its own
      // glassGroup, and a root container hoists ungrouped glass layers above scrims and popover text.
      .environment(\.glassTier, sample.transition && sample.includesCompanion ? .frost : .supported)
      .overlay {
        if pose.black < 1, windowOpacity < 1 || pose.pull > 0 {
          let rim = pose.outline.exposed(in: CGRect(origin: .zero, size: rect.size))
          let sheen = chromeGlass.increased ? 0 : (pose.openness == 0 ? pose.borrowed : 0)
          let rimColor =
            pose.panel > 0 && !chromeGlass.dark && !chromeGlass.increased
            ? chromeGlass.borderShellOuter : chromeGlass.glassEdge
          rim.stroke(rimColor, lineWidth: chromeGlass.increased ? 2 : 2 / scale)
            .opacity((1 - pose.black) * (1 - windowOpacity) * (1 - 0.55 * sheen))
            .overlay {
              if sheen > 0 {
                rim.stroke(
                  LinearGradient(
                    colors: [.white.opacity(0.16), .clear, .white.opacity(0.10)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2 / scale
                ).opacity(sheen * (1 - windowOpacity))
              }
              if pose.pull > 0 {
                rim.stroke(
                  LinearGradient(
                    colors: [chromeGlass.focus.opacity(0.8), chromeGlass.focus.opacity(0.12)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 2
                ).opacity(pose.pull)
              }
            }
            .allowsHitTesting(false)
        }
      }
      .clipShape(pose.outline)
      .offset(x: rect.minX, y: rect.minY)
    }
    .opacity(sample.opacity)
    .frame(width: sample.canvas.width, height: sample.canvas.height, alignment: .topLeading)
  }

  private func shell(_ sample: CanvasState.Sample, size: CGSize, notchInk: ColorScheme) -> some View {
    let pose = sample.pose
    return ZStack {
      if pose.black > 0 {
        // Off the housing or unfolding into the light/dark panel, clear black before content fades in.
        Color.black.opacity(max(0, (pose.black - 0.6) / 0.4))
          .allowsHitTesting(false)
      }
      if pose.panel > 0.42 {
        smallPanel(sample, size)
      }
      if pose.preview > 0 {
        let opacity = fade((pose.preview - 0.40) / 0.60)
        IslandPreview(store: store, session: store.session)
          .scaleEffect(0.96 + 0.04 * opacity).opacity(opacity)
      }
      if pose.openness < 1 {
        notch(sample)
          .environment(\.colorScheme, notchInk)
      }
    }
    .frame(width: size.width, height: size.height)
  }

  /// It is gone before anything else appears.
  private func notch(_ sample: CanvasState.Sample) -> some View {
    let pose = sample.pose
    let isVertical = pose.host?.edge.isVertical == true
    let anchor = pose.anchor ?? pose.frame
    let size = pose.outline.footprint(around: anchor).size
    let depth = pose.openness > 0 && pose.host != nil ? pose.depth : nil
    return NotchView(ui: ui, host: pose.host, look: state.look, outline: pose.outline)
      .frame(width: isVertical ? depth : nil, height: isVertical ? nil : depth)
      .frame(width: size.width, height: size.height, alignment: pose.host?.edge.alignment ?? .center)
      .offset(x: anchor.midX - pose.frame.midX, y: pose.frame.midY - anchor.midY)
      .opacity(fade(1 - pose.openness / 0.40))
      .allowsHitTesting(!sample.transition && pose.openness == 0)
      .accessibilityHidden(pose.openness > 0)
  }

  private func smallPanel(_ sample: CanvasState.Sample, _ size: CGSize) -> some View {
    let pose = sample.pose
    let opacity = fade((pose.panel - 0.40) / 0.60)
    let isReady = !sample.transition && pose.panel == 1
    let isVertical = pose.host?.edge.isVertical == true
    let hShoulder = isVertical ? 0 : DockMetrics.shoulder
    let vShoulder = isVertical ? DockMetrics.shoulder : 0
    let footSize = CGSize(
      width: pose.panelSize.width + 2 * hShoulder, height: pose.panelSize.height + 2 * vShoulder)
    return ZStack {
      StickyPanelBackdrop(railWidth: CompanionLayout.rail + hShoulder)
        .frame(width: footSize.width, height: footSize.height)
        .allowsHitTesting(false)
      StickyChat(ui: ui, store: store, session: store.session, ready: isReady)
        .environment(\.isCanvasSlotActive, pose.panel > pose.companion && pose.panel > 0.42)
        .frame(width: pose.panelSize.width, height: pose.panelSize.height)
    }
    .frame(width: footSize.width, height: footSize.height)
    .frame(width: size.width, height: size.height, alignment: pose.host?.edge.alignment ?? .center)
    .opacity(opacity).allowsHitTesting(isReady).accessibilityHidden(!isReady)
  }

  private func fade(_ amount: CGFloat) -> CGFloat {
    let t = max(0, min(1, amount))
    return t * t * (3 - 2 * t)
  }
}

/// The window in small: its rail, its title and what runs. It opens where this is let go.
// elyx: blocks/notch-dock.elyx#windowPreview
private struct IslandPreview: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  @Environment(\.glassPalette) private var glass
  @Environment(\.effectiveGlassTier) private var tier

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
      }
      .background(tier == .solid ? glass.ink(0xFFFFFF, 0x13151A) : glass.sheet)
      .overlay(alignment: .leading) {
        Rectangle().fill(glass.sheetEdge).frame(width: CompanionLayout.hairline).allowsHitTesting(false)
      }
    }.frame(width: DockDrag.preview.width, height: DockDrag.preview.height)
      .allowsHitTesting(false).accessibilityHidden(true)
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
      // Floating chrome (such as the header bar above the chat canvas) takes the hit in SwiftUI, so
      // the wheel reaches this hosting view instead of the web view underneath. Pass it through.
      if !rootView.ui.hasPresentation, let target = wheelTargetUnderPointer(event) {
        target.scrollWheel(with: event)
        return
      }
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

  /// The visible chat web view under the pointer itself. Sending the wheel to the web view (rather
  /// than an internal subview) enters `CanvasWebView.scrollWheel` so notched wheels over header/input
  /// chrome smooth identically, and transparent pooled background pages (`alphaValue == 0`) never win.
  private func wheelTargetUnderPointer(_ event: NSEvent) -> NSView? {
    visibleWebView(in: self, windowPoint: event.locationInWindow)
  }

  private func visibleWebView(in view: NSView, windowPoint: NSPoint) -> WKWebView? {
    if !view.isHidden, view.alphaValue > 0.01 {
      for sub in view.subviews.reversed() {
        if let found = visibleWebView(in: sub, windowPoint: windowPoint) { return found }
      }
      if let webView = view as? WKWebView {
        let local = webView.convert(windowPoint, from: nil)
        if webView.bounds.contains(local) { return webView }
      }
    }
    return nil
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

extension NSPanel {
  /// Setting the floating flag also changes the level. Apply the exact level last so the
  /// camera housing can sit above the menu bar and ordinary panels stay visible behind other apps.
  func applyPresentationLevel(_ next: NSWindow.Level) {
    let floats = next != .normal
    if isFloatingPanel != floats { isFloatingPanel = floats }
    if level != next { level = next }
    if hidesOnDeactivate { hidesOnDeactivate = false }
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
    // NSPanel rounds both edges outward at init. A half-point origin can add a point
    // to the canvas until the first resize.
    if frame.size != rect.size { setFrame(rect, display: false) }
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    isMovable = false
    isMovableByWindowBackground = false
    applyPresentationLevel(.normal)
    hasShadow = true
    animationBehavior = .none
    acceptsMouseMovedEvents = true
    // The exact usage is only in the tooltip of a ring, and at rest another app is active.
    allowsToolTipsWhenApplicationIsInactive = true
    collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    title = "Forcas"
  }

  /// Only the main window opts into system resizing. The panel has a fixed seam and custom grips.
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
