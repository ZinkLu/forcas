import Foundation
import Observation
import OrcaProtocol

/// A dispatch can fail after the RPC itself succeeded. The words follow from the public rejection kind,
/// never from provider diagnostics.
struct ChatDispatchRefusal: LocalizedError {
  let keptInQueue: Bool
  private let rejection: OrcaRejection
  var explanation: String { rejection.explanation }

  /// - Parameter agent: The Agent of this chat.
  init(_ record: JSONValue, agent: String? = nil) {
    keptInQueue =
      record["keptAsQueuedMessageId"]?.stringValue?.isEmpty == false
      || (record["dispatchState"]?.stringValue == "rejected"
        && record["queuedMessageId"]?.stringValue?.isEmpty == false)
    rejection = OrcaRejection(record, agent: agent)
  }

  var errorDescription: String? {
    keptInQueue ? rejection.reason + " Check the copy in Orca’s queue before resending." : explanation
  }
}

/// The composer observes only its own text. Keystrokes never invalidate the whole workspace
/// or the mounted chat transcript.
@MainActor
@Observable
public final class ChatDraft {
  /// The Agent's commands and skills, plus history. The store adds capability-dependent controls.
  public private(set) var commands: [OrcaComposerCommand] = []
  /// More commands may come: the first list is on its way, or the Agent still loads.
  public private(set) var commandsLoading = false
  @ObservationIgnored var commandState = ComposerCommandState()
  func installCommands() {
    let next = commandState.entries
    if commands != next { commands = next }
    showCommandProgress()
  }
  /// - Parameter isFirst: Nothing was ever listed, and the first read has begun.
  func showCommandProgress(isFirst: Bool = false) {
    let next = commandState.isPending || isFirst
    if commandsLoading != next { commandsLoading = next }
  }
  /// Set while the panel of `/resume` is open.
  public internal(set) var pastChats: ChatResume?
  private static let resume = "/resume "
  /// What the composer shows. While past chats are open that is the command, and what follows it searches
  /// them. Any other text closes them. The draft itself stays empty, so no Agent gets the command.
  public var composerText: String {
    get { pastChats.map { Self.resume + $0.query } ?? text }
    set {
      if let pastChats, newValue.hasPrefix(Self.resume) {
        let query = String(newValue.dropFirst(Self.resume.count))
        if pastChats.query != query { pastChats.query = query }
        return
      }
      pastChats = nil
      text = newValue
    }
  }
  public internal(set) var changingOption = false
  public internal(set) var modelPickerRequest: UUID?
  @ObservationIgnored public private(set) var chosenSkills: [OrcaComposerCommand] = []
  public func selectSkill(_ command: OrcaComposerCommand) {
    guard command.category == .skill || command.isMCP, command.isAvailable, commands.contains(command) else {
      return
    }
    inputChanged()
    chosenSkills.removeAll { $0.name == command.name }
    if chosenSkills.count < 16 { chosenSkills.append(command) }
  }
  public var text = "" {
    didSet {
      if text != oldValue {
        inputChanged()
        if !textAttachments.isEmpty {
          let prefix = zip(oldValue.utf16, text.utf16).prefix(while: ==).count
          let delta = text.utf16.count - oldValue.utf16.count
          for index in textAttachments.indices where textAttachments[index].offset > prefix {
            textAttachments[index].offset = max(prefix, textAttachments[index].offset + delta)
          }
        }
      }
      chosenSkills.removeAll { !text.contains($0.token) }
    }
  }
  public struct TextAttachment: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let text: String
    var offset: Int
  }
  public private(set) var textAttachments: [TextAttachment] = [] {
    didSet { if oldValue != textAttachments { inputChanged() } }
  }
  public func pasteText(_ value: String, selection: NSRange) -> Bool {
    guard value.utf8.count >= 32 * 1024, selection.location >= 0, selection.length >= 0,
      selection.location <= text.utf16.count,
      selection.length <= text.utf16.count - selection.location, let range = Range(selection, in: text),
      NSRange(range, in: text) == selection, range.lowerBound.samePosition(in: text) != nil,
      range.upperBound.samePosition(in: text) != nil,
      messageText.utf8.count + value.utf8.count <= 256 * 1024
    else { return false }
    text.removeSubrange(range)
    textAttachments.append(.init(text: value, offset: selection.location))
    return true
  }
  public func removeText(_ id: UUID) { textAttachments.removeAll { $0.id == id } }
  func clearText() {
    textAttachments = []
    text = ""
  }
  var messageText: String {
    var result = text
    for attachment in textAttachments.sorted(by: { $0.offset < $1.offset }).reversed() {
      let position = String.Index(utf16Offset: min(attachment.offset, result.utf16.count), in: result)
      result.insert(contentsOf: attachment.text, at: position.samePosition(in: result) ?? result.endIndex)
    }
    return result
  }
  public let attachments = ChatAttachments()
  /// The wire message has already flattened pasted text and replaced pictures with host paths.
  /// Keep the actual composer values until this specific operation is settled.
  struct Input: Equatable {
    var text: String
    var pastes: [TextAttachment] = []
    var images: [ChatDraftImage] = []
    var skills: [OrcaComposerCommand] = []

    var empty: Bool { text.isEmpty && pastes.isEmpty && images.isEmpty }
  }

  var input: Input {
    Input(text: text, pastes: textAttachments, images: attachments.items, skills: chosenSkills)
  }

  func prepend(_ prior: Input) {
    let current = input
    guard !prior.empty else { return }
    let separate =
      (!current.text.isEmpty || !current.pastes.isEmpty)
      && (!prior.text.isEmpty || !prior.pastes.isEmpty)
    let prefix = prior.text + (separate ? "\n" : "")
    textAttachments = []
    text = prefix + current.text
    var ids = Set(prior.pastes.map(\.id))
    textAttachments =
      prior.pastes
      + current.pastes.compactMap { paste in
        guard ids.insert(paste.id).inserted else { return nil }
        var moved = paste
        moved.offset += prefix.utf16.count
        return moved
      }
    var images = Set(prior.images.map(\.id))
    attachments.replace(prior.images + current.images.filter { images.insert($0.id).inserted })
    var skills = Set<String>()
    chosenSkills = (prior.skills + current.skills).filter { skills.insert($0.id).inserted }
  }

  private func inputChanged() {
    awaitingProof = false
    restoredAfterUncertainty = nil
    deliveryWarning = nil
    sendError = nil
    dismissActionNotice()
  }

  public internal(set) var models = ChatModelMenu()
  public internal(set) var agentMenu = AgentMenu()
  /// The newest choice of an Agent on its way to the host. A message waits for it.
  @ObservationIgnored var staging: Task<Result<OrcaStagedPick?, AgentProblem>, Never>?
  /// How full this chat's context window is. Nil until Orca counts it, and again while no count holds.
  public private(set) var contextUsage: OrcaContextUsage?
  /// Views observe only `contextUsage`, and only when the reading itself changes.
  @ObservationIgnored var contextLedger = ChatContextLedger() {
    didSet {
      let next = contextLedger.usage
      if contextUsage != next { contextUsage = next }
    }
  }
  public internal(set) var submitting = false
  public internal(set) var stopping = false
  public internal(set) var deliveryWarning: String?
  public internal(set) var sendError: String?
  public func dismissSendError() { sendError = nil }
  public var disclosures: [String: Bool] = [:]
  @ObservationIgnored public var readingOffset: Double?
  public internal(set) var loadingEarlier = false
  // A page can advance entirely inside a folded row. Publish availability separately
  // so the canvas gets its new paging state even when the visible messages are identical.
  private(set) var hasEarlier = false
  @ObservationIgnored var history = ChatHistoryWindow() {
    didSet {
      let available = history.hasOlder && history.head != nil
      if hasEarlier != available { hasEarlier = available }
    }
  }
  @ObservationIgnored var submissions = ChatSubmissions()
  public internal(set) var followUps: OrcaFollowUps?
  var runtimeRevision = 0
  var runtimeOptions: (scope: ChatRuntimeScope, options: OrcaComposerOptions)?
  public internal(set) var queue = ChatQueue()
  public internal(set) var action: OrcaChatAction?
  public internal(set) var actionError: String?
  public internal(set) var actionNote: String?
  public internal(set) var editor: ChatQueueEditor?
  public func dismissActionNotice() {
    actionError = nil
    actionNote = nil
  }
  /// Orca has the last message and the Agent doesn’t yet. This only shows that an answer is on its way. The
  /// composer stays open, because Orca keeps the order of what follows.
  public internal(set) var awaitingDispatch = false
  @ObservationIgnored var followUpAgent: String?
  /// The host's Agents that read images.
  @ObservationIgnored var imageAgents = Set<String>()
  @ObservationIgnored var followUpEpoch: UUID?
  @ObservationIgnored var observedOperation: String?
  @ObservationIgnored var dispatchConfirmed = false
  /// Only an untouched recovery can be withdrawn after a late acknowledgement.
  @ObservationIgnored private var restoredAfterUncertainty: (sent: Input, later: Input)?
  /// One change per local send, even when retrying with the same RPC operation ID.
  public internal(set) var localSendID: UUID?
  @ObservationIgnored var lastOperation: String? {
    didSet {
      guard oldValue != lastOperation else { return }
      pendingOnHost = false
      unasked = nil
      hasWarned = false
    }
  }
  /// Orca has the last message and hasn’t said yet how it ended.
  @ObservationIgnored private(set) var pendingOnHost = false
  /// The last message, if its answer went down with the connection and nobody could ask about it.
  @ObservationIgnored var unasked: String?
  /// A host with an unreadable journal can be asked again on a new connection.
  @ObservationIgnored var inconclusiveEpoch: UUID?
  /// There was a warning about the last message. Every page repeats what it says, and one is enough.
  @ObservationIgnored private var hasWarned = false
  @ObservationIgnored var lastInput: Input?
  @ObservationIgnored private var lastFields: [String: JSONValue] = [:]
  @ObservationIgnored private var openSends: [(operation: String, input: Input)] = []
  var queuedInputs: [String: Input] = [:]
  var recoveredQueue = Set<String>()
  var failedQueueID: String?
  public func canRecover(_ card: OrcaQueueCard) -> Bool {
    guard !submitting, action == nil, editor == nil, !attachments.busy, queue.cards.contains(card),
      card.state == .returned || card.failed || card.id == failedQueueID,
      !recoveredQueue.contains(card.id)
    else { return false }
    // A bodyless receipt can only supply this draft’s own saved input.
    if card.body == nil { return queuedInputs[card.id] != nil }
    return card.isPersonal && (card.editText != nil || queuedInputs[card.id] != nil)
  }

  func didRecover(_ card: OrcaQueueCard) {
    recoveredQueue.insert(card.id)
    if failedQueueID == card.id { failedQueueID = nil }
    queuedInputs[card.id] = nil
  }

  var isOpenOnHost: Bool { pendingOnHost || !openSends.isEmpty || !queuedInputs.isEmpty }
  @ObservationIgnored var originalSelection: OrcaChatSelection?
  var pendingResponse = false
  func clearHeldWarning() {
    if !awaitingDispatch && lastOperation == nil && restoredAfterUncertainty == nil { deliveryWarning = nil }
  }
  public func acknowledgeDeliveryWarning() {
    guard !awaitingProof else { return }
    deliveryWarning = nil
  }
  /// Take over a message that is about to go out.
  /// - Parameter fields: What its fingerprint is made of.
  func begin(
    _ operation: String, fields: [String: JSONValue], input: Input, pick: OrcaChatSelection?
  ) {
    if pendingOnHost, let lastOperation, let lastInput { openSends.append((lastOperation, lastInput)) }
    restoredAfterUncertainty = nil
    observedOperation = nil
    dispatchConfirmed = false
    awaitingDispatch = false
    lastOperation = operation
    unasked = nil
    inconclusiveEpoch = nil
    hasWarned = false
    lastFields = fields
    lastInput = input
    originalSelection = pick
  }

  /// The ID of the last message, if this is the same one again and its first try has an unknown end. Orca
  /// answers a known ID from its journal, so the Agent can’t get the message twice.
  func operation(repeating fields: [String: JSONValue]) -> String? {
    guard !pendingOnHost, !dispatchConfirmed, observedOperation != lastOperation, lastFields == fields else {
      return nil
    }
    return lastOperation
  }

  /// Orca turned the old ID down. The next try needs a new one.
  func spendOperation() { lastFields = [:] }

  func confirmed() {
    dispatchConfirmed = true
    awaitingDispatch = false
    unasked = nil
    withdrawCopy()
    pendingResponse = false
    lastInput = nil
  }

  /// Orca has this message, whatever becomes of it. A copy in the composer would only be sent twice. Its
  /// text is kept here, because Orca can still reject it.
  func hold(starting: Bool) {
    // Every page repeats this. A warning that came after the first time belongs to something else.
    if !pendingOnHost {
      if let restoredAfterUncertainty { lastInput = restoredAfterUncertainty.sent }
      withdrawCopy()
    }
    pendingOnHost = true
    awaitingDispatch = starting
    pendingResponse = false
    unasked = nil
  }

  /// Take back what `uncertain` left behind, unless someone has changed it since.
  private func withdrawCopy() {
    awaitingProof = false
    hasWarned = false
    deliveryWarning = nil
    if let later = restoredAfterUncertainty?.later {
      text = later.text
      textAttachments = later.pastes
      attachments.replace(later.images)
      chosenSkills = later.skills
    }
    restoredAfterUncertainty = nil
  }

  // A durable pending submission is already in Orca's custody. Do not
  // repopulate a second sendable copy on navigation, timeout or reply loss.
  func releaseDispatch() {
    guard awaitingDispatch else { return }
    if pendingOnHost {
      observedOperation = lastOperation
      awaitingDispatch = false
      pendingResponse = false
    } else {
      uncertain()
    }
  }

  /// A closed ID cannot be reused, even with exactly the same body. A provisional copy
  /// might already be in the composer (or edited), so never prepend it a second time.
  func neverAdmitted() {
    recoverDraft()
    restoredAfterUncertainty = nil
    awaitingProof = false
    deliveryWarning = nil
    lastOperation = nil
    sendError = "Not sent. Review the draft before sending again."
  }

  public private(set) var awaitingProof = false

  func uncertain(requiresProof: Bool = false) {
    pendingOnHost = false
    awaitingDispatch = false
    pendingResponse = false
    guard !hasWarned else { return }
    if let sent = lastInput {
      let later = input
      recoverDraft()
      restoredAfterUncertainty = (sent, later)
    }
    awaitingProof = requiresProof && restoredAfterUncertainty != nil
    hasWarned = true
    deliveryWarning = ChatConfigurationError.ambiguous.localizedDescription
  }

  func recoverDraft() {
    pendingResponse = false
    awaitingDispatch = false
    guard let lastInput else { return }
    self.lastInput = nil
    prepend(lastInput)
  }

  /// A rejection can arrive after several more sends. Settle each operation only once.
  func settleOpenSends(_ record: (String) -> JSONValue?) -> String? {
    var problem: String?
    for index in openSends.indices.reversed() {
      let (operation, input) = openSends[index]
      guard let row = record(operation) else { continue }
      if ChatSubmissions.ambiguous(row) {
        prepend(input)
        problem = ChatConfigurationError.ambiguous.localizedDescription
        openSends.remove(at: index)
        continue
      }
      switch row["dispatchState"]?.stringValue {
      case "accepted": break
      case "refused", "rejected", "failed", "cancelled":
        let refusal = ChatDispatchRefusal(row, agent: followUpAgent)
        markRecovered(row)
        prepend(input)
        problem = refusal.localizedDescription
      default: continue
      }
      openSends.remove(at: index)
    }
    return problem
  }

  func receiveQueued(_ card: OrcaQueueCard) {
    if let saved = lastInput ?? restoredAfterUncertainty?.sent { queuedInputs[card.id] = saved }
    confirmed()
    lastOperation = nil
    if card.state == .returned || card.failed { dispatchConfirmed = false }
    recoverQueued(card)
  }

  func recoverQueued(_ card: OrcaQueueCard) {
    // A paused waiting card may still be resumed. Only an inert returned copy is auto-restored.
    guard card.state == .returned, let saved = queuedInputs[card.id], !recoveredQueue.contains(card.id),
      input.empty, !attachments.busy
    else { return }
    prepend(saved)
    didRecover(card)
    sendError = "Not sent. A copy remains in Orca’s queue."
  }

  private func markRecovered(_ row: JSONValue) {
    if let id = row["keptAsQueuedMessageId"]?.stringValue ?? row["queuedMessageId"]?.stringValue {
      recoveredQueue.insert(id)
      queuedInputs[id] = nil
    }
  }

  func recordAdmission(_ submission: JSONValue) throws {
    guard !ChatSubmissions.ambiguous(submission) else {
      throw ChatConfigurationError.ambiguous
    }
    let state = submission["dispatchState"]?.stringValue
    switch state {
    case "refused", "rejected", "failed", "cancelled":
      awaitingDispatch = false
      pendingResponse = false
      let refusal = ChatDispatchRefusal(submission, agent: followUpAgent)
      markRecovered(submission)
      awaitingProof = false
      restoredAfterUncertainty = nil
      models.accepted = nil
      deliveryWarning = nil
      lastOperation = nil
      throw refusal
    case "accepted":
      pendingOnHost = false
      awaitingDispatch = false
    // Any other row proves just as much that Orca has the message. `unknown` is no failure: a steer stays
    // that way until the Agent has read it.
    default: hold(starting: state == "pending")
    }
    guard let pick = originalSelection else { return }
    guard let options = submission["options"], let model = options["model"]?.stringValue else {
      models.notice = "Orca hasn’t confirmed the selection."
      return
    }
    guard model == pick.model, pick.effort == nil || options["effort"]?.stringValue == pick.effort else {
      models.notice = "Orca received different settings. Check this turn before continuing."
      return
    }
    if submission["dispatchState"]?.stringValue == "accepted" {
      models.accepted = pick
      models.notice = nil
    }
  }

  public init() {
    attachments.onChange = { [weak self] in self?.inputChanged() }
  }
}

/// In-memory only. A runtime identity change discards this cache.
@MainActor
struct ChatDraftCache {
  struct Seed {
    let text: String
    let images: ChatAttachments
    let agent: String?
    let choice: OrcaChatSelection?
  }
  var uncreated: [ChatCreation.Destination: Seed] = [:]
  private var recent: [(id: String, draft: ChatDraft)] = []
  private(set) var active = ChatDraft()

  mutating func forget(bot: String, sessions: Set<String>) {
    recent.removeAll { sessions.contains($0.id) }
    uncreated = uncreated.filter { $0.key.bot != bot }
  }

  mutating func select(_ session: String?) {
    active.pastChats = nil
    guard let session else {
      active = ChatDraft()
      return
    }
    if let index = recent.firstIndex(where: { $0.id == session }) {
      active = recent.remove(at: index).draft
    } else {
      active = ChatDraft()
    }
    recent.append((session, active))
    // Bound disposable reading state, never discard an unsent or unconfirmed draft.
    if recent.count > 16,
      let index = recent.dropLast().firstIndex(where: {
        let draft = $0.draft
        return draft.text.isEmpty && draft.textAttachments.isEmpty && !draft.attachments.pending
          && draft.deliveryWarning == nil
          && !draft.submitting && !draft.pendingResponse && !draft.isOpenOnHost
          && draft.editor == nil && draft.action == nil && draft.actionError == nil
          && draft.models.choice == nil && draft.agentMenu.choice == nil
      })
    {
      recent.remove(at: index)
    }
  }
}
