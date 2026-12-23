import AppKit
import ForcasChatUI
import ForcasCore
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
  case ports
  case quickJump
  case hosts
  case addBot
  case addProject
  case newSession(CompanionTarget, worktree: Bool)
  case settings
  case context(CompanionTarget, CGPoint)
  case discard
  case discardAndQuit
  case sessionList

  var trigger: String? {
    switch self {
    case .ports: "ports"
    case .sessionList: "sessions"
    case .hosts: "sidebarAdd"
    default: nil
    }
  }

  var dim: Bool {
    switch self {
    case .subscriptions, .ports, .context, .sessionList, .hosts, .newSession: false
    default: true
    }
  }
}

struct SidebarReveal: Identifiable, Equatable {
  let id = UUID()
  let target: CompanionTarget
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
  @Published var overlay: CompanionOverlay? {
    didSet {
      guard overlay != oldValue else { return }
      choices.active = nil
      overlayFrame = .zero
      onNavigate = nil
      onConfirm = nil
      onEscape = nil
      if overlay != nil { cancelComposerFocus() }
      onOverlayChange(oldValue, overlay)
    }
  }
  @Published var pendingPairing: String?
  /// The keyboard goes to the composer when the user arrives at a chat. See `requestComposerFocus()`.
  @Published private(set) var composerFocus: ChatFocusRequest?
  private var focusRequests = 0
  private var arrival = 0
  @Published var wrapLines = false
  @Published var chatReveal: ChatReveal?
  @Published var sidebarReveal: SidebarReveal?
  /// The size of the window while the green button has it centered.
  @Published var enlarged: CGSize?
  var onClose: () -> Void = {}
  var onMinimize: () -> Void = {}
  var onZoom: () -> Void = {}
  var onToggle: () -> Void = {}
  var onSticky: () -> Void = {}
  var onExpand: () -> Void = {}
  var onQuit: () -> Void = {}
  var onDrag: () -> Void = {}
  var onRelease: () -> Void = {}
  var onResize: () -> Void = {}
  var onNavigate: ((Int) -> Void)?
  /// Return in a list without a field of its own, such as the session list.
  var onConfirm: (() -> Void)?
  /// A focused field or open menu that owns Escape closes before anything around it. Return true
  /// when it closed something. False passes Escape on, so it never folds the island by itself.
  var onEscape: (@MainActor () -> Bool)?
  var onOverlayChange: (CompanionOverlay?, CompanionOverlay?) -> Void = { _, _ in }
  var overlayFrame: CGRect = .zero
  /// The control that opened the overlay, when one control among several can.
  private(set) var opener: CGRect?
  /// The window goes on with it when the list unloads the row on the way.
  var rowDrag: RowDrag?
  var anchors: [String: CGRect] = [:]
  var sidebarTargets: [CompanionTarget: CGRect] = [:]
  var companion: CompanionLayout {
    .init(minimal: store.minimal, files: store.showingFiles, enlarged: enlarged)
  }

  init(store: CompanionStore) {
    self.store = store
  }

  func show(_ next: CompanionOverlay?, from opener: CGRect? = nil) {
    hover.clear()
    if case .newSession = next, !store.canNavigate {
      overlay = nil
      return
    }
    guard next != overlay else { return }
    self.opener = opener
    let animate = next != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    withAnimation(animate ? .spring(response: 0.24, dampingFraction: 0.88) : nil) { overlay = next }
  }

  var hasPresentation: Bool { overlay != nil || hover.group != nil || hover.branch != nil }

  /// Non-modal popovers are dismissed before dispatch. The original mouse event still goes to the
  /// clicked control. Leave the opener alone so its own toggle can close the panel exactly once.
  func dismissOutside(_ point: CGPoint, secondary: Bool = false) {
    if choices.active != nil && !choices.frame.contains(point) { choices.active = nil }
    if let overlay {
      guard !overlay.dim, !overlayFrame.contains(point) else { return }
      if !secondary, case .newSession(let target, _) = overlay, let row = sidebarTargets[target],
        row.contains(point), point.x >= row.maxX - 32
      {
        return
      }
      let trigger = overlay.trigger.flatMap { anchors[$0] } ?? opener
      if !secondary, trigger?.contains(point) == true { return }
      show(nil)
      return
    }
    if hover.branchPanel.contains(point) || hover.branch?.anchor.contains(point) == true { return }
    if hover.branch != nil { hover.cancelBranch() }
    if let group = hover.group, !hover.groupPanel.contains(point), !group.anchor.contains(point) {
      hover.clear()
    }
  }

  func resignKey() {
    choices.active = nil
    hover.clear()
    if let overlay, overlay == .quickJump || !overlay.dim { show(nil) }
  }

  func routeKey(_ key: UInt16, composing: Bool) -> Bool {
    guard !composing else { return false }
    if key == ShellKeyCode.escape, let rowDrag {
      rowDrag.cancel()
      return true
    }
    // A focused field or an open menu that owns Escape takes it before the presentation around it.
    if key == ShellKeyCode.escape, choices.active == nil, onEscape?() == true { return true }
    guard hasPresentation else { return false }
    if key == ShellKeyCode.escape {
      dismissPresentation()
      return true
    }
    if key == ShellKeyCode.downArrow || key == ShellKeyCode.upArrow, let onNavigate,
      overlay == .quickJump || overlay == .hosts || overlay == .sessionList || hover.branch != nil
    {
      onNavigate(key == ShellKeyCode.downArrow ? 1 : -1)
      return true
    }
    if key == ShellKeyCode.returnKey || key == ShellKeyCode.enter, overlay == .sessionList, let onConfirm {
      onConfirm()
      return true
    }
    return false
  }
  func toggle(_ item: CompanionOverlay, from opener: CGRect? = nil) {
    show(overlay == item ? nil : item, from: opener)
  }
  /// Escape closes the innermost presentation: an inline menu, a rail hover panel, then a popover or
  /// sheet. It never closes a document and never folds the island. ⌘W and the traffic lights do that.
  private func dismissPresentation() {
    if choices.active != nil {
      choices.active = nil
    } else if hover.branch != nil {
      hover.cancelBranch()
    } else if hover.group != nil {
      hover.clear()
    } else {
      show(nil)
    }
  }
  func dismissFile() {
    if store.files.dirty { show(.discard) } else { store.files.close() }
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
  func add() {
    store.sidebarAction()
    switch store.mode {
    case .bots: show(.addBot)
    case .projects: show(.addProject)
    case .term: show(.hosts)
    }
  }

  func create(_ target: CompanionTarget) {
    switch target {
    case .bot, .project, .worktree:
      store.sidebarAction()
      toggle(.newSession(target, worktree: false))
    case .host, .terminal:
      show(nil)
      Task { await store.createTerminal(in: target) }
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
    guard !hasPresentation, store.files.document == nil, store.selection?.session != nil else {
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
  func windowDrag(_ ui: CompanionUI) -> some View {
    highPriorityGesture(
      DragGesture(minimumDistance: 3, coordinateSpace: .global)
        .onChanged { _ in ui.onDrag() }
        .onEnded { _ in ui.onRelease() })
  }

  func saveAnchor(_ key: String, in ui: CompanionUI) -> some View {
    frameInCompanion { ui.anchors[key] = $0 }
  }
}
