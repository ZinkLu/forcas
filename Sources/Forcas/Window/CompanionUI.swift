import AppKit
import ForcasCore
import SwiftUI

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

  var inSheet: Bool {
    if case .newSession = self { return true }
    return false
  }

  var trigger: String? {
    switch self {
    case .subscriptions: "subscriptions"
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

/// Window-level presentation state. RPCs and ownership stay in CompanionStore.
@MainActor
final class CompanionUI: ObservableObject {
  let store: CompanionStore
  let hover = RailHover()
  let choices = InlineChoices()
  @Published var overlay: CompanionOverlay? {
    didSet {
      guard overlay != oldValue else { return }
      choices.active = nil
      overlayFrame = .zero
      onNavigate = nil
      onEscape = nil
      onOverlayChange(oldValue, overlay)
    }
  }
  @Published var pendingPairing: String?
  var onClose: () -> Void = {}
  var onMinimize: () -> Void = {}
  var onZoom: () -> Void = {}
  var onToggle: () -> Void = {}
  var onExpand: () -> Void = {}
  var onQuit: () -> Void = {}
  var onDrag: () -> Void = {}
  var onRelease: () -> Void = {}
  var onResize: () -> Void = {}
  var onNavigate: ((Int) -> Void)?
  /// A focused field or open menu that owns Escape closes before anything around it. Return true
  /// when it closed something. False passes Escape on, so it never folds the island by itself.
  var onEscape: (@MainActor () -> Bool)?
  var onOverlayChange: (CompanionOverlay?, CompanionOverlay?) -> Void = { _, _ in }
  var overlayFrame: CGRect = .zero
  var anchors: [String: CGRect] = [:]
  var sidebarTargets: [CompanionTarget: CGRect] = [:]
  var companion: CompanionLayout { .init(minimal: store.minimal, files: store.showingFiles) }

  init(store: CompanionStore) {
    self.store = store
  }

  func show(_ next: CompanionOverlay?) {
    hover.clear()
    if case .newSession = next, !store.canNavigate {
      overlay = nil
      return
    }
    guard next != overlay else { return }
    let animate = next != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    withAnimation(animate ? .spring(response: 0.24, dampingFraction: 0.88) : nil) { overlay = next }
  }

  var hasPresentation: Bool { overlay != nil || hover.group != nil || hover.branch != nil }

  /// Non-modal popovers are dismissed before dispatch. The original mouse event still goes to the
  /// clicked control. Leave the opener alone so its own toggle can close the panel exactly once.
  func dismissOutside(_ point: CGPoint, secondary: Bool = false) {
    if choices.active != nil && !choices.frame.contains(point) { choices.active = nil }
    if let overlay {
      guard !overlay.dim, !overlay.inSheet, !overlayFrame.contains(point) else { return }
      if !secondary, let key = overlay.trigger, anchors[key]?.contains(point) == true { return }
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
    if let overlay, overlay == .quickJump || (!overlay.inSheet && !overlay.dim) { show(nil) }
  }

  func routeKey(_ key: UInt16, composing: Bool) -> Bool {
    guard !composing else { return false }
    // A focused field or an open menu that owns Escape takes it before the presentation around it.
    if key == 53, choices.active == nil, onEscape?() == true { return true }
    guard hasPresentation else { return false }
    if key == 53 {
      dismissPresentation()
      return true
    }
    if key == 125 || key == 126, let onNavigate,
      overlay == .quickJump || overlay == .hosts || hover.branch != nil
    {
      onNavigate(key == 125 ? 1 : -1)
      return true
    }
    return false
  }
  func toggle(_ item: CompanionOverlay) {
    show(overlay == item ? nil : item)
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
    show(nil)
    switch target {
    case .bot: Task { await store.newChat(in: target) }
    case .project, .worktree:
      store.sidebarAction()
      show(.newSession(target, worktree: false))
    case .host, .terminal: Task { await store.createTerminal(in: target) }
    }
  }

  func select(_ target: CompanionTarget) {
    show(nil)
    Task { await store.select(target) }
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
