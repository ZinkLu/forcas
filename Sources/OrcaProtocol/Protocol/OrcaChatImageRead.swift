import Foundation

/// Routes for chat images, not general file access. A worktree is local to its
/// own Orca runtime; a paired runtime always receives its own RPC.
public enum OrcaChatImageRead: Equatable, Sendable {
  case inline(String)
  case stored(String)
  case workspace(path: String, worktree: String)

  public enum Failure: Error { case denied, invalid, tooLarge, changed }
  public static let limit = 10 * 1_024 * 1_024
  private static let range = 256 * 1_024 / 3 * 3
  private static let mime = [
    "image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp", "image/x-icon", "image/heic",
    "image/heif", "image/avif", "image/tiff"
  ]
  private static let suffix = [
    "jpg", "jpeg", "png", "webp", "gif", "bmp", "ico", "avif", "heic", "heif", "tiff", "tif"
  ]

  public init(_ image: OrcaChatImage, worktree: OrcaWorkspace.Key?, root: String?) throws {
    switch image.source {
    case .unavailable: throw Failure.denied
    case .data(let url):
      guard url.utf8.count <= (Self.limit + 2) / 3 * 4 + 64,
        let separator = url.firstIndex(of: ","),
        Self.mime.contains(where: { url[..<separator] == "data:" + $0 + ";base64" })
      else { throw Failure.invalid }
      self = .inline(String(url[url.index(after: separator)...]))
    case .path(let path):
      guard worktree?.host == "local", let parts = Self.components(path), let name = parts.last,
        name.first != ".",
        !name.contains(".") || Self.suffix.contains(name.split(separator: ".").last?.lowercased() ?? "")
      else { throw Failure.denied }
      if let index = parts.lastIndex(of: "agent-session-attachments") {
        // Same committed upload layout as isCommittedAgentSessionAttachmentPath.
        guard index + 3 == parts.count, UUID(uuidString: String(parts[index + 1])) != nil else {
          throw Failure.denied
        }
        self = .stored(path)
      } else {
        let within =
          root.flatMap(Self.components).map { parts.count > $0.count && parts.starts(with: $0) } ?? false
        let generated =
          image.origin == .generated && parts.count >= 3 && parts[parts.count - 3] == "generated_images"
        let temporary = image.origin != .reference && name.contains(".") && Self.temporaryImage(parts)
        guard let worktree, !worktree.worktree.isEmpty, within || generated || temporary else {
          throw Failure.denied
        }
        self = .workspace(path: path, worktree: worktree.worktree)
      }
    }
  }

  /// Compare paths in the producing runtime's namespace. Never resolve a
  /// remote path against this Mac's temporaryDirectory, home, or filesystem.
  /// Even a matching path is only a *request* to files.readChatImage.
  private static func temporaryImage(_ parts: [Substring]) -> Bool {
    let folders = parts.dropLast()
    if folders.first?.hasSuffix(":") == true {
      let path = folders.dropFirst().map { $0.lowercased() }
      return path.starts(with: ["windows", "temp"])
        || (path.count >= 5 && path.first == "users"
          && path.dropFirst(2).starts(with: ["appdata", "local", "temp"]))
    }
    let path = folders.dropFirst(folders.first == "private" ? 1 : 0)
    if path.first == "tmp" || path.starts(with: ["var", "tmp"]) { return true }
    return path.starts(with: ["var", "folders"]) && path.dropFirst(4).first == "T"
  }

  /// Lexical containment is an extra limit. Only Orca's chat-image access
  /// resolver authorizes the real target. Never follow local URLs or UNC shares.
  private static func components(_ path: String) -> [Substring]? {
    guard !path.isEmpty, path.utf8.count <= 8192, !path.contains(where: { $0.isNewline || $0 == "\0" }),
      !path.contains("://")
    else { return nil }
    let windows =
      path.first?.isASCII == true && path.first?.isLetter == true
      && (path.dropFirst().hasPrefix(":\\") || path.dropFirst().hasPrefix(":/"))
    guard windows || (path.hasPrefix("/") && !path.hasPrefix("//") && !path.contains("\\")) else {
      return nil
    }
    let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    guard parts.count > (windows ? 1 : 0), !parts.contains(".."), !parts.contains("."),
      !windows
        || !parts.dropFirst().contains(where: { $0.contains(":") || $0.hasSuffix(".") || $0.hasSuffix(" ") })
    else { return nil }
    return parts
  }

  public func read(from client: any OrcaUnaryRpcTransport, paged: Bool) async throws -> Data {
    try Task.checkCancellation()
    let reply: JSONValue
    switch self {
    case .inline(let text): return try Self.decode(text)
    case .stored(let path):
      do {
        reply = try await client.call(
          method: "agentSessionAttachment.read", params: ["path": .string(path)], timeoutSeconds: 15)
      } catch OrcaRpcError.rpcError(let code, let message, _)
        where message == "file_too_large" || code == "file_too_large"
      {
        guard paged else { throw Failure.tooLarge }
        return try await Self.readRanges(path, client: client)
      }
    case .workspace(let path, let worktree):
      reply = try await client.call(
        method: "files.readChatImage",
        params: ["worktree": .string("id:" + worktree), "path": .string(path)], timeoutSeconds: 15)
    }
    try Task.checkCancellation()
    guard reply["isImage"]?.boolValue == true, let type = reply["mimeType"]?.stringValue,
      Self.mime.contains(type.lowercased()), let encoded = reply["content"]?.stringValue
    else { throw Failure.invalid }
    return try Self.decode(encoded)
  }

  private static func decode(_ encoded: String) throws -> Data {
    guard encoded.utf8.count <= (limit + 2) / 3 * 4 else { throw Failure.tooLarge }
    guard let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count <= limit else {
      throw Failure.invalid
    }
    return bytes
  }

  private static func readRanges(_ path: String, client: any OrcaUnaryRpcTransport) async throws -> Data {
    let deadline = ContinuousClock.now.advanced(by: .seconds(45))
    func request(_ offset: Int, _ length: Int, _ snapshot: String? = nil) async throws -> JSONValue {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
      var params: [String: JSONValue] = [
        "path": .string(path), "offset": .int(Int64(offset)), "length": .int(Int64(length))
      ]
      if let snapshot { params["expectedSnapshot"] = .string(snapshot) }
      return try await client.call(
        method: "agentSessionAttachment.readTextChunk", params: params, timeoutSeconds: 12)
    }
    let header = try await request(0, 1)
    guard let size = header["size"]?.intValue, size > 0, let token = header["snapshot"]?.stringValue,
      token.utf8.count == 64, token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { throw Failure.invalid }
    guard size <= limit else { throw Failure.tooLarge }
    var result = Data()
    result.reserveCapacity(size)
    while result.count < size {
      let chunk = try await request(result.count, range, token)
      let count = min(range, size - result.count)
      guard chunk["snapshot"]?.stringValue == token, chunk["size"]?.intValue == size,
        chunk["bytesRead"]?.intValue == count, chunk["eof"]?.boolValue == (result.count + count == size),
        let encoded = chunk["contentBase64"]?.stringValue, encoded.utf8.count == (count + 2) / 3 * 4,
        let bytes = Data(base64Encoded: encoded), bytes.count == count
      else { throw Failure.changed }
      result.append(bytes)
    }
    return result
  }
}
