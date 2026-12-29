import Foundation
import OrcaProtocol

extension ForcasStore {
  public func answer(_ item: OrcaChatItem, answers: [OrcaQuestionAnswer]) async {
    guard case .question(_, let options, _, _) = item.kind, canAnswer(item),
      let session = activeSessionId, presentedRows.contains(where: { $0.item == item }),
      OrcaQuestionAnswer.valid(answers, for: item.detail.questions)
    else { return }
    if !item.detail.grouped, answers.count == 1, answers.first?.optionIDs.count == 1,
      answers.first?.other == nil, let selected = answers.first?.optionIDs.first,
      let option = options.first(where: { $0.id == selected })
    {
      await respondToPrompt(item: item, option: option, isApproval: false)
      return
    }
    await writePrompt(item, session: session, action: .answers(answers))
  }

  @discardableResult
  public func setComposerOption(_ key: String, value: String, for draft: ChatDraft) async -> Bool {
    guard let id = activeSessionId, activeDraft === draft, canEditModel, let catalog = draft.models.catalog,
      !draft.changingOption
    else { return false }
    let options = catalog.options
    switch key {
    case "permissionMode":
      let modes = OrcaComposerOptions.permissions(
        followUpAgent, supportsOwn: followUps?.capabilities?.permissionOwn == true)
      guard options.permission != nil, modes.contains(value) else {
        return false
      }
    case "fastMode":
      guard options.fastMode != nil, draft.models.row?.supportsFastMode != false,
        ["true", "false"].contains(value)
      else { return false }
    case "serviceTier":
      guard draft.models.row?.serviceTiers?.contains(value) == true else { return false }
    case "interactionMode":
      guard options.interaction != nil, ["plan", "default"].contains(value) else { return false }
    default: return false
    }
    let method = "agentSession.setOption"
    let epoch = connectionID
    draft.changingOption = true
    defer { draft.changingOption = false }
    let params = OrcaChatMutation.parameters(
      method: method, session: id, fence: currentFence,
      operation: CanonicalFingerprint.makeOperationId(),
      fields: ["key": .string(key), "value": .string(value)])
    do {
      let response = try await callRPC(method: method, params: params)
      guard response["ok"] == true, response["value"]?["key"]?.stringValue == key else {
        throw OrcaRpcError.invalidResponse
      }
      if epoch == connectionID, draft === activeDraft { await loadModels(for: draft) }
      return true
    } catch {
      if epoch == connectionID, draft === activeDraft { draft.actionError = "Couldn’t change session option" }
      return false
    }
  }

  public func searchFiles(_ query: String) async -> [OrcaComposerCommand] {
    guard let tree = focusedWorkspace, tree.id.host == "local", let client = transport else { return [] }
    let selection = selectionID
    let selector = tree.id.worktree.hasPrefix("folder:") ? tree.id.worktree : "id:" + tree.id.worktree
    let result = try? await client.call(
      method: "files.searchPaths",
      params: [
        "worktree": .string(selector), "query": .string(query), "limit": 16, "followSymlinks": false
      ])
    guard selectionID == selection, !Task.isCancelled else { return [] }
    return (result?["files"]?.arrayValue ?? []).compactMap { row in
      guard let path = row["relativePath"]?.stringValue else { return nil }
      return OrcaComposerCommand(.file, name: path)
    }
  }

  public func readVisual(_ name: String, session: String) async -> String? {
    guard session == activeSessionId, !transcriptOnly, chatReady else { return nil }
    let ticket = selectionID
    let page = await visualPage(name, session: session)
    return selectionID == ticket ? page.html : nil
  }

  /// For a window that stays when another chat is shown. It names the chat by itself. The pictures that the
  /// page names are in it, because the sandbox that shows it can read none.
  public func visualPage(_ name: String, session: String) async -> OrcaVisualPage {
    guard name.hasSuffix(".html"), !name.contains("/"), !name.contains("\\"), !name.contains("..")
    else { return .missing }
    guard let client = transport else { return .failed }
    let answer = try? await client.call(
      method: "agentSession.readVisual",
      params: ["sessionId": .string(session), "file": .string(name)])
    let page = OrcaVisualPage(answer)
    guard case .page(let html) = page else { return page }
    let connection = connectionID
    let filled = await OrcaVisualImages.fill(html) { source, limit in
      let key = VisualImageCache.Key(connection: connection, session: session, source: source)
      let known = await VisualImageCache.shared.picture(for: key)
      let picture = try await OrcaVisualImages.read(
        source, session: session, limit: limit, known: known, from: client)
      await VisualImageCache.shared.keep(picture, for: key)
      return picture
    }
    return .page(filled)
  }
}
