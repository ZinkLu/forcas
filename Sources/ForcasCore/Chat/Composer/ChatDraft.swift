import Foundation
import Observation
import OrcaProtocol

/// A dispatch can fail after the RPC itself succeeded. Use the public rejection
/// kind, never provider diagnostics or an arbitrary server-supplied reason.
struct ChatDispatchRefusal: LocalizedError {
  let explanation: String
  let keptInQueue: Bool

  init(_ record: JSONValue) {
    keptInQueue =
      record["keptAsQueuedMessageId"]?.stringValue?.isEmpty == false
      || (record["dispatchState"]?.stringValue == "rejected"
        && record["queuedMessageId"]?.stringValue?.isEmpty == false)
    explanation =
      switch record["rejection"]?["kind"]?.stringValue {
      case "providerStartFailed", "startFailed", "restartFailed":
        "The agent couldn’t start."
      case "notSignedIn": "Sign in to the agent on this host."
      case "cliMissing", "agentCommandNotRunnable", "runtimeNotInstalled":
        "The agent isn’t installed or can’t run on this host."
      case "launchFolderMissing": "The working folder is missing."
      case "modelUnavailable", "modelNotSelected": "Choose an available model."
      case "claudeEffortInvalid": "Choose a supported reasoning effort."
      case "chatClosed": "This chat was closed."
      case "queueFull": "The chat queue is full."
      case "cancelled": "Delivery was cancelled."
      default: "Orca couldn’t deliver the message."
      }
  }

  var errorDescription: String? {
    keptInQueue ? explanation + " Check the copy in Orca’s queue before resending." : explanation
  }
}

/// The composer observes only its own text. Keystrokes never invalidate the whole workspace
/// or the mounted chat transcript.
@MainActor
@Observable
public final class ChatDraft {
  /// Everything the `/` menu lists.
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
  @ObservationIgnored public private(set) var chosenSkills: [OrcaComposerCommand] = []
  public func selectSkill(_ command: OrcaComposerCommand) {
    guard command.category == .skill, command.path != nil, commands.contains(command) else { return }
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
  @ObservationIgnored var history = ChatHistoryWindow()
  @ObservationIgnored var submissions = ChatSubmissions()
  public internal(set) var followUps: OrcaFollowUps?
  public internal(set) var queue = ChatQueue()
  public internal(set) var action: OrcaChatAction?
  public internal(set) var actionError: String?
  public internal(set) var actionNote: String?
  public internal(set) var editor: ChatQueueEditor?
  public func dismissActionNotice() {
    actionError = nil
    actionNote = nil
  }
  public internal(set) var awaitingDispatch = false
  @ObservationIgnored var followUpAgent: String?
  /// The host's Agents that read images.
  @ObservationIgnored var imageAgents = Set<String>()
  @ObservationIgnored var followUpEpoch: UUID?
  @ObservationIgnored var observedOperation: String?
  @ObservationIgnored var dispatchConfirmed = false
  @ObservationIgnored var restoredAfterUncertainty: String?
  @ObservationIgnored var lastOperation: String? {
    didSet { if oldValue != lastOperation { pendingOnHost = false } }
  }
  @ObservationIgnored private(set) var pendingOnHost = false
  @ObservationIgnored var lastText: String?
  @ObservationIgnored var originalSelection: OrcaChatSelection?
  var pendingResponse = false
  func clearHeldWarning() {
    if !awaitingDispatch && lastOperation == nil && restoredAfterUncertainty == nil { deliveryWarning = nil }
  }
  public func acknowledgeDeliveryWarning() {
    deliveryWarning = nil
    restoredAfterUncertainty = nil
  }
  func confirmed() {
    dispatchConfirmed = true
    awaitingDispatch = false
    deliveryWarning = nil
    if let restoredAfterUncertainty, text == restoredAfterUncertainty,
      textAttachments.isEmpty, attachments.items == lastImages, !attachments.busy
    {
      text = ""
      attachments.replace([])
    }
    lastImages = []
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

  func uncertain() {
    awaitingDispatch = false
    if restoredAfterUncertainty != nil || deliveryWarning != nil { return }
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
    guard let lastText else { return }
    if text.isEmpty && textAttachments.isEmpty && !attachments.pending {
      text = lastText
      attachments.replace(lastImages)
    } else if text != lastText || attachments.items != lastImages {
      failedSubmission = lastText
      failedImages = lastImages
    }
  }

  func recordAdmission(_ submission: JSONValue) throws {
    guard !ChatSubmissions.ambiguous(submission) else {
      throw ChatConfigurationError.ambiguous
    }
    let state = submission["dispatchState"]?.stringValue
    pendingOnHost = state == "pending"
    awaitingDispatch = pendingOnHost
    switch state {
    case "refused", "rejected", "failed", "cancelled":
      pendingResponse = false
      let refusal = ChatDispatchRefusal(submission)
      models.accepted = nil
      deliveryWarning = refusal.keptInQueue ? refusal.localizedDescription : nil
      lastOperation = nil
      throw refusal
    case "pending", "accepted": break
    default: throw ChatConfigurationError.ambiguous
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
          && !draft.submitting && !draft.pendingResponse && !draft.awaitingDispatch
          && draft.editor == nil && draft.action == nil && draft.actionError == nil
          && draft.models.choice == nil && draft.agentMenu.choice == nil
      })
    {
      recent.remove(at: index)
    }
  }
}
