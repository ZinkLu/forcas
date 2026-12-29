import AppKit
import Observation
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

/// The composer's controls and panels: who answers next, past chats, commands, and the queue above it.
@MainActor
final class ComposerTests: XCTestCase {
  // MARK: - What is gone

  func testNoMicrophoneAndNoPauseAreLeft() {
    func names(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap(\.label)) }
    XCTAssertTrue(names(ChatComposerActions()).isDisjoint(with: ["dictate", "reload"]))
    XCTAssertFalse(names(ChatComposerState()).contains("dictating"))
    XCTAssertTrue(names(QueueActions()).isDisjoint(with: ["pause", "openOrca"]))
  }

  func testPermissionObservationsAreReadOnlyAndShowActualMode() throws {
    var state = ChatComposerState()
    state.agent = "codex"
    state.changeOptions = true
    state.catalog = OrcaModelCatalog([
      "current": ["permissionMode": "ask"], "reportedPermissionMode": "custom"
    ])
    XCTAssertEqual(state.permissions.effective, "custom")
    XCTAssertFalse(state.writablePermissions.contains("custom"))
    let runtime = try XCTUnwrap(
      OrcaSessionStatus.parse([
        "sessionId": "s", "permissionMode": "ask", "runningPermissionMode": "full-access",
        "runtimePermission": ["fence": 1, "mode": "limited"]
      ])?.runtime)
    state.permissionState = .init(options: state.currentOptions, runtime: runtime)
    XCTAssertEqual(
      state.permissions.title(for: try XCTUnwrap(state.permissions.effective)), "Agent · limited")
    XCTAssertEqual(state.permissions.observations, ["Agent · limited", "Running · Full access"])
    XCTAssertFalse(state.writablePermissions.contains("limited"))
    XCTAssertTrue(state.writablePermissions.contains("ask"))
  }

  // MARK: - Queue

  func testEveryQueuedMessageHasOneWayOut() throws {
    var actions = QueueActions()
    actions.sendable = { _ in true }
    let person: JSONValue = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": "Attach the report"]]
    ]
    let waiting = try AgentFixtures.queued("a", body: person)
    let mail = try AgentFixtures.queued("b")
    let returned = try AgentFixtures.queued("c", body: person, state: "returned")
    let command = try AgentFixtures.queued("d", body: ["kind": "command", "command": "compact"])
    for card in [waiting, mail] {
      XCTAssertEqual(QueueDelivery(card, working: true, actions: actions), .steer)
      XCTAssertEqual(QueueDelivery(card, working: false, actions: actions), .send)
    }
    XCTAssertEqual(QueueDelivery(returned, working: false, actions: actions), .retry)
    XCTAssertNil(QueueDelivery(command, working: false, actions: actions))
    XCTAssertEqual(QueueDelivery.retry.title, "Retry")

    actions.resume = {}
    XCTAssertEqual(QueueDelivery(waiting, working: false, actions: actions), .sendNow)
    XCTAssertEqual(QueueDelivery.sendNow.title, "Send")

    actions.sendable = { _ in false }
    XCTAssertNil(QueueDelivery(waiting, working: true, actions: actions))
  }

  // MARK: - Agent, model and effort

  private func catalog(_ names: [String], current: String? = nil) -> OrcaModelCatalog {
    let efforts: JSONValue = [["value": "low", "label": "Low"], ["value": "high", "label": "High"]]
    let models: [JSONValue] = names.map {
      ["id": .string($0.lowercased()), "label": .string($0), "efforts": efforts]
    }
    return .init([
      "models": .array(models), "current": ["model": current.map(JSONValue.string) ?? .null]
    ])
  }

  private func harness(_ ids: [String], next: String? = nil) -> ComposerHarness {
    var harness = ComposerHarness(current: "codex")
    harness.agents = ids.map { .init(id: $0, name: $0.capitalized) }
    harness.next = next
    harness.canSwitch = true
    return harness
  }

  func testBothAgentsOfASwitchAreAlwaysInSight() {
    let few = harness(["claude", "codex", "goose", "gemini"]).layout
    XCTAssertEqual(few.cells.count, 4)
    XCTAssertTrue(few.more.isEmpty)
    let many = harness(["claude", "antigravity", "goose", "gemini", "codex"], next: "gemini").layout
    XCTAssertEqual(many.cells.map(\.id), ["claude", "gemini", "codex"])
    XCTAssertEqual(many.more.map(\.id), ["antigravity", "goose"])
  }

  func testTheModelsBelongToTheAgentOfTheNextMessage() {
    var state = ChatComposerState()
    state.catalog = catalog(["GPT-5"], current: "gpt-5")
    state.harness = harness(["codex", "claude"])
    XCTAssertEqual(state.currentModel?.label, "GPT-5")
    state.harness?.next = "claude"
    XCTAssertNil(state.currentModel)
    state.harness?.catalog = catalog(["Opus", "Sonnet"])
    state.model = "sonnet"
    state.modelLabel = "Sonnet"
    state.effortLabel = "High"
    XCTAssertEqual(state.currentModel?.label, "Sonnet")
    XCTAssertEqual(HarnessControl.title(state), "Sonnet · High")
    state.changeModel = true
    XCTAssertEqual(
      HarnessMenu.stops(state, more: false),
      [.agent("codex"), .agent("claude"), .model("opus"), .model("sonnet")])
  }

  func testPickerKeysFollowSelectedHiddenAndLegacyModels() {
    var state = ChatComposerState()
    state.changeModel = true
    state.agent = "muse"
    state.changeOptions = true
    state.catalog = OrcaModelCatalog([
      "models": [["id": "alias", "hidden": true], ["id": "old", "isLegacy": true], ["id": "regular"]]
    ])
    XCTAssertTrue(state.writablePermissions.isEmpty)
    XCTAssertEqual(HarnessMenu.stops(state, more: false), [.model("regular"), .model("old")])
    state.model = "alias"
    XCTAssertEqual(HarnessMenu.stops(state, more: false), [.model("alias"), .model("regular"), .model("old")])
    state.catalog = OrcaModelCatalog(["current": ["permissionMode": "auto", "reportedPermissionMode": "ask"]])
    XCTAssertEqual(state.permissions.effective, "ask")
    XCTAssertEqual(state.writablePermissions, ["ask", "auto", "full-access"])
    state.supportsOwnPermission =
      OrcaModelCapabilities(status: ["capabilities": ["agent-session.permission-own.v1"]]).permissionOwn
    XCTAssertEqual(state.writablePermissions, ["own", "ask", "auto", "full-access"])
    state.agent = "pi"
    XCTAssertTrue(state.writablePermissions.isEmpty)
  }

  func testAnAgentThatCannotStartIsPassedOver() {
    var state = ChatComposerState()
    var agents = harness(["codex", "claude"])
    agents.agents.append(.init(id: "goose", name: "goose", note: "Not installed"))
    state.harness = agents
    XCTAssertEqual(HarnessMenu.stops(state, more: false), [.agent("codex"), .agent("claude")])
    // An older host still lets the model be chosen.
    state.harness?.canSwitch = false
    state.harness?.note = "Update Orca on lab-1 to switch Agents"
    XCTAssertEqual(HarnessMenu.stops(state, more: false), [.agent("codex")])
    XCTAssertTrue(state.opensHarness)
    state.editable = false
    XCTAssertFalse(state.opensHarness, "A read-only chat keeps the words and loses the chevron")
  }

  func testAPanelStaysInsideTheComposer() {
    XCTAssertEqual(ChatComposer.edge(120, panel: 288, in: 592), 120)
    XCTAssertEqual(ChatComposer.edge(400, panel: 288, in: 592), 304)
    XCTAssertEqual(ChatComposer.edge(120, panel: 288, in: 240), 0)
  }

  func testMainChatConfirmsASwitchFromTheKeyboard() async throws {
    let desk = Desk()
    desk.state.harness = harness(["claude", "codex"])
    var chosen: [String] = []
    var confirmed = 0
    var refused = 0
    var opened = 0
    desk.actions.openHarness = { opened += 1 }
    desk.actions.chooseAgent = { [desk] agent in
      chosen.append(agent)
      desk.state.harness?.question = .init(
        agent: agent, title: "Switch Forcas to Claude?",
        detail: "Main Chat, new chats and automations will use Claude.")
    }
    desk.actions.confirmAgent = { [desk] in
      confirmed += 1
      desk.state.harness?.question = nil
      desk.state.harness?.next = "claude"
    }
    desk.actions.dismissAgentQuestion = { [desk] in
      refused += 1
      desk.state.harness?.question = nil
    }
    let mount = try Mount(desk, menu: .harness)
    defer { mount.close() }
    try await until { opened == 1 }
    try await mount.press(.down)
    try await mount.press(.submit(command: false))
    XCTAssertEqual(chosen, ["claude"])
    XCTAssertEqual(confirmed, 0, "Picking an Agent only asks")

    try await mount.press(.escape)
    XCTAssertEqual(refused, 1)
    XCTAssertNil(desk.state.harness?.next)
    XCTAssertNotNil(desk.close, "Escape goes back to the panel, which stays open")

    try await mount.press(.down)
    try await mount.press(.submit(command: false))
    try await mount.press(.submit(command: false))
    XCTAssertEqual(chosen, ["claude", "claude"])
    XCTAssertEqual(confirmed, 1)
    XCTAssertEqual(desk.state.harness?.next, "claude")

    // ⌘W closes the panel before anything else.
    desk.close?()
    try await until { desk.close == nil }
  }

  // MARK: - Past chats

  func testPastChatsOpenFromTheKeyboardAndCloseFirst() async throws {
    let desk = Desk()
    var opened: [String] = []
    desk.actions.openPastChat = { opened.append($0) }
    desk.actions.closePastChats = { [desk] in desk.state.pastChats = nil }
    let mount = try Mount(desk)
    defer { mount.close() }
    XCTAssertNil(desk.close)
    var chats = ComposerPastChats()
    chats.rows = ["a", "b", "c"].map { .init(id: $0, agent: "codex", title: $0, time: "2h") }
    desk.text = "/resume "
    desk.state.pastChats = chats
    try await until { desk.close != nil }
    try await mount.press(.submit(command: false))
    try await mount.press(.down)
    try await mount.press(.submit(command: false))
    XCTAssertEqual(opened, ["a", "b"])
    XCTAssertTrue(desk.sent.isEmpty, "The Agent never gets the command")

    // One at a time.
    desk.state.pastChats?.opening = "b"
    try await mount.settle()
    try await mount.press(.submit(command: false))
    XCTAssertEqual(opened, ["a", "b"])

    desk.close?()
    try await until { desk.close == nil }
    XCTAssertNil(desk.state.pastChats)
  }

  func testTheHighlightGoesAroundAndSurvivesASearch() {
    let rows = ["a", "b"].map { ComposerPastChats.Row(id: $0, agent: "codex", title: $0) }
    XCTAssertEqual(PastChatsPanel.step(nil, by: 1, in: rows), "b")
    XCTAssertEqual(PastChatsPanel.step("b", by: 1, in: rows), "a")
    XCTAssertEqual(PastChatsPanel.step(nil, by: -1, in: rows), "b")
    XCTAssertNil(PastChatsPanel.step("b", by: 1, in: []))
    XCTAssertEqual(PastChatsPanel.row("gone", in: rows)?.id, "a")
  }

  // MARK: - Commands and skills

  func testTypingCompactAfterSlashPicksCompactInsteadOfResume() async throws {
    let desk = Desk()
    desk.state.commands = [
      OrcaComposerCatalog.resume, .init(.command, name: "clear"),
      .init(.command, name: "model"), .init(.command, name: "compact"),
      .init(.command, name: "compress"), .init(.skill, name: "compact-notes")
    ]
    desk.actions.openPastChats = { XCTFail("Unexpected /resume") }
    let mount = try Mount(desk)
    defer { mount.close() }
    // AppKit drops mouse events for unordered windows. Keep the non-key test window invisible.
    mount.window.alphaValue = 0
    mount.window.isExcludedFromWindowsMenu = true
    mount.window.orderBack(nil)
    XCTAssertTrue(mount.window.makeFirstResponder(mount.editor))
    var typed = ""
    for letter in "/compact" {
      typed.append(letter)
      mount.editor.insertText(String(letter), replacementRange: mount.editor.selectedRange())
      try await mount.settle()
      XCTAssertEqual(mount.editor.token?.query, String(typed.dropFirst()))
      XCTAssertNotNil(desk.close, typed)
    }
    // Return uses the filtered array directly. Click the visible button to also check its identity.
    try await mount.clickFirst()
    XCTAssertEqual(desk.text, "/compact ")
    XCTAssertTrue(desk.sent.isEmpty)
  }

  func testReturnPicksALateExactCommandOverAnEarlierDescriptionMatch() async throws {
    let desk = Desk()
    desk.state.commands = [.init(.command, name: "resume", description: "Resume a compacted session")]
    let mount = try Mount(desk)
    defer { mount.close() }
    XCTAssertTrue(mount.window.makeFirstResponder(mount.editor))
    mount.editor.insertText("/compact", replacementRange: mount.editor.selectedRange())
    try await until { desk.close != nil }
    desk.state.commands.append(.init(.command, name: "compact"))
    try await mount.settle()
    try await mount.press(.submit(command: false))
    XCTAssertEqual(desk.text, "/compact ")
    XCTAssertTrue(desk.sent.isEmpty)
  }

  func testTheHighlightStaysOnItsRowWhileMoreCommandsCome() {
    let old: [OrcaComposerCommand] = [.init(.command, name: "plan"), .init(.command, name: "review")]
    let new = [.init(.command, name: "init")] + old + [.init(.skill, name: "elyx")]
    let token = ComposerToken("/")
    XCTAssertEqual(ComposerSuggestions.selection(old[1].id, in: new, for: token), 2)
    let disabled = OrcaComposerCommand(.command, name: "review", unavailableReason: "Connecting…")
    XCTAssertEqual(ComposerSuggestions.selection(old[1].id, in: [disabled, old[0]], for: token), 1)
    XCTAssertEqual(ComposerSuggestions.selection(old[1].id, in: [old[0]], for: token), 0)
    XCTAssertNil(ComposerSuggestions.selection(old[1].id, in: [], for: token))
  }

  func testEveryRowOfTheMenuHasAnIconOfTheDesign() {
    let rows: [OrcaComposerCommand] =
      ["resume", "plan", "goal", "compact", "review"].map { .init(.command, name: $0) }
      + [
        .init(.skill, name: "elyx"), .init(.file, name: "a.md"),
        .init(.command, name: "notes:search", isMCP: true)
      ]
    XCTAssertEqual(
      rows.map(ComposerSuggestions.icon),
      ["history", "list-checks", "flag", "fold-vertical", "terminal", "sparkles", "file-text", "plug"])
    for name in rows.map(ComposerSuggestions.icon) { XCTAssertNotNil(DesignIcon.image(name), name) }
    XCTAssertEqual(ComposerSuggestions.title(ComposerToken("/re")), "Commands and Skills")
    XCTAssertEqual(ComposerSuggestions.title(ComposerToken("$el")), "Skills")
  }

  // MARK: - Rig

  private func until(_ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(4)
    while !condition() {
      guard ContinuousClock.now < end else { return XCTFail("Timed out") }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @MainActor
  @Observable
  final class Desk {
    var text = ""
    var state = ChatComposerState()
    @ObservationIgnored var actions = ChatComposerActions()
    @ObservationIgnored var sent: [OrcaChatDelivery] = []
    /// What the window's ⌘W would run.
    @ObservationIgnored var close: (@MainActor () -> Void)?

    init() {
      state.canSend = true
      actions.send = { [unowned self] in self.sent.append($0) }
      actions.menuChanged = { [unowned self] in self.close = $0 }
    }
  }

  private struct Surface: View {
    @Bindable var desk: Desk
    let menu: ComposerMenu?

    var body: some View {
      Group {
        if let menu {
          ChatComposer(text: $desk.text, state: desk.state, initialMenu: menu, actions: desk.actions)
        } else {
          ChatComposer(text: $desk.text, state: desk.state, actions: desk.actions)
        }
      }.frame(width: 592, height: 480, alignment: .bottom)
    }
  }

  @MainActor
  private struct Mount {
    let window: NSWindow
    let editor: ComposerTextView

    init(_ desk: Desk, menu: ComposerMenu? = nil) throws {
      _ = NSApplication.shared
      window = NSWindow(
        contentRect: .init(x: 0, y: 0, width: 592, height: 480), styleMask: .borderless, backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: Surface(desk: desk, menu: menu))
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      editor = try XCTUnwrap(Self.find(ComposerTextView.self, in: host))
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
      if let match = view as? T { return match }
      for child in view.subviews { if let match = find(type, in: child) { return match } }
      return nil
    }

    /// The text view keeps the keyboard, also while a panel is open.
    func press(_ key: ComposerKey) async throws {
      XCTAssertTrue(try XCTUnwrap(editor.editor).onKey(key))
      try await settle()
    }

    func clickFirst() async throws {
      let panel = try XCTUnwrap(Self.find(ComposerEventRegion.Region.self, in: XCTUnwrap(window.contentView)))
      let bounds = panel.convert(panel.bounds, to: nil)
      // Top inset, title and half a row.
      let location = NSPoint(x: bounds.midX, y: bounds.maxY - 50)
      for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: kind, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(event)
      }
      try await settle()
    }

    /// The text view answers keys with the state of the last update.
    func settle() async throws {
      try await Task.sleep(for: .milliseconds(60))
      window.contentView?.layoutSubtreeIfNeeded()
    }

    func close() {
      window.contentView = nil
      window.close()
    }
  }
}
