import ForcasCore
import SwiftUI

/// Mouse positions, icon frames and menu bounds all use Companion coordinates.
/// Only the current targets are published. Pointer movement does not redraw the list.
@MainActor
final class RailHover: ObservableObject {
  struct Target: Equatable {
    let id: CompanionTarget
    var anchor: CGRect
  }

  /// An account in Usage.
  struct Account: Equatable {
    let id: Subscription.ID
    var anchor: CGRect
  }

  @Published private(set) var group: Target?
  @Published private(set) var branch: Target?
  /// The account under the pointer. Its tooltip only tells something, so it goes as soon as the pointer does.
  @Published private(set) var account: Account?
  var groupPanel: CGRect = .zero
  var branchPanel: CGRect = .zero

  private var pointer: CGPoint?
  private var origin: CGPoint = .zero
  private var childOrigin: CGPoint = .zero
  private var pendingGroup: Target?
  private var pendingBranch: Target?
  private var pendingAccount: Account?
  private var opening: Task<Void, Never>?
  private var submenu: Task<Void, Never>?
  private var tip: Task<Void, Never>?
  private var exiting: Task<Void, Never>?
  private var childExit: Task<Void, Never>?
  private var pinned = false
  private var overGroup = false
  private var overChild = false

  func enter(_ target: CompanionTarget, anchor: CGRect, immediate: Bool = false) {
    guard !pinned || immediate else { return }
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

  private func openGroup() {
    guard let target = pendingGroup else { return }
    pendingGroup = nil
    cancelBranch()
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

  func enterBranch(_ target: CompanionTarget, anchor: CGRect, immediate: Bool = false) {
    guard !pinned || immediate else { return }
    submenu?.cancel()
    childExit?.cancel()
    childExit = nil
    exiting?.cancel()
    exiting = nil
    pendingBranch = nil
    if branch?.id == target {
      if immediate {
        if pinned { cancelBranch() } else { pinned = true }
      }
      return
    }
    pendingBranch = Target(id: target, anchor: anchor)
    if immediate {
      openBranch(pinned: true)
    } else {
      submenu = delayed(.milliseconds(90)) { $0.openBranch(pinned: false) }
    }
  }

  private func openBranch(pinned: Bool) {
    guard let target = pendingBranch else { return }
    pendingBranch = nil
    self.pinned = pinned
    overChild = false
    branch = target
    childOrigin = initialOrigin(in: target.anchor)
  }

  func updateBranchAnchor(_ id: CompanionTarget, to box: CGRect) {
    if pendingBranch?.id == id { pendingBranch?.anchor = box }
    if branch?.id == id, branch?.anchor != box {
      branch?.anchor = box
      childOrigin = initialOrigin(in: box)
    }
  }

  func leaveBranch(_ id: CompanionTarget) {
    guard pendingBranch?.id == id || branch?.id == id else { return }
    if pendingBranch?.id == id {
      submenu?.cancel()
      pendingBranch = nil
    }
    updateGrace()
  }

  func insideChild(_ value: Bool) {
    overChild = value
    updateGrace()
  }

  func track(_ point: CGPoint) {
    pointer = point
    if let group, group.anchor.contains(point) { origin = point }
    if let branch, branch.anchor.contains(point) { childOrigin = point }
    updateGrace()
  }

  private func initialOrigin(in box: CGRect) -> CGPoint {
    if let pointer, box.contains(pointer) { return pointer }
    return CGPoint(x: box.maxX - 4, y: box.midY)
  }

  private func protected(_ target: Target?, from start: CGPoint, to panel: CGRect) -> Bool {
    guard let target, let pointer else { return false }
    return target.anchor.contains(pointer) || panel.contains(pointer)
      || (!panel.isEmpty && MagneticSnapEngine.inCorridor(origin: start, point: pointer, destination: panel))
  }

  // Keep a single grace deadline per level. A diagonal crossing can take arbitrarily
  // long. Outside the triangle continuous motion must not keep restarting the timer.
  private func updateGrace() {
    guard !pinned else { return }
    let childSafe = overChild || pendingBranch != nil || protected(branch, from: childOrigin, to: branchPanel)
    if childSafe {
      childExit?.cancel()
      childExit = nil
    } else if branch != nil && childExit == nil {
      childExit = delayed(.milliseconds(140)) { $0.cancelBranch() }
    }
    if childSafe || overGroup || pendingGroup != nil || protected(group, from: origin, to: groupPanel) {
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

  func cancelBranch() {
    submenu?.cancel()
    pendingBranch = nil
    childExit?.cancel()
    childExit = nil
    if branch != nil { branch = nil }
    overChild = false
    pinned = false
    branchPanel = .zero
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
    opening?.cancel()
    pendingGroup = nil
    if group != nil { group = nil }
    exiting?.cancel()
    exiting = nil
    groupPanel = .zero
    overGroup = false
    pointer = nil
    cancelBranch()
  }
}
