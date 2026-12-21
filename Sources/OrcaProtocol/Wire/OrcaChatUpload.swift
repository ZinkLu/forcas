import Foundation

/// A send only accepts references committed by its original session's transport.
/// The picker never supplies a path, a URL, or a filename to the wire.
public enum OrcaChatUpload {
  public static let maxCount = 20
  public static let maxBytes = 64 * 1_024 * 1_024
  private static let chunkSize = 384 * 1_024

  public struct Reference: Equatable, Sendable {
    public let path: String
    fileprivate init(_ reply: JSONValue, upload: String, name: String, bytes: Int) throws {
      guard let path = reply["path"]?.stringValue, path.utf16.count <= 4_096,
        !path.contains("://"), path.rangeOfCharacter(from: .controlCharacters) == nil,
        reply["name"]?.stringValue == name, reply["byteLength"]?.intValue == bytes
      else { throw Failure.invalidReceipt }
      let parts = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
      guard path.first == "/" || (parts.first?.count == 2 && parts.first?.last == ":"),
        !parts.contains(".."), !parts.contains("."),
        parts.suffix(3).map(String.init) == ["agent-session-attachments", upload, name]
      else { throw Failure.invalidReceipt }
      self.path = path
    }
  }

  public enum Failure: LocalizedError {
    case invalidImage, invalidReceipt, upload, changed
    public var errorDescription: String? {
      switch self {
      case .invalidImage: "Use a PNG or JPEG up to 10 MB."
      case .invalidReceipt: "The host couldn’t confirm the image. Message not sent."
      case .upload: "Image upload failed. Message not sent."
      case .changed: "Chat changed. The draft and images were kept."
      }
    }
  }

  /// An append is never retried. A failed partial upload is abandoned on the
  /// same transport only. Orca sweeps committed files that no turn references.
  public static func commit(
    _ data: Data, to client: any OrcaUnaryRpcTransport, session: String,
    check: @Sendable () async -> Bool
  ) async throws -> Reference {
    let suffix: String
    if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
      suffix = "png"
    } else if data.starts(with: [255, 216, 255]) {
      suffix = "jpg"
    } else {
      throw Failure.invalidImage
    }
    guard data.count <= OrcaChatImageRead.limit, !session.isEmpty else { throw Failure.invalidImage }
    let name = "Image-" + String(UUID().uuidString.prefix(8)) + "." + suffix
    func requireSameChat() async throws {
      try Task.checkCancellation()
      guard await check() else { throw Failure.changed }
    }
    try await requireSameChat()
    let start = try await client.call(
      method: "agentSessionAttachment.uploadStart",
      params: [
        "sessionId": .string(session), "name": .string(name), "byteLength": .int(Int64(data.count))
      ])
    guard let id = start["uploadId"]?.stringValue, UUID(uuidString: id) != nil else {
      throw Failure.invalidReceipt
    }
    let identity: [String: JSONValue] = ["uploadId": .string(id)]
    do {
      for offset in stride(from: 0, to: data.count, by: chunkSize) {
        try await requireSameChat()
        let end = min(data.count, offset + chunkSize)
        let chunk = data[(data.startIndex + offset)..<(data.startIndex + end)]
        let part = try await client.call(
          method: "agentSessionAttachment.uploadAppend",
          params: [
            "uploadId": .string(id), "offset": .int(Int64(offset)),
            "contentBase64": .string(chunk.base64EncodedString())
          ], timeoutSeconds: 20)
        guard part["receivedBytes"]?.intValue == end else { throw Failure.invalidReceipt }
      }
      try await requireSameChat()
      let result = try await client.call(method: "agentSessionAttachment.uploadCommit", params: identity)
      return try Reference(result, upload: id, name: name, bytes: data.count)
    } catch {
      _ = try? await client.call(
        method: "agentSessionAttachment.uploadAbort", params: identity, timeoutSeconds: 3)
      throw error
    }
  }
}
