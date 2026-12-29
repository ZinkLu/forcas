import AppKit
import Combine
import ForcasCore
import Observation
import OrcaProtocol
import QuartzCore
import SwiftUI

enum IslandPresentation {
  case notch, sticky, window
  var tappingNotch: Self {
    switch self {
    case .notch: .sticky
    case .sticky: .notch
    case .window: .window
    }
  }
  /// ⌥Space. The small panel grows into the window.
  var toggled: Self { self == .window ? .notch : .window }

  enum Closing { case content, panel, notch }
  /// What ⌘W closes. The window closes one thing after the other in itself.
  var closing: Closing {
    switch self {
    case .window: .content
    case .sticky: .panel
    case .notch: .notch
    }
  }
}

/// All motion here uses global screen coordinates. A display link drives the springs and
/// the short wait at a shared top edge, even when the pointer stops moving.
@MainActor
final class IslandWindowController: NSObject {
  private struct Drag {
    enum Subject {
      case notch(DockDrag, DockDrag.Sample?)
      case window(IslandPose, WindowDragSample?)
    }
    /// The shape changes over time, not over distance, while the hand goes on moving it.
    struct Morph {
      let from: IslandPose
      let pointer: CGPoint
      let began: CFTimeInterval
      var spring = IslandTransition.Spring(response: 0.28)
    }

    let start: CGPoint
    var subject: Subject
    var last: CGPoint
    var time: CFTimeInterval
    var velocity: CGPoint = .zero
    var display: DisplayGeometry
    var morph: Morph?
    let signpost: ForcasSignposts.Interval

    var dwellDeadline: CFTimeInterval? {
      guard case .window(_, let sample?) = subject, case .waiting(let deadline) = sample.capture
      else { return nil }
      return deadline
    }
  }

  /// Where the notch rests. It is kept while only its content changes.
  private struct Berth {
    let placement: DockPlacement
    let metrics: DockMetrics
    let host: DockHost
    /// The end with the Bots.
    let lead: CGFloat
    var rect: CGRect
    /// The notch as it was when the panel unfolded from it. The panel does not follow its length.
    var opened: CGRect?
    var anchor: CGRect { opened ?? rect }

    func panel(size: CGSize) -> CGRect {
      metrics.panel(from: anchor, on: host, preferred: size)
    }
  }

  /// One pull at a side or a corner of the window.
  private struct Stretch {
    let grip: WindowGrip
    let start: CGPoint
    let initial: CGRect
  }

  /// One live drag on the left sidebar or right drawer divider.
  private struct DividerDrag {
    let side: CompanionColumnSizing.DividerSide
    let startX: CGFloat
    let initialWidth: CGFloat
    let otherWidth: CGFloat
    let windowWidth: CGFloat
    let railOpacity: CGFloat
    var liveWidth: CGFloat
    var collapseProgress: CGFloat = 0
    var hasMoved = false
    var didCollapse = false
  }

  let ui: CompanionUI
  let state: CanvasState
  let panel: IslandPanel
  let host: IslandHost
  private let barInk = MenuBarInk()
  /// The display of the window. The notch can be on another one.
  private var active: DisplayGeometry
  private var place = WindowPlace()
  private var berth: Berth?
  private var link: CADisplayLink?
  var isMotionClockRunning: Bool { link != nil }
  private var animation: IslandTransition?
  private var transitionSignpost: ForcasSignposts.Interval?
  private var drag: Drag?
  private let dragLocation: () -> CGPoint
  private let mediaTime: () -> CFTimeInterval
  private let keyWindow: () -> NSWindow?
  private let displays: () -> [DisplayGeometry]
  private var stretch: Stretch?
  private var dividerDrag: DividerDrag?
  /// The grip under the pointer.
  private var hoveredGrip: WindowGrip?
  /// The column divider under the pointer.
  private var hoveredDivider: CompanionColumnSizing.DividerSide?
  /// A mouse-up delivered to another application must also end the resize.
  private var resizeMouseUpMonitor: Any?
  private var cursorRectsDisabled = false
  /// The panel moves because this controller moves it.
  private var isPresenting = false
  private var press: (point: CGPoint, time: CFTimeInterval)?
  private weak var previousResponder: NSView?
  private var observers = Set<AnyCancellable>()
  private var reflow: Task<Void, Never>?
  private(set) var presentation = IslandPresentation.window
  var expanded: Bool { presentation == .window }
  var sticky: Bool { presentation == .sticky }
  var isFrontmost: Bool { panel.isVisible && keyWindow() === panel }
  private var outsideClick: Any?
  /// When the small panel opened, in the time of events.
  private var opened: TimeInterval = 0
  /// Nothing gets shorter while the pointer is on it, and for a moment after.
  private var keepsLength = false
  private var leaving: Task<Void, Never>?
  private var rect: CGRect { state.sample.pose.frame }
  private var screens: [DisplayGeometry] { displays() }
  private var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  #if DEBUG
    var onDevStateChange: (() -> Void)?
    private var devInitiallyHidden = false
  #endif

  init?(
    ui: CompanionUI, dragLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation },
    mediaTime: @escaping () -> CFTimeInterval = CACurrentMediaTime,
    keyWindow: @escaping () -> NSWindow? = { NSApp.isActive ? NSApp.keyWindow : nil },
    displays: @escaping () -> [DisplayGeometry] = { NSScreen.screens.map(\.displayGeometry) }
  ) {
    guard let display = (NSScreen.main ?? NSScreen.screens.first)?.displayGeometry else { return nil }
    self.ui = ui
    self.dragLocation = dragLocation
    self.mediaTime = mediaTime
    self.keyWindow = keyWindow
    self.displays = displays
    active = display
    let frame = place.frame(
      minimal: ui.store.minimal, files: ui.store.showingFiles,
      sidebar: ui.store.sidebarWidth, drawer: ui.store.drawerWidth, on: display)
    state = CanvasState(.expanded(frame, layout: ui.companion))
    panel = IslandPanel(rect: frame)
    host = IslandHost(rootView: PanelCanvas(state: state, files: ui.store.files, ui: ui))
    super.init()
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    host.frame = CGRect(origin: .zero, size: frame.size)
    panel.contentView = host
    panel.route = { [weak self] event in self?.handle(event) ?? false }
    barInk.onChange = { [weak self] in
      guard let self else { return }
      state.look.bar = barInk.scheme
    }
    ui.previews.companion = { [weak self] in self?.rect }
    ui.onClose = { [weak self] in self?.hide() }
    ui.onMinimize = { [weak self] in self?.collapse() }
    ui.onZoom = { [weak self] in self?.zoom() }
    ui.onSticky = { [weak self] in self?.toggleSticky() }
    ui.onMove = { [weak self] in self?.moveNotch(to: $0) }
    ui.onExpand = { [weak self] in self?.expand() }
    ui.onToggle = { [weak self] in self?.toggle() }
    ui.onResize = { [weak self] in self?.resize() }
    ui.onDrag = { [weak self] in self?.trackDrag() }
    ui.onRelease = { [weak self] in self?.endDrag() }
    ui.onOverlayChange = { [weak self] old, next in self?.updateFocus(from: old, to: next) }
    host.onPointer = { [weak self] in self?.trackPointer() }
    host.onTurn = { [weak self] in self?.ui.store.turnSlot() }
    settleSize()
    observe()
  }

  private func observe() {
    let center = NotificationCenter.default
    for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
      center.addObserver(self, selector: #selector(frameChanged), name: name, object: panel)
    }
    center.addObserver(
      self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: panel)
    ui.store.$snapshot.removeDuplicates().map { _ in () }
      .merge(
        with: ui.store.subscriptions.objectWillChange, ui.store.$minimal.map { _ in () },
        ui.store.$showingFiles.map { _ in () }, ui.store.$slotPage.map { _ in () },
        ui.store.$notchPlace.map { _ in () }
      )
      .merge(
        with: ui.store.$sidebarWidth.dropFirst().map { _ in () },
        ui.store.$drawerWidth.dropFirst().map { _ in () }
      )
      .sink { [weak self] in self?.scheduleReflow() }.store(in: &observers)
    NSApplication.shared.publisher(for: \.currentSystemPresentationOptions).dropFirst()
      .sink { [weak self] _ in self?.scheduleReflow() }.store(in: &observers)
    watchWorkers()
    center.addObserver(
      self, selector: #selector(topologyChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.addObserver(
      self, selector: #selector(topologyChanged),
      name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    workspace.addObserver(
      self, selector: #selector(accessibilityChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    workspace.addObserver(
      self, selector: #selector(systemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
    workspace.addObserver(
      self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
  }

  /// The number of Workers changes the length of the notch.
  private func watchWorkers() {
    withObservationTracking {
      _ = ui.store.fleet.running
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.scheduleReflow()
        self?.watchWorkers()
      }
    }
  }

  func start() {
    ui.store.start()
    #if DEBUG
      if devInitiallyHidden {
        devInitiallyHidden = false
        return
      }
      if presentation == .notch {
        panel.orderFront(nil)
        return
      }
    #endif
    panel.makeKeyAndOrderFront(nil)
  }
  func stop() {
    leaveSticky()
    cancelDrag()
    barInk.follow(false)
    link?.invalidate()
    link = nil
    endSignpost()
    observers.removeAll()
    reflow?.cancel()
    leaving?.cancel()
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    panel.route = nil
    ui.previews.closeAll()
    panel.orderOut(nil)
    ui.store.stop()
  }
  func toggle() {
    // A window covered by another app still counts as visible to AppKit.
    if isFrontmost, presentation.toggled == .notch { collapse() } else { expand() }
  }
  /// A drag changes where the window opens. All paths use the same saved columns.
  func expand(from drag: (point: CGPoint, display: DisplayGeometry)? = nil) {
    let changed = !expanded || !panel.isVisible
    cancelDrag()
    if let drag {
      show(on: drag.display)
      place.open(at: .init(x: drag.point.x, y: drag.point.y + 6))
    } else if sticky, let berth {
      openWindow(over: berth)
    }
    leaveSticky()
    presentation = .window
    panel.acceptsKeyboard = true
    ui.store.didLeaveNotch()
    if changed { animate(to: expandedPose()) }
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate()
    // Arriving at a writable chat puts the keyboard in its composer, unless something else holds it.
    if changed { ui.requestComposerFocus() }
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  /// The window grows out of the small panel, from the middle of its upper side.
  private func openWindow(over berth: Berth) {
    show(on: berth.metrics.display)
    let small = berth.panel(size: ui.store.panelSize)
    if !place.isEnlarged { place.drop(at: .init(x: small.midX, y: small.maxY)) }
  }

  func toggleSticky() {
    switch presentation.tappingNotch {
    case .window: return
    case .notch:
      collapse()
      return
    case .sticky: presentation = .sticky
    }
    panel.acceptsKeyboard = true
    var next = moor()
    next.opened = next.rect
    berth = next
    if let target = ui.store.didLeaveNotch(inPanel: true, opening: ui.store.panelTarget) {
      ui.select(target)
    } else {
      ui.requestComposerFocus()
    }
    opened = ProcessInfo.processInfo.systemUptime
    animate(to: foldedPose())
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate()
    installOutsideClickMonitor()
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  private func installOutsideClickMonitor() {
    guard outsideClick == nil else { return }
    outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .otherMouseDown
    ]) { [weak self] event in
      let time = event.timestamp
      MainActor.assumeIsolated { self?.clickedOutside(at: NSEvent.mouseLocation, time: time) }
    }
  }

  /// The click that opened the panel does not close it, and neither does one on the panel itself.
  func clickedOutside(at point: CGPoint, time: TimeInterval) {
    guard sticky, time > opened, !shows(point) else { return }
    collapse()
  }

  /// The same click also brings Forcas to the front. While that goes on, the keyboard can leave the panel
  /// for a moment, and that is not the person going somewhere else.
  static func isSettling(since opened: TimeInterval, at time: TimeInterval) -> Bool { time - opened < 0.5 }

  /// Whether something is drawn at this point of the display.
  private func shows(_ point: CGPoint) -> Bool {
    let sample = state.sample
    let local = CGPoint(x: point.x - sample.canvas.minX, y: sample.canvas.maxY - point.y)
    return sample.pose.contains(local, in: sample.canvas)
  }

  private func leaveSticky() {
    if sticky {
      ui.find.close(restoreFocus: false)
      ui.show(nil)
      presentation = .notch
    }
    berth?.opened = nil
    if let outsideClick {
      NSEvent.removeMonitor(outsideClick)
      self.outsideClick = nil
    }
  }

  /// Folding the panel gives a terminal back to whoever uses it elsewhere.
  private func releaseTerminal() {
    let terminal = ui.store.session.terminal
    if sticky, terminal.controlling { terminal.setControl(false) }
  }

  func collapse() {
    guard expanded || sticky else { return }
    cancelDrag()
    ui.show(nil)
    ui.cancelComposerFocus()
    if expanded { place.keep(destination) }
    releaseTerminal()
    leaveSticky()
    presentation = .notch
    releaseKeyboard()
    ui.store.didEnterNotch()
    animate(to: foldedPose())
    #if DEBUG
      onDevStateChange?()
    #endif
  }
  /// The notch never takes typing. `resignKey()` is only AppKit's notification hook and
  /// leaves the panel key, so keystrokes would still reach a hidden composer, terminal or
  /// editor. Drop the first responder and give activation back to the app the user came from.
  private func releaseKeyboard() {
    // A preview or file picker taking the keyboard also folds StickyChat. Keep that window active.
    let wasFrontmost = isFrontmost
    ui.find.close(restoreFocus: false)
    panel.acceptsKeyboard = false
    panel.makeFirstResponder(nil)
    if wasFrontmost { NSApp.deactivate() }
  }
  func hide() {
    cancelDrag()
    ui.find.close(restoreFocus: false)
    ui.show(nil)
    ui.cancelComposerFocus()
    if expanded { place.keep(destination) }
    releaseTerminal()
    leaveSticky()
    panel.orderOut(nil)
    ui.store.setVisible(false)
    if let target = animation?.destination { finish(target) }
    #if DEBUG
      onDevStateChange?()
    #endif
  }
  /// Where the window stands, or where it is on its way to.
  private var destination: CGRect { animation?.destination.frame ?? rect }

  /// The green button. The window never becomes a full screen Space of its own.
  private func zoom() {
    guard expanded, drag == nil, stretch == nil, dividerDrag == nil else { return }
    ui.show(nil)
    place.zoom(from: destination)
    animate(to: expandedPose(), spring: .zoom)
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  /// Another display does not know the place that the window had on this one.
  private func show(on display: DisplayGeometry) {
    if display.frame != active.frame { place.changeDisplay() }
    active = display
  }

  /// The columns are laid out for the size that the window gets.
  private func expandedPose() -> IslandPose {
    let frame = place.frame(
      minimal: ui.store.minimal, files: ui.store.showingFiles,
      sidebar: ui.store.sidebarWidth, drawer: ui.store.drawerWidth, on: active)
    let size = place.hasOwnSize ? frame.size : nil
    if ui.enlarged != size { ui.enlarged = size }
    if ui.isCentered != place.isEnlarged { ui.isCentered = place.isEnlarged }
    return .expanded(frame, layout: ui.companion)
  }

  // MARK: - The notch and its panel

  private func measure(_ display: DisplayGeometry) -> DockMetrics {
    DockMetrics(display, bar: MenuBar.state(on: display), others: screens.map(\.frame))
  }

  /// Reads the displays and the menu bar again each time, because neither of them tells of every change.
  @discardableResult
  private func moor() -> Berth {
    let screens = self.screens
    let main = screens.first ?? active
    let (display, placement) = (ui.store.notchPlace ?? .first(on: main)).resolved(on: screens, main: main)
    let metrics = measure(display)
    let extent = NotchExtent(ui.store.notch)
    let host = placement.host(on: display, bar: metrics.bar)
    let next: Berth
    if var known = berth, known.placement == placement, known.metrics == metrics {
      let rect = metrics.rest(extent, at: placement, lead: known.lead)
      let isShorter = rect.width < known.rect.width || rect.height < known.rect.height
      if !isShorter || !keepsLength || presentation != .notch { known.rect = rect }
      next = known
    } else {
      let rect = metrics.rest(extent, at: placement)
      next = Berth(
        placement: placement, metrics: metrics, host: host,
        lead: DockMetrics.lead(of: rect, on: placement.edge), rect: rect)
    }
    berth = next
    updateLook(display)
    return next
  }

  private func updateLook(_ display: DisplayGeometry) {
    let width = display.notch?.width ?? 0
    if state.look.housing != width { state.look.housing = width }
  }

  private func foldedPose() -> IslandPose {
    let berth = moor()
    guard sticky else { return .notch(berth.rect, on: berth.host) }
    // Changes to the folded length must not restart an open chat or its switcher.
    return .small(berth.panel(size: ui.store.panelSize), from: berth.anchor, on: berth.host)
  }

  var notchEdge: DockEdge { moor().placement.edge }

  /// The way without a drag, for the menu and for VoiceOver.
  func moveNotch(to edge: DockEdge) {
    let metrics = moor().metrics
    let display = metrics.display
    if edge == .top {
      ui.store.keepNotch(at: .first(on: display))
    } else {
      let middle = DockPlacement(edge: edge, display: display.id)
      let rest = metrics.rest(NotchExtent(ui.store.notch), at: middle)
      ui.store.keepNotch(at: metrics.placement(edge, middle: edge.isVertical ? rest.midY : rest.midX))
    }
    if sticky { collapse() } else { resize() }
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  /// Hover, and the cursor at the sides and column dividers of the window.
  private func trackPointer() {
    let mouse = NSEvent.mouseLocation
    updatePointerControls(at: mouse)
    let isInside =
      presentation == .notch && drag == nil && panel.isVisible && state.sample.isNotch && shows(mouse)
    guard isInside != state.look.isHovered else { return }
    state.look.isHovered = isInside
    leaving?.cancel()
    if isInside {
      keepsLength = true
      scheduleReflow()
      return
    }
    leaving = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      self?.keepsLength = false
      self?.resize()
    }
  }

  /// Follow the destination from the first frame, even when a spring reverses. A small
  /// panel leaving the camera housing keeps the black strip above the menu bar until it fades.
  private func updateLevel() {
    if expanded {
      panel.applyPresentationLevel(.normal)
    } else if let animation, animation.start.black > 0 {
      panel.applyPresentationLevel(.aboveMenuBar)
    } else if presentation == .notch, let berth {
      panel.applyPresentationLevel(.notch(on: berth.host))
    } else {
      panel.applyPresentationLevel(.floating)
    }
  }

  /// A window shadow also traces the attached edge and leaves a dark seam across the join.
  private func casts(_ pose: IslandPose) -> Bool { pose.outline.edge == nil }

  private func scheduleReflow() {
    guard reflow == nil else { return }
    reflow = Task { [weak self] in
      await Task.yield()
      guard let self, !Task.isCancelled else { return }
      reflow = nil
      resize()
    }
  }
  func resize() {
    guard panel.isVisible, drag == nil, stretch == nil, dividerDrag == nil else { return }
    let target = expanded ? expandedPose() : foldedPose()
    guard animation?.destination != target, animation != nil || state.sample.pose != target else {
      updateLevel()
      return
    }
    animate(to: target)
  }

  @objc private func systemWillSleep(_ note: Notification) {
    if expanded || sticky { ui.store.setVisible(false) }
  }

  @objc private func systemDidWake(_ note: Notification) {
    ui.store.systemDidWake()
    if (expanded || sticky) && panel.isVisible { ui.store.setVisible(true, inPanel: sticky) }
  }

  @objc private func accessibilityChanged(_ note: Notification) { scheduleReflow() }

  @objc private func topologyChanged(_ note: Notification) {
    let screens = self.screens
    let middle = expanded ? CGPoint(x: rect.midX, y: rect.midY) : nil
    let nearest = middle ?? CGPoint(x: active.frame.midX, y: active.frame.midY)
    guard let next = MagneticSnapEngine.screen(at: nearest, on: screens) else { return }
    cancelDrag()
    show(on: next)
    // Screen removals must clamp immediately, before re-enabling pointer interaction.
    let target = expanded ? expandedPose() : foldedPose()
    if screens.contains(where: { $0.frame.intersects(rect) }) { resize() } else { finish(target) }
  }

  // MARK: - Motion

  /// With a Space for each display, a panel shows on one of them only.
  private func crossesDisplays(_ start: CGRect, _ end: CGRect) -> Bool {
    let screens = self.screens
    func home(_ frame: CGRect) -> CGRect? {
      MagneticSnapEngine.screen(at: .init(x: frame.midX, y: frame.midY), on: screens)?.frame
    }
    return home(start) != home(end)
  }

  private func animate(
    to target: IslandPose, velocity: Double = 0, spring: IslandTransition.Spring? = nil,
    fromSharedEdge: Bool = false
  ) {
    clearHoveredDivider()
    let origin = state.sample.pose
    if !expanded { settleSize() }
    if target == origin || !panel.isVisible {
      finish(target)
      return
    }
    if target.host == .menuBar { barInk.follow(true) }
    if !casts(target) { panel.hasShadow = false }
    // The dragged window can straddle the seam. Its center must not turn this drop into a fade.
    let transition = IslandTransition(
      from: origin, to: target, began: mediaTime(), velocity: velocity,
      display: expanded ? active : berth?.metrics.display ?? active, spring: spring,
      reduced: isReduced || (!fromSharedEdge && crossesDisplays(origin.frame, target.frame)))
    animation = transition
    updateLevel()
    endSignpost()
    let isPanel = origin.panel > 0 || target.panel > 0
    transitionSignpost = ForcasSignposts.begin(isPanel ? "notch.unfold" : "panel.transition")
    present(
      .init(
        pose: transition.reduced ? target : origin,
        canvas: transition.reduced ? target.footprint : transition.canvas,
        opacity: transition.reduced ? 0 : 1, transition: true,
        includesCompanion: transition.includesCompanion))
    startClock()
  }

  private func startClock() {
    guard link == nil else { return }
    let clock = host.displayLink(target: self, selector: #selector(step(_:)))
    let maximum = Float(min(120, max(1, panel.screen?.maximumFramesPerSecond ?? 120)))
    clock.preferredFrameRateRange = CAFrameRateRange(
      minimum: min(60, maximum), maximum: maximum, preferred: maximum)
    clock.add(to: .main, forMode: .common)
    link = clock
  }

  private func stopClock() {
    link?.invalidate()
    link = nil
  }

  private func endSignpost() {
    guard let interval = transitionSignpost else { return }
    ForcasSignposts.end(interval)
    transitionSignpost = nil
  }

  @objc private func step(_ clock: CADisplayLink) {
    // Drag events and display ticks can alternate. Use the same time base so the next event
    // never rewinds a frame that was drawn for a future presentation timestamp.
    advanceMotion(at: drag == nil ? clock.targetTimestamp : mediaTime())
  }

  func advanceMotion(at time: CFTimeInterval) {
    if let drag {
      if let deadline = drag.dwellDeadline, time >= deadline {
        // Check the live pointer again before arming, including a crossing since the last event.
        trackDrag(at: time)
      } else if drag.morph != nil {
        showDrag(at: time)
      }
      return
    }
    guard let animation else {
      stopClock()
      return
    }
    if let pose = animation.pose(at: time) {
      state.sample = .init(
        pose: pose, canvas: state.sample.canvas,
        opacity: animation.reduced ? min(1, max(0, (time - animation.began) / 0.16)) : 1,
        transition: true,
        includesCompanion: animation.includesCompanion)
    } else {
      finish(animation.destination)
    }
  }

  private func finish(_ destination: IslandPose) {
    stopClock()
    animation = nil
    updateLevel()
    endSignpost()
    barInk.follow(destination.host == .menuBar)
    present(.init(pose: destination, canvas: destination.footprint))
    panel.hasShadow = casts(destination)
    panel.invalidateShadow()
    settleSize()
    trackPointer()
  }

  private func present(_ sample: CanvasState.Sample) {
    // Move the canvas and rebase its visible shape in a single AppKit transaction. No implicit
    // layer animation may lag behind the display link, including on a mid-flight reversal.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    isPresenting = true
    defer {
      isPresenting = false
      CATransaction.commit()
    }
    if panel.frame.size != sample.canvas.size {
      panel.setFrame(sample.canvas, display: false)
    } else if panel.frame.origin != sample.canvas.origin {
      panel.setFrameOrigin(sample.canvas.origin)
    }
    state.sample = sample
    host.layoutSubtreeIfNeeded()
  }

  // MARK: - The size of the window

  /// The system draws the cursors at the sides and lets tiling apps in only for a window that can change.
  private func settleSize() {
    let smallest = WindowPlace.smallest(
      minimal: ui.store.minimal, files: ui.store.showingFiles,
      sidebar: ui.store.sidebarWidth, drawer: ui.store.drawerWidth)
    panel.allowSizes(from: expanded ? smallest : nil, to: active.visible.size)
  }

  private func findGrip(at point: CGPoint) -> WindowGrip? {
    guard expanded || sticky, panel.isVisible, animation == nil, drag == nil, dividerDrag == nil,
      ui.rowDrag == nil
    else { return nil }
    let grip = WindowGrip(
      at: point, of: rect, radius: CompanionLayout.windowRadius, attachedTo: state.sample.pose.host?.edge)
    // The panel's canvas also contains transparent space beside the shoulders.
    if sticky, grip != nil, !shows(point) { return nil }
    return grip
  }

  private func findDivider(at point: CGPoint) -> CompanionColumnSizing.DividerSide? {
    guard expanded, panel.isVisible, animation == nil, drag == nil, stretch == nil,
      !ui.hasPresentation, ui.choices.active == nil, ui.rowDrag == nil
    else { return nil }
    guard rect.contains(point) else { return nil }
    let localX = point.x - rect.minX
    let localY = rect.maxY - point.y
    guard localY > WindowGrip.reach, localY < rect.height - WindowGrip.reach else { return nil }
    guard findGrip(at: point) == nil else { return nil }
    let columns = state.sample.pose.viewport ?? CompanionViewport(ui.companion, size: rect.size)
    let half = CompanionColumnSizing.dividerHitHalfWidth
    if !ui.store.minimal, columns.railOpacity == 0, abs(localX - columns.leading) <= half {
      return .left
    }
    if ui.store.showingFiles, columns.drawer > 0,
      abs(localX - (rect.width - columns.drawer)) <= half
    {
      return .right
    }
    return nil
  }

  private func updatePointerControls(at point: CGPoint) {
    if let stretch {
      hoveredGrip = stretch.grip
      clearHoveredDivider(restoreCursor: false)
      stretch.grip.cursor.set()
      return
    }
    if let activeDrag = dividerDrag {
      hoveredGrip = nil
      if !activeDrag.didCollapse { NSCursor.resizeLeftRight.set() }
      return
    }
    let nextGrip = findGrip(at: point)
    let nextDivider = nextGrip == nil ? findDivider(at: point) : nil
    let wasHoveringControl = hoveredGrip != nil || hoveredDivider != nil
    hoveredGrip = nextGrip
    hoveredDivider = nextDivider
    let nextFeedback: ColumnDividerFeedback = nextDivider.map { .init(phase: .hovered($0)) } ?? .idle
    if ui.dividerFeedback != nextFeedback { ui.dividerFeedback = nextFeedback }
    if let nextGrip {
      nextGrip.cursor.set()
    } else if nextDivider != nil {
      NSCursor.resizeLeftRight.set()
    } else if wasHoveringControl {
      NSCursor.arrow.set()
      panel.resetCursorRects()
    }
  }

  private func clearHoveredDivider(restoreCursor: Bool = true) {
    let wasHovered = hoveredDivider != nil
    hoveredDivider = nil
    if dividerDrag == nil, ui.dividerFeedback != .idle { ui.dividerFeedback = .idle }
    if restoreCursor, wasHovered, stretch == nil, hoveredGrip == nil, dividerDrag == nil {
      NSCursor.arrow.set()
      panel.resetCursorRects()
    }
  }

  private func disableResizeCursorRects() {
    guard !cursorRectsDisabled else { return }
    panel.disableCursorRects()
    cursorRectsDisabled = true
  }

  private func enableResizeCursorRects() {
    guard cursorRectsDisabled else { return }
    cursorRectsDisabled = false
    panel.enableCursorRects()
    panel.resetCursorRects()
  }

  private func installResizeMouseUpMonitor() {
    guard resizeMouseUpMonitor == nil else { return }
    resizeMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.endStretch()
        self?.endDividerDrag()
      }
    }
  }

  private func removeResizeMouseUpMonitor() {
    guard let monitor = resizeMouseUpMonitor else { return }
    NSEvent.removeMonitor(monitor)
    resizeMouseUpMonitor = nil
  }

  /// - Returns: Whether the press is on a side or a corner. Nothing under it gets the click then.
  func beginStretch(at point: CGPoint) -> Bool {
    guard stretch == nil, dividerDrag == nil, let grip = findGrip(at: point) else { return false }
    // Their places come from the size. A dialog stays in the middle.
    if ui.overlay?.dim != true { ui.show(nil) }
    clearHoveredDivider(restoreCursor: false)
    press = nil
    stretch = Stretch(grip: grip, start: point, initial: rect)
    disableResizeCursorRects()
    installResizeMouseUpMonitor()
    grip.cursor.set()
    return true
  }

  func pull(to point: CGPoint) {
    guard let stretch else { return }
    stretch.grip.cursor.set()
    let delta = CGVector(dx: point.x - stretch.start.x, dy: point.y - stretch.start.y)
    if sticky {
      guard let berth else { return }
      let frame = berth.metrics.resizedPanel(
        stretch.initial, from: berth.anchor, on: berth.host, grip: stretch.grip, by: delta)
      guard frame != rect else { return }
      let pose = IslandPose.small(frame, from: berth.anchor, on: berth.host)
      present(.init(pose: pose, canvas: pose.footprint, moving: true))
      return
    }
    let frame = stretch.grip.pull(
      stretch.initial, by: delta,
      smallest: WindowPlace.smallest(
        minimal: ui.store.minimal, files: ui.store.showingFiles,
        sidebar: ui.store.sidebarWidth, drawer: ui.store.drawerWidth),
      on: active)
    if frame != rect { take(frame, moving: true) }
  }

  func endStretch() {
    guard let stretch else { return }
    if sticky { ui.store.keepPanelSize(from: stretch.initial.size, to: rect.size) }
    clearStretch()
    finish(sticky ? foldedPose() : expandedPose())
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  private func clearStretch() {
    stretch = nil
    removeResizeMouseUpMonitor()
    enableResizeCursorRects()
  }

  private func take(_ frame: CGRect, moving: Bool = false) {
    if frame.size == rect.size { place.drop(at: WindowPlace.top(of: frame)) } else { place.resize(to: frame) }
    let pose = expandedPose()
    present(.init(pose: pose, canvas: pose.footprint, moving: moving))
  }

  /// macOS or another app arranged the window. Without this the next change would put it back.
  @objc private func frameChanged(_ note: Notification) {
    guard !isPresenting, expanded, animation == nil, drag == nil, stretch == nil, dividerDrag == nil,
      panel.frame != rect
    else { return }
    let frame = panel.frame
    if let screen = MagneticSnapEngine.screen(at: .init(x: frame.midX, y: frame.midY), on: screens) {
      show(on: screen)
    }
    take(frame)
    panel.invalidateShadow()
    settleSize()
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  /// The sides come before everything that lies under them.
  private func stretches(_ event: NSEvent) -> Bool {
    switch event.type {
    case .leftMouseDown:
      guard beginStretch(at: panel.convertPoint(toScreen: event.locationInWindow)) else { return false }
      if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
    case .leftMouseDragged where stretch != nil: pull(to: NSEvent.mouseLocation)
    case .leftMouseUp where stretch != nil:
      pull(to: NSEvent.mouseLocation)
      endStretch()
    case .keyDown where sticky && stretch != nil && event.keyCode == ShellKeyCode.escape:
      clearStretch()
      finish(foldedPose())
    default: return false
    }
    return true
  }

  // MARK: - Column dividers

  func beginDividerDrag(_ side: CompanionColumnSizing.DividerSide, at screenPoint: CGPoint) {
    let columns = state.sample.pose.viewport ?? CompanionViewport(ui.companion, size: rect.size)
    let initialWidth: CGFloat
    let otherWidth: CGFloat
    switch side {
    case .left:
      initialWidth = columns.leading
      otherWidth = ui.store.showingFiles ? columns.drawer : 0
    case .right:
      initialWidth = columns.drawer
      otherWidth = columns.leading
    }
    if ui.overlay?.dim != true { ui.show(nil) }
    hoveredDivider = side
    dividerDrag = DividerDrag(
      side: side, startX: screenPoint.x, initialWidth: initialWidth, otherWidth: otherWidth,
      windowWidth: rect.width, railOpacity: columns.railOpacity, liveWidth: initialWidth)
    ui.dividerFeedback = .init(phase: .dragging(side, collapseProgress: 0))
    disableResizeCursorRects()
    installResizeMouseUpMonitor()
    NSCursor.resizeLeftRight.set()
  }

  func updateDividerDrag(to screenPoint: CGPoint) {
    guard var activeDrag = dividerDrag else { return }
    if activeDrag.didCollapse { return }
    NSCursor.resizeLeftRight.set()
    let dx = screenPoint.x - activeDrag.startX
    if !activeDrag.hasMoved && abs(dx) >= 1 { activeDrag.hasMoved = true }
    let rawWidth = activeDrag.side == .left ? activeDrag.initialWidth + dx : activeDrag.initialWidth - dx
    let result = CompanionColumnSizing.drag(
      side: activeDrag.side, rawWidth: rawWidth, initialWidth: activeDrag.initialWidth,
      totalWidth: activeDrag.windowWidth, otherWidth: activeDrag.otherWidth)
    if result.shouldCollapse {
      activeDrag.didCollapse = true
      activeDrag.collapseProgress = 1
      dividerDrag = activeDrag
      enableResizeCursorRects()
      hoveredDivider = nil
      ui.dividerFeedback = .idle
      NSCursor.arrow.set()
      tap()
      switch activeDrag.side {
      case .left: ui.store.setMinimal(true)
      case .right: ui.store.closeFilesDrawer()
      }
      animate(to: expandedPose())
      #if DEBUG
        onDevStateChange?()
      #endif
      return
    }
    let snapped = active.pixel(result.width)
    activeDrag.liveWidth = snapped
    activeDrag.collapseProgress = result.collapseProgress
    dividerDrag = activeDrag
    let feedback = ColumnDividerFeedback(
      phase: .dragging(activeDrag.side, collapseProgress: result.collapseProgress))
    if ui.dividerFeedback != feedback { ui.dividerFeedback = feedback }
    let current = state.sample.pose.viewport ?? CompanionViewport(ui.companion, size: rect.size)
    let viewport: CompanionViewport
    switch activeDrag.side {
    case .left:
      viewport = CompanionViewport(
        size: rect.size, leading: snapped, drawer: current.drawer,
        expandedSidebar: snapped, expandedDrawer: current.expandedDrawer, railOpacity: 0)
    case .right:
      viewport = CompanionViewport(
        size: rect.size, leading: current.leading, drawer: snapped,
        expandedSidebar: current.expandedSidebar, expandedDrawer: snapped,
        railOpacity: activeDrag.railOpacity)
    }
    var pose = state.sample.pose
    pose.viewport = viewport
    present(.init(pose: pose, canvas: pose.footprint, moving: true))
  }

  func endDividerDrag() {
    guard let finished = dividerDrag else { return }
    removeResizeMouseUpMonitor()
    dividerDrag = nil
    hoveredDivider = nil
    if ui.dividerFeedback != .idle { ui.dividerFeedback = .idle }
    NSCursor.arrow.set()
    enableResizeCursorRects()
    if !finished.didCollapse {
      if finished.hasMoved {
        switch finished.side {
        case .left: ui.store.setSidebarWidth(finished.liveWidth)
        case .right: ui.store.setDrawerWidth(finished.liveWidth)
        }
      }
      finish(expandedPose())
      #if DEBUG
        onDevStateChange?()
      #endif
    } else {
      trackPointer()
    }
  }

  private func cancelDividerDrag(restore: Bool) {
    guard let activeDrag = dividerDrag else {
      clearHoveredDivider()
      return
    }
    removeResizeMouseUpMonitor()
    enableResizeCursorRects()
    dividerDrag = nil
    hoveredDivider = nil
    if ui.dividerFeedback != .idle { ui.dividerFeedback = .idle }
    if restore && !activeDrag.didCollapse && expanded {
      finish(expandedPose())
    } else {
      NSCursor.arrow.set()
      panel.resetCursorRects()
    }
  }

  private func resetDivider(_ side: CompanionColumnSizing.DividerSide) {
    let targetWidth: CGFloat
    let currentWidth: CGFloat
    switch side {
    case .left:
      targetWidth = CompanionColumnSizing.sidebarDefault
      currentWidth = ui.store.sidebarWidth
      guard currentWidth != targetWidth else { return }
      ui.store.setSidebarWidth(targetWidth)
    case .right:
      targetWidth = CompanionColumnSizing.drawerDefault
      currentWidth = ui.store.drawerWidth
      guard currentWidth != targetWidth else { return }
      ui.store.setDrawerWidth(targetWidth)
    }
    animate(to: expandedPose())
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  /// Intercepts column divider hover, cursor updates, double-click resets, and full drag sessions
  /// before AppKit dispatches events into WKWebView or the Ghostty terminal responder.
  private func dividers(_ event: NSEvent) -> Bool {
    switch event.type {
    case .cursorUpdate:
      if let stretch {
        stretch.grip.cursor.set()
        return true
      }
      if let hoveredGrip {
        hoveredGrip.cursor.set()
        return true
      }
      if let activeDrag = dividerDrag, !activeDrag.didCollapse {
        NSCursor.resizeLeftRight.set()
        return true
      }
      if hoveredDivider != nil {
        NSCursor.resizeLeftRight.set()
        return true
      }
      return false
    case .mouseMoved:
      if let activeDrag = dividerDrag {
        if !activeDrag.didCollapse { NSCursor.resizeLeftRight.set() }
        return true
      }
      trackPointer()
      return hoveredDivider != nil || hoveredGrip != nil
    case .leftMouseDown:
      let point = panel.convertPoint(toScreen: event.locationInWindow)
      guard let side = findDivider(at: point) else { return false }
      if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
      if event.clickCount >= 2 {
        resetDivider(side)
        return true
      }
      beginDividerDrag(side, at: point)
      return true
    case .leftMouseDragged where dividerDrag != nil:
      updateDividerDrag(to: NSEvent.mouseLocation)
      return true
    case .leftMouseUp where dividerDrag != nil:
      if dividerDrag?.didCollapse == false { updateDividerDrag(to: NSEvent.mouseLocation) }
      endDividerDrag()
      return true
    case .rightMouseDown where dividerDrag != nil, .otherMouseDown where dividerDrag != nil:
      return true
    case .keyDown where dividerDrag != nil && event.keyCode == ShellKeyCode.escape:
      cancelDividerDrag(restore: true)
      return true
    default:
      return false
    }
  }

  // MARK: - Drags

  private func beginDrag(from press: (point: CGPoint, time: CFTimeInterval), on screen: DisplayGeometry)
    -> Drag
  {
    let subject: Drag.Subject
    if expanded {
      subject = .window(state.sample.pose, nil)
    } else {
      let berth = moor()
      panel.applyPresentationLevel(.aboveMenuBar)
      let notch = DockDrag(
        berth.rect, at: berth.placement, extent: NotchExtent(ui.store.notch), on: berth.metrics,
        pressed: press.point)
      subject = .notch(notch, nil)
    }
    return Drag(
      start: press.point, subject: subject, last: press.point, time: press.time, display: screen,
      signpost: ForcasSignposts.begin("notch.drag"))
  }

  private func cancelDrag() {
    cancelDividerDrag(restore: false)
    if stretch != nil {
      clearStretch()
      state.sample.moving = false
    }
    guard let drag else { return }
    ForcasSignposts.end(drag.signpost)
    self.drag = nil
    stopClock()
    state.sample.moving = false
    state.sample.landing = nil
  }

  private func trackDrag(at timestamp: CFTimeInterval? = nil) {
    guard animation == nil, stretch == nil, dividerDrag == nil, !sticky, let press else { return }
    let now = timestamp ?? mediaTime()
    let mouse = dragLocation()
    if let drag, drag.last == mouse {
      guard let deadline = drag.dwellDeadline, now >= deadline else { return }
    }
    let screen =
      (expanded
        ? MagneticSnapEngine.windowScreen(at: mouse, on: screens)
        : MagneticSnapEngine.screen(at: mouse, on: screens)) ?? active
    var current = drag ?? beginDrag(from: press, on: screen)
    let duration = max(1.0 / 240, now - current.time)
    let filter = 1 - exp(-duration / 0.022)
    let vx = (mouse.x - current.last.x) / duration
    let vy = (mouse.y - current.last.y) / duration
    current.velocity = CGPoint(
      x: current.velocity.x + (vx - current.velocity.x) * filter,
      y: current.velocity.y + (vy - current.velocity.y) * filter)
    let metrics = measure(screen)
    switch current.subject {
    case .notch(var notch, let last):
      let sample = notch.move(to: mouse, on: metrics, isReduced: isReduced)
      // Sliding along the same edge tracks the pointer directly, including on the first drag event.
      let changed =
        last.map { $0.stage != sample.stage || $0.host != sample.host }
        ?? (sample.host != state.sample.pose.host)
      if changed {
        current.morph = Drag.Morph(from: state.sample.pose, pointer: mouse, began: now)
        if last.map({ Self.taps(from: $0.stage, to: sample.stage) }) ?? false { tap() }
      }
      current.subject = .notch(notch, sample)
    case .window(let initial, let last):
      let sameDisplay = current.display.frame == screen.frame && current.display.id == screen.id
      let sample = WindowDragSample(
        initial: initial, start: current.start, pointer: mouse, velocity: current.velocity, metrics: metrics,
        extent: NotchExtent(ui.store.notch), reduceMotion: isReduced,
        previous: sameDisplay ? last?.capture ?? .free : .free, at: now)
      if last?.target?.host != sample.target?.host {
        // Keep the grab point under the hand. Only the change in shape springs, even on reversal.
        current.morph = Drag.Morph(
          from: state.sample.pose, pointer: current.last, began: now,
          spring: .init(response: 0.28, damping: 0.8))
      }
      if sample.target != nil, !sameDisplay || last?.placement == nil { tap() }
      current.subject = .window(initial, sample)
    }
    current.display = screen
    current.last = mouse
    current.time = now
    drag = current
    showDrag(at: now)
  }

  /// Once when it comes off an edge, and once when an edge takes it.
  static func taps(from last: DragStage, to next: DragStage) -> Bool {
    switch (last, next) {
    case (.attached(let old), .attached(let new)): old != new
    case (.attached, _), (_, .attached): true
    case (.capsule, _), (.preview, _): false
    }
  }

  private func tap() {
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
  }

  private func dragPose(toward target: IslandPose, during current: Drag, at time: CFTimeInterval)
    -> IslandPose
  {
    guard let morph = current.morph else { return target }
    let elapsed = max(0, time - morph.began)
    let spring = morph.spring
    guard !isReduced, elapsed < spring.response * 1.65 else {
      drag?.morph = nil
      return target
    }
    var start = morph.from
    start.frame = start.frame.offsetBy(
      dx: current.last.x - morph.pointer.x, dy: current.last.y - morph.pointer.y)
    let progress = MagneticSnapEngine.progress(
      elapsed: elapsed, response: spring.response, damping: spring.damping)
    return start.interpolated(to: target, progress: progress, screen: current.display)
  }

  private func showDrag(at time: CFTimeInterval) {
    guard let current = drag else { return }
    switch current.subject {
    case .notch(_, let sample?):
      let pose = dragPose(toward: .dragged(sample), during: current, at: time)
      if pose.host == .menuBar { barInk.follow(true) }
      updateLook(current.display)
      let landing: IslandPose?
      if let frame = sample.landing, case .dock(let placement) = sample.release {
        let host = placement.host(on: current.display, bar: measure(current.display).bar)
        landing = .notch(frame, on: host)
      } else {
        landing = nil
      }
      let whole = landing.map { pose.footprint.union($0.footprint) } ?? pose.footprint
      // A panel on two displays shows on one of them only.
      let canvas = whole.insetBy(dx: -12, dy: -12).intersection(current.display.frame).integral
      panel.hasShadow = casts(pose)
      present(
        .init(
          pose: pose, canvas: canvas.isEmpty ? pose.footprint : canvas, moving: true, landing: landing))
    case .window(_, let sample?):
      let pose = dragPose(toward: sample.pose, during: current, at: time)
      // Reserve the full window while it shrinks. A stationary pointer normally needs no AppKit layout.
      let canvas = sample.free.union(pose.footprint)
      let frame = CanvasState.Sample(pose: pose, canvas: canvas, moving: true)
      if canvas == state.sample.canvas {
        state.sample = frame
      } else {
        present(frame)
      }
    case .notch(_, nil), .window(_, nil): break
    }
    if drag?.morph != nil || drag?.dwellDeadline != nil {
      startClock()
    } else {
      stopClock()
    }
  }

  private func endDrag() {
    guard drag != nil else { return }
    // Both AppKit and SwiftUI can end the gesture. Sample the release even without a final drag event.
    trackDrag()
    guard let current = drag else { return }
    cancelDrag()
    var fromSharedEdge = false
    switch current.subject {
    case .notch(_, let sample?):
      switch sample.release {
      case .openWindow:
        expand(from: (current.last, current.display))
        return
      case .dock(let placement): ui.store.keepNotch(at: placement)
      }
    case .window(let initial, let sample?):
      let changedScreen = active.frame != current.display.frame
      show(on: current.display)
      if let placement = sample.placement {
        fromSharedEdge = sample.capture == .shared
        if !changedScreen { place.keep(initial.frame) }
        ui.store.keepNotch(at: placement)
        ui.show(nil)
        ui.cancelComposerFocus()
        presentation = .notch
        releaseKeyboard()
        ui.store.didEnterNotch()
      } else {
        let frame = active.constrained(sample.free)
        place.drop(at: .init(x: frame.midX, y: frame.maxY))
      }
    case .notch(_, nil), .window(_, nil): break
    }
    let target = expanded ? expandedPose() : foldedPose()
    let dx = target.frame.midX - rect.midX
    let dy = target.frame.midY - rect.midY
    let speed = (current.velocity.x * dx + current.velocity.y * dy) / max(64, dx * dx + dy * dy)
    animate(to: target, velocity: speed, fromSharedEdge: fromSharedEdge)
    #if DEBUG
      onDevStateChange?()
    #endif
  }

  #if DEBUG
    func devWindowSnapshotState() -> (
      presentation: DevSessionSnapshot.Presentation, frame: CGRect, isEnlarged: Bool, hasCustomSize: Bool
    ) {
      let currentPresentation: DevSessionSnapshot.Presentation
      if !panel.isVisible {
        currentPresentation = .hidden
      } else {
        switch presentation {
        case .window: currentPresentation = .window
        case .notch: currentPresentation = .notch
        case .sticky: currentPresentation = .sticky
        }
      }
      let frame =
        expanded
        ? destination
        : place.frame(
          minimal: ui.store.minimal, files: ui.store.showingFiles,
          sidebar: ui.store.sidebarWidth, drawer: ui.store.drawerWidth, on: active)
      return (currentPresentation, frame, place.isEnlarged, place.chosen != nil)
    }

    func applyDevWindowSnapshot(_ snapshot: DevSessionSnapshot) {
      if let savedFrame = snapshot.windowFrame?.cgRect {
        if let display = MagneticSnapEngine.screen(
          at: CGPoint(x: savedFrame.midX, y: savedFrame.midY), on: screens)
        {
          active = display
        }
        place.restoreDevFrame(
          savedFrame, isEnlarged: snapshot.isEnlarged, hasCustomSize: snapshot.hasCustomSize)
      }
      devInitiallyHidden = false
      switch snapshot.presentation {
      case .window:
        presentation = .window
        panel.acceptsKeyboard = true
        ui.store.didLeaveNotch()
        finish(expandedPose())
      case .notch:
        presentation = .notch
        panel.acceptsKeyboard = false
        ui.store.didEnterNotch()
        finish(foldedPose())
      case .sticky:
        presentation = .sticky
        panel.acceptsKeyboard = true
        ui.store.didLeaveNotch(inPanel: true)
        var next = moor()
        next.opened = next.rect
        berth = next
        opened = ProcessInfo.processInfo.systemUptime
        finish(foldedPose())
        installOutsideClickMonitor()
      case .hidden:
        presentation = .window
        panel.acceptsKeyboard = false
        ui.store.setVisible(false)
        devInitiallyHidden = true
        finish(expandedPose())
      }
    }
  #endif

  @objc private func resignedKey(_ note: Notification) {
    if stretch != nil { endStretch() }
    if dividerDrag != nil {
      endDividerDrag()
    } else {
      clearHoveredDivider()
    }
    ui.resignKey()
    guard sticky, panel.attachedSheet == nil else { return }
    guard Self.isSettling(since: opened, at: ProcessInfo.processInfo.systemUptime) else {
      collapse()
      return
    }
    Task { [weak self] in
      await Task.yield()
      guard let self, sticky, panel.isVisible, panel.attachedSheet == nil else { return }
      if let next = keyWindow() {
        if next !== panel { collapse() }
      } else {
        panel.makeKeyAndOrderFront(nil)
      }
    }
  }

  private func updateFocus(from old: CompanionOverlay?, to next: CompanionOverlay?) {
    if next != nil { clearHoveredDivider() }
    if old == nil {
      previousResponder = panel.firstResponder as? NSView
      if let editor = panel.firstResponder as? NSTextView, editor.isFieldEditor {
        previousResponder = editor.delegate as? NSView
      }
    }
    guard next == nil, let previousResponder else { return }
    let departing = panel.firstResponder
    self.previousResponder = nil
    Task { @MainActor [weak self, weak previousResponder, weak departing] in
      await Task.yield()
      guard let self, let previousResponder, previousResponder.window === panel,
        expanded || sticky, panel.isKeyWindow, ui.overlay == nil,
        panel.firstResponder === departing || panel.firstResponder === panel || panel.firstResponder == nil
      else { return }
      panel.makeFirstResponder(previousResponder)
    }
  }

  private func handle(_ event: NSEvent) -> Bool {
    if stretches(event) { return true }
    if dividers(event) { return true }
    // A click or Tab says where the user wants the keyboard. Typing doesn't, so it keeps a request.
    if event.type == .leftMouseDown || event.type == .rightMouseDown
      || (event.type == .keyDown && event.keyCode == ShellKeyCode.tab)
    {
      ui.cancelComposerFocus()
    }
    if event.type == .leftMouseDown {
      press = (dragLocation(), mediaTime())
    } else if event.type == .leftMouseUp {
      endDrag()
      press = nil
    } else if event.type == .leftMouseDragged, drag != nil {
      // Keep sampling when the panel stops moving or the originating SwiftUI view changes form.
      trackDrag()
    }
    let local = CGPoint(x: event.locationInWindow.x, y: panel.frame.height - event.locationInWindow.y)
    if let row = ui.rowDrag {
      if event.type == .leftMouseDragged { row.move(local.y) }
      if event.type == .leftMouseUp { row.drop() }
    }
    // A click beside the visible shapes reaches the panel only where the system does not pass it on.
    if sticky, event.type == .leftMouseDown || event.type == .rightMouseDown {
      if !state.sample.pose.contains(local, in: state.sample.canvas) {
        collapse()
        return true
      }
      if animation == nil {
        let origin = state.sample.pose.local(in: state.sample.canvas).origin
        let inSticky = CGPoint(x: local.x - origin.x, y: local.y - origin.y)
        let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        ui.dismissOutside(inSticky, secondary: secondary)
      }
      return false
    }
    if sticky, event.type == .keyDown {
      let composing = (panel.firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
      if ui.routeKey(event, composing: composing) { return true }
      if event.keyCode == ShellKeyCode.escape, !composing {
        // A program in a terminal needs Escape itself once the person has clicked into it.
        if ui.store.showsTerminal, ui.store.session.terminal.controlling { return false }
        if let dismiss = ui.closeMenu {
          ui.closeMenu = nil
          dismiss()
        } else {
          collapse()
        }
        return true
      }
      return false
    }
    guard expanded else { return false }
    if event.type == .keyDown {
      let composing = (panel.firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
      return ui.routeKey(event, composing: composing)
    }
    guard animation == nil, event.type == .rightMouseDown || event.type == .leftMouseDown else {
      return false
    }
    let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
    ui.dismissOutside(local, secondary: secondary)
    guard secondary, !ui.hasPresentation else { return false }
    if let row = ui.sidebarTargets.first(where: { $0.value.contains(local) }) {
      ui.show(.context(row.key, local))
      return true
    }
    if let place = ui.fileMenu(at: local) {
      ui.show(.fileMenu(place))
      return true
    }
    return false
  }
}
