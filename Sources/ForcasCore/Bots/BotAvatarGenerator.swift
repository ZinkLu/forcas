import Darwin
import Foundation
import OrcaProtocol

/// Orca's avatarGeneration API is desktop IPC, not a runtime method. Use the same local
/// Codex image tool and thread-scoped output. Only the picture the owner accepts goes to Orca.
public struct BotAvatarGenerator: Sendable {
  public enum Availability: Sendable { case unavailable, signedOut, ready }
  public static let descriptionLimit = 500

  typealias Run = @Sendable ([String], Data, URL, Duration) async throws -> Data
  private let run: Run
  private let images: URL
  private static let fileLogin = ["-c", #"cli_auth_credentials_store="file""#]

  public static func local() -> Self? {
    let manager = FileManager.default
    let home = manager.homeDirectoryForCurrentUser
    let environment = ProcessInfo.processInfo.environment
    let paths =
      [
        home.appending(path: ".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"
      ] + (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    guard let executable = paths.map({ $0 + "/codex" }).first(where: manager.isExecutableFile) else {
      return nil
    }
    let codex =
      environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil }
      ?? home.appending(path: ".codex")
    return Self(images: codex.appending(path: "generated_images")) { args, input, directory, timeout in
      try await LocalCommand.run(
        executable: executable, arguments: fileLogin + args, input: input,
        limit: 4 * 1024 * 1024, directory: directory, timeout: timeout)
    }
  }

  init(images: URL, run: @escaping Run) {
    self.images = images
    self.run = run
  }

  public func availability() async -> Availability {
    let temp = URL.temporaryDirectory
    guard let flags = try? await run(["features", "list"], Data(), temp, .seconds(10)),
      String(decoding: flags, as: UTF8.self).split(whereSeparator: \.isNewline).contains(where: {
        let row = $0.split(whereSeparator: \.isWhitespace)
        return row.first == "image_generation" && row.last == "true"
      })
    else { return .unavailable }
    let login = try? await run(["login", "status"], Data(), temp, .seconds(10))
    return login == nil ? .signedOut : .ready
  }

  public func generate(_ description: String) async throws -> Data {
    let subject = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !subject.isEmpty, subject.utf16.count <= Self.descriptionLimit else {
      throw OrcaRpcError.invalidResponse
    }
    let prompt = """
      Use the image generation tool once to make a square chat avatar. Center a bold, recognizable \
      subject on a simple full-bleed background. No frame, lettering, logo or watermark. \
      Do not use other tools or edit files. The subject is \(subject)
      """
    let directory = URL.temporaryDirectory.appending(path: "forcas-avatar-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let events = try await run(
      [
        "exec", "--json", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config",
        "--no-subagents", "--no-read-memories", "--web-search", "disabled",
        "-s", "read-only", "-c", "features.plugins=false", "-c", "features.shell_tool=false",
        "-c", #"model_reasoning_effort="low""#, "-C", directory.path, "-"
      ], Data(prompt.utf8), directory, .seconds(240))
    try Task.checkCancellation()
    for line in events.split(separator: 10) {
      guard let event = try? JSONValue.decode(from: Data(line)), event["type"] == "thread.started" else {
        continue
      }
      guard let id = event["thread_id"]?.stringValue, UUID(uuidString: id) != nil else { break }
      return try image(in: images.appending(path: id))
    }
    throw OrcaRpcError.invalidResponse
  }

  /// Never follow a path printed by a model or a symlink out of this thread's directory.
  private func image(in directory: URL) throws -> Data {
    let root = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else { throw OrcaRpcError.invalidResponse }
    defer { Darwin.close(root) }
    for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
      guard ["png", "jpeg", "jpg", "webp"].contains((name as NSString).pathExtension.lowercased()) else {
        continue
      }
      let fd = openat(root, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      guard fd >= 0 else { continue }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? file.close() }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
        info.st_size > 0, info.st_size <= OrcaBotPicture.maxSourceBytes,
        let data = try file.read(upToCount: OrcaBotPicture.maxSourceBytes + 1), data.count == info.st_size
      else { continue }
      return data
    }
    throw OrcaRpcError.invalidResponse
  }
}
