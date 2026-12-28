import AppKit
import ImageIO
import OrcaProtocol
import QuartzCore
import SwiftUI
import WebKit

/// The parts of the chat page that stand outside of it.
@MainActor @Observable
final class CanvasScreen {
  struct Lightbox: Identifiable {
    let id = UUID()
    let images: [OrcaChatImage]
    let index: Int
  }

  /// The reader has moved away from the newest message.
  var readingOffset: Double?
  var isAway: Bool { readingOffset != nil }
  /// The page has loaded, committed its rows and settled at its position without animation.
  /// Cached pages that already revealed stay revealed, so returning to one never shows a veil.
  var isRevealed = false
  var lightbox: Lightbox?
  @ObservationIgnored weak var bridge: CanvasBridge?
}

/// The bundled page. Nothing else is ever loaded into the canvas.
enum CanvasPage {
  /// Packaged apps have `Canvas/` in `Contents/Resources`, debug and test runs in the module's bundle.
  static let url: URL? = WebHost.resourceBundles(module: .module).lazy.compactMap {
    $0.url(forResource: "index", withExtension: "html", subdirectory: "Canvas")
  }.first?.standardizedFileURL

  /// Formulas come from `Render/`, next to `Canvas/`.
  static var folder: URL? { url?.deletingLastPathComponent().deletingLastPathComponent() }

  #if DEBUG
    static let devURLKey = "FORCAS_DEV_CANVAS_URL"

    /// Only loopback HTTP URLs (`http://127.0.0.1:<port>[/path]` or `http://localhost:<port>[/path]`)
    /// are permitted for the Vite HMR dev server. Anything else returns nil and falls back to the bundle.
    static func validatedDevURL(from raw: String?) -> URL? {
      guard let raw,
        !raw.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
      else { return nil }
      let trimmed = raw.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty,
        !trimmed.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
        var components = URLComponents(string: trimmed),
        components.scheme?.lowercased() == "http",
        components.user == nil, components.password == nil,
        components.query == nil, components.fragment == nil,
        let host = components.host?.lowercased(), host == "127.0.0.1" || host == "localhost",
        let port = components.port, (1...65_535).contains(port)
      else { return nil }
      if components.path.isEmpty { components.path = "/" }
      return components.url
    }

    static var devURL: URL? {
      validatedDevURL(from: ProcessInfo.processInfo.environment[devURLKey])
    }

    static func matchesDevOrigin(_ candidate: URL?, target: URL) -> Bool {
      guard let candidate,
        let lhs = URLComponents(url: candidate, resolvingAgainstBaseURL: true),
        let rhs = URLComponents(url: target, resolvingAgainstBaseURL: true)
      else { return false }
      return lhs.scheme?.lowercased() == "http"
        && lhs.host?.lowercased() == rhs.host?.lowercased()
        && lhs.port == rhs.port
        && lhs.user == nil && lhs.password == nil
    }
  #endif
}

final class CanvasWebView: WKWebView {
  /// The companion floats above other apps. WebKit would use up the first click to bring it forward, so
  /// a link would need two.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// WebKit offers to reload the page or to open pictures in windows. Only what fits text stays.
  private static let kept: Set<String> = [
    "WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierLookUp",
    "WKMenuItemIdentifierTranslate", "WKMenuItemIdentifierShareMenu", "WKMenuItemIdentifierSpeechMenu"
  ]

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    menu.items.removeAll { !Self.kept.contains($0.identifier?.rawValue ?? "") }
  }

  /// Trackpads and Magic Mice have precise deltas and keep WebKit's native scroll and inertia. Only a
  /// notched mouse (`hasPreciseScrollingDeltas == false`) takes the page's smooth-wheel animation, and
  /// it is consumed here so WebKit never dispatches a second native notch for it. Header/input wheels
  /// forwarded by `IslandHost` arrive here with the same window point and take the same path.
  override func scrollWheel(with event: NSEvent) {
    guard !event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
      !event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command)
    else {
      super.scrollWheel(with: event)
      return
    }
    let rawX = -event.scrollingDeltaX
    let rawY = -event.scrollingDeltaY
    guard rawX.isFinite, rawY.isFinite, !isHidden, window != nil else {
      super.scrollWheel(with: event)
      return
    }
    let dx = min(120, max(-120, rawX))
    let dy = min(120, max(-120, rawY))
    guard dx != 0 || dy != 0 else {
      super.scrollWheel(with: event)
      return
    }
    let local = convert(event.locationInWindow, from: nil)
    let x = local.x - bounds.minX
    let y = isFlipped ? local.y - bounds.minY : bounds.maxY - local.y
    let shift = event.modifierFlags.contains(.shift) ? "true" : "false"
    let args =
      "\(Self.jsNumber(dx)), \(Self.jsNumber(dy)), \(Self.jsNumber(x)), \(Self.jsNumber(y)), \(shift)"
    evaluateJavaScript("window.forcas?.wheel?.(\(args));", completionHandler: nil)
  }

  private static func jsNumber(_ value: CGFloat) -> String {
    guard value.isFinite else { return "0" }
    return String(Double(value))
  }

  /// WebKit has no public way to leave out the background of a `WKWebView`. This is the only place that
  /// uses the private one, and without it the page is only less transparent.
  func clearBackground() {
    guard responds(to: NSSelectorFromString("_setDrawsBackground:")) else { return }
    setValue(false, forKey: "drawsBackground")
  }
}

/// Keeps the page equal to the chat, and turns clicks in the page into the callbacks of the native list.
/// Rows go in and actions come out. Tokens, host addresses and paths stay on this side.
@MainActor
final class CanvasBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  struct Look: Equatable {
    var isDark = false
    var hasContrast = false
    var isSolid = false
    var isPaused = false
    var isCompact = false

    var op: JSONValue {
      [
        "op": "environment", "theme": .string(isDark ? "dark" : "light"), "contrast": .bool(hasContrast),
        "solid": .bool(isSolid), "paused": .bool(isPaused), "compact": .bool(isCompact)
      ]
    }
  }

  /// Safe area the floating header and bottom dock leave for the page, in points.
  struct Insets: Equatable {
    var top: Double = 0
    var bottom: Double = 0

    var op: JSONValue {
      ["op": "insets", "top": .double(top), "bottom": .double(bottom)]
    }
  }

  struct Update {
    /// Nil for a chat that has no id yet.
    let session: String?
    /// The history of this chat is here.
    let isLoaded: Bool
    let source: CanvasProjection.Source
    let look: Look
    let visuals: VisualPresenter
    let details: WorkerPanelPresenter
    var insets: Insets = .init()
  }

  private struct ItemKey: Equatable {
    let visit: UUID?
    let generation: Int
  }

  /// Text that arrives in between waits, so the page draws one larger piece instead of many small ones.
  static let pace = Duration.milliseconds(60)
  static let patience = Duration.milliseconds(300)

  let screen: CanvasScreen
  let findPage = WebFindPage(.canvas)
  /// When a pool owns visibility, `painted()` only marks the screen revealed and calls `onReveal`;
  /// the pool chooses when and how the page's opacity rises.
  var externalAlphaControl = false
  var onReveal: (@MainActor () -> Void)?
  private(set) weak var webView: CanvasWebView?
  private(set) var projection: CanvasProjection?
  /// The page has drawn this chat.
  private(set) var isPainted = false
  private var update: Update?
  private var memory = CanvasProjection.Memory()
  /// Stands for the chat in the page. The real id stays here.
  private(set) var token = UUID().uuidString
  private(set) var revision = 0
  /// Minimum `painted.rev` accepted to reveal the current navigation/reset; prevents stale frames from
  /// lifting the curtain early while still allowing newer streaming batches to reveal without starving.
  private(set) var minimumPaintedRevision: Int?
  /// What the page has. Nil until it was sent as a whole.
  private var sent: [CanvasRow]?
  private var sentLook: Look?
  private var sentInsets: Insets?
  private var sentOlder = false
  private var isReady = false
  private var isSending = false
  private var needsFlush = false
  private var immediateFlush = false
  private(set) var isBackgrounded = false
  private var failures = 0
  private var navigationEpoch = 0
  #if DEBUG
    private(set) var activeDevURL: URL?
  #endif
  private var lastSent = ContinuousClock.now - .seconds(1)
  private var timer: Task<Void, Never>?
  private var curtain: Task<Void, Never>?
  private var extra: [JSONValue] = []
  private enum OlderRead: Equatable {
    case idle
    case loading(UUID)
    case finished(failed: Bool, request: UUID? = nil)
  }

  private var olderRead = OlderRead.idle
  private var isMenuOpen = false
  private var reveal: String?
  private var offered: Set<String> = []
  private var readItems: [String: ItemKey] = [:]
  private var readOutputs: [String: OrcaChatItem] = [:]
  private var icons: [String: String] = [:]
  private var missingIcons: Set<String> = []
  private var sentIcons: Set<String> = []
  private var loadingIcons: Set<String> = []
  /// Pictures that the page asked for before the chat was connected.
  private var waitingImages: [(key: String, text: String?)] = []
  /// The page asks only once per diagram. Its debounce can expire while a cached chat is parked.
  private var parkedDiagrams: [CanvasAction] = []
  /// Pictures that a text names, by the keys of the page.
  private var linkedImages: [String: OrcaChatImage] = [:]

  #if DEBUG
    init(screen: CanvasScreen, devURL: URL? = CanvasPage.devURL) {
      self.screen = screen
      self.activeDevURL = devURL.flatMap { CanvasPage.validatedDevURL(from: $0.absoluteString) }
      super.init()
      screen.bridge = self
    }
  #else
    init(screen: CanvasScreen) {
      self.screen = screen
      super.init()
      screen.bridge = self
    }
  #endif

  private var callbacks: ChatCallbacks? { update?.source.callbacks }

  // MARK: - The view

  func makeView() -> CanvasWebView {
    let configuration = WebHost.makeConfiguration()
    findPage.install(in: configuration)
    configuration.userContentController.add(self, name: "canvas")
    let view = CanvasWebView(frame: .zero, configuration: configuration)
    webView = view
    view.navigationDelegate = self
    WebHost.configure(view)
    // Hidden until the page says its first rows are drawn and scrolled into place.
    view.alphaValue = 0
    view.clearBackground()
    // Files that are dropped on the chat belong to the composer.
    view.unregisterDraggedTypes()
    load()
    return view
  }

  private func load() {
    navigationEpoch &+= 1
    parkedDiagrams = []
    timer?.cancel()
    timer = nil
    curtain?.cancel()
    curtain = nil
    isReady = false
    isSending = false
    immediateFlush = false
    needsFlush = true
    isPainted = false
    minimumPaintedRevision = nil
    webView?.alphaValue = 0
    sent = nil
    sentLook = nil
    sentInsets = nil
    sentIcons = []
    if isBackgrounded { queueBackground(true) }
    if screen.isRevealed {
      Task { [weak self] in self?.screen.isRevealed = false }
    }
    #if DEBUG
      if let devURL = activeDevURL {
        var request = URLRequest(url: devURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        webView?.load(request)
        return
      }
    #endif
    guard let page = CanvasPage.url, let folder = CanvasPage.folder else { return }
    webView?.loadFileURL(page, allowingReadAccessTo: folder)
  }

  /// Final teardown, on LRU eviction or when a standalone bridge is done. Parking a page in the pool
  /// never calls this, so a cached WebView keeps its handlers, DOM and scroll position.
  func dismantle(_ view: CanvasWebView) {
    findPage.bind(nil)
    timer?.cancel()
    timer = nil
    curtain?.cancel()
    curtain = nil
    setMenu(open: false)
    navigationEpoch &+= 1
    token = ""
    view.stopLoading()
    view.configuration.userContentController.removeScriptMessageHandler(forName: "canvas")
    view.configuration.userContentController.removeAllScriptMessageHandlers()
    view.navigationDelegate = nil
    isReady = false
    isSending = false
    needsFlush = false
    immediateFlush = false
    isBackgrounded = false
    update = nil
    olderRead = .idle
    projection = nil
    sent = nil
    sentLook = nil
    sentInsets = nil
    extra = []
    waitingImages = []
    parkedDiagrams = []
    linkedImages = [:]
    readItems = [:]
    readOutputs = [:]
    sentIcons = []
    loadingIcons = []
    offered = []
    memory = .init()
    isPainted = false
    minimumPaintedRevision = nil
    onReveal = nil
    view.alphaValue = 0
    view.isHidden = true
    if webView === view { webView = nil }
  }

  // MARK: - Swift to the page

  func show(_ next: Update) {
    let isOther = update.map { $0.session != next.session } ?? true
    let insetsChanged = !isOther && sentInsets != nil && sentInsets != next.insets
    update = next
    if isOther { begin() }
    if next.source.callbacks.canLoadImages, !waitingImages.isEmpty {
      let waiting = waitingImages
      waitingImages = []
      for (key, text) in waiting { loadAsset(key, .image, text: text, width: 0) }
    }
    if insetsChanged || next.source.callbacks.localSendID != projection?.source.callbacks.localSendID {
      immediateFlush = true
    }
    flushSoon()
  }

  private func begin() {
    token = UUID().uuidString
    memory = .init()
    sent = nil
    sentLook = nil
    sentInsets = nil
    projection = nil
    extra = []
    offered = []
    readItems = [:]
    readOutputs = [:]
    sentIcons = []
    waitingImages = []
    parkedDiagrams = []
    linkedImages = [:]
    olderRead = .idle
    isPainted = false
    minimumPaintedRevision = nil
    webView?.alphaValue = 0
    reveal = nil
    curtain?.cancel()
    curtain = nil
    // The state of SwiftUI must not change while it asks for this view.
    Task { [weak self] in
      guard let self else { return }
      setMenu(open: false)
      if screen.isAway { screen.readingOffset = nil }
      if !isPainted { screen.isRevealed = false }
    }
  }

  /// Parks (or wakes) this bridge's page in the pool. A parked page stops row flushes and rAF loops and
  /// drops to background state in one batch with the latest rows on wake.
  func setBackgrounded(_ hidden: Bool) {
    guard isBackgrounded != hidden else { return }
    isBackgrounded = hidden
    queueBackground(hidden)
    if hidden {
      // A parked page can outlive the store selection that started the read.
      if olderRead != .idle { olderRead = .finished(failed: false) }
      findPage.bind(nil)
      timer?.cancel()
      timer = nil
      curtain?.cancel()
      curtain = nil
      if isMenuOpen { closeMenu() }
      flushSoon(immediate: true)
    } else {
      for request in parkedDiagrams { receive(request) }
      parkedDiagrams = []
      immediateFlush = true
      flushSoon(immediate: true)
      if !isPainted, isReady { lift(after: Self.patience) }
    }
  }

  private func queueBackground(_ hidden: Bool) {
    extra.removeAll { $0["op"]?.stringValue == "background" }
    extra.append(["op": "background", "hidden": .bool(hidden)])
  }

  private func flushSoon(immediate: Bool = false) {
    needsFlush = true
    guard isReady, !isSending else { return }
    if immediate || immediateFlush {
      timer?.cancel()
      timer = Task { [weak self] in self?.flush() }
      return
    }
    guard timer == nil else { return }
    let wait = Self.pace - (ContinuousClock.now - lastSent)
    guard wait > .zero else {
      // Not within the update of SwiftUI that brought the change.
      timer = Task { [weak self] in self?.flush() }
      return
    }
    timer = Task { [weak self] in
      try? await Task.sleep(for: wait)
      guard !Task.isCancelled else { return }
      self?.flush()
    }
  }

  private var canLoadOlder: Bool { callbacks?.loadEarlier != nil }

  private func flush() {
    timer = nil
    guard isReady, !isSending, needsFlush, let update else { return }
    immediateFlush = false
    needsFlush = false
    let now = Date().timeIntervalSince1970 * 1000
    var ops: [JSONValue] = []
    let sendsRows = update.isLoaded && !isBackgrounded
    // The page only knows our session token and revision once a `reset` has been applied. Before that,
    // or while parked before first load, never send bare control batches that would trigger resync loops.
    guard sendsRows || sent != nil else { return }
    if sendsRows {
      let next = CanvasProjection(update.source, memory)
      if let sent {
        ops = CanvasDiff.ops(from: sent, to: next.rows, older: canLoadOlder, now: now)
        // A live update can prepend rows before the history read returns. Only the
        // completed request can rearm paging, even if it folded into an existing row.
        let prepended = ops.contains { $0["op"] == "prepend" }
        if case .finished(let failed, _) = olderRead {
          if !prepended {
            ops.append([
              "op": "prepend", "rows": [], "older": .bool(canLoadOlder),
              "failed": .bool(failed && canLoadOlder)
            ])
          }
          olderRead = .idle
        } else if !prepended, olderRead == .idle, sentOlder != canLoadOlder {
          ops.append(["op": "prepend", "rows": [], "older": .bool(canLoadOlder)])
        }
      } else {
        let open = (update.source.callbacks.disclosures?.wrappedValue ?? [:]).filter(\.value).keys.sorted()
        let rows = next.rows.map { $0.json(now: now) }
        ops.append([
          "op": "reset", "rows": .array(rows), "open": .array(open.map(JSONValue.string)),
          "older": .bool(canLoadOlder)
        ])
        sentLook = nil
        sentInsets = nil
        sentIcons = []
        olderRead = .idle
      }
      if olderRead == .idle { sentOlder = canLoadOlder }
      for agent in next.iconAgents.sorted() where !sentIcons.contains(agent) {
        if let cached = icons[agent] {
          ops.append(["op": "asset", "key": .string("agent:" + agent), "src": .string(cached)])
          sentIcons.insert(agent)
        } else if missingIcons.contains(agent) {
          ops.append(["op": "asset", "key": .string("agent:" + agent), "src": .null])
          sentIcons.insert(agent)
        }
      }
      if let reveal, let row = next.places[reveal] {
        ops.append(["op": "reveal", "id": .string(row)])
        self.reveal = nil
      }
      if let id = next.keyboard, offered.insert(id).inserted, takesKeyboard() {
        ops.append(["op": "focus", "id": .string(id)])
      }
      // Consume the send only with a row batch. Parked pages and pending history reads can
      // produce intervening control batches. A fresh reset already starts at the end.
      if let projection, let id = next.source.callbacks.localSendID,
        id != projection.source.callbacks.localSendID
      {
        ops.append(["op": "latest"])
      }
      projection = next
      sent = next.rows
      readMissing(next)
    }
    if sentLook != update.look {
      sentLook = update.look
      ops.append(update.look.op)
    }
    if sentInsets != update.insets {
      sentInsets = update.insets
      ops.append(update.insets.op)
    }
    ops += extra
    extra = []
    guard !ops.isEmpty else { return }
    send(ops)
  }

  private func send(_ ops: [JSONValue]) {
    revision += 1
    if ops.first?["op"] == "reset" {
      minimumPaintedRevision = revision
    }
    let batch: JSONValue = [
      "session": .string(token), "rev": .int(Int64(revision)), "ops": .array(ops)
    ]
    guard let webView, let text = try? batch.encodeToString() else { return }
    isSending = true
    lastSent = .now
    let isFirst = !isPainted
    let session = token
    let epoch = navigationEpoch
    Task { [weak self] in
      let isDone = await Self.apply(text, in: webView)
      guard let self, epoch == navigationEpoch else { return }
      isSending = false
      if isDone {
        failures = 0
        if isFirst, session == token, !isBackgrounded { lift(after: Self.patience) }
        if needsFlush { flushSoon() }
      } else {
        recover()
      }
    }
  }

  /// The text is an argument, never a part of the script.
  private static func apply(_ batch: String, in view: WKWebView) async -> Bool {
    do {
      _ = try await view.callAsyncJavaScript(
        "window.forcas.apply(JSON.parse(batch));", arguments: ["batch": batch], in: nil, contentWorld: .page)
      return true
    } catch {
      return false
    }
  }

  private func recover() {
    guard isReady else { return }
    failures += 1
    sent = nil
    if failures > 2 {
      failures = 0
      load()
    } else {
      flushSoon()
    }
  }

  /// A hidden window draws nothing and so never says that it did.
  private func lift(after delay: Duration) {
    let session = token
    curtain?.cancel()
    curtain = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self, session == token else { return }
      painted()
    }
  }

  private func painted() {
    curtain?.cancel()
    curtain = nil
    guard !isBackgrounded, isReady else { return }
    isPainted = true
    screen.isRevealed = true
    if externalAlphaControl {
      onReveal?()
      return
    }
    guard let webView else { return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.16
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      webView.animator().alphaValue = 1
    }
  }

  /// A question may take the keyboard from an empty composer, never from words that are being written.
  private func takesKeyboard() -> Bool {
    guard let webView, let window = webView.window, window.isKeyWindow else { return false }
    if let text = window.firstResponder as? NSText, !text.string.isEmpty { return false }
    return window.firstResponder === webView || window.makeFirstResponder(webView)
  }

  func jumpToLatest() {
    extra.append(["op": "latest"])
    flushSoon()
  }

  func jump(to message: String) {
    reveal = message
    flushSoon()
  }

  private func closeMenu() {
    isMenuOpen = false
    extra.append(["op": "closeMenu"])
    flushSoon()
  }

  // MARK: - Reads the page waits for

  private func readMissing(_ next: CanvasProjection) {
    let session = token
    if let callbacks {
      for agent in next.iconAgents.sorted()
      where icons[agent] == nil && !missingIcons.contains(agent) && !loadingIcons.contains(agent) {
        loadingIcons.insert(agent)
        Task { [weak self] in
          let picture = await self?.icon(agent, callbacks)
          guard let self else { return }
          loadingIcons.remove(agent)
          guard session == token else { return }
          sentIcons.insert(agent)
          deliver("agent:" + agent, picture)
        }
      }
    }
    if let read = callbacks?.viewDetails {
      for item in next.wanted where readOutputs[item.id] != item {
        readOutputs[item.id] = item
        Task { [weak self] in
          let result = await read(item)
          let detail = ToolDetail(result, for: item)
          guard let self, session == token else { return }
          if let detail, detail.output != nil {
            memory.outputs[item.id] = .loaded(detail)
          } else {
            memory.outputs[item.id] = .failed(item)
          }
          flushSoon()
        }
      }
    }
    guard let read = callbacks?.botQuestion, let state = update?.source.turn.workerState else { return }
    let key = ItemKey(visit: state.visit, generation: state.questionGeneration)
    for uid in next.items where readItems[uid] != key {
      readItems[uid] = key
      Task { [weak self] in
        let result = await read(uid)
        guard let self, session == token, readItems[uid] == key else { return }
        if let result, result.uid == uid {
          memory.questions[uid] = .known(result)
        } else if memory.questions[uid] == nil {
          memory.questions[uid] = .unavailable
        }
        flushSoon()
      }
    }
  }

  private func deliver(_ key: String, _ picture: CanvasPicture?) {
    guard let picture else {
      extra.append(["op": "asset", "key": .string(key), "src": .null])
      flushSoon()
      return
    }
    extra.append(
      .record([
        "op": "asset", "key": .string(key), "src": .string(picture.source),
        "width": .number(picture.size.map { Int($0.width.rounded()) }),
        "height": .number(picture.size.map { Int($0.height.rounded()) })
      ]))
    flushSoon()
  }

  private func loadAsset(_ key: String, _ kind: CanvasAction.Asset, text: String?, width: Double) {
    guard let callbacks else { return }
    let session = token
    let isDark = update?.look.isDark == true
    if kind == .image, !callbacks.canLoadImages {
      waitingImages.append((key, text))
      return
    }
    let image = kind == .image ? wantedImage(key, text: text) : nil
    Task { [weak self] in
      var picture: CanvasPicture?
      switch kind {
      case .image:
        if let image, let data = await callbacks.loadImage(image) {
          picture = await CanvasPicture.thumbnail(data)
        }
      case .mermaid:
        guard let text else { break }
        let snapshot = VisualSnapshotKey(kind: .diagram(text), dark: isDark, width: width)
        if let drawn = await ChatVisualRenderer.shared.render(snapshot) {
          picture = await CanvasPicture.png(drawn.image, size: drawn.size)
        }
      case .icon:
        if let text { picture = await self?.icon(text, callbacks) }
      }
      guard let self, session == token else { return }
      if kind == .icon, let text { sentIcons.insert(text) }
      deliver(key, picture)
    }
  }

  /// A picture of a message, or one that its text names. The host reads neither outside of the workspace.
  private func wantedImage(_ key: String, text: String?) -> OrcaChatImage? {
    if let known = projection?.pictures[key] { return known.images[known.index] }
    guard let text, let path = CanvasAction.path(text) else { return nil }
    let image = OrcaChatImage(path: path)
    linkedImages[key] = image
    return image
  }

  private func icon(_ agent: String, _ callbacks: ChatCallbacks) async -> CanvasPicture? {
    if let known = icons[agent] { return CanvasPicture(source: known) }
    if missingIcons.contains(agent) { return nil }
    guard let icon = await callbacks.workerIcon?(agent, 16) else {
      missingIcons.insert(agent)
      return nil
    }
    // The page uses it as a mask, so only its shape matters. Scale 4 matches GlyphCache's 4x bitmap.
    let renderer = ImageRenderer(
      content: icon.resizable().renderingMode(.template).interpolation(.high).scaledToFit()
        .frame(width: 16, height: 16).foregroundStyle(.black))
    renderer.scale = 4
    guard let image = renderer.cgImage, let picture = await CanvasPicture.png(image) else { return nil }
    icons[agent] = picture.source
    return picture
  }

  // MARK: - The page to Swift

  private func isAllowedPageURL(_ url: URL?) -> Bool {
    #if DEBUG
      if let devURL = activeDevURL {
        return CanvasPage.matchesDevOrigin(url, target: devURL)
      }
    #endif
    return url?.standardizedFileURL == CanvasPage.url
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let isPage =
      isAllowedPageURL(navigationAction.request.url)
      && navigationAction.targetFrame?.isMainFrame == true
    decisionHandler(isPage ? .allow : .cancel)
  }

  #if DEBUG
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
      guard activeDevURL != nil, isAllowedPageURL(webView.url) else { return }
      navigationEpoch &+= 1
      timer?.cancel()
      timer = nil
      isReady = false
      isSending = false
      isPainted = false
      minimumPaintedRevision = nil
      screen.isRevealed = false
      self.webView?.alphaValue = 0
      sent = nil
      sentLook = nil
      sentInsets = nil
      sentIcons = []
      olderRead = .idle
      waitingImages = []
      parkedDiagrams = []
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
      guard activeDevURL != nil, (error as NSError).code != NSURLErrorCancelled else { return }
      activeDevURL = nil
      load()
    }
  #endif

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard isAllowedPageURL(webView.url) else { return }
    #if DEBUG
      if activeDevURL != nil, isReady { return }
    #endif
    isReady = true
    flushSoon()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    timer?.cancel()
    timer = nil
    load()
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.webView === webView, message.frameInfo.isMainFrame, message.name == "canvas",
      isAllowedPageURL(message.frameInfo.request.url),
      let text = message.body as? String, text.utf8.count <= CanvasAction.longestMessage,
      let raw = try? JSONValue.decode(from: text), let action = CanvasAction(raw)
    else { return }
    receive(action)
  }

  #if DEBUG
    /// Replays full chat state (rows, streaming state, theme/environment, disclosures) after Vite HMR
    /// triggers a full page reload and the canvas posts a fresh `ready` handshake.
    private func handleDevReady() {
      navigationEpoch &+= 1
      timer?.cancel()
      timer = nil
      curtain?.cancel()
      isReady = true
      isSending = false
      isPainted = false
      minimumPaintedRevision = nil
      screen.isRevealed = false
      webView?.alphaValue = 0
      sent = nil
      sentLook = nil
      sentInsets = nil
      sentIcons = []
      olderRead = .idle
      waitingImages = []
      parkedDiagrams = []
      needsFlush = true
      flushSoon(immediate: true)
      if !isBackgrounded { lift(after: Self.patience) }
    }
  #endif

  func receive(_ action: CanvasAction) {
    switch action {
    case .painted(let session, let rev):
      if session == token, let minimum = minimumPaintedRevision, rev >= minimum, rev <= revision {
        painted()
      }
      return
    case .resync(let session):
      if session == token {
        sent = nil
        sentIcons = []
        flushSoon()
      }
      return
    case .menu(let isOpen):
      if !isBackgrounded { setMenu(open: isOpen) }
      return
    case .loadOlder(let session):
      // History, like assets, can be requested before the first painted handshake.
      if session == token { loadOlder() }
      return
    case .asset(let key, let kind, let text, let width):
      // Assets are requested immediately on commit, before the two-frame `painted` handshake lands.
      guard update != nil, projection != nil else { return }
      if !isBackgrounded {
        loadAsset(key, kind, text: text, width: width)
      } else if kind == .mermaid {
        parkedDiagrams.append(action)
      }
      return
    #if DEBUG
      case .ready:
        handleDevReady()
        return
    #endif
    default: break
    }
    // Until the new chat is drawn, a click still means the old one.
    guard isPainted, !isBackgrounded, let update, let projection else { return }
    let callbacks = update.source.callbacks
    switch action {
    case .painted, .resync, .menu, .loadOlder: break
    #if DEBUG
      case .ready: break
    #endif
    case .latest(let isShown, let gap): screen.readingOffset = isShown ? gap : nil
    case .answerItem(let uid, let id, let answers):
      guard let question = projection.questions[uid], question.eventId == id,
        answers.count == max(1, question.decisions.count),
        BotItemAnswer(question, picks: answers.itemPicks) != nil, let send = callbacks.answerItem
      else { return }
      Task { [weak self] in
        await send(uid, question, answers.itemPicks)
        self?.flushSoon()
      }
    case .decide(let id, let option):
      guard let row = projection.prompts[id], case .approval(_, _, let options, _, _) = row.item.kind,
        let choice = options.first(where: { $0.id == option })
      else { return }
      attempt(row, choice) { await callbacks.decide(row.item, choice) }
    case .answerQuestion(let id, let picks):
      guard let row = projection.prompts[id], let answers = picks.answers(to: row.item.detail.questions)
      else { return }
      attempt(row, nil) { await callbacks.answer(row.item, answers) }
    case .cancelPrompt(let id):
      guard let row = projection.prompts[id], let cancel = callbacks.cancelPrompt,
        callbacks.canCancelPrompt(row.item)
      else { return }
      Task { await cancel(row.item) }
    case .openWorker(let link):
      if let open = callbacks.openWorker { open(link) } else { callbacks.openOrca() }
    case .openReport(let dispatch):
      if let dispatch, callbacks.workerResult != nil {
        update.details(.report(dispatch))
      } else {
        callbacks.openOrca()
      }
    case .openAgent(let id):
      if projection.agents.contains(id) { update.details(.subagent(id)) }
    case .openPreview(let file, let title):
      update.visuals.open(VisualTarget(source: .page(file: file, title: title), callbacks: callbacks))
    case .openDiagram(let source):
      update.visuals.open(VisualTarget(source: .diagram(source), callbacks: callbacks))
    case .openImage(let key):
      let linked = linkedImages[key].map { (images: [$0], index: 0) }
      guard let picture = projection.pictures[key] ?? linked else { return }
      if let open = callbacks.openContent {
        open(.pictures(picture.images, picture.index))
      } else {
        screen.lightbox = .init(images: picture.images, index: picture.index)
      }
    case .openFile(let key): if let path = projection.files[key] { callbacks.openFile?(path) }
    case .openLink(let url): callbacks.openURL?(url)
    case .openItem(let number):
      if let open = callbacks.openItem { open(number) }
    case .openCustomLink(let url):
      if let open = callbacks.openCustomLink { open(url) } else { callbacks.openURL?(url) }
    case .openPath(let path): callbacks.openPath?(path)
    case .openOrca: callbacks.openOrca()
    case .copy(let text): callbacks.copy(text)
    case .asset: break
    case .detail(let step):
      memory.asked.insert(step)
      flushSoon()
    case .rewind(let id):
      if let row = projection.messages[id], ChatRewind.canRewind(row, callbacks) {
        ChatRewind.rewind(row, callbacks)
      }
    case .choose(let id, let choice): choose(choice, for: id, projection, update.source)
    case .disclosure(let key, let isOpen): callbacks.disclosures?.wrappedValue[key] = isOpen
    }
  }

  private func choose(
    _ choice: String, for id: String, _ projection: CanvasProjection, _ source: CanvasProjection.Source
  ) {
    let actions = source.queueActions
    let callbacks = source.callbacks
    guard let card = projection.mail[id] else {
      if choice == "retry", let row = projection.prompts[id], let option = memory.attempts[id]?.option {
        attempt(row, option) { await callbacks.decide(row.item, option) }
      } else if choice == "openOrca" {
        callbacks.openOrca()
      }
      return
    }
    switch choice {
    case "resume": if let resume = actions.resume { Task { await resume() } }
    case "delete": if actions.removable(card) { Task { await actions.remove(card) } }
    case "edit": if actions.editable(card) { actions.edit(card) }
    case "send": if actions.sendable(card) { Task { await actions.send(card) } }
    default: break
    }
  }

  /// Locks the card while the answer is on its way. Whether it was taken shows in the journal, or in the
  /// card that can be answered again.
  private func attempt(
    _ row: ChatRow, _ option: OrcaPromptOption?, _ send: @escaping @MainActor () async -> Void
  ) {
    guard row.actionable, memory.attempts[row.id]?.state != .sending else { return }
    let session = token
    memory.attempts[row.id] = .init(item: row.item, option: option)
    flushSoon()
    Task { [weak self] in
      await send()
      // The next update of the view says whether the card can be answered again.
      try? await Task.sleep(for: Self.pace)
      self?.advance(row, to: .sent, in: session)
      try? await Task.sleep(for: .seconds(10))
      self?.advance(row, to: .overdue, in: session)
    }
  }

  private func advance(_ row: ChatRow, to state: CanvasProjection.Attempt.State, in session: String) {
    guard session == token, let attempt = memory.attempts[row.id], attempt.item == row.item,
      state == .sent || attempt.state == .sent
    else { return }
    memory.attempts[row.id]?.state = state
    flushSoon()
  }

  private func loadOlder() {
    if case .loading = olderRead { return }
    guard !isBackgrounded, update?.isLoaded == true, let load = callbacks?.loadEarlier else {
      // A click can race with parking or a cached page waking before its new tail.
      // Report the current availability on the next foreground flush.
      olderRead = .finished(failed: false)
      flushSoon()
      return
    }
    let request = UUID()
    olderRead = .loading(request)
    Task { [weak self] in
      guard self?.olderRead == .loading(request) else { return }
      let isLoaded = await load()
      guard self?.olderRead == .loading(request) else { return }
      let result = OlderRead.finished(failed: !isLoaded, request: request)
      self?.olderRead = result
      // Give SwiftUI the next projection. If no rows changed, send just the paging state.
      try? await Task.sleep(for: Self.pace * 2)
      if self?.olderRead == result { self?.flushSoon() }
    }
  }

  /// ⌘W closes a card of the page before it closes the chat.
  private func setMenu(open isOpen: Bool) {
    guard isOpen != isMenuOpen else { return }
    isMenuOpen = isOpen
    guard isOpen else {
      callbacks?.menuChanged(nil)
      return
    }
    callbacks?.menuChanged { [weak self] in self?.closeMenu() }
  }
}

/// A picture as the page takes it: a `data:` address, because the page may load nothing.
struct CanvasPicture: Sendable {
  let source: String
  var size: CGSize?

  /// Twice the widest place a picture has in the chat.
  static let mostPixels = 800

  static func thumbnail(_ data: Data) async -> Self? {
    await Task.detached(priority: .utility) { () -> CanvasPicture? in
      guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      let options: [CFString: CFTypeRef] = [
        kCGImageSourceCreateThumbnailFromImageAlways: kCFBooleanTrue,
        kCGImageSourceThumbnailMaxPixelSize: mostPixels as CFNumber,
        kCGImageSourceCreateThumbnailWithTransform: kCFBooleanTrue,
        kCGImageSourceShouldCacheImmediately: kCFBooleanTrue
      ]
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
      }
      let plain: [CGImageAlphaInfo] = [.none, .noneSkipFirst, .noneSkipLast]
      let isOpaque = plain.contains(image.alphaInfo)
      return encode(image, as: isOpaque ? "jpeg" : "png", size: nil)
    }.value
  }

  static func png(_ image: CGImage, size: CGSize? = nil) async -> Self? {
    await Task.detached(priority: .utility) { () -> CanvasPicture? in
      encode(image, as: "png", size: size)
    }.value
  }

  private static func encode(_ image: CGImage, as type: String, size: CGSize?) -> Self? {
    let data = NSMutableData()
    let kind = "public.\(type)" as CFString
    guard let file = CGImageDestinationCreateWithData(data as CFMutableData, kind, 1, nil) else {
      return nil
    }
    let quality = 0.85
    let options: [CFString: CFTypeRef] = [
      kCGImageDestinationLossyCompressionQuality: quality as CFNumber
    ]
    CGImageDestinationAddImage(file, image, options as CFDictionary)
    guard CGImageDestinationFinalize(file) else { return nil }
    return Self(source: "data:image/\(type);base64," + (data as Data).base64EncodedString(), size: size)
  }
}

/// Cache fetched output only for the matching journal revision, producer and preview.
struct ToolDetail: Equatable {
  let item: OrcaChatItem
  let output: String?

  init?(_ result: OrcaChatItem?, for item: OrcaChatItem) {
    guard let result, result.id == item.id, result.origin == item.origin, result.scope == item.scope,
      result.revision == item.revision, case .toolCall(let name, _, _, let output) = result.kind,
      case .toolCall(let requested, _, _, _) = item.kind, name == requested
    else { return nil }
    self.item = item
    self.output = output
  }
}
