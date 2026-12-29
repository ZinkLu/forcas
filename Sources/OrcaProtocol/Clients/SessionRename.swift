import Foundation

extension CompanionRPC {
  public enum RenameError: Error, Equatable {
    case invalidName
    case notApplied
    case terminalChanged
  }

  /// Orca's schema counts JavaScript string units before it normalizes a name for display.
  public static func chatName(_ input: String) -> String? {
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    return (1...4096).contains(name.utf16.count) ? name : nil
  }

  /// Explicit edits use the same two fields as Orca's rename dialog. Legacy alias migration
  /// and conditional automatic naming have different semantics. Only show the name Orca saved.
  public func renameChat(_ sessionID: String, name: String) async throws -> String {
    guard !sessionID.isEmpty, let name = Self.chatName(name) else { throw RenameError.invalidName }
    let result = try await client.call(
      method: "agentSession.rename", params: ["sessionId": .string(sessionID), "name": .string(name)],
      timeoutSeconds: 15)
    guard let applied = result["applied"]?.boolValue else { throw OrcaRpcError.invalidResponse }
    guard applied else { throw RenameError.notApplied }
    guard let saved = result["name"]?.stringValue.flatMap(Self.chatName) else {
      throw OrcaRpcError.invalidResponse
    }
    return saved
  }

  /// This method accepts only a handle, so verify its current PTY before sending the write.
  /// The title field is required even for a reset.
  public func renameTerminal(_ terminal: OrcaTerminal, title: String?) async throws -> String? {
    guard terminal.connected, !terminal.unverifiable,
      let current = try await terminals(workspace: terminal.workspace, handle: terminal.id).first,
      current.connected, !current.unverifiable, current.isSameProcess(as: terminal)
    else { throw RenameError.terminalChanged }
    try Task.checkCancellation()
    let name = title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    let result = try await client.call(
      method: "terminal.rename",
      params: ["terminal": .string(current.id), "title": name.map(JSONValue.string) ?? .null],
      timeoutSeconds: 15)
    guard let rename = result["rename"], rename["handle"]?.stringValue == current.id,
      let tab = rename["tabId"], tab == .null || tab.stringValue?.nonEmpty != nil,
      current.orphaned || current.tabID == nil || current.tabID == tab.stringValue,
      rename["title"] == (name.map(JSONValue.string) ?? .null)
    else { throw OrcaRpcError.invalidResponse }
    return name
  }
}
