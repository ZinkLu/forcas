import Foundation
import OrcaProtocol

struct PromptKey: Hashable {
  let session: String
  let fence: Int
  let id: String
  let revision: Int

  init(session: String, fence: Int, item: OrcaChatItem) {
    self.session = session
    self.fence = fence
    self.id = item.id
    revision = item.revision
  }
}

extension ForcasStore {
  enum PromptAction {
    case cancel
    case choice(OrcaPromptOption, approval: Bool, open: (@MainActor (URL) -> Bool)?)
    case answers([OrcaQuestionAnswer])
  }

  public func respondToPrompt(
    item: OrcaChatItem, option: OrcaPromptOption, isApproval: Bool,
    open: (@MainActor (URL) -> Bool)? = nil
  ) async {
    guard let session = activeSessionId, canAnswer(item) else { return }
    switch item.kind {
    case .approval(_, _, let choices, _, _) where isApproval && choices.contains(option):
      guard item.detail.subject.allows(option.id) else { return }
    case .question(_, let choices, _, _)
    where !isApproval && !item.detail.grouped && choices.contains(option): break
    default: return
    }
    await writePrompt(item, session: session, action: .choice(option, approval: isApproval, open: open))
  }

  public func canCancelPrompt(_ item: OrcaChatItem) -> Bool {
    followUps?.capabilities?.promptCancel == true && canTargetPrompt(item)
  }

  public func cancelPrompt(_ item: OrcaChatItem) async {
    guard let session = activeSessionId, canCancelPrompt(item) else { return }
    await writePrompt(item, session: session, action: .cancel)
  }

  func writePrompt(_ item: OrcaChatItem, session: String, action: PromptAction) async {
    let key = PromptKey(session: session, fence: currentFence, item: item)
    let selection = selectionID
    let target: [String: JSONValue] = [
      "itemId": .string(item.id), "expectedRevision": .int(Int64(item.revision))
    ]
    var fields = target
    var method = "agentSession.respondToQuestion"
    var fingerprint = "agentSession.respondTo:question"
    guard promptLocks.insert(key).inserted else { return }
    switch action {
    case .cancel:
      guard followUps?.capabilities?.promptCancel == true else {
        promptLocks.remove(key)
        return
      }
      method = "agentSession.cancel"
      fingerprint = method
      fields = ["prompt": .object(target)]
    case .choice(let option, let approval, let open):
      if approval {
        method = "agentSession.respondToApproval"
        fingerprint = "agentSession.respondTo:approval"
        if case .url(let url, _) = item.detail.subject, option.id == "open" {
          guard let url, open?(url) == true else {
            promptLocks.remove(key)
            lastErrorMessage = "Couldn’t open the page."
            return
          }
        }
      }
      fields["optionId"] = .string(option.id)
    case .answers(let answers):
      guard answers.count <= (followUps?.capabilities?.questionLimit ?? OrcaQuestion.legacyCount) else {
        promptLocks.remove(key)
        lastErrorMessage = "Answer this group in Orca."
        return
      }
      if followUps?.capabilities?.questionAnswers == true {
        fields["answers"] = .array(answers.map(\.wire))
      } else if let packed = Self.legacyAnswer(answers, grouped: item.detail.grouped) {
        fields["optionId"] = .string(packed)
      } else {
        promptLocks.remove(key)
        lastErrorMessage = "Answer this question in Orca."
        return
      }
    }
    guard selection == selectionID, key.fence == currentFence, session == activeSessionId else {
      promptLocks.remove(key)
      return
    }
    let params = OrcaChatMutation.parameters(
      method: fingerprint, session: session, fence: key.fence,
      operation: CanonicalFingerprint.makeOperationId(), fields: fields)
    do {
      let response = try await callRPC(method: method, params: params)
      guard selection == selectionID else { return }
      let value = response["value"]
      let settled: Bool
      if case .cancel = action {
        settled = value?["cancelled"] == true
      } else {
        settled =
          value?["itemId"]?.stringValue == item.id && (value?["revision"]?.intValue ?? -1) >= item.revision
          && value?["resolution"]?["state"] == "resolved"
      }
      guard response["ok"] == true, settled else { throw OrcaRpcError.invalidResponse }
      // Keep the exact revision locked until the journal supersedes it.
      if wsClient == nil { await reloadActiveChatHistory(sessionId: session) }
    } catch {
      guard selection == selectionID else { return }
      await reloadActiveChatHistory(sessionId: session)
      guard selection == selectionID else { return }
      if presentedRows.contains(where: { $0.item == item }) {
        lastErrorMessage = "Couldn’t confirm the response. Check Orca."
        if case OrcaRpcError.rpcError = error { promptLocks.remove(key) }
      }
    }
  }

  static func legacyAnswer(_ answers: [OrcaQuestionAnswer], grouped: Bool) -> String? {
    guard answers.count <= OrcaQuestion.legacyCount else { return nil }
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
    func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
    let packed: String
    if grouped, let json = try? JSONValue.array(answers.map(\.wire)).encodeToString() {
      packed = "question-group:" + encode(json)
    } else if !grouped, answers.count == 1, let first = answers.first, first.optionIDs.isEmpty,
      let other = first.other
    {
      packed = encode(first.questionID) + ":" + encode(other)
    } else {
      return nil
    }
    return packed.utf16.count <= 1024 ? packed : nil
  }
}
