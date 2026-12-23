import AppKit
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

@MainActor
final class WindowContractTests: XCTestCase {
  func testFullBleedWindowAndDrawerColumns() {
    let expected: [(Bool, Bool, CGFloat, CGFloat, CGFloat)] = [
      (false, false, 864, 240, 624), (true, false, 720, 36, 684),
      (false, true, 1080, 240, 632), (true, true, 936, 36, 692)
    ]
    let display = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1500, height: 900),
      visible: .init(x: 0, y: 0, width: 1500, height: 860), scale: 2)
    for (minimal, files, width, leading, center) in expected {
      let layout = CompanionLayout(minimal: minimal, files: files)
      XCTAssertEqual(layout.size, CGSize(width: width, height: 632))
      XCTAssertEqual(layout.size, display.companion(minimal: minimal, files: files).size)
      XCTAssertEqual(layout.leading, leading)
      XCTAssertEqual(layout.center, center)
      XCTAssertEqual(CompanionViewport(layout).drawer, files ? 208 : 0)
      XCTAssertEqual(layout.size.height - CompanionLayout.header, 588)
    }
  }

  func testColumnsShareTheWidthOfACenteredWindow() {
    let large = CGSize(width: 1120, height: 760)
    for (minimal, files, center) in [
      (false, false, 880), (true, false, 1084), (false, true, 672), (true, true, 876)
    ] {
      let layout = CompanionLayout(minimal: minimal, files: files, enlarged: large)
      XCTAssertEqual(layout.size, large)
      XCTAssertEqual(layout.center, CGFloat(center))
      XCTAssertEqual(CompanionViewport(layout).drawer, files ? 208 : 0)
      // Popups may use the additional height.
      XCTAssertEqual(layout.popoverTop(700, height: 200), 552)
    }
  }

  func testTheGreenButtonCentersTheWindowOnItsDisplayAndBringsItBack() async throws {
    let ui = try await RenderExamples.window(.bots)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    // The panel stays hidden, so every change is immediate.
    XCTAssertFalse(controller.panel.isVisible)
    let display = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first).visibleFrame
    let before = controller.panel.frame
    XCTAssertEqual(before.size, CGSize(width: 864, height: 632))
    ui.onZoom()
    let large = controller.panel.frame
    XCTAssertEqual(
      large.size, CGSize(width: min(1120, display.width - 48), height: min(760, display.height - 48)))
    XCTAssertEqual(large.midX, display.midX, accuracy: 1)
    XCTAssertEqual(large.midY, display.midY, accuracy: 1)
    XCTAssertEqual(ui.companion.size, large.size)
    ui.toggleMinimal()
    XCTAssertEqual(ui.companion.size, large.size)
    XCTAssertEqual(ui.companion.leading, 36)
    ui.toggleMinimal()
    ui.onZoom()
    XCTAssertEqual(controller.panel.frame, before)
    XCTAssertNil(ui.enlarged)
  }

  func testTheWayToTheMiddleHasASpringOfItsOwn() throws {
    let display = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1512, height: 982),
      visible: .init(x: 0, y: 60, width: 1512, height: 890), scale: 2)
    var place = WindowPlace()
    place.drop(at: .init(x: 500, y: 900))
    let small = place.frame(minimal: false, files: false, on: display)
    place.zoom(from: small)
    let large = place.frame(minimal: false, files: false, on: display)
    let layout = CompanionLayout(minimal: false, files: false, enlarged: large.size)
    let start = IslandPose.expanded(small, layout: .init(minimal: false, files: false))
    let end = IslandPose.expanded(large, layout: layout)
    let move = IslandTransition(
      from: start, to: end, began: 0, velocity: 0, display: display, spring: .zoom)
    XCTAssertEqual(move.spring, .init(response: 0.42, damping: 0.88))
    for step in 0...40 {
      guard let pose = move.pose(at: Double(step) / 60) else { break }
      XCTAssertTrue(move.canvas.contains(pose.frame))
      XCTAssertEqual(pose.viewport?.leading, 240)
      XCTAssertEqual(pose.viewport?.size, pose.frame.size)
    }
    XCTAssertNil(move.pose(at: 0.7))
    let other = IslandTransition(from: start, to: end, began: 0, velocity: 0, display: display)
    XCTAssertEqual(other.spring, .init(response: 0.28, damping: 0.86))
  }

  func testClickTogglesStickyChatAndOnlyVisibleShapesInterceptMouseEvents() throws {
    let display = DisplayGeometry(
      frame: .init(x: -1380, y: 150, width: 1380, height: 900),
      visible: .init(x: -1380, y: 150, width: 1380, height: 875), scale: 2)
    let island = display.indicator(idle: false, quota: false)
    let folded = IslandPose.indicator(island)
    let sticky = IslandPose.indicator(island, sticky: display.stickyChat(below: island))
    XCTAssertEqual(IslandPresentation.notch.tappingNotch, .sticky)
    XCTAssertEqual(IslandPresentation.sticky.tappingNotch, .notch)
    XCTAssertEqual(IslandPresentation.window.tappingNotch, .window)
    let animation = IslandTransition(from: folded, to: sticky, began: 0, velocity: 0, display: display)
    XCTAssertTrue(animation.canvas.contains(sticky.footprint))
    let sample = try XCTUnwrap(animation.pose(at: 0.05))
    XCTAssertTrue((0.01...0.99).contains(sample.reveal))
    let rect = sticky.local(in: animation.canvas)
    let chat = try XCTUnwrap(sticky.stickyLocal(in: animation.canvas))
    XCTAssertEqual(chat.size, .init(width: 384, height: 336))
    XCTAssertEqual(chat.minY - rect.maxY, 4)
    for point in [CGPoint(x: chat.midX, y: chat.midY), CGPoint(x: rect.midX, y: rect.minY + 1)] {
      XCTAssertTrue(sticky.contains(point, in: animation.canvas))
    }
    for point in [
      CGPoint.zero, CGPoint(x: rect.midX, y: rect.maxY + 2), CGPoint(x: chat.minX + 1, y: chat.minY + 1),
      CGPoint(x: rect.minX + 1, y: rect.maxY - 1), CGPoint(x: rect.minX - 3, y: rect.midY)
    ] {
      XCTAssertFalse(sticky.contains(point, in: animation.canvas))
    }
    let reduced = IslandTransition(
      from: folded, to: sticky, began: 0, velocity: 0, display: display, reduced: true)
    XCTAssertEqual(reduced.pose(at: 0.08), sticky)
    XCTAssertNil(reduced.pose(at: 0.17))
  }

  func testNativeNotchClickAndQuotaShortcut() async throws {
    _ = NSApplication.shared
    let quota = try await RenderExamples.window(.bots, snapshot: .init(bots: [RenderExamples.bots()[0]]))
    for ui in [RenderExamples.indicator(.working), quota] {
      var presentation = IslandPresentation.notch
      ui.onSticky = { presentation = presentation.tappingNotch }
      ui.onExpand = { presentation = .window }
      let isQuota = ui === quota
      XCTAssertEqual(IndicatorProfile(ui.store).quota, isQuota)
      let bounds = CGRect(x: 0, y: 0, width: isQuota ? 144 : 104, height: 28)
      let root = IslandIndicator(ui: ui).frame(width: bounds.width, height: bounds.height)
        .environment(\.allowsRuntimeRequests, false)
      let host = NSHostingView(rootView: root)
      let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      host.sizingOptions = []
      window.contentView = host
      defer {
        window.contentView = nil
        window.close()
      }
      host.frame = bounds
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(110))
      host.layoutSubtreeIfNeeded()
      if isQuota {
        try clickCompanion(host, at: CGPoint(x: 114, y: 14))
        XCTAssertEqual(presentation, .window)
        XCTAssertEqual(ui.overlay, .subscriptions)
      } else {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        try clickCompanion(host, at: point)
        XCTAssertEqual(presentation, .sticky)
        try clickCompanion(host, at: point)
        XCTAssertEqual(presentation, .notch)
      }
    }
  }

  func testDragGeometryAndHandoffUseIndependentProgress() {
    let display = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1440, height: 900),
      visible: .init(x: 0, y: 0, width: 1440, height: 875), scale: 2)
    let ui = RenderExamples.indicator(.working)
    let profile = IndicatorProfile(ui.store)
    let island = IslandPose.indicator(profile.rect(on: display))
    let start = CGPoint(x: island.frame.midX, y: island.frame.midY)
    func sample(_ distance: CGFloat, reduced: Bool = false) -> IslandDragSample {
      .init(
        initial: island, docked: true, start: start, pointer: .init(x: start.x, y: start.y - distance),
        velocity: .zero, display: display, profile: profile, reduceMotion: reduced)
    }
    XCTAssertEqual(sample(20).pose.frame.size, .init(width: 112, height: 36))
    XCTAssertEqual(sample(32).pose.frame.size, .init(width: 128, height: 48))
    XCTAssertEqual(sample(36).pose.frame.size, .init(width: 176, height: 64))
    XCTAssertEqual(sample(60).pose.frame.size, .init(width: 336, height: 156))
    XCTAssertEqual(sample(60).release, .returnToNotch)
    XCTAssertEqual(sample(98, reduced: true).pose, island)
    XCTAssertEqual(sample(98, reduced: true).release, .openWindow)
    XCTAssertEqual(IslandHandoff(ui: ui, progress: 0.16).glyphOpacity, 0.6, accuracy: 0.001)
    XCTAssertEqual(IslandHandoff(ui: ui, progress: 0.4).glyphOpacity, 0)
    XCTAssertEqual(IslandHandoff(ui: ui, progress: 0.4).previewProgress, 0)
    XCTAssertEqual(IslandHandoff(ui: ui, progress: 1).previewProgress, 1)
  }

  func testStickyAndFullWindowKeepTheSameDraftAndRestoreChatFromTerminal() async throws {
    let ui = try await RenderExamples.window(.bots, minimal: true)
    ui.store.session.activeSessionId = RenderExamples.chat.session
    let draft = ui.store.session.activeDraft
    draft.text = "Continue with the selected test"
    ui.store.setVisible(false)
    ui.store.setVisible(true)
    ui.store.showingFiles = true
    ui.store.prepareFullWindow()
    XCTAssertEqual(ui.companion.size, .init(width: 864, height: 632))
    XCTAssertTrue(ui.store.session.activeDraft === draft)
    XCTAssertEqual(ui.store.session.activeDraft.text, "Continue with the selected test")
    XCTAssertEqual(ui.store.snapshot.recentChat, RenderExamples.agent)
    XCTAssertNil(CompanionSnapshot(terminals: RenderExamples.terminals()).recentChat)
  }

  func testOnlyUnreadAndPendingUseMediumAndTerminalsCannotInheritStatus() {
    XCTAssertFalse(CompanionActivity.idle.emphasized)
    XCTAssertFalse(CompanionActivity.working.emphasized)
    XCTAssertTrue(CompanionActivity.needsYou.emphasized)
    XCTAssertTrue(CompanionActivity.unread.emphasized)
    let chat = CompanionRow(
      RenderExamples.chat, title: "Verification", icon: .asset("bot"), activity: .unread)
    XCTAssertEqual(chat.visibleActivity(), .unread)
    XCTAssertEqual(chat.visibleActivity(selected: true), .idle)
    XCTAssertEqual(CompanionActivity.unread.mark.diameter, 4.5)
    XCTAssertEqual(CompanionActivity.working.mark.diameter, 8)
    XCTAssertEqual(CompanionActivity.needsYou.mark.diameter, 6)
    XCTAssertEqual(ActivityDot.slot, 12)
    XCTAssertEqual(CompanionType.label.medium, Font.system(size: 12, weight: .medium).monospacedDigit())
    let targets: [CompanionTarget] = [
      .host("dev"), RenderExamples.terminal,
      .worktree(source: "desktop", key: RenderExamples.main, tab: .pane("shell"))
    ]
    for id in targets {
      for activity in [CompanionActivity.working, .unread, .needsYou, .idle] {
        let row = CompanionRow(id, title: "swift test", icon: .asset("terminal"), activity: activity)
        XCTAssertEqual(row.activity, activity)
        XCTAssertEqual(row.visibleActivity().mark, .idle)
        XCTAssertFalse(row.visibleActivity().emphasized)
      }
    }
  }

  func testPendingDestinationsUseChatIdentityAndRepeatRequests() async throws {
    let ui = try await RenderExamples.window(.bots)
    let group = RenderExamples.bots()[1]
    let requests = BotRequest.list(for: group, in: ui.store)
    XCTAssertEqual(requests.map(\.id.chat), [group.rows[0].id])
    XCTAssertTrue(BotRequest.list(for: RenderExamples.projects()[0], in: ui.store).isEmpty)
    ui.store.session.activeSessionId = RenderExamples.chat.session
    let prompt = BotRequest(
      id: .init(chat: RenderExamples.chat, item: .message("prompt")), title: "Which branch?")
    ui.overlay = .sessionList
    prompt.open(in: ui)
    let first = try XCTUnwrap(ui.chatReveal)
    XCTAssertNil(ui.overlay)
    XCTAssertEqual(first.destination, .message("prompt"))
    prompt.open(in: ui)
    XCTAssertNotEqual(first, ui.chatReveal)
  }
}
