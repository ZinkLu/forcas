import AppKit
import ForcasChatUI
import SwiftUI

/// The windows beside the companion, one for each thing that is previewed.
@MainActor
final class PreviewWindows {
  /// Where the companion is on screen.
  var companion: @MainActor () -> CGRect? = { nil }
  var report: @MainActor (String) -> Void = { _ in }
  private(set) var windows: [PreviewItem.Key: PreviewWindow] = [:]
  private let defaults: UserDefaults
  private let root: URL
  private let present: @MainActor (PreviewWindow) -> Void
  private let openFile: @MainActor (URL) -> Void
  private static let frameKey = "preview.frame"

  init(
    defaults: UserDefaults = .standard,
    root: URL = FileManager.default.temporaryDirectory.appending(path: "ai.forcas.app/Previews"),
    present: @escaping @MainActor (PreviewWindow) -> Void = PreviewWindows.bringForward,
    openFile: @escaping @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
  ) {
    self.defaults = defaults
    self.root = root
    self.present = present
    self.openFile = openFile
  }

  /// The same thing again brings its window forward and reads it again.
  func open(_ item: PreviewItem) {
    if let window = windows[item.key] {
      window.title = item.title
      window.model.show(item)
      present(window)
      return
    }
    let model = PreviewModel(item, root: root, open: openFile) { [weak self] in self?.report($0) }
    let window = PreviewWindow(model: model, frame: nextFrame())
    window.onClose = { [weak self, weak window] in
      guard let self else { return }
      if let window, !window.model.isFullScreen {
        defaults.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
      }
      windows[item.key] = nil
    }
    windows[item.key] = window
    model.load()
    present(window)
  }

  func closeAll() {
    for window in Array(windows.values) { window.close() }
  }

  static func bringForward(_ window: PreviewWindow) {
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  private func nextFrame() -> CGRect {
    let saved = defaults.string(forKey: Self.frameKey).map { NSRectFromString($0) }
    return Self.frame(
      saved: saved, beside: companion(), on: NSScreen.screens.map(\.visibleFrame),
      taken: windows.values.map(\.frame.origin))
  }

  /// The last place, as long as its bar is still on a screen. Otherwise beside the companion when there is
  /// room, and in the middle when there is none.
  static func frame(
    saved: CGRect?, beside companion: CGRect?, on screens: [CGRect], taken: [CGPoint] = []
  ) -> CGRect {
    var frame = CGRect(origin: .zero, size: PreviewWindow.size)
    if let saved, saved.width >= PreviewWindow.minimum.width, saved.height >= PreviewWindow.minimum.height,
      screens.contains(where: { $0.contains(CGPoint(x: saved.midX, y: saved.maxY - 22)) })
    {
      frame = saved
    } else if let screen = screens.first(where: { companion?.intersects($0) == true }) ?? screens.first {
      frame.size.width = min(frame.width, screen.width)
      frame.size.height = min(frame.height, screen.height)
      frame.origin.x = screen.midX - frame.width / 2
      frame.origin.y = screen.midY - frame.height / 2
      if let companion {
        let right = companion.maxX + 16
        let left = companion.minX - 16 - frame.width
        if right + frame.width <= screen.maxX {
          frame.origin.x = right
        } else if left >= screen.minX {
          frame.origin.x = left
        }
        frame.origin.y = max(screen.minY, min(screen.maxY, companion.maxY) - frame.height)
      }
    }
    for _ in taken where taken.contains(frame.origin) { frame = frame.offsetBy(dx: 24, dy: -24) }
    return frame
  }
}

/// A window of its own, never a sheet of the chat. Only this one can fill the screen.
// elyx: screens/preview-window.elyx#previewWindow
final class PreviewWindow: NSWindow, NSWindowDelegate {
  static let size = CGSize(width: 960, height: 680)
  static let minimum = CGSize(width: 480, height: 320)

  let model: PreviewModel
  var onClose: (@MainActor () -> Void)?

  init(model: PreviewModel, frame: CGRect) {
    self.model = model
    super.init(
      contentRect: frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isRestorable = false
    title = model.item.title
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      standardWindowButton(button)?.isHidden = true
    }
    tabbingMode = .disallowed
    collectionBehavior = [.fullScreenPrimary]
    // The companion floats. A normal window would open behind it.
    level = .floating
    minSize = Self.minimum
    delegate = self
    let scene = PreviewScene(
      model: model,
      actions: .init(
        close: { [weak self] in self?.performClose(nil) },
        minimize: { [weak self] in self?.miniaturize(nil) },
        fullScreen: { [weak self] in self?.toggleFullScreen(nil) }))
    let host = NSHostingView(rootView: scene)
    host.sizingOptions = []
    host.safeAreaRegions = []
    contentView = host
    setFrame(frame, display: false)
  }

  /// AppKit would press its own button, which is hidden.
  override func performClose(_ sender: Any?) { close() }

  override func close() {
    let done = onClose
    onClose = nil
    super.close()
    model.close()
    done?()
    // The button that closed the window is still handling its click. After that the page goes too.
    Task { self.contentView = nil }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if routeFind(event) { return true }
    let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if event.type == .keyDown, modifiers == .command, event.charactersIgnoringModifiers == "r" {
      model.load()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func sendEvent(_ event: NSEvent) {
    if routeFind(event) { return }
    // The page has the keyboard, so Escape has to be taken before it.
    if event.type == .keyDown, event.keyCode == ShellKeyCode.escape, model.isFullScreen,
      (firstResponder as? any NSTextInputClient)?.hasMarkedText() != true
    {
      toggleFullScreen(nil)
      return
    }
    super.sendEvent(event)
  }

  private func routeFind(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, (firstResponder as? any NSTextInputClient)?.hasMarkedText() != true
    else { return false }
    if event.keyCode == ShellKeyCode.escape, model.find.isOpen {
      model.find.close()
      return true
    }
    return model.find.shortcut(event, canOpen: model.canFind)
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    level = .normal
    model.isFullScreen = true
  }

  func windowDidExitFullScreen(_ notification: Notification) { leftFullScreen() }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) { leftFullScreen() }

  private func leftFullScreen() {
    level = .floating
    model.isFullScreen = false
  }

  /// The menu bar would cover the window's own bar, which comes back at the same edge.
  func window(
    _ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions
  ) -> NSApplication.PresentationOptions {
    [.fullScreen, .hideDock, .hideMenuBar]
  }
}

struct PreviewActions {
  let close: @MainActor () -> Void
  let minimize: @MainActor () -> Void
  let fullScreen: @MainActor () -> Void
}

private struct PreviewScene: View {
  let model: PreviewModel
  let actions: PreviewActions
  @State private var showsBar = true
  @State private var isOverBar = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let isHidden = model.isFullScreen && !showsBar && !model.find.isOpen
    ZStack(alignment: .top) {
      PreviewStage(model: model)
        .environment(\.paneFind, model.find)
        .padding(.top, model.isFullScreen && !model.find.isOpen ? 0 : CompanionLayout.header)
      if model.isFullScreen {
        Color.clear.contentShape(Rectangle()).frame(height: 4)
          .onHover { if $0 { showsBar = true } }
      }
      PreviewBar(model: model, actions: actions)
        .offset(y: isHidden ? -CompanionLayout.header : 0)
        .onHover { inside in
          isOverBar = inside
          if !inside, model.isFullScreen { showsBar = false }
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity).background(glass.sheet).clipped()
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHidden)
    .task(id: model.isFullScreen) {
      showsBar = true
      guard model.isFullScreen else { return }
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      if !isOverBar { showsBar = false }
    }
  }
}

// elyx: screens/preview-window.elyx#previewBar
struct PreviewBar: View {
  let model: PreviewModel
  let actions: PreviewActions
  @State private var isOverLights = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 16) {
      if model.find.isOpen {
        lights
        name.frame(maxWidth: .infinity, alignment: .leading)
        PaneFindBar(find: model.find)
      } else {
        lights.frame(maxWidth: .infinity, alignment: .leading)
        name.layoutPriority(1)
        capsule.fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .padding(.horizontal, 12).frame(height: CompanionLayout.header)
    .background(PreviewDrag()).background(glass.sheet)
    .overlay(alignment: .bottom) {
      Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline)
        .opacity(model.isFullScreen ? 1 : 0).allowsHitTesting(false)
    }
  }

  private var lights: some View {
    HStack(spacing: 0) {
      TrafficLight(
        color: glass.chromeTrafficRed, label: "Close", icon: "x-close", help: "Close ⌘W",
        showsIcon: isOverLights, action: actions.close)
      TrafficLight(
        color: glass.chromeTrafficYellow, label: "Minimize", icon: "minus", showsIcon: isOverLights,
        action: actions.minimize)
      TrafficLight(
        color: glass.chromeTrafficGreen,
        label: model.isFullScreen ? "Exit Full Screen" : "Enter Full Screen", icon: "move-diagonal",
        showsIcon: isOverLights, action: actions.fullScreen)
    }.onHover { isOverLights = $0 }
  }

  private var name: some View {
    HStack(spacing: 8) {
      Glyph("chart").foregroundStyle(glass.secondary)
      Text(verbatim: model.item.title).font(CompanionType.label.medium).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.middle)
      Text(verbatim: model.item.kind).font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        .fixedSize()
    }.allowsHitTesting(false)
  }

  private var capsule: some View {
    HStack(spacing: 0) {
      if model.canFind {
        HeaderAction(label: "Find ⌘F", icon: "search", action: model.find.open)
      }
      HeaderAction(label: "Refresh ⌘R", icon: "refresh", action: model.load)
      HeaderAction(label: "Open in Browser", icon: "external-open") {
        model.openInBrowser(isDark: glass.dark)
      }.disabled(model.html(isDark: glass.dark) == nil)
    }.headerCapsule()
  }
}

/// The empty parts of the bar move the window, and a double click zooms it.
private struct PreviewDrag: NSViewRepresentable {
  final class Handle: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
  }

  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ view: Handle, context: Context) {}
}

private struct PreviewStage: View {
  let model: PreviewModel
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Group {
      switch model.phase {
      case .loading: loading
      case .shown(let content):
        PreviewSurface(content, callbacks: model.item.callbacks).id(identity(of: content))
      case .file(let document): MediaSurface(document: document) { nil }
      case .missing:
        PreviewNotice(icon: "file", title: "File not found", detail: "It’s no longer in this session.")
      case .tooLarge(let html): tooLarge(html)
      case .failed:
        PreviewNotice(
          icon: "alert-circle", title: "Couldn’t load the preview",
          detail: "Check the connection to \(model.item.host).", button: "Retry", action: model.load)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// A page changes in place, so the old one stays until the new one is drawn. Pictures begin again.
  private func identity(of content: PreviewContent) -> Int {
    if case .pictures = content { model.revision } else { 0 }
  }

  // elyx: screens/preview-window.elyx#previewLoading
  private var loading: some View {
    VStack(spacing: 16) {
      LoadingLine(label: "Loading preview", height: 4).frame(width: 160)
      Text("Loading preview").font(CompanionType.label.regular).foregroundStyle(glass.secondary)
    }.padding(.bottom, CompanionLayout.header)
  }

  /// Orca sends nothing of a page that is too large, so a browser can only open one that came as a file.
  private func tooLarge(_ html: String?) -> some View {
    PreviewNotice(
      icon: "alert-circle", title: "Too large to preview", detail: "Pages open here up to 512 KiB.",
      button: html == nil ? "Open in Orca" : "Open in Browser"
    ) {
      if html == nil { model.item.callbacks.openOrca() } else { model.openInBrowser(isDark: glass.dark) }
    }
  }
}

// elyx: screens/preview-window.elyx#previewFailed
private struct PreviewNotice: View {
  let icon: String
  let title: String
  let detail: String
  var button: String?
  var action: () -> Void = {}
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 16) {
      VStack(spacing: 8) {
        Glyph(icon).foregroundStyle(glass.secondary)
        Text(verbatim: title).font(CompanionType.label.medium).foregroundStyle(glass.primary)
        Text(verbatim: detail).font(CompanionType.label.regular).foregroundStyle(glass.secondary)
      }.multilineTextAlignment(.center)
      if let button { PillButton(button, action: action) }
    }.padding(.horizontal, 24).padding(.bottom, CompanionLayout.header)
  }
}
