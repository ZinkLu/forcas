import Foundation

/// A past chat of one workspace, found by its host on disk.
public struct OrcaPastChat: Identifiable, Equatable, Sendable {
  public enum Route: Equatable, Sendable {
    /// Orca still has this chat.
    case reveal(session: String)
    /// It ran in a terminal. A new chat can carry it on.
    case resume(provider: String)
  }

  public let id: String
  public let agent: String
  public let title: String
  public let updatedAt: Date?
  public let messageCount: Int
  public let route: Route
  // Real paths on the host. They go back to it in one request, and are never shown or logged.
  let file: String
  let codexHome: String?

  /// Only a Codex account home may have to be put in order first.
  public var needsPreparation: Bool {
    guard case .resume = route, agent == "codex", let codexHome else { return false }
    let tail = codexHome.split { $0 == "/" || $0 == "\\" }.suffix(3)
    guard tail.last == "home" else { return false }
    return tail.dropLast().last == "codex-runtime-home" || (tail.count == 3 && tail.first == "codex-accounts")
  }

  init?(_ raw: JSONValue, workspace: String, capabilities: OrcaHostCapabilities) {
    guard let agent = raw.nonemptyString("agent"), let provider = raw.nonemptyString("sessionId"),
      raw["subagent"]?.objectValue == nil
    else { return nil }
    if let session = raw["structuredSession"]?.nonemptyString("sessionId") {
      route = .reveal(session: session)
    } else {
      guard Self.resumes(raw, agent: agent, workspace: workspace, capabilities: capabilities) else {
        return nil
      }
      route = .resume(provider: provider)
    }
    self.agent = agent
    id = agent + ":" + (raw.nonemptyString("id") ?? provider)
    title = OrcaDisplayText.line(raw["title"]?.stringValue, limit: 240) ?? "Untitled"
    updatedAt = (raw.nonemptyString("updatedAt") ?? raw.nonemptyString("modifiedAt")).flatMap(Self.date)
    messageCount = raw["messageCount"]?.intValue ?? 0
    file = raw["filePath"]?.stringValue ?? ""
    codexHome = raw.nonemptyString("codexHome")
  }

  /// These Agents find a chat from any folder. The others look only where it was saved.
  private static let roaming: Set<String> = ["codex", "copilot", "antigravity"]

  private static func resumes(
    _ raw: JSONValue, agent: String, workspace: String, capabilities: OrcaHostCapabilities
  ) -> Bool {
    let file = raw["filePath"]?.stringValue ?? ""
    let previews = raw.entries("previewMessages") { $0["role"]?.stringValue }
    // aiVault lists the providers this host knows. Creation validates the selected transcript.
    guard capabilities.has(.resumeHistory),
      agent != "copilot" || capabilities.has(.resumeCopilot),
      (raw["messageCount"]?.intValue ?? 0) > 0 || previews.contains("user") || previews.contains("assistant"),
      agent != "grok" || OrcaHostPath.name(file) == "summary.json"
    else { return false }
    // A chat saved inside WSL belongs to another system than its host.
    let folded = file.lowercased().replacingOccurrences(of: "\\", with: "/")
    if folded.hasPrefix("//wsl.localhost/") || folded.hasPrefix("//wsl$/") { return false }
    if roaming.contains(agent) { return true }
    guard let cwd = raw.nonemptyString("cwd") else { return false }
    if OrcaHostPath.isSame(cwd, workspace) { return true }
    guard agent == "pi" || capabilities.has(.resumeLinkedFolder) else { return false }
    let paths = [cwd] + (raw["cwdAliases"]?.stringArrayValue ?? [])
    if paths.contains(where: { OrcaHostPath.isSame($0, workspace) }) { return true }
    return capabilities.has(.resumeSubfolder)
      && paths.contains { OrcaHostPath.contains(workspace, $0) }
  }

  private static func date(_ text: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
      ?? (try? Date.ISO8601FormatStyle().parse(text))
  }
}

/// One answer of the host's scan. It holds every Agent, so changing the Agent needs no second scan.
public struct OrcaPastChats: Equatable, Sendable {
  public let chats: [OrcaPastChat]
  /// Send it with the next scan, so an unchanged host answers without the list.
  public let fingerprint: String?

  /// The rows of a chat's own Agent, newest first, without that chat.
  public func rows(agent: String, except session: String? = nil, matching query: String = "")
    -> [OrcaPastChat]
  {
    // One OpenCode store holds the chats of both versions.
    let family: Set<String> = agent.hasPrefix("opencode") ? ["opencode", "opencode2"] : [agent]
    let words = query.lowercased().split(whereSeparator: \.isWhitespace)
    return chats.enumerated().filter { _, chat in
      let title = chat.title.lowercased()
      return family.contains(chat.agent) && chat.route != session.map { .reveal(session: $0) }
        && words.allSatisfy { title.contains($0) }
    }.sorted {
      let (left, right) = ($0.element.updatedAt ?? .distantPast, $1.element.updatedAt ?? .distantPast)
      return left == right ? $0.offset < $1.offset : left > right
    }.map(\.element)
  }
}

/// Why a past chat did not open.
public enum OrcaResumeFailure: Error, Equatable, Sendable {
  /// Another chat already has this conversation. Open that one, without an error.
  case owned(session: String)
  case heldInTerminal
  case notSaved
  /// The host's own sentence.
  case host(String)
  /// The answer was lost, so the chat may be there. Asking again under the same ids finds it.
  case unconfirmed
  case other

  /// - Parameter usesHostText: Reveal answers with a sentence for people; create does not.
  public init(refusal: JSONValue?, usesHostText: Bool = false) {
    let details = refusal?["details"]
    let owner = (details?["owner"] ?? refusal?["owner"])?.nonemptyString("sessionId")
    let code = refusal?["code"]?.stringValue
    let userFacing = usesHostText || code == "structured_agent_session_unsupported"
    self.init(
      code: code, reason: details?["reason"]?.stringValue, owner: owner,
      message: userFacing ? refusal?.nonemptyString("message") : nil)
  }

  public init(_ error: any Error, usesHostText: Bool = false) {
    if let known = error as? Self {
      self = known
      return
    }
    let rpc = error as? OrcaRpcError
    if rpc?.leavesOutcomeUnknown == true {
      self = .unconfirmed
      return
    }
    let code = rpc?.refusal?.code ?? rpc?.code
    let userFacing = usesHostText || code == "structured_agent_session_unsupported"
    self.init(
      code: code, reason: rpc?.refusal?.reason, owner: nil,
      message: userFacing ? rpc?.hostMessage : nil)
  }

  private init(code: String?, reason: String?, owner: String?, message: String?) {
    switch (code, reason) {
    case ("agent_session_conflict", _) where owner != nil: self = .owned(session: owner ?? "")
    case ("agent_session_conflict", "conversationHeldElsewhere"): self = .heldInTerminal
    case ("agent_session_identity_required", "transcriptNotFound"): self = .notSaved
    case ("agent_session_identity_required", "transcriptUnreadable"):
      self = .host("Orca couldn’t read the saved chat.")
    case ("structured_agent_session_unsupported", _):
      self = .host(message ?? "This host can’t open this chat with the selected agent.")
    default: self = message.map { .host($0) } ?? .other
    }
  }

  /// What to tell the person. Nil when there is a chat to open instead.
  public func text(agent: String) -> String? {
    let name = OrcaAgentName.label(agent)
    return switch self {
    case .owned: nil
    case .heldInTerminal: "\(name) is running this chat in a terminal. Quit it there, then try again."
    case .notSaved: "\(name) hasn’t saved this chat yet. Try again after it replies."
    case .host(let text): text
    case .unconfirmed, .other: "Couldn’t open this chat. Try again."
    }
  }
}

/// Reads past chats and opens them again. Only a paired connection may ask without moving Orca's window.
public struct AgentHistoryClient: Sendable {
  /// A busy host's first scan can take minutes.
  static let scanTimeout: TimeInterval = 150
  private let client: any OrcaUnaryRpcTransport
  private let capabilities: OrcaHostCapabilities

  public init?(_ client: any OrcaUnaryRpcTransport, capabilities: OrcaHostCapabilities) {
    guard capabilities.has(.agentHistory) else { return nil }
    self.client = client
    self.capabilities = capabilities
  }

  /// - Returns: Nil when nothing changed since `fingerprint`.
  public func chats(in workspace: String, after fingerprint: String? = nil) async throws -> OrcaPastChats? {
    let result = try await client.call(
      method: "aiVault.listSessions",
      params: [
        "limit": 200, "scopePaths": [.string(workspace)], "scopeOnly": true,
        "afterFingerprint": fingerprint.map(JSONValue.string) ?? .null
      ], timeoutSeconds: Self.scanTimeout)
    if result["unchanged"] == true { return nil }
    guard result["sessions"]?.arrayValue != nil else { throw OrcaRpcError.invalidResponse }
    let stamp = result.nonemptyString("fingerprint")
    return OrcaPastChats(
      chats: result.entries("sessions") {
        OrcaPastChat($0, workspace: workspace, capabilities: capabilities)
      }, fingerprint: stamp?.utf8.count == 64 ? stamp : nil)
  }

  /// Puts back the tab of a chat Orca still has, without touching Orca's window.
  public func reveal(_ session: String, in workspace: OrcaWorkspace.Key? = nil) async throws {
    let result: JSONValue
    do {
      result = try await client.call(
        method: "agentSession.reveal", params: ["sessionId": .string(session), "navigation": "caller"])
    } catch { throw OrcaResumeFailure(error, usesHostText: true) }
    guard result["ok"] == true else {
      throw OrcaResumeFailure(refusal: result["refusal"] ?? result["error"], usesHostText: true)
    }
    guard result["readable"] != false, result["sessionId"] == nil || result["sessionId"] == .string(session)
    else { throw OrcaResumeFailure.other }
    if let workspace, let id = result["workspaceId"], id != .string(workspace.worktree) {
      throw OrcaResumeFailure.other
    }
  }

  /// Starts a chat that carries `past` on.
  /// - Parameters:
  ///   - agent: The Agent of the open chat. It runs on this host, so it can take over its own past chat.
  ///   - session: The new chat's id. Reuse it with `operation` when the first answer was lost.
  ///   - permission: The Bot's own, in its folder. Orca would use the host's default, which can allow more.
  public func resume(
    _ past: OrcaPastChat, agent: String, worktree: String, session: String, operation: String,
    permission: OrcaPermissionMode? = nil
  ) async throws {
    guard capabilities.has(.resumeHistory), case .resume(let provider) = past.route else {
      throw OrcaResumeFailure.other
    }
    var fields: [String: JSONValue] = [
      "worktree": .string(worktree), "agent": .string(agent),
      "resumeFrom": ["providerSessionId": .string(provider)]
    ]
    if let permission {
      guard capabilities.chat.canCreateWithModel else {
        throw OrcaResumeFailure.host("Update Orca on this host to open this Bot’s past chats.")
      }
      fields["options"] = ["permissionMode": .string(permission.rawValue)]
    }
    do {
      if past.needsPreparation {
        let ready = try await client.call(
          method: "aiVault.prepareSessionResume",
          params: [
            "agent": .string(past.agent), "sessionId": .string(provider), "filePath": .string(past.file),
            "codexHome": past.codexHome.map(JSONValue.string) ?? .null
          ], timeoutSeconds: 30)
        guard ready["useRealCodexHome"]?.boolValue != nil else { throw OrcaResumeFailure.other }
      }
      let result = try await client.call(
        method: "agentSession.create",
        params: OrcaChatMutation.parameters(
          method: "agentSession.create", session: session, fence: nil, operation: operation,
          fields: fields), timeoutSeconds: 30)
      guard result["ok"] == true, result["value"]?["sessionId"]?.stringValue == session else {
        throw OrcaResumeFailure(refusal: result["refusal"] ?? result["error"])
      }
    } catch { throw OrcaResumeFailure(error) }
  }
}
