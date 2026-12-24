import AppKit
import QuartzCore
import SwiftUI

extension EnvironmentValues {
  @Entry var canvasPagePool: CanvasPagePool?
}

/// Keeps a bounded LRU of live chat pages in one persistent, window-resident stack view.
///
/// Cached `WKWebView`s are never moved between superviews, never removed from the window, never
/// `isHidden`, and never resized on session switches. Inactive pages differ only by `alphaValue` and
/// an explicit `background` JS pause, so WebKit never tears down or reallocates their IOSurface backing.
@MainActor
final class CanvasPagePool {
  static let shared = CanvasPagePool()
  static let defaultCapacity = 7

  private let capacity: Int
  let stackView = CanvasPoolStackView()
  private weak var activeSlot: CanvasSlotView?
  private var activeEntry: CanvasPageEntry?
  private var entries: [String: CanvasPageEntry] = [:]
  private var clock: UInt64 = 0
  private weak var lastWindow: NSWindow?
  /// Lives inside `window.contentView` (never removed while the window lives) at an off-screen origin,
  /// with `isHidden == false` and a constant size. Holds the stack only while no chat slot is mounted.
  private let parkingHost = NSView(frame: .zero)

  init(capacity: Int = CanvasPagePool.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  /// Returns the existing page for `key` or creates one. Idempotent within a turn, so evaluating a
  /// SwiftUI `body` twice never builds two web views for the same chat.
  func entry(forKey key: String) -> CanvasPageEntry {
    clock &+= 1
    if let existing = entries[key] {
      existing.lastUsed = clock
      return existing
    }
    evictIfNeeded()
    let screen = CanvasScreen()
    let bridge = CanvasBridge(screen: screen)
    bridge.externalAlphaControl = true
    let view = bridge.makeView()
    view.autoresizingMask = []
    view.alphaValue = 0
    view.isHidden = false
    let created = CanvasPageEntry(key: key, screen: screen, bridge: bridge, webView: view)
    bridge.onReveal = { [weak self, weak created] in
      guard let self, let created else { return }
      self.handleReveal(of: created)
    }
    created.lastUsed = clock
    entries[key] = created
    // Permanent child of the pool stack from creation until eviction.
    stackView.addSubview(view)
    fitViews()
    bridge.setBackgrounded(true)
    return created
  }

  /// Shows `entry` inside `slot` and updates its bridge. Session-to-session switches reuse the same
  /// mounted slot, so cached pages switch immediately in place without leaving the window.
  func display(
    _ entry: CanvasPageEntry, in slot: CanvasSlotView, update: CanvasBridge.Update, reduceMotion _: Bool
  ) {
    let wasHostedHere = activeSlot === slot && stackView.superview === slot
    let targetChanged = activeEntry !== entry
    if let window = slot.window { lastWindow = window }

    slot.pool = self
    slot.entry = entry
    if stackView.superview !== slot {
      slot.addSubview(stackView)
    }
    stackView.autoresizingMask = [.width, .height]
    if slot.bounds.width > 1, slot.bounds.height > 1, stackView.frame != slot.bounds {
      stackView.frame = slot.bounds
    }
    fitViews()

    activeSlot = slot
    activeEntry = entry
    stackView.activeWebView = entry.webView
    stackView.isInteractive = true
    clock &+= 1
    entry.lastUsed = clock

    for item in entries.values where item !== entry {
      item.bridge.setBackgrounded(true)
    }
    entry.bridge.setBackgrounded(false)
    entry.bridge.show(update)

    // Avoid touching layer opacity on ordinary streaming re-renders of the same target.
    guard !wasHostedHere || targetChanged else { return }
    applyOpacities()
  }

  /// Unmounts a slot. Before the slot leaves its window (or when SwiftUI dismantles it), the pool stack
  /// moves into an off-screen-origin container inside the same window so no WebView detaches from it.
  func unhostSlot(_ slot: CanvasSlotView, window hint: NSWindow? = nil) {
    let ownsStack = stackView.superview === slot
    if slot.entry != nil { slot.entry = nil }
    if activeSlot === slot {
      activeSlot = nil
      activeEntry = nil
      stackView.activeWebView = nil
      stackView.isInteractive = false
    }
    guard activeSlot == nil else { return }
    for item in entries.values where !item.bridge.isBackgrounded {
      item.bridge.setBackgrounded(true)
    }
    if ownsStack { parkStackInWindow(window: slot.window ?? hint ?? lastWindow) }
    applyOpacities()
  }

  private func parkStackInWindow(window: NSWindow?) {
    guard let window, let content = window.contentView else {
      stackView.removeFromSuperview()
      return
    }
    lastWindow = window
    let size =
      stackView.bounds.width > 1 && stackView.bounds.height > 1
      ? stackView.bounds.size : CGSize(width: 960, height: 720)
    // Negative X lies entirely outside window bounds: nothing paints on screen even mid-composite,
    // yet every view stays non-hidden with an unchanged frame size inside the visible window.
    parkingHost.autoresizingMask = []
    parkingHost.frame = NSRect(x: -(size.width + 400), y: 0, width: size.width, height: size.height)
    if parkingHost.superview !== content {
      content.addSubview(parkingHost)
    }
    if stackView.superview !== parkingHost {
      parkingHost.addSubview(stackView)
    }
    stackView.autoresizingMask = []
    stackView.frame = NSRect(origin: .zero, size: size)
    fitViews()
  }

  private func fitViews() {
    guard stackView.bounds.width > 1, stackView.bounds.height > 1 else { return }
    for view in stackView.subviews where view.frame != stackView.bounds {
      view.frame = stackView.bounds
    }
  }

  private func handleReveal(of entry: CanvasPageEntry) {
    guard activeEntry === entry, activeSlot != nil else {
      // Revealed in background: keep opacity 0. Next switch to it treats it as revealed and instant.
      applyOpacities()
      return
    }
    applyOpacities()
  }

  /// Cuts directly to the active revealed page in one disabled-actions transaction so cached page
  /// switches have zero fade-out/fade-in and never expose a blank frame.
  private func applyOpacities() {
    let isMounted = activeSlot != nil && stackView.superview === activeSlot

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for item in entries.values {
      let target: Float = isMounted && item === activeEntry && item.screen.isRevealed ? 1 : 0
      let view = item.webView
      view.layer?.removeAnimation(forKey: "opacity")
      view.alphaValue = CGFloat(target)
      view.layer?.opacity = target
    }
    CATransaction.commit()
  }

  private func evictIfNeeded() {
    while entries.count >= capacity {
      // Never evict a page that is currently the active foreground one.
      guard let victim = entries.values.filter({ $0 !== activeEntry }).min(by: { $0.lastUsed < $1.lastUsed })
      else { return }
      evict(victim)
    }
  }

  /// Evicts and tears down every page in this pool. Used by short-lived preview windows on close.
  func evictAll() {
    let all = Array(entries.values)
    activeSlot = nil
    activeEntry = nil
    stackView.activeWebView = nil
    stackView.isInteractive = false
    for entry in all { evict(entry) }
    stackView.removeFromSuperview()
    parkingHost.removeFromSuperview()
  }

  private func evict(_ entry: CanvasPageEntry) {
    entries.removeValue(forKey: entry.key)
    entry.webView.layer?.removeAnimation(forKey: "opacity")
    entry.webView.removeFromSuperview()
    entry.bridge.dismantle(entry.webView)
  }
}

@MainActor
final class CanvasPageEntry {
  let key: String
  let screen: CanvasScreen
  let bridge: CanvasBridge
  let webView: CanvasWebView
  var lastUsed: UInt64 = 0

  init(key: String, screen: CanvasScreen, bridge: CanvasBridge, webView: CanvasWebView) {
    self.key = key
    self.screen = screen
    self.bridge = bridge
    self.webView = webView
  }
}

/// Holds every pooled WebView as a permanent sibling. Only `activeWebView` can receive hits, so
/// inactive cached pages never swallow clicks meant for the active chat.
@MainActor
final class CanvasPoolStackView: NSView {
  var activeWebView: NSView?
  var isInteractive = false

  override func layout() {
    super.layout()
    guard bounds.width > 1, bounds.height > 1 else { return }
    for view in subviews where view.frame != bounds {
      view.frame = bounds
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard isInteractive, let target = activeWebView, !target.isHidden else { return nil }
    let local = target.convert(point, from: superview)
    guard target.bounds.contains(local) else { return nil }
    return target.hitTest(point)
  }
}

/// The AppKit container `NSViewRepresentable` puts in the SwiftUI tree below the composer and header.
/// It never owns WebViews directly; it hosts the pool's single stack view.
@MainActor
final class CanvasSlotView: NSView {
  var entry: CanvasPageEntry?
  weak var pool: CanvasPagePool?

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil, let pool, pool.stackView.superview === self {
      pool.unhostSlot(self, window: window)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func layout() {
    super.layout()
    guard let stack = pool?.stackView, stack.superview === self else { return }
    guard bounds.width > 1, bounds.height > 1, stack.frame != bounds else { return }
    stack.frame = bounds
  }
}
