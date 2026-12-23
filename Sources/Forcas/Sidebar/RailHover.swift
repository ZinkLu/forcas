import ForcasCore
import SwiftUI

/// Where a + stands. What can be made there follows from it.
enum LaunchPlace: Hashable {
  /// The sidebar's own +.
  case add(CompanionMode)
  /// The + of a Bot, a project or a worktree.
  case row(CompanionTarget)
}

/// Mouse positions, icon frames and menu bounds all use Companion coordinates.
/// Only the current targets are published. Pointer movement does not redraw the list.
@MainActor
final class RailHover: ObservableObject {
  struct Target: Equatable {
    let id: CompanionTarget
    var anchor: CGRect
  }

  struct Launch: Equatable {
    let place: LaunchPlace
    /// The + itself, or the row that a menu opened it for.
    var anchor: CGRect
  }

  /// An account in Usage.
  struct Account: Equatable {
    let id: Subscription.ID
    var anchor: CGRect
  }

  @Published private(set) var group: Target?
  /// The + whose panel is open.
  @Published private(set) var launch: Launch?
  /// The account under the pointer. Its tooltip only tells something, so it goes as soon as the pointer does.
  @Published private(set) var account: Account?
  var groupPanel: CGRect = .zero
  var launchPanel: CGRect = .zero
  /// A click, or a field somebody types in, keeps the panel wherever the pointer goes.
  @Published private(set) var isLocked = false
  /// A click on a rail icon pins its group popover until dismissed or another chat is chosen.
  @Published private(set) var isGroupPinned = false
  /// Runs before a panel shows and after it closed, so its form is there with it.
  var onLaunch: (LaunchPlace?) -> Void = { _ in }

  private var pointer: CGPoint?
  private var origin: CGPoint = .zero
  private var childOrigin: CGPoint = .zero
  private var pendingGroup: Target?
  private var pendingLaunch: Launch?
  private var pendingAccount: Account?
  private var opening: Task<Void, Never>?
  private var submenu: Task<Void, Never>?
  private var tip: Task<Void, Never>?
  private var exiting: Task<Void, Never>?
  private var childExit: Task<Void, Never>?
  private var overGroup = false
  private var overChild = false

  func enter(_ target: CompanionTarget, anchor: CGRect, immediate: Bool = false) {
    guard (!isLocked && !isGroupPinned) || immediate else { return }
    opening?.cancel()
    exiting?.cancel()
    exiting = nil
    pendingGroup = nil
    guard group?.id != target else { return }
    pendingGroup = Target(id: target, anchor: anchor)
    if immediate {
      openGroup()
    } else {
      opening = delayed(.milliseconds(90)) { $0.openGroup() }
    }
  }

  /// Opens the group's popover immediately and pins it so clicks work without hover timing;
  /// clicking the same pinned icon again toggles it closed.
  func togglePinned(_ target: CompanionTarget, anchor: CGRect) {
    if group?.id == target, isGroupPinned {
      closeGroup()
      return
    }
    opening?.cancel()
    exiting?.cancel()
    exiting = nil
    pendingGroup = nil
    cancelLaunch()
    isGroupPinned = true
    overGroup = false
    group = Target(id: target, anchor: anchor)
    origin = initialOrigin(in: anchor)
  }

  private func openGroup() {
    guard let target = pendingGroup else { return }
    pendingGroup = nil
    cancelLaunch()
    exiting?.cancel()
    exiting = nil
    // Equal-sized menus clamped to the same edge do not emit another geometry
    // change. Keep the previous bounds until a changed frame is reported.
    overGroup = false
    group = target
    origin = initialOrigin(in: target.anchor)
  }

  func updateGroupAnchor(_ id: CompanionTarget, to box: CGRect) {
    if pendingGroup?.id == id { pendingGroup?.anchor = box }
    if group?.id == id, group?.anchor != box {
      group?.anchor = box
      origin = initialOrigin(in: box)
    }
  }

  func leave(_ target: CompanionTarget) {
    guard pendingGroup?.id == target || group?.id == target else { return }
    if pendingGroup?.id == target {
      opening?.cancel()
      pendingGroup = nil
    }
    updateGrace()
  }

  func inside(_ value: Bool) {
    overGroup = value
    updateGrace()
  }

  /// - Parameter immediate: A click. The first one opens the panel or keeps it, the next one closes it.
  func enterLaunch(_ place: LaunchPlace, anchor: CGRect, immediate: Bool = false) {
    guard !isLocked || immediate else { return }
    submenu?.cancel()
    childExit?.cancel()
    childExit = nil
    exiting?.cancel()
    exiting = nil
    pendingLaunch = nil
    if launch?.place == place {
      if immediate { if isLocked { cancelLaunch() } else { isLocked = true } }
      return
    }
    pendingLaunch = Launch(place: place, anchor: anchor)
    if immediate {
      openLaunch(locked: true)
    } else {
      submenu = delayed(.milliseconds(90)) { $0.openLaunch(locked: false) }
    }
  }

  private func openLaunch(locked: Bool) {
    guard let next = pendingLaunch else { return }
    pendingLaunch = nil
    isLocked = locked
    overChild = false
    launchPanel = .zero
    // The sidebar's + is no part of an open popup.
    if case .add = next.place { leaveGroup() }
    onLaunch(next.place)
    launch = next
    childOrigin = initialOrigin(in: next.anchor)
  }

  func updateLaunchAnchor(_ place: LaunchPlace, to box: CGRect) {
    if pendingLaunch?.place == place { pendingLaunch?.anchor = box }
    if launch?.place == place, launch?.anchor != box {
      launch?.anchor = box
      childOrigin = initialOrigin(in: box)
    }
  }

  func leaveLaunch(_ place: LaunchPlace) {
    guard pendingLaunch?.place == place || launch?.place == place else { return }
    if pendingLaunch?.place == place {
      submenu?.cancel()
      pendingLaunch = nil
    }
    updateGrace()
  }

  func insideLaunch(_ value: Bool) {
    overChild = value
    updateGrace()
  }

  func lock() {
    guard launch != nil, !isLocked else { return }
    isLocked = true
    childExit?.cancel()
    childExit = nil
    exiting?.cancel()
    exiting = nil
  }

  func track(_ point: CGPoint) {
    pointer = point
    if let group, group.anchor.contains(point) { origin = point }
    if let launch, launch.anchor.contains(point) { childOrigin = point }
    updateGrace()
  }

  private func initialOrigin(in box: CGRect) -> CGPoint {
    if let pointer, box.contains(pointer) { return pointer }
    return CGPoint(x: box.maxX - 4, y: box.midY)
  }

  private func protected(_ anchor: CGRect?, from start: CGPoint, to panel: CGRect) -> Bool {
    guard let anchor, let pointer else { return false }
    return anchor.contains(pointer) || panel.contains(pointer)
      || (!panel.isEmpty && MagneticSnapEngine.inCorridor(origin: start, point: pointer, destination: panel))
  }

  // Keep a single grace deadline per level. A diagonal crossing can take arbitrarily
  // long. Outside the triangle continuous motion must not keep restarting the timer.
  private func updateGrace() {
    guard !isLocked else { return }
    let childSafe =
      overChild || pendingLaunch != nil || protected(launch?.anchor, from: childOrigin, to: launchPanel)
    if childSafe {
      childExit?.cancel()
      childExit = nil
    } else if launch != nil && childExit == nil {
      childExit = delayed(.milliseconds(140)) { $0.cancelLaunch() }
    }
    if isGroupPinned || childSafe || overGroup || pendingGroup != nil
      || protected(group?.anchor, from: origin, to: groupPanel)
    {
      exiting?.cancel()
      exiting = nil
    } else if group != nil && exiting == nil {
      exiting = delayed(.milliseconds(140)) { $0.closeGroup() }
    }
  }

  private func delayed(_ delay: Duration, perform: @escaping @MainActor (RailHover) -> Void)
    -> Task<Void, Never>
  {
    Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      perform(self)
    }
  }

  func cancelLaunch() {
    submenu?.cancel()
    pendingLaunch = nil
    childExit?.cancel()
    childExit = nil
    overChild = false
    if isLocked { isLocked = false }
    launchPanel = .zero
    if launch != nil {
      launch = nil
      onLaunch(nil)
    }
    updateGrace()
  }

  func enterAccount(_ id: Subscription.ID, anchor: CGRect) {
    tip?.cancel()
    pendingAccount = .init(id: id, anchor: anchor)
    tip = delayed(.milliseconds(90)) { hover in
      hover.account = hover.pendingAccount
      hover.pendingAccount = nil
    }
  }

  func moveAccount(_ id: Subscription.ID, to box: CGRect) {
    if pendingAccount?.id == id { pendingAccount?.anchor = box }
    if account?.id == id, account?.anchor != box { account?.anchor = box }
  }

  /// The pointer can reach the next account before it has left this one.
  func leaveAccount(_ id: Subscription.ID) {
    if pendingAccount?.id == id {
      tip?.cancel()
      pendingAccount = nil
    }
    if account?.id == id { account = nil }
  }

  func clear() {
    if let id = pendingAccount?.id { leaveAccount(id) }
    if let id = account?.id { leaveAccount(id) }
    closeGroup()
  }

  private func closeGroup() {
    leaveGroup()
    pointer = nil
    cancelLaunch()
  }

  private func leaveGroup() {
    opening?.cancel()
    pendingGroup = nil
    isGroupPinned = false
    if group != nil { group = nil }
    exiting?.cancel()
    exiting = nil
    groupPanel = .zero
    overGroup = false
  }
}
