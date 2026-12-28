import AppKit
import ForcasCore
import SwiftUI

/// Carries a row through its list with the pointer. All positions are in the window.
@MainActor @Observable
final class RowCarrier<ID: Hashable & Sendable> {
  struct Row: Equatable {
    let id: ID
    /// From the top of the row to the pointer.
    let grab: CGFloat
    var pointer: CGFloat
    /// It was let go and glides into its place.
    var isLanding = false
  }

  /// What the list knows about its rows.
  struct Work {
    let ui: CompanionUI
    /// Nil moves everything at once.
    let animation: Animation?
    let plan: (ID) -> DragPlan<ID>?
    /// Saves the new order. The number is the place that the row goes to.
    let reorder: (DragPlan<ID>, Int) -> Void
  }

  private(set) var held: Row?
  /// The part of the window that shows the list.
  var viewport: CGRect = .zero
  /// The top of the list, which moves while it scrolls. It only has to redraw the list during a drag.
  private(set) var top: CGFloat = 0
  @ObservationIgnored private var origin: CGFloat = 0
  @ObservationIgnored private var isPressed = false
  /// This press already dropped its row, or Escape gave the row back.
  @ObservationIgnored private var isSpent = false
  @ObservationIgnored private var work: Work?

  func listMoved(to y: CGFloat) {
    origin = y
    if held != nil { top = y }
  }

  /// Where the held row would land now. On its way there it already has that place.
  func place(in plan: DragPlan<ID>) -> Int? {
    held.map { $0.isLanding ? plan.home : plan.place(at: $0.pointer - $0.grab - top) }
  }

  /// How far below the top of the viewport the held row floats. It never leaves the viewport.
  func offset(in plan: DragPlan<ID>, height: CGFloat) -> CGFloat {
    guard let held else { return 0 }
    let y = held.isLanding ? plan.top(of: plan.home) + top : held.pointer - held.grab
    return min(max(0, viewport.height - height), max(0, y - viewport.minY))
  }

  // MARK: Dragging

  func gesture(_ id: ID, pressed: GestureState<Bool>, _ work: Work) -> some Gesture {
    DragGesture(minimumDistance: 5, coordinateSpace: .named("Companion"))
      .updating(pressed) { _, isPressed, _ in isPressed = true }
      .onChanged { event in
        if self.held == nil || self.held?.isLanding == true {
          self.lift(id, at: event.startLocation.y, work)
        }
        if self.held?.id == id { self.move(to: event.location.y) }
      }
      .onEnded { _ in self.drop() }
  }

  /// The list can unload the row that the press began on. The window then goes on with the drag.
  func pressChanged(_ pressed: Bool) {
    isPressed = pressed
    guard !pressed else { return }
    isSpent = false
    if NSEvent.pressedMouseButtons & 1 == 0 { cancel() }
  }

  private func lift(_ id: ID, at y: CGFloat, _ work: Work) {
    guard !isSpent, let plan = work.plan(id) else { return }
    top = origin
    withAnimation(work.animation) {
      held = Row(id: id, grab: y - top - plan.top(of: plan.home), pointer: y)
    }
    if self.work == nil { NSCursor.closedHand.push() }
    self.work = work
    work.ui.rowDrag = .init(
      move: { [weak self] in self?.move(to: $0) }, drop: { [weak self] in self?.drop() },
      cancel: { [weak self] in self?.cancel() })
  }

  private func move(to y: CGFloat) {
    if held?.isLanding == false { held?.pointer = y }
  }

  private func drop() {
    guard let row = held, !row.isLanding, let work else { return }
    if let plan = work.plan(row.id), let place = place(in: plan), place != plan.home {
      work.reorder(plan, place)
    }
    land(row)
  }

  private func cancel() {
    if let row = held, !row.isLanding { land(row) }
  }

  /// The order is settled. The row glides from the pointer to its place, and only then belongs to the list.
  private func land(_ row: Row) {
    let animation = work?.animation
    letGo()
    isSpent = isPressed
    var landing = row
    landing.isLanding = true
    guard let animation else {
      held = nil
      return
    }
    withAnimation(animation, completionCriteria: .logicallyComplete) {
      held = landing
    } completion: {
      if self.held == landing { withAnimation(animation) { self.held = nil } }
    }
  }

  func letGo() {
    guard let work else { return }
    work.ui.rowDrag = nil
    self.work = nil
    NSCursor.pop()
  }

  /// Drops any held row immediately without landing animation (for example when switching modes).
  func reset() {
    letGo()
    held = nil
    isSpent = false
  }

  // MARK: Scrolling

  /// The edge of the list that the held row waits at.
  fileprivate var edge: Edge? {
    guard let held, !held.isLanding, !viewport.isEmpty else { return nil }
    if held.pointer < viewport.minY + 16 { return .top }
    if held.pointer > viewport.maxY - 16 { return .bottom }
    return nil
  }

  fileprivate func neighbor(at edge: Edge) -> ID? {
    guard let held, let plan = work?.plan(held.id), let place = place(in: plan) else { return nil }
    let start = viewport.minY - top
    return plan.sibling(beyond: start...(start + viewport.height), above: edge == .top, at: place)
  }
}

extension View {
  /// The row in the list and the one under the pointer change places without fading into each other.
  func hiddenAtOnce(_ isHidden: Bool) -> some View {
    animation(nil) { $0.opacity(isHidden ? 0 : 1) }
  }

  /// The list of the carrier's rows. It scrolls on while a row is held at its edge.
  func carriesRows<ID>(
    _ carrier: RowCarrier<ID>, pressed: Bool, reader: ScrollViewProxy, animation: Animation?
  ) -> some View {
    frameInCompanion { carrier.viewport = $0 }
      .onChange(of: pressed) { carrier.pressChanged($1) }
      .onDisappear { carrier.letGo() }
      .task(id: carrier.edge) {
        while let edge = carrier.edge {
          do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
          guard !Task.isCancelled, let next = carrier.neighbor(at: edge) else { return }
          withAnimation(animation) { reader.scrollTo(next, anchor: edge == .top ? .top : .bottom) }
        }
      }
  }
}
