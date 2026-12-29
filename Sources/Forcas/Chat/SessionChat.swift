import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI
import UniformTypeIdentifiers

struct SessionChat: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var session: ForcasStore
  let draft: ChatDraft
  /// The small panel. It has the same chat with one line to answer.
  var isCompact = false
  /// The composer waits until the panel has unfolded before it takes the keyboard.
  var isReady = true
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.controlActiveState) private var activation

  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.canvasTopChromeInset) private var headerInset
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var workerVisit = UUID()
  @State private var rewindRequest: ChatRewindRequest?
  @State private var topFloatingBottom: CGFloat = 0

  private struct WorkerVisitKey: Equatable {
    let epoch: UUID
    let session: String?
    let draft: ObjectIdentifier
    let visible: Bool
  }

  private var visitKey: WorkerVisitKey {
    .init(
      epoch: session.connectionID, session: session.activeSessionId, draft: ObjectIdentifier(draft),
      visible: runtime && session.canObserveWorkers)
  }

  private var viewedSession: String? {
    guard runtime, activation == .key, ui.overlay == nil, session.chatReady,
      ui.store.session === session, case .bot(_, let bot, let id?) = ui.store.detailTarget,
      session.selectedBotId == bot, id == session.activeSessionId,
      session.activeBotChats.contains(where: { $0.sessionID == id && $0.unseen })
    else { return nil }
    return id
  }

  private struct SessionKey: Hashable {
    let epoch: UUID
    let id: String?
    let agent: String?
    let ready: Bool
    let fence: Int
  }

  private var key: SessionKey {
    .init(
      epoch: session.connectionID, id: session.activeSessionId, agent: session.followUpAgent,
      ready: runtime && session.chatReady && session.readOnlyReason == nil && session.historyProblem == nil
        && !session.isStoppingTurn,
      fence: session.chatFence)
  }

  private var rows: [ChatRow] {
    session.presentedRows.map { row in
      ChatRow(
        item: row.item, actions: row.actions, approvalTool: row.approvalTool, images: row.images,
        actionable: session.canAnswer(row.item))
    }
  }

  var body: some View {
    let rows = self.rows
    let taskItem = ChatRow.dockedTaskItem(in: rows)
    let promptOwnsFocus = rows.contains { ChatPrompt.ownsFocus($0) }
    let transcriptID = (ui.store.source?.id ?? "local") + "\u{1f}" + (session.activeSessionId ?? "")
    // Key the pooled page by the selected target session (shownSession updates on click, before the
    // store retires the outgoing session and reloads history). Only trust rows once activeSessionId
    // matches it, so a cached page is never fed another chat's rows mid-handoff.
    let targetSession = ui.store.shownSession ?? session.activeSessionId
    let sessionAligned = targetSession == session.activeSessionId
    let tailReady = sessionAligned && (session.chatReady || !session.presentedRows.isEmpty)
    let sourceID = ui.store.source?.id ?? "local"
    let pageSession = targetSession ?? "draft:\(String(describing: ObjectIdentifier(draft)))"
    let canvasKey = session.connectionID.uuidString + "\u{1f}" + sourceID + "\u{1f}" + pageSession

    ZStack(alignment: .top) {
      SessionTranscriptPane(
        ui: ui, session: session, draft: draft, rows: rows, taskItem: isCompact ? nil : taskItem,
        isCompact: isCompact, transcriptID: transcriptID, canvasKey: canvasKey, tailReady: tailReady,
        requestRewind: { rewindRequest = $0 }
      ) {
        // Only the composer resets its identity per draft. Keeping the transcript and its pooled
        // WebView container above this boundary avoids tearing the view down on session switches.
        SessionComposerDock(
          ui: ui, session: session, draft: draft, taskItem: isCompact ? nil : taskItem,
          promptOwnsFocus: promptOwnsFocus, isCompact: isCompact, isReady: isReady
        )
        .id(ObjectIdentifier(draft))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .environment(
        \.canvasTopChromeInset, isCompact ? headerInset : max(headerInset, topFloatingBottom))

      if !isCompact {
        // Top notices float over the canvas right below the floating header. Their measured bottom
        // tells the web view how much padding-top to leave.
        SessionGoalBanner(draft: draft)
          .padding(.top, headerInset)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            topFloatingBottom = $0
          }
          .animation(
            reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0),
            value: draft.models.catalog?.options.goal != nil)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(\.chatReveal, ui.chatReveal)
    .environment(\.glassTier, runtime ? tier : .solid)
    .overlay {
      if let request = rewindRequest {
        ChatRewindConfirmation(cancel: { rewindRequest = nil }) {
          rewindRequest = nil
          Task { await session.rewind(request, in: draft) }
        }
      }
    }
    .onChange(of: rewindRequest != nil) { _, isAsking in
      ui.closeMenu = nil
      if isAsking { ui.closeMenu = { rewindRequest = nil } }
    }
    .onChange(of: session.chatGate, initial: true) { _, _ in
      if runtime && draft === session.activeDraft { session.logChatGate() }
    }
    .onChange(of: visitKey, initial: true) { _, visit in
      rewindRequest = nil
      if visit.visible {
        session.beginWorkerObservation(visit: workerVisit, for: draft)
      } else {
        session.endWorkerObservation(visit: workerVisit)
      }
    }
    .onDisappear { session.endWorkerObservation(visit: workerVisit) }
    .task(id: viewedSession) {
      if let id = viewedSession { await session.markViewedBotChat(session: id, focused: true) }
    }
    .task(id: key) { if runtime && key.ready { await session.prepareComposer(draft) } }
    .task(id: draft.awaitingDispatch) {
      if runtime && draft.awaitingDispatch { await session.limitPendingDispatch(for: draft) }
    }
    .dropDestination(for: URL.self) { items, _ in
      guard session.acceptsImages, items.allSatisfy(\.isFileURL), !items.isEmpty else { return false }
      Task { await draft.attachments.importImages(items) }
      return true
    }
  }
}

private struct SessionGoalBanner: View {
  let draft: ChatDraft

  var body: some View {
    if let goal = draft.models.catalog?.options.goal {
      GoalBanner(text: goal).padding(.horizontal, 16).padding(.top, 12)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
  }
}

/// Observes only transcript inputs. Keystrokes on `draft.text` never invalidate this subtree.
private struct SessionTranscriptPane<Dock: View>: View {
  let ui: CompanionUI
  @ObservedObject var session: ForcasStore
  @Bindable var draft: ChatDraft
  let rows: [ChatRow]
  let taskItem: OrcaChatItem?
  let isCompact: Bool
  let transcriptID: String
  let canvasKey: String
  let tailReady: Bool
  let requestRewind: (ChatRewindRequest) -> Void
  @ViewBuilder let dock: () -> Dock
  @Environment(\.allowsRuntimeRequests) private var runtime

  var body: some View {
    let presentation = QueuePresentation(
      draft.queue.cards, editing: draft.editor?.card.id, transcript: tailReady)
    ChatTranscript(
      rows: rows, turn: turn, callbacks: callbacks, dockedTaskID: taskItem?.id,
      queue: presentation, queueActions: .chat(session: session, draft: draft),
      segments: session.segments, isCompact: isCompact
    ).composerDock(
      transcriptID: transcriptID, tailReady: tailReady, canvasKey: canvasKey, content: dock)
  }

  private var turn: ChatTurnIndicator {
    let status = session.activeSessionStatus
    let live = session.liveTurn
    let running = session.isActiveSessionWorking && !session.waitingForAction
    let start = status?.statusStartedAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
    var indicator = ChatTurnIndicator(
      working: running, activity: live.activity, start: start, streamingItem: live.append?.item)
    indicator.agent =
      session.followUpAgent ?? session.activeSessionStatus?.publishedAgent ?? ui.store.panelAgent
    indicator.workerState = workerState
    indicator.roster = ChatWorker.active(in: session.chatItems, roster: session.chat.subagentRoster)
    // The store projects bot answers before grouping tools and preserves project prose.
    indicator.suppressBotMarkers = false
    return indicator
  }

  private var workerState: ChatWorkerState {
    let chat = session.chat
    var state = ChatWorkerState()
    state.background = chat.backgroundTasks
    state.dockClosed = chat.backgroundTasksKnown && chat.backgroundTasks?.workerDock == nil
    state.subagents = chat.subagentRoster
    if !chat.backgroundTasksKnown, let status = session.activeSessionStatus {
      state.statusTasks = status.backgroundTasks
      state.statusChildren = status.children
    }
    if let feeds = chat.workerFeeds {
      state.visit = feeds.id
      state.dockIdentities = feeds.dock.identities
      state.dock = feeds.dock.rows
      state.dockAvailable = feeds.dock.available
      state.dockRefused = feeds.dock.refused
      state.dockGeneration = feeds.dock.generation
      state.elsewhere = feeds.dock.elsewhere
      state.sessions = feeds.sessionWorkers.workers
      state.approvals = feeds.approvals.entries
      state.submitting = feeds.approvals.submitting
      state.confirmed = feeds.approvals.confirmed
      state.failed = feeds.approvals.failed
      state.pending = feeds.pending
      state.stoppingProvider = feeds.stoppingProvider
      state.commandGeneration = feeds.commandGeneration
      state.questionGeneration = feeds.questions.generation
    }
    return state
  }

  private var callbacks: ChatCallbacks {
    var output = ChatCallbacks()
    output.disclosures = $draft.disclosures
    output.localSendID = draft.localSendID
    output.submissionProblems = session.submissionProblems
    let source = session.chatImageSource
    let id = session.activeSessionId
    output.canAnswer = session.canAnswer
    output.canCancelPrompt = session.canCancelPrompt
    output.cancelPrompt = { [session, draft] item in
      guard session.activeDraft === draft else { return }
      await session.cancelPrompt(item)
    }
    output.decide = { [session, draft] item, option in
      guard session.activeDraft === draft else { return }
      let approval: Bool
      if case .approval = item.kind { approval = true } else { approval = false }
      await session.respondToPrompt(
        item: item, option: option, isApproval: approval, open: { NSWorkspace.shared.open($0) })
    }
    output.answer = { [session, draft] item, answers in
      guard session.activeDraft === draft else { return }
      await session.answer(item, answers: answers)
    }
    output.canLoadImages = source != nil
    output.loadImage = { image in try? await source?.bytes(for: image) }
    output.viewDetails = { item in await source?.details(for: item) }
    output.readVisual = { [session] name in
      guard let id else { return nil }
      return await session.readVisual(name, session: id)
    }
    output.visualEscape = { [weak ui] close in
      ui?.onEscape = close
      ui?.closeMenu = nil
      if let close { ui?.closeMenu = { _ = close() } }
    }
    output.dockHeight = { [weak ui] in ui?.dock.height = $0 }
    output.menuChanged = { [weak ui] in ui?.pageMenuChanged($0) }
    output.openOrca = ui.openOrca
    output.openWindow = { [weak ui] in ui?.onExpand() }
    output.workerIcon = GlyphCache.agentIcons(official: runtime)
    if let feeds = session.chat.workerFeeds {
      if let source = ui.store.source, source.session === session {
        output.openWorker = { [ui, session] link in
          guard session.chat.workerFeeds === feeds else { return }
          ui.openWorker(link, source: source.id)
        }
      }
      output.botQuestion = { await session.botQuestionState(for: $0, in: feeds) }
      if session.botItems.access.canAnswer {
        output.answerItem = { await session.answerItem($0, $1, $2) }
      }
      output.itemAnswer = { session.botItems.answer(to: $1, of: $0) }
      output.workerResult = { await session.workerResult(dispatch: $0, for: feeds) }
      if session.canControlWorkerDock {
        let generation = feeds.dock.generation
        output.stopWorker = {
          guard generation == feeds.dock.generation else { return }
          await session.stopWorker($0, for: feeds)
        }
        output.clearWorker = {
          guard generation == feeds.dock.generation else { return }
          await session.clearWorker($0, for: feeds)
        }
      }
      if session.canAnswerWorkerApproval {
        output.answerWorker = { await session.answerWorkerApproval($0, decision: $1, for: feeds) }
      }
      if session.canStopBackgroundRow {
        output.stopBackgroundTask = { await session.stopBackgroundTask($0, for: feeds) }
      }
      if session.canStopAllBackgroundTasks {
        output.stopAllBackgroundTasks = { await session.stopAllBackgroundTasks(for: feeds) }
      }
      if session.followUps?.capabilities?.backgroundTaskChildViews == true {
        output.backgroundCommand = { await session.backgroundCommand($0, for: feeds) }
      }
      output.rewindableItems = session.rewindableItems
      output.rewind = { [session, requestRewind] row in
        guard session.chat.workerFeeds === feeds, let request = session.rewindRequest(for: row) else {
          return
        }
        requestRewind(request)
      }
    }
    output.copy = ExternalLink.copy
    output.readingOffset = $draft.readingOffset
    if session.canLoadEarlier {
      output.loadEarlier = { [session, draft] in await session.loadEarlier(for: draft) }
    }
    if ui.store.mode == .projects {
      output.openFile = { [ui, session, draft] path in
        guard session.activeDraft === draft else { return }
        Task { await ui.store.openFile(path) }
      }
    }
    output.openPath = { [ui, session, draft] path in
      guard session.activeDraft === draft else { return }
      Task { await ui.store.openPath(path) }
    }
    let origin = ui.store.chatLinkOrigin(for: session)
    output.openURL = { [weak ui] url in
      Task { await ui?.store.openSessionLink(url, from: origin, open: ExternalLink.open) }
    }
    output.openItem = { [weak ui] number in
      ui?.openItemFromLink(number)
    }
    output.openCustomLink = { [weak ui] url in
      ui?.openCustomLinkFromChat(url)
    }
    if runtime { addPreviews(to: &output) }
    return output
  }

  /// A preview has a window of its own, which stays when another chat is shown.
  private func addPreviews(to output: inout ChatCallbacks) {
    // Only what the window needs. The rest belongs to this chat.
    var kept = ChatCallbacks()
    kept.loadImage = output.loadImage
    kept.canLoadImages = output.canLoadImages
    kept.copy = output.copy
    kept.openURL = output.openURL
    kept.openOrca = output.openOrca
    output.openContent = { [weak ui, kept] in ui?.previews.open(.content($0, callbacks: kept)) }
    guard let id = session.activeSessionId else { return }
    let source = ui.store.source
    let host = source?.isLocal == false ? source?.label ?? "Orca" : "Orca"
    output.openPreview = { [weak ui, weak session, kept] file, title in
      ui?.previews.open(
        .page(file, title: title, session: id, host: host, callbacks: kept) { [weak session] in
          await session?.visualPage(file, session: id) ?? .failed
        })
    }
  }
}

/// Owns the composer, feedback banner, docked tasks, and queue strip.
/// Keystrokes on `@Observable ChatDraft.text` re-evaluate only this dock.
struct SessionComposerDock: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var session: ForcasStore
  @Bindable var draft: ChatDraft
  let taskItem: OrcaChatItem?
  let promptOwnsFocus: Bool
  var isCompact = false
  var isReady = true
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private struct SummaryShape: Equatable {
    let summaries: Bool
    let feedback: Bool
    let task: String?
    let queueCount: Int
    let editing: Bool
  }

  private var working: Bool {
    session.isActiveSessionWorking && !session.waitingForAction
  }

  var body: some View {
    let presentation = QueuePresentation(
      draft.queue.cards, editing: draft.editor?.card.id,
      transcript: session.chatReady || !session.presentedRows.isEmpty)
    let hasSummaries =
      feedback != nil || taskItem != nil || !presentation.composer.isEmpty || draft.editor != nil
    let bottomPadding: CGFloat =
      session.transcriptOnly ? (hasSummaries ? (isCompact ? 12 : 16) : 0) : (isCompact ? 10 : 12)
    VStack(spacing: 8) {
      if hasSummaries {
        ChatDockSummaries {
          if let feedback { FeedbackStrip(note: feedback) }
          if let tasks = taskItem?.acceptedTasks { ChatTasks(list: tasks, docked: true) }
          if !presentation.composer.isEmpty {
            QueueStrip(
              presentation.composer, working: working, actions: .chat(session: session, draft: draft))
          }
          if let editor = draft.editor { ActiveQueueEdit(editor: editor, draft: draft, session: session) }
        }
      }
      if !session.transcriptOnly {
        ChatComposer(
          text: $draft.composerText, state: composer, actions: actions, promptOwnsFocus: promptOwnsFocus)
      }
    }
    .padding(.horizontal, isCompact ? 12 : 16)
    .padding(.bottom, bottomPadding)
    .animation(
      reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0),
      value: SummaryShape(
        summaries: hasSummaries, feedback: feedback != nil, task: taskItem?.id,
        queueCount: presentation.composer.count, editing: draft.editor != nil))
  }

  private var composer: ChatComposerState {
    var state = session.quickState(of: draft)
    // The words of the control and what its panel chooses from belong to the Agent of the next message.
    let menu = session.shownModels
    let isStaged = session.nextAgent != nil
    state.agent = session.followUpAgent
    state.catalog = draft.models.catalog
    state.permissionState = session.chatPermissions
    state.supportsOwnPermission = session.followUps?.capabilities?.permissionOwn == true
    state.harness = harness
    state.model = menu.displayedID
    state.effort = menu.effort
    state.modelLabel = menu.modelLabel
    state.effortLabel = menu.effort == nil ? nil : menu.effortLabel
    state.customSelection = menu.choice != nil
    state.changeOptions = session.canEditModel && !draft.changingOption
    state.changeModel = (isStaged ? session.canSwitchAgent : state.changeOptions) && menu.canChoose
    state.stopping = draft.stopping || session.activeSessionStatus?.stopping == true
    state.canStop = session.canStopTurn
    state.canAttach = session.acceptsImages && !draft.attachments.busy
    state.supportsCompact = session.supportsCompact
    state.commands = session.composerCommands
    state.modelPickerRequest = draft.modelPickerRequest
    state.commandsLoading = draft.commandsLoading
    state.pastChats = draft.pastChats.map(Self.pastChats)
    state.images = draft.attachments.items.map { ComposerImage(id: $0.id, title: $0.name, data: $0.data) }
    state.textAttachments = draft.textAttachments.map {
      .init(id: $0.id, title: "Pasted text · \($0.text.utf8.count / 1024) KB")
    }
    state.focusRequest = isReady ? ui.composerFocus : nil
    state.contextUsage = draft.contextUsage
    return state
  }

  private var harness: ComposerHarness? {
    guard let current = session.activeSessionStatus?.publishedAgent else { return nil }
    let menu = draft.agentMenu
    var harness = ComposerHarness(current: current)
    harness.next = session.nextAgent?.target.agent
    harness.agents = session.agentRows.map {
      .init(id: $0.id, name: AgentLabel.name($0.id, short: true), note: $0.note)
    }
    harness.canSwitch = session.canSwitchAgent
    harness.catalog = menu.models.catalog
    harness.isLoading = session.shownModels.loading
    harness.note = session.agentNote(host: ui.store.source?.label ?? "this host")
    harness.problem = menu.problem
    harness.question = menu.question.map { .init(agent: $0.agent, title: $0.title, detail: $0.detail) }
    return harness
  }

  static func pastChats(_ panel: ChatResume) -> ComposerPastChats {
    var chats = ComposerPastChats()
    chats.rows = panel.rows.map {
      .init(id: $0.id, agent: $0.agent, title: $0.title, time: $0.age())
    }
    chats.note = panel.note
    chats.isLoading = panel.phase == .loading
    chats.canRetry = panel.phase == .failed && panel.rows.isEmpty
    chats.opening = panel.opening
    chats.problem = panel.problem
    return chats
  }

  private var actions: ChatComposerActions {
    var output = ChatComposerActions()
    output.send = { [session, draft] in await session.submit(draft, delivery: $0) }
    output.stop = { [session, draft] in
      if session.activeDraft === draft && session.canStopTurn { await session.stopActiveTurn() }
    }
    output.attach = importImages
    output.steerHead = { [session, draft, queue = draft.queue] in
      await session.steerHead(in: draft, displayed: queue)
    }
    output.importImages = { [session, draft] urls in
      guard session.activeDraft === draft, session.acceptsImages else { return }
      Task { await draft.attachments.importImages(urls) }
    }
    output.pasteImages = { [session, draft] images in
      guard session.activeDraft === draft, session.acceptsImages, draft.attachments.begin(count: images.count)
      else { return }
      draft.attachments.finish(
        images.enumerated().map { .init(name: "Image \($0.offset+1)", data: $0.element) })
    }
    output.pasteTextAttachment = { [session, draft] text, range in
      session.activeDraft === draft && draft.pasteText(text, selection: range)
    }
    output.removeTextAttachment = draft.removeText
    output.clearGoal = { [session, draft] in await session.clearGoal(in: draft) }
    output.removeImage = { [draft] in draft.attachments.remove(id: $0) }
    output.chooseModel = { [session, draft] in await session.choose($0, for: draft) }
    output.change = { [session, draft] in _ = await session.setComposerOption($0, value: $1, for: draft) }
    output.agentIcon = GlyphCache.agentIcons(official: runtime)
    output.openHarness = { [session, draft] in
      // The models of the next Agent come with the menu. The chat's own are read when it opens.
      if session.nextAgent == nil, !draft.models.canChoose, !draft.models.loading {
        await session.loadModels(for: draft, refresh: true)
      }
      await session.loadAgentMenu(for: draft)
    }
    output.chooseAgent = { [session, draft] in await session.chooseAgent($0, for: draft) }
    output.confirmAgent = { [session, draft] in await session.confirmAgent(for: draft) }
    output.dismissAgentQuestion = { [session, draft] in session.dismissAgentQuestion(for: draft) }
    output.selectSkill = draft.selectSkill
    output.followCommands = { [session, draft] in await session.followCommands(for: draft) }
    output.openPastChats = { [session, draft] in _ = session.openPastChats(from: draft) }
    output.openPastChat = { [ui, session, draft] id in
      guard let chat = draft.pastChats?.rows.first(where: { $0.id == id }) else { return }
      let window = NSApp.keyWindow
      await session.openPastChat(chat, from: draft) {
        guard let window, window.isKeyWindow else { return false }
        let alert = NSAlert()
        alert.messageText = "Replace this chat?"
        alert.informativeText = "Resuming “\(chat.title)” will close this chat and may stop work in progress."
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
      } didOpen: {
        ui.requestComposerFocus()
      }
    }
    output.retryPastChats = { [session, draft] in await session.loadPastChats(for: draft) }
    output.closePastChats = { [session, draft] in session.closePastChats(of: draft) }
    output.files = { [session, draft] query in
      guard session.activeDraft === draft else { return [] }
      return await session.searchFiles(query)
    }
    output.compact = { [session, draft] in await session.compact(draft) }
    output.menuChanged = { [ui] in ui.closeMenu = $0 }
    output.focusHandled = { [ui] in ui.composerFocusHandled($0) }
    return output
  }

  private func importImages() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [.png, .jpeg]
    panel.prompt = "Attach"
    panel.applyPresentationLevel(.normal)
    panel.begin { [draft] response in
      guard response == .OK else { return }
      let locations = panel.urls
      Task { await draft.attachments.importImages(locations) }
    }
  }
}

private struct ActiveQueueEdit: View {
  @Bindable var editor: ChatQueueEditor
  let draft: ChatDraft
  let session: ForcasStore
  var body: some View {
    QueueEditor(
      text: $editor.text, held: editor.held, canSave: editor.canSave, issue: editor.issue,
      save: { await session.saveQueued(editor, in: draft) }, cancel: { session.endEditing(editor, in: draft) }
    )
    .task(id: editor.id) { await session.hold(editor, in: draft) }
  }
}

private extension QueueActions {
  static func chat(session: ForcasStore, draft: ChatDraft) -> QueueActions {
    var output = QueueActions()
    output.editingID = draft.editor?.card.id
    if session.followUps?.capabilities?.reorder == true {
      output.move = { [session, draft] card, anchor, after in
        await session.moveQueued(card, relativeTo: anchor, after: after, in: draft)
      }
    }
    output.recoverable = draft.canRecover
    output.recover = { [session, draft] in await session.copyQueued($0, to: draft) }
    output.editable = { [session] in session.canChange($0, edit: true) }
    output.removable = { [session] in session.canChange($0) }
    output.sendable = session.canSendNow
    output.remove = { [session, draft] in await session.removeQueued($0, in: draft) }
    output.send = { [session, draft] in await session.sendQueued($0, in: draft) }
    output.edit = { [session, draft] in session.editQueued($0, in: draft) }
    if session.canResumeQueue { output.resume = { [session, draft] in await session.resumeQueue(draft) } }
    return output
  }
}

extension ForcasStore {
  /// What Return and Send do with this draft, in both the main window and the sticky panel.
  func quickState(of draft: ChatDraft) -> ChatComposerState {
    var state = ChatComposerState()
    let actions = replyActions
    state.editable = draft === activeDraft && chatGate.editable
    state.working = isActiveSessionWorking
    state.waiting = waitingForAction
    state.canSend = !state.working && canSubmit(.message)
    state.canQueue = canSubmit(.queue)
    state.canSteer = canSubmit(.steer)
    state.offersQueue = actions.queue
    state.offersSteer = actions.steer
    state.primaryDelivery = actions.primary
    return state
  }
}
