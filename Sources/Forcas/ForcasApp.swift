import AppKit
import ForcasCore

@main
@MainActor
enum ForcasApp {
  static func main() {
    let application = NSApplication.shared
    let delegate = ApplicationDelegate()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  }
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  private let ui = CompanionUI(store: .init(primary: ApplicationDelegate.primary()))
  private var controller: IslandWindowController?
  private lazy var hotKey = GlobalHotKey { [weak self] in self?.controller?.toggle() }
  #if DEBUG
    private var devHotReload: DevHotReloadCoordinator?
    private var pendingDevSnapshot: DevSessionSnapshot?
    private var devReloadExiting = false
  #endif

  /// The window draws the panel of `/resume` and the Agents of the composer. Every other host's store
  /// takes these two from this one.
  static func primary() -> ForcasStore {
    let store = ForcasStore()
    store.drawsPastChats = true
    store.drawsAgentMenu = true
    return store
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    SidebarArtwork.configureResourceRoots(AppResources.resourceRoots)
    NSApp.mainMenu = menus()
    ui.onQuit = { NSApp.terminate(nil) }
    #if DEBUG
      if let coordinator = DevHotReloadCoordinator.fromEnvironment() {
        devHotReload = coordinator
        if let snapshot = coordinator.consumeInitialSnapshot() {
          pendingDevSnapshot = snapshot
          ui.store.applyDevLayoutSnapshot(snapshot)
        }
      }
    #endif
    startController()
    if !hotKey.install() { ui.store.error = "⌥Space is unavailable" }
  }
  private func startController() {
    guard controller == nil else { return }
    let created = IslandWindowController(ui: ui)
    controller = created
    #if DEBUG
      if let created {
        let snapshot = pendingDevSnapshot
        pendingDevSnapshot = nil
        if let snapshot { created.applyDevWindowSnapshot(snapshot) }
        devHotReload?.attach(controller: created, ui: ui, pendingSnapshot: snapshot) { [weak self] in
          self?.devReloadExiting = true
          NSApp.terminate(nil)
        }
      }
    #endif
    created?.start()
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    if controller == nil { startController() }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    startController()
    controller?.expand()
    return true
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    guard let input = ForcasStore.pairingURLString(from: urls) else { return }
    ui.pendingPairing = input
    showSettings()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !ui.store.files.saving else {
      #if DEBUG
        if devReloadExiting {
          devReloadExiting = false
          devHotReload?.deferReloadUntilSaved()
        }
      #endif
      ui.store.error = "Saving file"
      return .terminateCancel
    }
    if ui.store.files.dirty {
      #if DEBUG
        if devReloadExiting {
          devReloadExiting = false
          devHotReload?.deferReloadUntilSaved()
          return .terminateCancel
        }
      #endif
      controller?.expand()
      ui.show(.discardAndQuit)
      return .terminateCancel
    }
    #if DEBUG
      if devReloadExiting {
        devHotReload?.saveNow()
        return .terminateNow
      }
    #endif
    return .terminateNow
  }
  func applicationWillTerminate(_ notification: Notification) {
    #if DEBUG
      devHotReload?.saveNow()
      devHotReload?.stop()
    #endif
    hotKey.invalidate()
    controller?.stop()
  }

  @objc private func toggle() { controller?.toggle() }
  @objc private func showSettings() {
    controller?.expand()
    ui.show(.settings)
  }
  @objc private func jump() {
    controller?.expand()
    ui.quickJump()
  }
  @objc private func minimal() {
    controller?.expand()
    ui.toggleMinimal()
  }
  @objc private func terminal() {
    controller?.expand()
    ui.store.sidebarAction()
    ui.launch(.add(.term), beside: ui.anchors["sidebarAdd"])
  }
  @objc private func subscriptions() {
    controller?.expand()
    ui.toggle(.subscriptions)
  }
  @objc private func ports() {
    controller?.expand()
    ui.toggle(.ports)
  }
  @objc private func reveal() {
    controller?.expand()
    ui.locateInSidebar()
  }
  @objc private func closeWindow() {
    // Holding the keys down is still one press.
    if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
    guard let controller else { return }
    if let front = NSApp.keyWindow, front !== controller.panel {
      // The dialog that attaches files, for example. The chat behind it stays.
      front.performClose(nil)
      return
    }
    // Forcas can still be active after its window was hidden. Nobody would see what closes then.
    guard controller.panel.isVisible else { return }
    switch controller.presentation.closing {
    case .content: ui.closeNext()
    case .panel: controller.collapse()
    case .notch: controller.hide()
    }
  }
  @objc private func minimize() {
    if let preview = NSApp.keyWindow as? PreviewWindow {
      preview.miniaturize(nil)
    } else {
      controller?.collapse()
    }
  }
  @objc private func openWindow() { controller?.expand() }
  @objc private func moveNotch(_ sender: NSMenuItem) {
    if let edge = DockEdge.allCases.first(where: { $0.title == sender.title }) {
      controller?.moveNotch(to: edge)
    }
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(moveNotch) {
      item.state = item.title == controller?.notchEdge.title ? .on : .off
    }
    // In the window there is nothing left to expand.
    if item.action == #selector(openWindow) { return controller?.expanded != true }
    return true
  }
  @objc private func save() {
    if ui.store.files.document?.text != nil { ui.store.files.saveRequest &+= 1 }
  }
  @objc private func openOrca() { ui.openOrca() }

  /// The macOS application menu owns system shortcuts and responder-chain text commands.
  /// In-window selectors and context actions are custom SwiftUI surfaces.
  private func menus() -> NSMenu {
    let bar = NSMenu()
    func section(_ title: String) -> NSMenu {
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      let menu = NSMenu(title: title)
      item.submenu = menu
      bar.addItem(item)
      return menu
    }
    func command(
      _ menu: NSMenu, _ label: String, _ action: Selector, _ key: String = "",
      _ modifiers: NSEvent.ModifierFlags = [.command], target: NSObject? = nil
    ) {
      let item = menu.addItem(withTitle: label, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.target = target
    }
    let app = section("Forcas")
    command(app, "Settings…", #selector(showSettings), ",", target: self)
    app.addItem(.separator())
    command(app, "Quick Jump…", #selector(jump), "k", target: self)
    command(app, "Toggle Sidebar", #selector(minimal), "s", [.control, .command], target: self)
    command(app, "Show/Hide Companion", #selector(toggle), " ", [.option], target: self)
    command(app, "Open in Orca", #selector(openOrca), target: self)
    app.addItem(.separator())
    command(app, "Hide Forcas", #selector(NSApplication.hide(_:)), "h", target: NSApp)
    command(app, "Quit Forcas", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
    let file = section("File")
    command(file, "New Terminal…", #selector(terminal), "t", target: self)
    command(file, "Save", #selector(save), "s", target: self)
    command(file, "Close", #selector(closeWindow), "w", target: self)
    let edit = section("Edit")
    command(edit, "Undo", Selector(("undo:")), "z")
    command(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
    edit.addItem(.separator())
    command(edit, "Cut", #selector(NSText.cut(_:)), "x")
    command(edit, "Copy", #selector(NSText.copy(_:)), "c")
    command(edit, "Paste", #selector(NSText.paste(_:)), "v")
    command(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
    let view = section("View")
    command(view, "Expand", #selector(openWindow), "o", target: self)
    command(view, "Minimize to Notch", #selector(minimize), "m", target: self)
    command(view, "Reveal in Sidebar", #selector(reveal), "l", [.command, .shift], target: self)
    command(view, "Subscriptions", #selector(subscriptions), target: self)
    command(view, "Ports", #selector(ports), target: self)
    view.addItem(.separator())
    let position = view.addItem(withTitle: "Notch Position", action: nil, keyEquivalent: "")
    let edges = NSMenu(title: position.title)
    for edge in [DockEdge.top, .left, .right, .bottom] {
      command(edges, edge.title, #selector(moveNotch), target: self)
    }
    position.submenu = edges
    return bar
  }
}
