import AppKit
import Combine
import ForcasCore
import OrcaProtocol
import QuartzCore
import SwiftUI

extension NSScreen {
  var displayGeometry: DisplayGeometry {
    .init(
      frame: frame, visible: visibleFrame, scale: backingScaleFactor, safeTop: safeAreaInsets.top,
      leftArea: auxiliaryTopLeftArea, rightArea: auxiliaryTopRightArea)
  }
}

enum IslandPresentation {
  case notch, sticky, window
  var tappingNotch: Self {
    switch self {
    case .notch: .sticky
    case .sticky: .notch
    case .window: .window
    }
  }
}

/// All motion here uses global screen coordinates. A display link is active only for the
/// spring, and each frame updates the visible content inside an already expanded NSPanel.
@MainActor
final class IslandWindowController: NSObject {
  struct Drag {
    let start: CGPoint
    let initial: IslandPose
    let docked: Bool
    var last: CGPoint
    var time: CFTimeInterval
    var velocity: CGPoint = .zero
    var sample: IslandDragSample?
    var display: DisplayGeometry
  }

  let ui: CompanionUI
  let state: CanvasState
  let panel: IslandPanel
  let host: IslandHost
  private var active: DisplayGeometry
  private var place = WindowPlace()
  private var link: CADisplayLink?
  private var animation: IslandTransition?
  private var transitionSignpost: ForcasSignposts.Interval?
  private var drag: Drag?
  private var press: (point: CGPoint, time: CFTimeInterval)?
  private weak var previousResponder: NSView?
  private var observers = Set<AnyCancellable>()
  private var reflow: Task<Void, Never>?
  private var presentation = IslandPresentation.window
  var expanded: Bool { presentation == .window }
  var sticky: Bool { presentation == .sticky }
  private var outsideClick: Any?
  private var profile: IndicatorProfile { IndicatorProfile(ui.store) }
  private var rect: CGRect { state.sample.pose.frame }
  private var screens: [DisplayGeometry] { NSScreen.screens.map(\.displayGeometry) }
  private var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  init?(ui: CompanionUI) {
    guard let display = (NSScreen.main ?? NSScreen.screens.first)?.displayGeometry else { return nil }
    self.ui = ui
    active = display
    let frame = place.frame(minimal: ui.store.minimal, files: ui.store.showingFiles, on: display)
    state = CanvasState(.expanded(frame, layout: ui.companion))
    panel = IslandPanel(rect: frame)
    host = IslandHost(rootView: PanelCanvas(state: state, files: ui.store.files, ui: ui))
    super.init()
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    host.frame = CGRect(origin: .zero, size: frame.size)
    panel.contentView = host
    panel.route = { [weak self] event in self?.handle(event) ?? false }
    ui.previews.companion = { [weak self] in self?.rect }
    ui.onClose = { [weak self] in self?.hide() }
    ui.onMinimize = { [weak self] in self?.collapse() }
    ui.onZoom = { [weak self] in self?.zoom() }
    ui.onSticky = { [weak self] in self?.toggleSticky() }
    ui.onExpand = { [weak self] in self?.expand() }
    ui.onToggle = { [weak self] in self?.toggle() }
    ui.onResize = { [weak self] in self?.resize() }
    ui.onDrag = { [weak self] in self?.trackDrag() }
    ui.onRelease = { [weak self] in self?.endDrag() }
    ui.onOverlayChange = { [weak self] old, next in self?.updateFocus(from: old, to: next) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: panel)
    ui.store.$snapshot.removeDuplicates().map { _ in () }
      .merge(
        with: ui.store.subscriptions.objectWillChange, ui.store.$minimal.map { _ in () },
        ui.store.$showingFiles.map { _ in () }
      )
      .sink { [weak self] in self?.scheduleReflow() }.store(in: &observers)
    NotificationCenter.default.addObserver(
      self, selector: #selector(topologyChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(topologyChanged),
      name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(systemWillSleep),
      name: NSWorkspace.willSleepNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(systemDidWake),
      name: NSWorkspace.didWakeNotification, object: nil)
  }

  func start() {
    ui.store.start()
    panel.makeKeyAndOrderFront(nil)
  }
  func stop() {
    leaveSticky()
    link?.invalidate()
    link = nil
    if let interval = transitionSignpost {
      ForcasSignposts.end(interval)
      transitionSignpost = nil
    }
    observers.removeAll()
    reflow?.cancel()
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    panel.route = nil
    ui.previews.closeAll()
    panel.orderOut(nil)
    ui.store.stop()
  }
  func toggle() {
    if panel.isVisible && expanded { collapse() } else { expand() }
  }
  func expand() {
    let changed = !expanded || !panel.isVisible
    drag = nil
    leaveSticky()
    presentation = .window
    panel.acceptsKeyboard = true
    ui.store.setVisible(true)
    if changed { animate(to: expandedPose()) }
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate()
    // Arriving at a writable chat puts the keyboard in its composer, unless something else holds it.
    if changed { ui.requestComposerFocus() }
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
    ui.store.setVisible(true)
    if ui.store.selection?.session == nil, ui.store.files.document == nil,
      let target = ui.store.snapshot.recentChat
    {
      ui.select(target)
    }
    animate(to: indicatorPose())
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate()
    outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .otherMouseDown
    ]) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.sticky else { return }
        self.collapse()
      }
    }
  }

  private func leaveSticky() {
    if sticky { presentation = .notch }
    if let outsideClick {
      NSEvent.removeMonitor(outsideClick)
      self.outsideClick = nil
    }
  }

  func collapse() {
    guard expanded || sticky else { return }
    drag = nil
    ui.show(nil)
    ui.cancelComposerFocus()
    if expanded { place.keep(destination) }
    leaveSticky()
    presentation = .notch
    releaseKeyboard()
    ui.store.setVisible(false)
    animate(to: indicatorPose())
  }
  /// The indicator never takes typing. `resignKey()` is only AppKit's notification hook and
  /// leaves the panel key, so keystrokes would still reach a hidden composer, terminal or
  /// editor. Drop the first responder and give activation back to the app the user came from.
  private func releaseKeyboard() {
    panel.acceptsKeyboard = false
    panel.makeFirstResponder(nil)
    if NSApp.isActive { NSApp.deactivate() }
  }
  func hide() {
    drag = nil
    ui.show(nil)
    ui.cancelComposerFocus()
    if expanded { place.keep(destination) }
    leaveSticky()
    panel.orderOut(nil)
    ui.store.setVisible(false)
    if let target = animation?.destination { finish(target) }
  }
  /// Where the window stands, or where it is on its way to.
  private var destination: CGRect { animation?.destination.frame ?? rect }

  /// The green button. The window never becomes a full screen Space of its own.
  private func zoom() {
    guard expanded, drag == nil else { return }
    ui.show(nil)
    place.zoom(from: destination)
    animate(to: expandedPose(), spring: .zoom)
  }

  /// The columns are laid out for the size that the window gets.
  private func expandedPose() -> IslandPose {
    let frame = place.frame(minimal: ui.store.minimal, files: ui.store.showingFiles, on: active)
    let size = place.isEnlarged ? frame.size : nil
    if ui.enlarged != size { ui.enlarged = size }
    return .expanded(frame, layout: ui.companion)
  }

  private func indicatorPose() -> IslandPose {
    let notch = profile.rect(on: active)
    return .indicator(notch, sticky: sticky ? active.stickyChat(below: notch) : nil)
  }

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
    guard panel.isVisible, drag == nil else { return }
    let target = expanded ? expandedPose() : indicatorPose()
    guard animation?.destination != target, animation != nil || state.sample.pose != target else { return }
    animate(to: target)
  }

  @objc private func systemWillSleep(_ note: Notification) {
    if expanded || sticky { ui.store.setVisible(false) }
  }

  @objc private func systemDidWake(_ note: Notification) {
    ui.store.systemDidWake()
    if (expanded || sticky) && panel.isVisible { ui.store.setVisible(true) }
  }

  @objc private func topologyChanged(_ note: Notification) {
    guard let next = MagneticSnapEngine.screen(at: .init(x: rect.midX, y: rect.midY), on: screens) else {
      return
    }
    if drag != nil { drag = nil }
    if next.frame != active.frame { place.changeDisplay() }
    active = next
    // Screen removals must clamp immediately, before re-enabling pointer interaction.
    let target = expanded ? expandedPose() : indicatorPose()
    if !active.frame.intersects(rect) { finish(target) } else { resize() }
  }

  private func animate(to target: IslandPose, velocity: Double = 0, spring: IslandTransition.Spring? = nil) {
    let origin = state.sample.pose
    if target.companion == 0 { panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1) }
    if target == origin || !panel.isVisible {
      finish(target)
      return
    }
    let transition = IslandTransition(
      from: origin, to: target, began: CACurrentMediaTime(), velocity: velocity, display: active,
      spring: spring, reduced: isReduced)
    animation = transition
    if let previous = transitionSignpost { ForcasSignposts.end(previous) }
    transitionSignpost = ForcasSignposts.begin("panel.transition")
    present(
      .init(
        pose: transition.reduced ? target : origin, canvas: transition.canvas,
        opacity: transition.reduced ? 0 : 1, transition: true,
        includesCompanion: transition.includesCompanion))
    if link == nil {
      let clock = host.displayLink(target: self, selector: #selector(step(_:)))
      let maximum = Float(min(120, max(1, panel.screen?.maximumFramesPerSecond ?? 120)))
      clock.preferredFrameRateRange = CAFrameRateRange(
        minimum: min(60, maximum), maximum: maximum, preferred: maximum)
      clock.add(to: .main, forMode: .common)
      link = clock
    }
  }

  @objc private func step(_ clock: CADisplayLink) {
    guard let animation else {
      clock.invalidate()
      link = nil
      return
    }
    if let pose = animation.pose(at: clock.targetTimestamp) {
      state.sample = .init(
        pose: pose, canvas: animation.canvas,
        opacity: animation.reduced ? min(1, max(0, (clock.targetTimestamp - animation.began) / 0.16)) : 1,
        transition: true,
        includesCompanion: animation.includesCompanion)
    } else {
      finish(animation.destination)
    }
  }

  private func finish(_ destination: IslandPose) {
    link?.invalidate()
    link = nil
    animation = nil
    if let interval = transitionSignpost {
      ForcasSignposts.end(interval)
      transitionSignpost = nil
    }
    if destination.companion == 1 {
      panel.level = .floating
    } else {
      panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    }
    present(.init(pose: destination, canvas: destination.footprint))
    panel.invalidateShadow()
  }

  private func present(_ sample: CanvasState.Sample) {
    // Move the canvas and rebase its visible shape in a single AppKit transaction. No implicit
    // layer animation may lag behind the display link, including on a mid-flight reversal.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if panel.frame.size != sample.canvas.size {
      panel.setFrame(sample.canvas, display: false)
    } else if panel.frame.origin != sample.canvas.origin {
      panel.setFrameOrigin(sample.canvas.origin)
    }
    state.sample = sample
    host.layoutSubtreeIfNeeded()
  }

  private func trackDrag() {
    guard animation == nil, !sticky, press != nil else { return }
    let now = CACurrentMediaTime()
    let mouse = NSEvent.mouseLocation
    let screen = MagneticSnapEngine.screen(at: mouse, on: screens) ?? active
    let docked = !expanded
    let start = press?.point ?? mouse
    var current =
      drag
      ?? Drag(
        start: start, initial: state.sample.pose, docked: docked, last: start, time: press?.time ?? now,
        display: screen)
    if drag != nil && current.last == mouse { return }
    let duration = max(1.0 / 240, now - current.time)
    let filter = 1 - exp(-duration / 0.022)
    let vx = (mouse.x - current.last.x) / duration
    let vy = (mouse.y - current.last.y) / duration
    current.velocity = CGPoint(
      x: current.velocity.x + (vx - current.velocity.x) * filter,
      y: current.velocity.y + (vy - current.velocity.y) * filter)
    let sample = IslandDragSample(
      initial: current.initial, docked: current.docked, start: current.start, pointer: mouse,
      velocity: current.velocity, display: screen, profile: profile, reduceMotion: isReduced)
    if sample.detached && sample.target != nil && current.sample?.target == nil {
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    current.display = screen
    current.sample = sample
    current.last = mouse
    current.time = now
    drag = current
    let canvas =
      docked ? current.initial.frame.union(sample.pose.frame).insetBy(dx: -12, dy: -12) : sample.pose.frame
    present(.init(pose: sample.pose, canvas: canvas, pull: sample.attraction, moving: true))
  }

  private func endDrag() {
    guard let current = drag, let sample = current.sample else { return }
    drag = nil
    let changedScreen = active.frame != current.display.frame
    if changedScreen { place.changeDisplay() }
    active = current.display
    if sample.release == .openWindow {
      place.open(at: .init(x: current.last.x, y: current.last.y + 6))
      ui.store.prepareFullWindow()
      expand()
      return
    }
    let target: IslandPose
    if sample.release == .returnToNotch {
      if expanded {
        if !changedScreen { place.keep(current.initial.frame) }
        ui.show(nil)
        presentation = .notch
        releaseKeyboard()
        ui.store.setVisible(false)
      }
      target = indicatorPose()
    } else if expanded {
      let frame = active.constrained(sample.free)
      place.drop(at: .init(x: frame.midX, y: frame.maxY))
      target = expandedPose()
    } else {
      target = indicatorPose()
    }
    let dx = target.frame.midX - rect.midX
    let dy = target.frame.midY - rect.midY
    let speed = (current.velocity.x * dx + current.velocity.y * dy) / max(64, dx * dx + dy * dy)
    animate(to: target, velocity: speed)
  }

  @objc private func resignedKey(_ note: Notification) {
    ui.resignKey()
    if sticky { collapse() }
  }

  private func updateFocus(from old: CompanionOverlay?, to next: CompanionOverlay?) {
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
        expanded, panel.isKeyWindow, ui.overlay == nil,
        panel.firstResponder === departing || panel.firstResponder === panel || panel.firstResponder == nil
      else { return }
      panel.makeFirstResponder(previousResponder)
    }
  }

  private func handle(_ event: NSEvent) -> Bool {
    // A click or Tab says where the user wants the keyboard. Typing doesn't, so it keeps a request.
    if event.type == .leftMouseDown || event.type == .rightMouseDown
      || (event.type == .keyDown && event.keyCode == ShellKeyCode.tab)
    {
      ui.cancelComposerFocus()
    }
    if event.type == .leftMouseDown {
      press = (NSEvent.mouseLocation, CACurrentMediaTime())
    } else if event.type == .leftMouseUp {
      if drag != nil {
        trackDrag()
        endDrag()
      }
      press = nil
    } else if event.type == .leftMouseDragged, drag != nil {
      // Keep tracking even when the SwiftUI view that began the gesture changes form.
      trackDrag()
    }
    let local = CGPoint(x: event.locationInWindow.x, y: panel.frame.height - event.locationInWindow.y)
    if let row = ui.rowDrag {
      if event.type == .leftMouseDragged { row.move(local.y) }
      if event.type == .leftMouseUp { row.drop() }
    }
    if sticky, event.type == .keyDown, event.keyCode == ShellKeyCode.escape,
      (panel.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true
    {
      collapse()
      return true
    }
    guard expanded else { return false }
    if event.type == .keyDown {
      let composing = (panel.firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
      return ui.routeKey(event.keyCode, composing: composing)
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
