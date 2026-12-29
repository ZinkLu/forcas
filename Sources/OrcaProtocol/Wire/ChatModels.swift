import Foundation

/// A structured chat pick. Absence of a pick means the host owns the defaults.
public struct OrcaChatSelection: Sendable, Equatable, Hashable {
  public let model: String
  public let effort: String?

  public init(model: String, effort: String? = nil) {
    self.model = model
    self.effort = effort
  }

  public var options: [String: JSONValue] {
    var fields: [String: JSONValue] = ["model": .string(model)]
    if let effort { fields["effort"] = .string(effort) }
    return fields
  }
}

public struct OrcaModel: Identifiable, Sendable, Equatable {
  public struct Effort: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
  }

  public let id: String
  public let label: String
  public let isDefault: Bool
  public let hidden: Bool
  public let legacy: Bool
  public let defaultEffort: String?
  public let effortsKnown: Bool
  public let efforts: [Effort]
  /// What the Agent's own terminal program takes. `efforts` adds the ones only a chat has.
  public let terminalEfforts: [Effort]
  public let supportsFastMode: Bool?
  public let serviceTiers: [String]?

  fileprivate init?(_ raw: JSONValue) {
    guard let id = raw["id"]?.identifier else { return nil }
    self.id = id
    label = raw["label"]?.identifier ?? id
    isDefault = raw["isDefault"]?.boolValue == true
    hidden = raw["hidden"] == true
    legacy = raw["legacy"] == true || raw["isLegacy"] == true
    defaultEffort = raw["declaredDefaultEffort"]?.identifier ?? raw["defaultEffort"]?.identifier
    supportsFastMode = raw["supportsFastMode"]?.boolValue
    serviceTiers = raw["serviceTiers"]?.arrayValue?.compactMap { $0["value"]?.identifier }
    effortsKnown = raw["effortsKnown"]?.boolValue != false
    let shared = raw["efforts"]?.arrayValue ?? []
    terminalEfforts = Self.efforts(shared)
    // chatEfforts can include structured-only values absent from the CLI.
    efforts = Self.efforts(shared + (raw["chatEfforts"]?.arrayValue ?? []))
  }

  private static func efforts(_ rows: [JSONValue]) -> [Effort] {
    var seen = Set<String>()
    return rows.compactMap {
      guard let key = $0["value"]?.identifier, seen.insert(key).inserted else { return nil }
      return Effort(id: key, label: $0["label"]?.identifier ?? key)
    }
  }

  public func allows(_ pick: OrcaChatSelection) -> Bool {
    guard pick.model == id else { return false }
    guard let effort = pick.effort else { return true }
    return effortsKnown && efforts.contains { $0.id == effort }
  }
}

public struct OrcaModelCatalog: Sendable, Equatable {
  public let options: OrcaComposerOptions
  public let acceptsImages: Bool?
  /// Absent on older hosts. An explicit list supersedes the agent's general capabilities.
  public let conversationCommands: [String]?
  public var canClear: Bool { conversationCommands?.contains("clear") == true }
  public let forkSupported: Bool?
  public var canCompact: Bool { conversationCommands?.contains("compact") == true }
  public let compactInstructions: Bool
  public let models: [OrcaModel]
  public let loading: Bool
  public let listed: Bool
  public let currentModel: String?
  public let currentEffort: String?
  public let reportedModel: String?
  public let reportedEffort: String?
  public let confirmed: Set<String>
  public let defaulted: Set<String>
  public let savedSpeed: [String: String]

  public init(_ payload: JSONValue, listing: JSONValue? = nil, refresh: Bool = false) {
    options = OrcaComposerOptions(payload)
    acceptsImages = payload["acceptsImages"]?.boolValue
    conversationCommands = payload["conversationCommands"]?.stringArrayValue?.filter(OrcaDisplayText.isToken)
    forkSupported = payload["forkSupport"].map { $0 == "supported" }
    compactInstructions =
      conversationCommands?.contains("compact") == true && payload["compactInstructions"] == true
    let current = payload["current"]
    currentModel = current?["model"]?.identifier
    currentEffort = current?["effort"]?.identifier
    reportedModel = current?["reportedModel"]?.identifier ?? current?["fallbackModel"]?.identifier
    reportedEffort = current?["reportedEffort"]?.identifier
    confirmed = Set(current?["confirmed"]?.stringArrayValue ?? [])
    defaulted = Set(current?["defaulted"]?.stringArrayValue ?? [])
    var speed: [String: String] = [:]
    if let tier = current?["serviceTier"]?.identifier, current?["acceptedInputSources"]?["serviceTier"] != nil
    {
      speed["serviceTier"] = tier
    } else if let fast = current?["fastMode"]?.boolValue, current?["acceptedInputSources"]?["fastMode"] != nil
    {
      speed["fastMode"] = String(fast)
    }
    savedSpeed = speed
    // A relist owns only the directory. Session facts always come from options.
    let directory = listing ?? payload
    let ids = ((refresh ? nil : payload["listedModelIds"]) ?? directory["listedModelIds"])?.stringArrayValue
      .map(Set.init)
    loading =
      directory["listingInProgress"]?.boolValue == true || directory["modelsKnown"]?.boolValue == false
    listed = !loading && directory["unavailable"] == nil && directory["models"]?.arrayValue != nil
    var seen = Set<String>()
    models = (directory["models"]?.arrayValue ?? []).compactMap {
      guard let model = OrcaModel($0), ids?.contains(model.id) != false, seen.insert(model.id).inserted
      else { return nil }
      return model
    }
  }

  /// Only the picker is filtered. The full directory still validates explicit picks and send options.
  public func pickerModels(selected: String? = nil, matching query: String = "") -> [OrcaModel] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var regular: [OrcaModel] = []
    var legacy: [OrcaModel] = []
    for row in models {
      let current = row.id == (selected ?? currentModel)
      if !current {
        if query.isEmpty {
          if row.hidden { continue }
        } else if !row.id.localizedCaseInsensitiveContains(query)
          && !row.label.localizedCaseInsensitiveContains(query)
        {
          continue
        }
      }
      if row.legacy { legacy.append(row) } else { regular.append(row) }
    }
    return regular + legacy
  }

  public func model(_ id: String?) -> OrcaModel? {
    models.first { $0.id == id }
  }

  /// What an Agent starts with when only the Agent was picked: its default model at that model's own effort.
  public var defaultSelection: OrcaChatSelection? {
    guard listed, let model = models.first(where: \.isDefault) else { return nil }
    let effort = model.defaultEffort.flatMap { id in model.efforts.contains { $0.id == id } ? id : nil }
    return OrcaChatSelection(model: model.id, effort: effort)
  }

  public func accepts(_ choice: OrcaChatSelection) -> Bool {
    listed && model(choice.model)?.allows(choice) == true
  }

  public func sendOptions(_ choice: OrcaChatSelection) -> [String: JSONValue]? {
    guard accepts(choice), let row = model(choice.model) else { return nil }
    var options = choice.options
    if let fast = savedSpeed["fastMode"], row.supportsFastMode != false {
      options["fastMode"] = .string(fast)
    }
    if let tier = savedSpeed["serviceTier"], row.serviceTiers?.contains(tier) != false {
      options["serviceTier"] = .string(tier)
    }
    return options
  }
}

private extension JSONValue {
  var identifier: String? {
    guard let value = stringValue, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      value.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return value
  }
}

public struct OrcaModelCapabilities: Sendable, Equatable {
  public enum SendField: String, Sendable { case selection, options }
  public let sendField: SendField?
  public let canCreateWithModel: Bool
  public let canReplaceOnCreate: Bool
  public let canRefresh: Bool
  public let canListEfforts: Bool
  public let coherentCatalog: Bool
  public let appends: Bool
  public let toolAppends: Bool
  public let queuedMessages: Bool
  public let queuedSendFingerprint: Bool
  public let fork: Bool
  public let reorder: Bool
  public let promptCancel: Bool
  public let permissionOwn: Bool
  public let questionAnswers: Bool
  public let questionLimit: Int
  public let editQueuedMessages: Bool
  public let queuedCommands: Bool
  public let itemDetail: Bool
  public let attachments: Bool
  public let attachmentChunks: Bool
  public let registeredAgents: Bool
  public let pairedWorkerApprovals: Bool
  public let pairedWorkerDockOwner: Bool
  public let backgroundTaskStop: Bool
  public let backgroundTaskRowStop: Bool
  public let backgroundTaskChildViews: Bool
  public let rewind: Bool
  /// A send can name the Agent it is for.
  public let switchProvider: Bool
  /// The host keeps a pick for the next message, and publishes it in the chat's status.
  public let stagedTarget: Bool
  /// The host can say whether it has a message whose answer was lost.
  public let sendRecorded: Bool
  public let closeLostSend: Bool
  /// A message sent again under its old ID is looked up in the journal before anything else.
  public let answersRepeats: Bool

  public init(status: JSONValue) {
    let flags = Set(status["capabilities"]?.stringArrayValue ?? [])
    switchProvider = flags.contains("agent-session.switch-provider.v2")
    stagedTarget = flags.contains("agent-session.staged-target-selection.v1")
    closeLostSend = flags.contains("agent-session.close-lost-send.v1")
    sendRecorded = flags.contains("agent-session.send-recorded.v1")
    answersRepeats = flags.contains("agent-session.send-answers-proof.v1")
    pairedWorkerApprovals = flags.contains("orchestration.paired-worker-approvals.v1")
    pairedWorkerDockOwner = flags.contains("orchestration.paired-worker-dock-owner.v1")
    backgroundTaskStop = flags.contains("agent-session.background-task-stop.v1")
    backgroundTaskRowStop = flags.contains("agent-session.background-task-row-stop.v1")
    backgroundTaskChildViews = flags.contains("agent-session.background-task-child-views.v1")
    rewind = flags.contains("agent-session.rewind.v1") && flags.contains("agent-session.rewind-recovery.v1")
    appends = flags.contains("agent-session.text-append.v1")
    toolAppends = appends && flags.contains("agent-session.tool-output-append.v1")
    queuedSendFingerprint = flags.contains("agent-session.queued-message-send-fingerprint.v1")
    queuedMessages = flags.contains("agent-session.queued-messages.v2")
    fork = flags.contains("agentSession.create.fork.v1")
    reorder = flags.contains("agent-session.queued-message-reorder.v1")
    promptCancel = flags.contains("agent-session.prompt-cancel.v1")
    permissionOwn = flags.contains("agent-session.permission-own.v1")
    questionAnswers = flags.contains("agent-session.question-answers.v1")
    // The answers schema changed in 1.4.324 without a new capability. Never probe by submitting.
    let version =
      status.nonemptyString("appVersion")?.split(separator: ".", omittingEmptySubsequences: false) ?? []
    let numbers = version.compactMap { Int($0) }
    let expanded =
      questionAnswers && version.count == 3 && numbers.count == 3
      && numbers.allSatisfy { $0 >= 0 } && !numbers.lexicographicallyPrecedes([1, 4, 324])
    questionLimit = expanded ? OrcaQuestion.maximumCount : OrcaQuestion.legacyCount
    editQueuedMessages = flags.contains("agent-session.queued-message-edit.v1")
    queuedCommands = queuedMessages && flags.contains("agent-session.queued-commands.v1")
    itemDetail = flags.contains("agent-session.item-detail.v1")
    attachments = flags.contains("agent-session.attachments.v1")
    attachmentChunks = flags.contains("native-chat.text-attachment-read.v1")
    registeredAgents = flags.contains("agent-session.structured.registered-agents.v1")
    if flags.contains("agent-session.send-selection.v1") {
      sendField = .selection
    } else if flags.contains("agent-session.send-options.v1") {
      sendField = .options
    } else {
      sendField = nil
    }
    canCreateWithModel = flags.contains("agent-session.create-options.v1")
    canReplaceOnCreate = flags.contains("agentSession.create.options-mode.v1")
    canRefresh = flags.contains("agent-session.model-catalog.relist.v1")
    canListEfforts = flags.contains("agent-session.model-catalog.model-efforts.v1")
    coherentCatalog = flags.contains("agent-session.coherent-model-catalog.v1")
  }
}

/// Hash exactly the admitted fields. The operation ID is also the journal's optimistic message key.
public enum OrcaChatMutation {
  public static func parameters(
    method: String, session: String, fence: Int?, operation: String, fields: [String: JSONValue]
  ) -> [String: JSONValue] {
    var params = fields
    let fingerprint = CanonicalFingerprint.payloadFingerprint(
      method: method, sessionId: session, fields: fields)
    params["envelope"] = .object([
      "sessionId": .string(session), "clientOperationId": .string(operation),
      "expectedRuntimeFence": fence.map { .int(Int64($0)) } ?? .null,
      "payloadFingerprint": .string(fingerprint)
    ])
    return params
  }
}
