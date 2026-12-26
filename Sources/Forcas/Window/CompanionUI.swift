import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

enum ShellKeyCode {
  static let returnKey: UInt16 = 36
  static let tab: UInt16 = 48
  static let escape: UInt16 = 53
  static let enter: UInt16 = 76
  static let downArrow: UInt16 = 125
  static let upArrow: UInt16 = 126
}

enum CompanionOverlay: Equatable {
  case subscriptions
  case workers
  case ports
  /// What More offers for the shown chat or terminal.
  case chatMenu
  case quickJump
  case addBot
  case addProject
  case settings
  case context(CompanionTarget, CGPoint)
  case fileMenu(FileMenuPlace)
  case itemMenu(ItemMenuPlace)
  case itemStatus(ItemStatusPlace)
  case discard
  case discardAndQuit
  case sessionList

  var trigger: String? {
    switch self {
    case .workers: "workers"
    case .ports: "ports"
    case .chatMenu: "more"
    case .sessionList: "sessions"
    default: nil
    }
  }

  var dim: Bool {
    switch self {
    case .subscriptions, .workers, .ports, .chatMenu, .context, .fileMenu, .itemMenu, .itemStatus,
      .sessionList:
      false
    default: true
    }
  }

  var requiresFullWindow: Bool {
    switch self {
    case .subscriptions, .quickJump, .addBot, .addProject, .settings: true
    default: false
    }
  }
}

/// Unified draft for the Projects tab + popover: New Task and Add Project live in one shell.
@MainActor
@Observable
final class ProjectsCreateDraft {
  enum Tab: Hashable { case newTask, addProject }

  let form: LaunchForm
  let project: NewProject
  var tab: Tab

  init(in store: CompanionStore, resuming project: NewProject? = nil) {
    form = LaunchForm(.anyProject, in: store)
    let resolved = project ?? store.clones.last.map(NewProject.init(resuming:)) ?? NewProject(in: store)
    resolved.reopen()
    self.project = resolved
    tab = form.projects.isEmpty || resolved.clone != nil ? .addProject : .newTask
  }

  var isUnfinished: Bool { form.isUnfinished || project.isUnfinished }
}

/// What the panel of a + is filled in with.
@MainActor
enum LaunchDraft {
  case task(LaunchForm)
  /// Projects tab +: New Task and Add Project in one unified popover.
  case projects(ProjectsCreateDraft)
  /// In a Bot's folder, or a chat with the Bot.
  case session(BotLaunch)
  case bot(BotForm)
  case host

  init(_ place: LaunchPlace, in store: CompanionStore, resuming project: NewProject? = nil) {
    switch place {
    case .add(.bots): self = .bot(BotForm(in: store))
    case .add(.projects): self = .projects(ProjectsCreateDraft(in: store, resuming: project))
    case .add(.term): self = .host
    case .row(let target):
      switch target {
      case .bot: self = .session(BotLaunch(target, in: store))
      case .project: self = .task(LaunchForm(.project(target), in: store))
      case .worktree, .host, .terminal: self = .task(LaunchForm(.worktree(target), in: store))
      }
    }
  }

  var isUnfinished: Bool {
    switch self {
    case .task(let form): form.isUnfinished
    case .projects(let draft): draft.isUnfinished
    case .bot(let form): form.isUnfinished
    case .session(let menu): menu.isStarting
    case .host: false
    }
  }
}

struct SidebarReveal: Identifiable, Equatable {
  let id = UUID()
  let target: CompanionTarget
}

/// Visual hover/drag feedback state for the main window's left and right column dividers.
struct ColumnDividerFeedback: Equatable {
  enum Phase: Equatable {
    case idle
    case hovered(CompanionColumnSizing.DividerSide)
    case dragging(CompanionColumnSizing.DividerSide, collapseProgress: CGFloat)
  }

  var phase: Phase = .idle

  static let idle = Self()

  func state(for side: CompanionColumnSizing.DividerSide) -> (
    active: Bool, dragging: Bool, collapse: CGFloat
  ) {
    switch phase {
    case .idle: (false, false, 0)
    case .hovered(let hovered): (hovered == side, false, 0)
    case .dragging(let dragged, let progress):
      (dragged == side, dragged == side, dragged == side ? progress : 0)
    }
  }
}

/// Window-level presentation state. RPCs and ownership stay in CompanionStore.
@MainActor
final class CompanionUI: ObservableObject {
  /// A row of the sidebar that the pointer carries. The heights are in the window.
  struct RowDrag {
    let move: (CGFloat) -> Void
    let drop: () -> Void
    let cancel: () -> Void
  }

  let store: CompanionStore
  let hover = RailHover()
  let choices = InlineChoices()
  let previews = PreviewWindows()
  /// What was typed at a + comes back when its panel closed before it was used. New Bot is the same form in
  /// the sidebar's dialog and in the panel of the rail.
  private(set) var drafts: [LaunchPlace: LaunchDraft] = [:]
  /// The form of Add Project, kept for the same reason.
  private(set) var newProject: NewProject?
  @Published var overlay: CompanionOverlay? {
    willSet {
      guard newValue != overlay else { return }
      if overlay == .addProject { closeProject() }
      if overlay == .addBot, drafts[.add(.bots)]?.isUnfinished == false { drafts[.add(.bots)] = nil }
      if newValue == .addBot { openDraft(.add(.bots)) }
      if newValue == .addProject { openProject() }
    }
    didSet {
      guard overlay != oldValue else { return }
      overlayFrame = .zero
      releaseKeys()
      onEscape = nil
      if overlay != nil {
        opening += 1
        cancelComposerFocus()
      }
      // Return works from the start, also when SwiftUI keeps the view of the dialog that was just closed.
      if overlay == .addBot || overlay == .addProject {
        onConfirm = { [weak self] in self?.submitDialog() }
      }
      onOverlayChange(oldValue, overlay)
    }
  }
  /// Counts what was opened over the window, so each opening gets a fresh view. SwiftUI can still miss a
  /// close when the next opening follows at once. What a dialog shows and what Return does there must not
  /// wait for that view: the page is in the form, and `onConfirm` is set together with `overlay`.
  @Published private(set) var opening = 0
  @Published var pendingPairing: String?
  /// The keyboard goes to the composer when the user arrives at a chat. See `requestComposerFocus()`.
  @Published private(set) var composerFocus: ChatFocusRequest?
  private var focusRequests = 0
  private var arrival = 0
  @Published var wrapLines = false
  @Published var chatReveal: ChatReveal?
  @Published var sidebarReveal: SidebarReveal?
  /// The chat is in the small panel, where an open file does not cover it.
  var showsPanel = false
  /// The size of the window while it does not follow from its columns: centered by the green button, or
  /// pulled by the person.
  @Published var enlarged: CGSize?
  @Published var isCentered = false
  @Published var dividerFeedback = ColumnDividerFeedback.idle
  var onClose: () -> Void = {}
  var onMinimize: () -> Void = {}
  var onZoom: () -> Void = {}
  var onToggle: () -> Void = {}
  var onSticky: () -> Void = {}
  var onMove: (DockEdge) -> Void = { _ in }
  var onExpand: () -> Void = {}
  var onQuit: () -> Void = {}
  var onDrag: () -> Void = {}
  var onRelease: () -> Void = {}
  var onResize: () -> Void = {}
  var onNavigate: ((Int) -> Void)?
  /// Return in a list or a panel that is open to stay. A panel under the pointer leaves it to the composer.
  var onConfirm: (() -> Void)?
  /// Escape in a panel with pages goes one page back. Return false on the first one.
  var onBack: (() -> Bool)?
  /// A focused field or open menu that owns Escape closes before anything around it. Return true
  /// when it closed something. False passes Escape on, so it never folds the island by itself.
  var onEscape: (@MainActor () -> Bool)?
  /// Closes the menu or the panel that is open inside the chat or the terminal.
  var closeMenu: (@MainActor () -> Void)? { didSet { isPageMenu = false } }
  private var isPageMenu = false
  /// A card in the canvas opens under the pointer. It never takes the place of a menu opened by a click,
  /// and when it goes, only its own way to close goes with it.
  func pageMenuChanged(_ close: (@MainActor () -> Void)?) {
    if let close {
      guard closeMenu == nil || isPageMenu else { return }
      closeMenu = close
      isPageMenu = true
    } else if isPageMenu {
      closeMenu = nil
    }
  }
  let dock = DockRoom()
  var onOverlayChange: (CompanionOverlay?, CompanionOverlay?) -> Void = { _, _ in }
  var overlayFrame: CGRect = .zero
  /// The control that opened the overlay, when one control among several can.
  private(set) var opener: CGRect?
  /// The window goes on with it when the list unloads the row on the way.
  var rowDrag: RowDrag?
  var anchors: [String: CGRect] = [:]
  var sidebarTargets: [CompanionTarget: CGRect] = [:]
  /// Live Bot item row frames for right-click menus. Cleared when the list is not on screen.
  var itemRowTargets: [String: ItemRowTarget] = [:]
  /// The rows of the file tree. Nil while it is not on screen.
  var fileRows: FileRows?
  var showInFinder: @MainActor (FinderTarget) -> Void = { FinderTarget.show($0) }
  /// The row whose menu is open.
  var fileMenuFile: WorkspaceFile? {
    if case .fileMenu(let place)? = overlay { return place.file }
    return nil
  }
  var companion: CompanionLayout {
    .init(
      minimal: store.minimal, files: store.showingFiles, enlarged: enlarged,
      preferredSidebar: store.sidebarWidth, preferredDrawer: store.drawerWidth)
  }

  init(store: CompanionStore) {
    self.store = store
    hover.onLaunch = { [weak self] in self?.prepare($0) }
    previews.report = { [weak store] in store?.error = $0 }
  }

  /// An overlay and the panel of a + bring their own. A search field behind them keeps its Escape.
  private func releaseKeys() {
    choices.close()
    onNavigate = nil
    onConfirm = nil
    onBack = nil
  }

  private func prepare(_ place: LaunchPlace?) {
    releaseKeys()
    drafts = drafts.filter { $0.key == place || $0.value.isUnfinished }
    guard let place else { return }
    if hover.isLocked { cancelComposerFocus() }
    openDraft(place)
  }

  private func openDraft(_ place: LaunchPlace) {
    if drafts[place] == nil {
      drafts[place] = LaunchDraft(
        place, in: store, resuming: place == .add(.projects) ? newProject : nil)
    }
    if case .projects(let draft)? = drafts[place] {
      draft.project.clone?.opensWhenDone = true
      if draft.form.projects.isEmpty { draft.tab = .addProject }
    }
  }

  /// A clone that still runs, or failed after its form was closed, comes back with it.
  private func openProject() {
    if newProject?.isUnfinished != true {
      newProject = store.clones.last.map(NewProject.init(resuming:)) ?? NewProject(in: store)
    }
    newProject?.reopen()
    newProject?.clone?.opensWhenDone = true
  }

  private func closeProject() {
    newProject?.clone?.opensWhenDone = false
    if newProject?.isUnfinished != true { newProject = nil }
  }

  /// Cancel forgets what was typed. Everything else that closes a dialog keeps it for the next time.
  func cancelDialog() {
    if overlay == .addBot { drafts[.add(.bots)] = nil }
    if overlay == .addProject {
      if let clone = newProject?.clone { store.dismiss(clone) }
      newProject = nil
    }
    show(nil)
  }

  private func submitDialog() {
    if overlay == .addBot, case .bot(let form)? = drafts[.add(.bots)] { create(form) }
    if overlay == .addProject, let newProject { submit(newProject) }
  }

  func submit(_ form: NewProject) {
    if !form.clones {
      addFolder(form)
    } else if form.canClone {
      Task { await store.startClone(form) }
    }
  }

  private func addFolder(_ form: NewProject) {
    guard form.canAdd else { return }
    hover.lock()
    Task {
      if await store.addFolder(form) {
        finish(form)
      } else if !isShowingProjectForm(form) {
        store.error = form.problem
      }
    }
  }

  private func isShowingProjectForm(_ form: NewProject) -> Bool {
    if overlay == .addProject && newProject === form { return true }
    if hover.launch?.place == .add(.projects), case .projects(let draft)? = drafts[.add(.projects)],
      draft.project === form
    {
      return true
    }
    return false
  }

  /// The project is there, so its form has nothing left to say.
  func finish(_ form: NewProject) {
    if newProject === form {
      newProject = nil
      if overlay == .addProject { show(nil) }
    }
    if case .projects(let draft)? = drafts[.add(.projects)], draft.project === form {
      if hover.launch?.place == .add(.projects) { hover.clear() }
      drafts[.add(.projects)] = nil
    }
  }

  func show(_ next: CompanionOverlay?, from opener: CGRect? = nil) {
    hover.clear()
    guard next != overlay else { return }
    if showsPanel, let next, next.requiresFullWindow { onExpand() }
    self.opener = opener
    let animate = next != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    withAnimation(animate ? .spring(response: 0.24, dampingFraction: 0.88) : nil) { overlay = next }
  }

  var hasPresentation: Bool { overlay != nil || hover.group != nil || hover.launch != nil }
  /// A panel that only the pointer keeps open takes no keys from the chat or the terminal behind it.
  private var takesKeys: Bool { overlay != nil || hover.isLocked || hover.isGroupPinned }

  /// Non-modal popovers are dismissed before dispatch. The original mouse event still goes to the
  /// clicked control. Leave the opener alone so its own toggle can close the panel exactly once.
  func dismissOutside(_ point: CGPoint, secondary: Bool = false) {
    if choices.active != nil {
      // A list is a part of its panel, also where it is longer. Its field closes it by itself.
      if choices.frame.contains(point) { return }
      if !choices.anchor.contains(point) { choices.close() }
    }
    if let overlay {
      guard !overlay.dim, !overlayFrame.contains(point) else { return }
      let trigger = overlay.trigger.flatMap { anchors[$0] } ?? opener
      if !secondary, trigger?.contains(point) == true { return }
      show(nil)
      return
    }
    if hover.launchPanel.contains(point) {
      hover.lock()
      return
    }
    if hover.launch?.anchor.contains(point) == true { return }
    if hover.launch != nil { hover.cancelLaunch() }
    if let group = hover.group, !hover.groupPanel.contains(point), !group.anchor.contains(point) {
      hover.clear()
    }
  }

  func resignKey() {
    choices.close()
    hover.clear()
    if let overlay, overlay == .quickJump || !overlay.dim { show(nil) }
  }

  func routeKey(_ key: UInt16, composing: Bool) -> Bool {
    guard !composing else { return false }
    if key == ShellKeyCode.escape, let rowDrag {
      rowDrag.cancel()
      return true
    }
    let isReturn = key == ShellKeyCode.returnKey || key == ShellKeyCode.enter
    let step = key == ShellKeyCode.downArrow ? 1 : key == ShellKeyCode.upArrow ? -1 : 0
    if choices.active != nil {
      if key == ShellKeyCode.escape {
        choices.close()
        return true
      }
      if step != 0 {
        choices.step(step)
        return true
      }
      if isReturn, choices.confirm() { return true }
    }
    if key == ShellKeyCode.escape {
      // A panel that is open to stay lies in front of everything else.
      if hover.isLocked {
        if onBack?() != true { hover.cancelLaunch() }
        return true
      }
      // A focused field or an open menu that owns Escape takes it before the presentation around it.
      if onEscape?() == true { return true }
    }
    guard hasPresentation else { return false }
    if key == ShellKeyCode.escape {
      dismissPresentation()
      return true
    }
    guard takesKeys else { return false }
    if step != 0, let onNavigate {
      onNavigate(step)
      return true
    }
    // Quick Jump's search field submits by itself.
    if isReturn, overlay != .quickJump, let onConfirm {
      onConfirm()
      return true
    }
    return false
  }
  func toggle(_ item: CompanionOverlay, from opener: CGRect? = nil) {
    show(overlay == item ? nil : item, from: opener)
  }
  /// Escape closes the innermost presentation: the panel of a +, a rail popup, then a popover or sheet.
  /// It never closes a document and never folds the island. ⌘W and the traffic lights do that.
  private func dismissPresentation() {
    if hover.launch != nil {
      hover.cancelLaunch()
    } else if hover.group != nil {
      hover.clear()
    } else {
      show(nil)
    }
  }
  /// The open file as a window can show it. Nil: only the editor or another app can.
  var filePreview: PreviewItem? {
    guard let document = store.files.document else { return nil }
    var callbacks = ChatCallbacks()
    callbacks.openURL = ExternalLink.open
    callbacks.copy = ExternalLink.copy
    return PreviewItem.document(document, of: store.selection, in: store.files, callbacks: callbacks)
  }

  func dismissFile() {
    if store.files.dirty { show(.discard) } else { store.files.close() }
  }

  /// ⌘W closes one thing at a time: a menu or a panel, the file, the Worker, then the chat or the terminal.
  /// With none of them left it hides the window.
  func closeNext() {
    if choices.active != nil {
      choices.close()
    } else if hasPresentation {
      dismissPresentation()
    } else if let dismiss = closeMenu {
      closeMenu = nil
      dismiss()
    } else {
      switch store.closeStep {
      case .file: dismissFile()
      case .worker: Task { await store.closeWorker() }
      case .tab(let target): close(target)
      case .window: onClose()
      }
    }
  }

  func close(_ target: CompanionTarget) {
    follow { [store] in await store.close(target) }
  }

  func undoClose() {
    follow { [store] in await store.undoClose() }
  }

  /// Closing a chat or bringing it back can put another one on screen. That one gets the keyboard.
  private func follow(_ change: @escaping @MainActor () async -> Void) {
    let origin = store.selection
    let epoch = beginArrival()
    Task {
      await change()
      if store.selection != origin { finishArrival(epoch) }
    }
  }

  func toggleMinimal() {
    show(nil)
    store.setMinimal(!store.minimal)
    onResize()
  }

  func locateInSidebar() {
    let expanding = store.minimal
    guard let target = store.revealSelectionInSidebar() else { return }
    show(nil)
    sidebarReveal = SidebarReveal(target: target)
    if expanding { onResize() }
  }

  func toggleFiles() {
    show(nil)
    Task {
      await store.toggleFiles()
      onResize()
    }
  }

  func mode(_ value: CompanionMode) {
    show(nil)
    Task { await store.changeMode(value) }
  }
  /// The sidebar's own +, and the empty window's button. All three tabs share one unified creation popover.
  func add() {
    store.sidebarAction()
    launch(.add(store.mode), beside: anchors["sidebarAdd"])
  }

  /// The panel of a +, as a click opens it.
  func launch(_ place: LaunchPlace, beside anchor: CGRect?) {
    if overlay != nil { show(nil) }
    hover.enterLaunch(place, anchor: anchor ?? .zero, immediate: true)
  }

  /// Something new in a row, from its menu or the empty window.
  /// - Parameter worktree: In a new worktree. A worktree's own panel has none, so its project's opens.
  func create(_ target: CompanionTarget, tool: LaunchForm.Tool = .agent, worktree: Bool = false) {
    switch target {
    case .bot, .project, .worktree:
      show(nil)
      let group = store.snapshot.parent(target)?.id
      let place = LaunchPlace.row(worktree ? group ?? target : target)
      launch(place, beside: sidebarTargets[target] ?? group.flatMap { sidebarTargets[$0] })
      guard case .task(let form)? = drafts[place] else { return }
      form.tool = tool
      if worktree {
        form.choose(tree: target)
        form.isNew = true
      }
    case .host, .terminal:
      show(nil)
      Task { await store.createTerminal(in: target) }
    }
  }

  func start(_ form: LaunchForm, at place: LaunchPlace) {
    guard form.canStart else { return }
    launch(at: place) { await form.start() }
  }

  /// - Parameter agent: Nil opens a terminal in the Bot's folder.
  func start(_ agent: LaunchAgent?, in menu: BotLaunch) {
    launch(at: .row(menu.bot)) { await menu.start(agent) }
  }

  /// Starts the selected Agent in a Bot's folder with its chosen mode, model, and effort.
  func startAgent(in menu: BotLaunch) {
    guard menu.canStartAgent else { return }
    launch(at: .row(menu.bot)) { await menu.startAgent() }
  }

  /// The panel stays until something started. Closed earlier, the window's own bar says what went wrong.
  private func launch(at place: LaunchPlace, _ start: @escaping @MainActor () async -> LaunchReport?) {
    hover.lock()
    let epoch = beginArrival()
    Task {
      let report = await start()
      let isOpen = hover.launch?.place == place
      guard let report else {
        if isOpen { store.error = nil }
        return
      }
      if isOpen { hover.clear() }
      drafts[place] = nil
      if !report.notes.isEmpty { store.error = report.notes.joined(separator: " ") }
      finishArrival(epoch)
    }
  }

  func create(_ form: BotForm) {
    guard form.canCreate else { return }
    hover.lock()
    let epoch = beginArrival()
    Task {
      let isMade = await form.create() != nil
      let place = LaunchPlace.add(.bots)
      let isOpen = overlay == .addBot || hover.launch?.place == place
      guard isMade else {
        if isOpen { store.error = nil }
        return
      }
      if isOpen { show(nil) }
      drafts[place] = nil
      finishArrival(epoch)
    }
  }

  /// Start a chat, then hand its composer the keyboard.
  func startChat(in target: CompanionTarget, agent: String? = nil) {
    show(nil)
    let epoch = beginArrival()
    Task {
      await store.newChat(in: target, agent: agent)
      finishArrival(epoch)
    }
  }

  func select(_ target: CompanionTarget) {
    show(nil)
    let epoch = beginArrival()
    Task {
      await store.select(target)
      finishArrival(epoch)
    }
  }

  /// Ask the composer to take the keyboard after the user expands the companion onto a chat or
  /// chooses one. The composer takes it only from no one and only while the chat is writable (see
  /// `ChatFocusRequest`). Popovers, sheets, an open document and terminals never get a request.
  func requestComposerFocus() {
    guard !takesKeys, hover.group == nil, showsPanel || store.files.document == nil,
      store.selection?.session != nil
    else {
      cancelComposerFocus()
      return
    }
    focusRequests += 1
    composerFocus = ChatFocusRequest(id: focusRequests)
  }

  /// The user acted first, for example by clicking, pressing Tab, opening a popover or leaving.
  /// A chat that is still loading for an earlier choice doesn't ask for the keyboard either.
  func cancelComposerFocus() {
    arrival &+= 1
    if composerFocus != nil { composerFocus = nil }
  }

  func composerFocusHandled(_ request: ChatFocusRequest) {
    if composerFocus?.id == request.id { composerFocus = nil }
  }

  /// Ask for the keyboard once the chat the user chose has loaded. Anything the user does in the
  /// meantime cancels the request, including choosing another chat.
  private func beginArrival() -> Int {
    cancelComposerFocus()
    return arrival
  }

  private func finishArrival(_ epoch: Int) {
    if arrival == epoch { requestComposerFocus() }
  }

  func quickJump() {
    store.sidebarAction()
    toggle(.quickJump)
  }

  func navigate(_ destination: QuickDestination) {
    show(nil)
    switch destination.id {
    case .show(let target): select(target)
    case .start(let id): create(.host(id))
    case .ssh(let alias): Task { await store.startSSH(alias) }
    case .port(let port):
      if let mapping = store.forwards.active.first(where: { $0.local == port }), let url = mapping.url {
        NSWorkspace.shared.open(url)
      }
    }
  }

  /// The page of one item in Orca, for everything this window leaves out.
  func openItem(_ number: Int, of bot: String) {
    guard let url = OrcaDeepLink.item(number, bot: bot), NSWorkspace.shared.open(url) else {
      store.error = "Couldn’t open Orca"
      return
    }
  }

  func openOrca() {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.stablyai.orca") else {
      store.error = "Orca not found"
      return
    }
    Task {
      do {
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        await store.revealInLocalOrca()
      } catch { store.error = "Couldn’t open Orca" }
    }
  }
}

extension View {
  /// - Parameter distance: Up to here a press is still a click.
  func windowDrag(_ ui: CompanionUI, from distance: CGFloat = 3) -> some View {
    highPriorityGesture(
      DragGesture(minimumDistance: distance, coordinateSpace: .global)
        .onChanged { _ in ui.onDrag() }
        .onEnded { _ in ui.onRelease() })
  }

  func saveAnchor(_ key: String, in ui: CompanionUI) -> some View {
    frameInCompanion { ui.anchors[key] = $0 }
  }
}
