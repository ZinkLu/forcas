import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Opt-in on a Mac with existing pairings. Counts only; never pair, control a
/// terminal, open a provider, mark a chat read, resume a bot or mutate a session.
@MainActor
final class PairedWorkspaceProbe: XCTestCase {
  func testExistingPairedHostsReadOnly() async throws {
    guard ProcessInfo.processInfo.environment["FORCAS_PAIRED_PROBE"] == "read-only" else {
      throw XCTSkip("Run make probe-paired with existing pairings.")
    }
    let primary = ForcasStore(credentialStore: SessionCredentials())
    defer { primary.stop() }
    let directory = primary.directory
    await directory.discover()
    let hosts = directory.additional
    guard !hosts.isEmpty else { throw XCTSkip("No paired hosts are registered.") }
    let until = ContinuousClock.now + .seconds(18)
    while hosts.contains(where: {
      if case .offline = $0.session.connectionStatus { return false }
      return $0.available && $0.session.navigation.catalog == nil && $0.session.navigation.error == nil
    }) && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(125))
    }
    for (index, host) in hosts.enumerated() {
      let runtime = host.session
      guard host.available, runtime.connectionStatus.isConnected, let catalog = runtime.navigation.catalog
      else {
        XCTFail(
          "Host \(index + 1) unavailable, connected=\(runtime.connectionStatus.isConnected), endpoint=\(host.available)"
        )
        continue
      }
      XCTAssertFalse(runtime.runtimeIsLocal)
      XCTAssertNil(runtime.botsError)
      let projects = catalog.projects
      let trees = projects.flatMap(\.workspaces)
      let paused = runtime.bots.filter(\.paused)
      var botSessions = 0
      var botHistories = 0
      for bot in paused {
        await directory.open(bot, on: host)
        XCTAssertFalse(runtime.canSubmitDraft)
        XCTAssertFalse(runtime.canStartChat)
        XCTAssertNotNil(runtime.readOnlyReason)
        for session in runtime.activeBotChats where !session.closed {
          if session.id != runtime.activeSessionId { await runtime.switchChat(sessionId: session.id) }
          botSessions += 1
          if runtime.chatReady { botHistories += 1 }
          XCTAssertTrue(runtime.activeSessionId == session.id)
          XCTAssertFalse(runtime.canEditModel)
          XCTAssertFalse(runtime.runtimeIsLocal)
        }
      }
      print(
        "Paired \(index + 1) projects=\(projects.count) worktrees=\(trees.count) bots=\(runtime.bots.count) paused=\(paused.count) open=\(botSessions) histories=\(botHistories)"
      )
      var terminalCount = 0
      var terminalAgents = 0
      var unavailable = 0
      var chatCount = 0
      var histories = 0
      var nonempty = 0
      for project in projects {
        for tree in project.workspaces {
          await directory.open(project, worktree: tree, on: host)
          XCTAssertTrue(directory.active?.session === runtime)
          XCTAssertTrue(runtime.focusedWorkspace?.id == tree.id)
          XCTAssertFalse(runtime.runtimeIsLocal)
          XCTAssertNil(runtime.activeSessionId)
          XCTAssertNil(runtime.terminal.selection)
          let tabs = runtime.navigation.currentTabs
          XCTAssertEqual(tabs.count, Set(tabs.map(\.id)).count)
          for tab in tabs {
            if tab.isTerminal {
              terminalCount += 1
              if tab.agent != nil { terminalAgents += 1 }
              if tab.terminal?.connected != true { unavailable += 1 }
              XCTAssertNil(tab.chat)
              if let terminal = tab.terminal { XCTAssertEqual(terminal.workspace, tree.id) }
              continue
            }
            chatCount += 1
            await runtime.selectTab(tab, in: tree, project: project)
            if runtime.chatReady { histories += 1 } else { XCTAssertNotNil(runtime.historyProblem) }
            if !runtime.chatItems.isEmpty { nonempty += 1 }
            XCTAssertTrue(tab.chat?.id == runtime.activeSessionId)
            XCTAssertNil(runtime.navigation.terminalTab)
          }
        }
      }
      print(
        "Paired \(index + 1) project chats=\(chatCount) selected histories=\(histories) nonempty=\(nonempty) terminal tabs=\(terminalCount) agents=\(terminalAgents) unavailable=\(unavailable)"
      )
      XCTAssertEqual(botSessions, botHistories)
    }
    directory.leave()
  }
}
