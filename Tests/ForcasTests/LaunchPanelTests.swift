import AppKit
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

/// The panels of a +, their lists and the two dialogs: who gets the keys, what stays, and their sizes in
/// `new-task-panel.elyx`.
@MainActor
final class LaunchPanelTests: XCTestCase {
  private let plus = CGRect(x: 200, y: 124, width: 24, height: 24)
  private let worktree = LaunchPlace.row(RenderExamples.branch)
  private let project = LaunchPlace.row(RenderExamples.project)

  private func press(_ key: UInt16, in ui: CompanionUI) -> Bool { ui.routeKey(key, composing: false) }

  private func task(_ ui: CompanionUI, at place: LaunchPlace) throws -> LaunchForm {
    var form: LaunchForm?
    if case .task(let task)? = ui.drafts[place] { form = task }
    return try XCTUnwrap(form, "No panel at this +")
  }

  // MARK: - Keys

  func testAPanelUnderThePointerLeavesTheKeysToTheChat() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.hover.enterLaunch(worktree, anchor: plus)
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertEqual(ui.hover.launch?.place, worktree)
    var starts = 0
    ui.onConfirm = { starts += 1 }
    XCTAssertFalse(press(ShellKeyCode.returnKey, in: ui))
    XCTAssertFalse(press(ShellKeyCode.downArrow, in: ui))

    // The first click keeps it, wherever the pointer goes, and gives it the keys.
    ui.launch(worktree, beside: plus)
    XCTAssertTrue(ui.hover.isLocked)
    XCTAssertTrue(press(ShellKeyCode.returnKey, in: ui))
    XCTAssertEqual(starts, 1)
    ui.hover.track(.init(x: 700, y: 500))
    ui.hover.leaveLaunch(worktree)
    try await Task.sleep(for: .milliseconds(180))
    XCTAssertEqual(ui.hover.launch?.place, worktree)

    // The next one closes it, and its keys go with it.
    ui.launch(worktree, beside: plus)
    XCTAssertNil(ui.hover.launch)
    XCTAssertFalse(ui.hover.isLocked)
    XCTAssertNil(ui.onConfirm)
    XCTAssertFalse(press(ShellKeyCode.returnKey, in: ui))
  }

  func testTheKeyboardStillReachesAChatThatOpensWhileThePointerRestsOnAPlus() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.requestComposerFocus()
    let request = try XCTUnwrap(ui.composerFocus)
    ui.hover.enterLaunch(worktree, anchor: plus)
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertNotNil(ui.hover.launch)
    XCTAssertEqual(ui.composerFocus, request)
    ui.launch(worktree, beside: plus)
    ui.requestComposerFocus()
    XCTAssertNil(ui.composerFocus, "a panel that stays has the keyboard")
  }

  func testEscapeClosesOneThingAtATime() async throws {
    let ui = try await RenderExamples.window(.projects)
    var searches = 0
    ui.onEscape = {
      searches += 1
      return true
    }
    ui.hover.enterLaunch(worktree, anchor: plus)
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
    XCTAssertEqual(searches, 1, "the search field in the drawer comes before a panel under the pointer")
    XCTAssertNotNil(ui.hover.launch)

    ui.launch(worktree, beside: plus)
    var pages = 1
    ui.onBack = {
      guard pages > 0 else { return false }
      pages -= 1
      return true
    }
    ui.choices.open("Model", at: plus) { [ChoiceItem(id: "a", title: "A") {}] }
    XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
    XCTAssertNil(ui.choices.active)
    XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
    XCTAssertEqual(pages, 0)
    XCTAssertNotNil(ui.hover.launch)
    XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
    XCTAssertNil(ui.hover.launch)
    XCTAssertEqual(searches, 1)
  }

  func testAListIsAPartOfItsPanel() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.launch(worktree, beside: plus)
    ui.hover.launchPanel = .init(x: 232, y: 124, width: 288, height: 308)
    let field = CGRect(x: 300, y: 352, width: 208, height: 28)
    ui.choices.open("Effort", at: field) { [ChoiceItem(id: "low", title: "Low") {}] }
    // It reaches beyond the panel, and other lines leave it where it is.
    ui.choices.frame = .init(x: 300, y: 384, width: 208, height: 120)
    ui.choices.open("Effort", at: field) { [ChoiceItem(id: "high", title: "High") {}] }
    ui.dismissOutside(.init(x: 400, y: 480))
    XCTAssertEqual(ui.choices.active, "Effort")
    // Its field closes it by itself.
    ui.dismissOutside(.init(x: 400, y: 360))
    XCTAssertEqual(ui.choices.active, "Effort")
    ui.dismissOutside(.init(x: 260, y: 140))
    XCTAssertNil(ui.choices.active)
    XCTAssertNotNil(ui.hover.launch, "that click was in the panel")
    ui.dismissOutside(.init(x: 700, y: 480))
    XCTAssertNil(ui.hover.launch)
  }

  // MARK: - Lists

  func testAListSkipsWhatCannotBePicked() {
    let choices = InlineChoices()
    var picked: [String] = []
    func line(_ id: String, isSelected: Bool = false, isEnabled: Bool = true) -> ChoiceItem {
      ChoiceItem(id: id, title: id, isSelected: isSelected, isEnabled: isEnabled) { picked.append(id) }
    }
    choices.open("Model", at: .zero) {
      [line("a"), line("b", isEnabled: false), line("c", isSelected: true)]
    }
    XCTAssertEqual(choices.cursor, AnyHashable("c"), "it starts on the chosen one")
    choices.step(1)
    XCTAssertEqual(choices.cursor, AnyHashable("a"))
    choices.step(1)
    XCTAssertEqual(choices.cursor, AnyHashable("c"))
    choices.step(-1)
    choices.point(at: choices.items[1])
    XCTAssertEqual(choices.cursor, AnyHashable("a"), "the pointer can't pick it either")
    XCTAssertTrue(choices.confirm())
    XCTAssertEqual(picked, ["a"])
    XCTAssertNil(choices.active)
    XCTAssertTrue(choices.items.isEmpty)
  }

  func testReturnStaysWithAFieldUntilTheArrowsReachItsList() {
    let choices = InlineChoices()
    var path = "~/"
    choices.open("Path", at: .zero, picks: false) {
      [ChoiceItem(id: path, title: "work", isSelected: true, keepsOpen: true) { path += "work/" }]
    }
    XCTAssertFalse(choices.confirm())
    choices.point(at: choices.items[0])
    XCTAssertFalse(choices.confirm(), "the pointer can be there by chance")
    choices.step(1)
    XCTAssertTrue(choices.confirm())
    XCTAssertEqual(path, "~/work/")
    XCTAssertEqual(choices.active, "Path", "the folders in it come next")
    XCTAssertNil(choices.cursor)
  }

  func testAListHangsBelowItsFieldOrAboveItWhereTheWindowEnds() {
    XCTAssertEqual(ChoiceList.height(rows: 3, rules: 1), 96)
    XCTAssertEqual(ChoiceList.height(rows: 3, rules: 0), 92)
    XCTAssertEqual(ChoiceList.height(rows: 30, rules: 1), 232, "eight lines, and the rest scrolls")
    let window = CompanionLayout(minimal: false, files: false).size
    let field = CGRect(x: 300, y: 300, width: 208, height: 28)
    XCTAssertEqual(ChoiceList.top(beside: field, height: 120, in: window), 332)
    let low = field.offsetBy(dx: 0, dy: 250)
    XCTAssertEqual(ChoiceList.top(beside: low, height: 120, in: window), 426)
  }

  // MARK: - What stays

  func testWhatWasTypedComesBackUntilItIsUsedOrCancelled() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.launch(project, beside: plus)
    let form = try task(ui, at: project)
    form.isNew = true
    form.branch = "feat/x"
    ui.hover.cancelLaunch()
    ui.launch(worktree, beside: plus)
    ui.launch(project, beside: plus)
    XCTAssertIdentical(try task(ui, at: project), form)
    form.branch = ""
    ui.hover.cancelLaunch()
    ui.launch(project, beside: plus)
    XCTAssertNotIdentical(try task(ui, at: project), form, "nothing was typed")
    XCTAssertFalse(try task(ui, at: project).isNew)

    ui.show(.addProject)
    let first = try XCTUnwrap(ui.newProject)
    first.path = "~/work"
    XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
    XCTAssertNil(ui.overlay)
    ui.show(.addProject)
    XCTAssertIdentical(ui.newProject, first)
    ui.cancelDialog()
    XCTAssertNil(ui.overlay)
    ui.show(.addProject)
    XCTAssertEqual(ui.newProject?.path, "")
  }

  /// No window here, so nothing in this test can come from a view that SwiftUI builds.
  func testADialogHasItsPageAndReturnAsSoonAsItOpens() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.show(.addBot)
    XCTAssertTrue(press(ShellKeyCode.returnKey, in: ui))
    ui.show(.addProject)
    let form = try XCTUnwrap(ui.newProject)
    XCTAssertFalse(form.clones)
    XCTAssertTrue(press(ShellKeyCode.returnKey, in: ui))
    XCTAssertEqual(ui.overlay, .addProject, "nothing was typed, so nothing is added")

    form.url = "https://git.example.com/fireside.git"
    ui.show(nil)
    XCTAssertNil(ui.onConfirm)
    ui.show(.addProject)
    XCTAssertIdentical(ui.newProject, form)
    XCTAssertTrue(form.clones, "it comes back on the page with the URL")
    XCTAssertNotNil(ui.onConfirm)

    form.path = "~/work"
    ui.show(nil)
    ui.show(.addProject)
    XCTAssertFalse(form.clones)
  }

  func testNewBotIsOneFormInTheDialogAndOnTheRail() async throws {
    let ui = try await RenderExamples.window(.bots)
    ui.show(.addBot)
    guard case .bot(let form)? = ui.drafts[.add(.bots)] else { return XCTFail("The dialog has no form") }
    form.name = "notes"
    ui.show(nil)
    ui.launch(.add(.bots), beside: plus)
    guard case .bot(let same)? = ui.drafts[.add(.bots)] else { return XCTFail("The panel has no form") }
    XCTAssertIdentical(form, same)
    ui.hover.cancelLaunch()
    ui.show(.addBot)
    ui.cancelDialog()
    XCTAssertNil(ui.drafts[.add(.bots)])
  }

  // MARK: - Where they open

  func testARowsMenuOpensTheSamePanels() async throws {
    let ui = try await RenderExamples.window(.projects)
    ui.create(RenderExamples.branch, tool: .terminal)
    XCTAssertEqual(ui.hover.launch?.place, worktree)
    XCTAssertEqual(try task(ui, at: worktree).tool, .terminal)
    // Only a project's panel can make a worktree. It starts on the host of the row.
    let remote = try XCTUnwrap(ui.store.snapshot.projects.first?.branches.last)
    ui.create(remote.id, worktree: true)
    XCTAssertEqual(ui.hover.launch?.place, project)
    let form = try task(ui, at: project)
    XCTAssertTrue(form.isNew)
    XCTAssertEqual(form.tree?.id, remote.id)
    XCTAssertTrue(ui.hover.isLocked)
  }

  func testARowsMenuIsAsHighAsWhatItOffers() {
    let bot = CompanionTarget.bot(source: "desktop", bot: "forcass", chat: nil)
    let botMain = CompanionTarget.bot(source: "desktop", bot: "forcass", chat: "forcass-home")
    let heights: [(CompanionTarget, Bool?, CGFloat)] = [
      (bot, nil, 76), (botMain, false, 44), (.host("box"), nil, 44), (RenderExamples.project, nil, 76),
      (RenderExamples.branch, nil, 76), (RenderExamples.chat, true, 84), (RenderExamples.terminal, true, 84),
      (RenderExamples.agent, true, 116)
    ]
    for (target, closable, height) in heights {
      XCTAssertEqual(ContextActions.height(for: target, canClose: closable), height, "\(target)")
    }
  }

  func testTheHostPickerShowsEightHostsAtMost() {
    XCTAssertEqual(SSHHostPicker.height(rows: 0), 212)
    XCTAssertEqual(SSHHostPicker.height(rows: 4), 324)
    XCTAssertEqual(SSHHostPicker.height(rows: 20), 468)
  }

  func testAllThreeSidebarTabsShareOneUnifiedCreationPopover() async throws {
    for mode in CompanionMode.allCases {
      let ui = try await RenderExamples.window(mode)
      ui.anchors["sidebarAdd"] = .init(x: 160, y: 9, width: 68, height: 26)
      ui.add()
      XCTAssertNil(ui.overlay, "\(mode) + opens the unified creation popover, not a dimmed modal")
      XCTAssertEqual(ui.hover.launch?.place, .add(mode))
      XCTAssertTrue(ui.hover.isLocked)
      switch mode {
      case .bots:
        guard case .bot? = ui.drafts[.add(.bots)] else { return XCTFail("Missing BotForm draft") }
      case .projects:
        guard case .projects(let draft)? = ui.drafts[.add(.projects)] else {
          return XCTFail("Missing ProjectsCreateDraft")
        }
        XCTAssertEqual(draft.tab, .newTask)
      case .term:
        guard case .host? = ui.drafts[.add(.term)] else { return XCTFail("Missing host draft") }
      }
    }

    // With zero projects, the unified Projects + popover opens directly on Add Project.
    let emptyProjects = try await RenderExamples.window(.projects, snapshot: .init(projects: []))
    emptyProjects.add()
    guard case .projects(let draft)? = emptyProjects.drafts[.add(.projects)] else {
      return XCTFail("Missing ProjectsCreateDraft")
    }
    XCTAssertEqual(draft.tab, .addProject)
  }

  // MARK: - Sizes, in a real window

  /// Waits until the panel has stopped moving.
  private func settle(_ expected: CGRect, _ frame: () -> CGRect, _ name: String) async throws {
    func isThere() -> Bool {
      let box = frame()
      return [
        box.minX - expected.minX, box.minY - expected.minY, box.width - expected.width,
        box.height - expected.height
      ].allSatisfy { abs($0) < 0.5 }
    }
    for _ in 0..<150 where !isThere() { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(isThere(), "\(name) is at \(frame()) and not at \(expected)")
  }

  func testTheLaunchPanelHasTheSizesOfTheDesign() async throws {
    let ui = try await RenderExamples.window(.projects)
    try await withWindow(ui, .light, EmptyView()) { view in
      func panel(_ y: CGFloat, _ height: CGFloat) -> CGRect {
        .init(x: 232, y: y, width: 288, height: height)
      }
      let frame = { ui.hover.launchPanel }
      ui.create(RenderExamples.branch)
      try await settle(panel(126, 308), frame, "launchPanel")
      try task(ui, at: worktree).tool = .terminal
      try await settle(panel(126, 140), frame, "launchTerminal")

      ui.create(RenderExamples.project)
      try await settle(panel(90, 352), frame, "launchProject")
      // The field, then its list: two worktrees, a line and New Worktree.
      try clickCompanion(view, at: .init(x: 376, y: 154))
      try await settle(.init(x: 244, y: 174, width: 264, height: 96), { ui.choices.frame }, "worktreeMenu")
      XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
      // The other half of the switch above it.
      try clickCompanion(view, at: .init(x: 441, y: 116))
      try await settle(panel(90, 416), frame, "launchNewWorktree")
      try clickCompanion(view, at: .init(x: 404, y: 154))
      try await settle(.init(x: 300, y: 174, width: 208, height: 92), { ui.choices.frame }, "hostMenu")
      XCTAssertEqual(ui.choices.items.map(\.isEnabled), [true, true, false], "gpu-01 is away")
    }
  }

  func testTheRailsPanelsHaveTheSizesOfTheDesign() async throws {
    let sizes: [CompanionMode: CGSize] = [
      .bots: .init(width: 288, height: 244), .projects: .init(width: 288, height: 428),
      .term: .init(width: 288, height: 324)
    ]
    for (mode, size) in sizes {
      let ui = try await RenderExamples.window(mode, minimal: true)
      try await withWindow(ui, .dark, EmptyView()) { _ in
        let add = try XCTUnwrap(ui.anchors["sidebarAdd"])
        ui.launch(.add(mode), beside: add)
        let top = ui.companion.popoverTop(add.minY - 12, height: size.height)
        try await settle(.init(origin: .init(x: 40, y: top), size: size), { ui.hover.launchPanel }, "\(mode)")
      }
    }
  }

  func testABotsPlusOpensItsUnifiedPopoverAndEscapeLeadsBackFromAgentPicker() async throws {
    // An Agent starts in the Bot's folder, so the Bot needs a host that is connected.
    let bot = CompanionTarget.bot(source: "primary", bot: "forcass", chat: nil)
    let header = CompanionRow(bot, title: "forcass", icon: .asset("bot"), agent: "claude")
    let ui = try await RenderExamples.window(.bots, snapshot: .init(bots: [.init(header: header)]))
    ui.store.selection = nil
    let host = ui.store.primary
    host.connectionStatus = .liveUnix(runtimeId: "fixture")
    host.bots = [OrcaBot(id: "forcass", name: "forcass", agent: "claude", folderWorkspaceId: "folder")]
    let cache = ui.store.launchCache
    cache.agents[.init(host: "primary", id: nil)] = cache.agents[.init(host: "desktop", id: nil)]
    try await withWindow(ui, .light, EmptyView()) { view in
      let row = try XCTUnwrap(ui.sidebarTargets[bot])
      let frame = { ui.hover.launchPanel }
      try clickCompanion(view, at: .init(x: row.maxX - 16, y: row.midY))
      let menu = CGRect(x: 232, y: row.minY, width: 288, height: 144)
      try await settle(menu, frame, "botAddPopover")
      // Click the middle "Agent" segment.
      try clickCompanion(view, at: .init(x: menu.midX, y: menu.minY + 68))
      let agentPanel = CGRect(x: 232, y: row.minY, width: 288, height: 312)
      try await settle(agentPanel, frame, "botAddAgent")
      // Click "All Agents" (bottom-right cell of the 2x2 Agent grid).
      try clickCompanion(view, at: .init(x: agentPanel.maxX - 48, y: agentPanel.minY + 138))
      for _ in 0..<80 where ui.onBack == nil { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertNotNil(ui.onBack, "AgentPickerModal installs Escape-back handler")
      try await Task.sleep(for: .milliseconds(280))
      XCTAssertEqual(frame().width, 288, accuracy: 0.5)
      // Escape returns from AgentPickerModal back to the Bot popover.
      XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
      try await settle(agentPanel, frame, "back")
      // Re-open AgentPickerModal, navigate down with arrow key, and confirm with Return.
      try clickCompanion(view, at: .init(x: agentPanel.maxX - 48, y: agentPanel.minY + 138))
      for _ in 0..<80 where ui.onBack == nil { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertTrue(press(ShellKeyCode.downArrow, in: ui))
      XCTAssertTrue(press(ShellKeyCode.returnKey, in: ui))
      try await settle(agentPanel, frame, "selected-and-returned")
      XCTAssertNil(ui.onBack, "Return selects the highlighted agent and closes the picker")
      XCTAssertTrue(press(ShellKeyCode.escape, in: ui))
      XCTAssertNil(ui.hover.launch)
    }
  }

  func testTheDialogsStandWhereTheDesignHasThem() async throws {
    let ui = try await RenderExamples.window(.projects)
    try await withWindow(ui, .light, EmptyView()) { _ in
      func dialog(_ y: CGFloat, _ height: CGFloat) -> CGRect {
        .init(x: 240, y: y, width: 384, height: height)
      }
      let frame = { ui.anchors["dialog"] ?? .zero }
      ui.show(.addBot)
      try await settle(dialog(204, 260), frame, "createBotModal")
      ui.show(.addProject)
      try await settle(dialog(184, 224), frame, "addProjectModal")
      ui.newProject?.url = "https://git.example.com/fireside.git"
      ui.show(nil)
      // It comes back with its URL, so it opens on that page.
      ui.show(.addProject)
      try await settle(dialog(184, 260), frame, "addProjectClone")
      XCTAssertNotNil(ui.onConfirm, "Return works in it again")
    }
  }

  func testAGroupWithoutASessionHasOneButton() async throws {
    let ui = try await RenderExamples.window(.projects, empty: true)
    let tree = try XCTUnwrap(ui.store.snapshot.projects.first?.branches.last?.id)
    try await withWindow(ui, .light, GroupContext(ui: ui, target: tree)) { view in
      try clickCompanion(
        view, at: .init(x: ui.companion.leading + ui.companion.center / 2, y: view.bounds.midY))
      XCTAssertEqual(ui.hover.launch?.place, .row(tree))
      XCTAssertEqual(try task(ui, at: .row(tree)).tool, .terminal)
    }
  }
}
