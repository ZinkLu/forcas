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
    guard command.category == .skill, commands.contains(command) else { return }
    chosenSkills.removeAll { $0.name == command.name }
    if chosenSkills.count < 16 { chosenSkills.append(command) }
  }
  public var text = "" {
    didSet {
      if text != oldValue {
        restoredAfterUncertainty = nil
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
  public private(set) var textAttachments: [TextAttachment] = []
  public func pasteText(_ value: String, selection: NSRange) -> Bool {
    guard !submitting, value.utf8.count >= 32 * 1024, selection.location >= 0, selection.length >= 0,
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
  @ObservationIgnored var lastImages: [ChatDraftImage] = []
  @ObservationIgnored private var failedImages: [ChatDraftImage] = []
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
  public internal(set) var failedSubmission: String?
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
  @ObservationIgnored var restoredAfterUncertainty: String?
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
  /// There was a warning about the last message. Every page repeats what it says, and one is enough.
  @ObservationIgnored private var hasWarned = false
  @ObservationIgnored var lastText: String?
  @ObservationIgnored private var lastFields: [String: JSONValue] = [:]
  private struct OpenSend {
    let operation: String
    let text: String
    let images: [ChatDraftImage]
  }
  /// Messages from before the last one that Orca has and hasn’t settled either.
  @ObservationIgnored private var openSends: [OpenSend] = []
  /// Text can still come back from Orca, so this draft must stay.
  var isOpenOnHost: Bool { pendingOnHost || !openSends.isEmpty }
  @ObservationIgnored var originalSelection: OrcaChatSelection?
  var pendingResponse = false
  func clearHeldWarning() {
    if !awaitingDispatch && lastOperation == nil && restoredAfterUncertainty == nil { deliveryWarning = nil }
  }
  public func acknowledgeDeliveryWarning() {
    deliveryWarning = nil
    restoredAfterUncertainty = nil
  }
  /// Take over a message that is about to go out.
  /// - Parameter fields: What its fingerprint is made of.
  func begin(
    _ operation: String, fields: [String: JSONValue], text: String, images: [ChatDraftImage],
    pick: OrcaChatSelection?
  ) {
    if pendingOnHost, let lastOperation, let lastText {
      openSends.append(.init(operation: lastOperation, text: lastText, images: lastImages))
      // An Agent that never reports back must not keep texts and images here for good.
      if openSends.count > 8 { openSends.removeFirst() }
    }
    restoredAfterUncertainty = nil
    observedOperation = nil
    dispatchConfirmed = false
    awaitingDispatch = false
    lastOperation = operation
    unasked = nil
    hasWarned = false
    lastFields = fields
    lastText = text
    lastImages = images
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
    lastImages = []
  }

  /// Orca has this message, whatever becomes of it. A copy in the composer would only be sent twice. Its
  /// text is kept here, because Orca can still reject it.
  func hold(starting: Bool) {
    // Every page repeats this. A warning that came after the first time belongs to something else.
    if !pendingOnHost { withdrawCopy() }
    pendingOnHost = true
    awaitingDispatch = starting
    pendingResponse = false
    unasked = nil
  }

  /// Take back what `uncertain` left behind, unless someone has changed it since.
  private func withdrawCopy() {
    hasWarned = false
    deliveryWarning = nil
    if let restoredAfterUncertainty, text == restoredAfterUncertainty,
      textAttachments.isEmpty, attachments.items == lastImages, !attachments.busy
    {
      text = ""
      attachments.replace([])
    }
    restoredAfterUncertainty = nil
    if failedSubmission != nil, failedSubmission == lastText, failedImages == lastImages { discardFailure() }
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

  func uncertain() {
    pendingOnHost = false
    awaitingDispatch = false
    if hasWarned || restoredAfterUncertainty != nil || deliveryWarning != nil { return }
    hasWarned = true
    let empty = text.isEmpty && textAttachments.isEmpty && !attachments.pending
    recoverDraft()
    restoredAfterUncertainty = empty ? lastText : nil
    deliveryWarning = ChatConfigurationError.ambiguous.localizedDescription
  }
  public func restoreFailure() {
    guard let failedSubmission, text.isEmpty, !attachments.pending else { return }
    text = failedSubmission
    attachments.replace(failedImages)
    discardFailure()
  }
  public func swapFailure() {
    guard let prior = failedSubmission, !attachments.busy, attachments.issue == nil else { return }
    failedSubmission = text
    text = prior
    let next = attachments.items
    attachments.replace(failedImages)
    failedImages = next
  }
  public func discardFailure() {
    failedSubmission = nil
    failedImages = []
  }
  func recoverDraft() {
    pendingResponse = false
    if let lastText { giveBack(lastText, images: lastImages) }
  }

  private func giveBack(_ message: String, images: [ChatDraftImage]) {
    if text.isEmpty && textAttachments.isEmpty && !attachments.pending {
      text = message
      attachments.replace(images)
    } else if text != message || attachments.items != images {
      failedSubmission = message
      failedImages = images
    }
  }

  /// Follow the messages from before the last one. A rejected one gives its text back, but never in place
  /// of another text that waits here.
  /// - Parameter record: What Orca’s journal says about an operation.
  /// - Returns: Why one of them was rejected.
  func settleOpenSends(_ record: (String) -> JSONValue?) -> String? {
    guard !openSends.isEmpty else { return nil }
    var problem: String?
    let open = openSends
    openSends = []
    for send in open {
      guard let row = record(send.operation), !ChatSubmissions.ambiguous(row) else {
        openSends.append(send)
        continue
      }
      switch row["dispatchState"]?.stringValue {
      case "accepted": break
      case "refused", "rejected", "failed", "cancelled":
        let refusal = ChatDispatchRefusal(row, agent: followUpAgent)
        if !refusal.keptInQueue, failedSubmission == nil { giveBack(send.text, images: send.images) }
        problem = refusal.localizedDescription
      default: openSends.append(send)
      }
    }
    return problem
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
      models.accepted = nil
      deliveryWarning = refusal.keptInQueue ? refusal.localizedDescription : nil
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

  public init() {}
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
          && draft.failedSubmission == nil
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
