import Darwin
import Foundation
import OrcaProtocol

public struct SSHHost: Sendable, Hashable, Identifiable {
  public var id: String { alias.lowercased() }
  public let alias: String
  public let hostname: String
  public let user: String?
  public let port: UInt16?

  public init(alias: String, hostname: String? = nil, user: String? = nil, port: UInt16? = nil) {
    self.alias = alias
    self.hostname = hostname ?? alias
    self.user = user
    self.port = port
  }

  public static func isSafeAlias(_ alias: String) -> Bool {
    CompanionRPC.validSSHDestination(alias)
  }

  func matches(_ link: OrcaSSHConfigLink, defaultUser: String = NSUserName()) -> Bool {
    alias.caseInsensitiveCompare(link.alias) == .orderedSame
      && hostname.caseInsensitiveCompare(link.hostname) == .orderedSame
      && (user ?? defaultUser) == link.user && (port ?? 22) == link.port
  }
}

/// Reads display metadata and explicit opt-outs. Only ssh evaluates executable connection options.
/// Includes are textual and relative to ~/.ssh even in an included subdirectory.
public struct SSHConfig: Sendable {
  private let root: URL
  private var visited = Set<URL>()
  private var directives: [[String]] = []
  private var fileCount = 0
  private var bytesLeft = 4_194_304

  public init(root: URL = URL.homeDirectory.appending(path: ".ssh", directoryHint: .isDirectory)) {
    self.root = root
  }

  public func read() -> [SSHHost] {
    var parser = self
    parser.expand(root.appendingPathComponent("config"), depth: 0)
    var seen = Set<String>()
    let candidates = parser.directives.filter { $0.first == "host" }.flatMap { $0.dropFirst() }
      .filter { SSHHost.isSafeAlias($0) && seen.insert($0.lowercased()).inserted }
    return candidates.map { parser.metadata(for: $0) }
  }

  /// Respect hosts that disable or require confirmation for sharing, or already specify
  /// a remote command. Never run ssh -G (it can execute Match exec).
  func allowsTerminalControl(_ destination: String) -> Bool {
    guard let host = destination.split(separator: "@").last else { return false }
    var parser = self
    parser.expand(root.appendingPathComponent("config"), depth: 0)
    let options = parser.options(for: String(host))
    let master = options["controlmaster"]?.lowercased() ?? "auto"
    return ["yes", "auto"].contains(master) && options["controlpath"]?.lowercased() != "none"
      && (options["remotecommand"]?.lowercased() ?? "none") == "none"
  }

  private func options(for alias: String) -> [String: String] {
    var applies = true
    var values: [String: String] = [:]
    for words in directives {
      let key = words[0]
      switch key {
      case "host":
        let patterns = words.dropFirst()
        let matches = patterns.filter { part in
          let pattern = part.hasPrefix("!") ? String(part.dropFirst()) : part
          return fnmatch(pattern.lowercased(), alias.lowercased(), 0) == 0
        }
        applies = !matches.isEmpty && !matches.contains { $0.hasPrefix("!") }
      case "match": applies = words[1].lowercased() == "all"
      case "hostname", "port", "user", "controlmaster", "controlpath", "remotecommand":
        if applies && values[key] == nil { values[key] = words[1] }
      default: break
      }
    }
    return values
  }

  private func metadata(for alias: String) -> SSHHost {
    let values = options(for: alias)
    return SSHHost(
      alias: alias, hostname: values["hostname"]?.replacingOccurrences(of: "%h", with: alias),
      user: values["user"], port: values["port"].flatMap(UInt16.init))
  }

  private mutating func expand(_ url: URL, depth: Int) {
    let canonical = url.resolvingSymlinksInPath().standardizedFileURL
    guard depth < 16, fileCount < 256, bytesLeft > 0, !visited.contains(canonical),
      let attrs = try? canonical.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      attrs.isRegularFile == true, let size = attrs.fileSize, size <= bytesLeft,
      let text = try? String(contentsOf: canonical, encoding: .utf8)
    else { return }
    fileCount += 1
    bytesLeft -= size
    visited.insert(canonical)
    defer { visited.remove(canonical) }
    for line in text.split(whereSeparator: \.isNewline) {
      var parts = Self.split(line)
      guard parts.count >= 2 else { continue }
      parts[0] = parts[0].lowercased()
      if parts[0] == "include" {
        for token in parts.dropFirst() {
          for path in paths(token) { expand(path, depth: depth + 1) }
        }
      } else if ["host", "match", "hostname", "port", "user", "controlmaster", "controlpath", "remotecommand"]
        .contains(parts[0])
      {
        directives.append(parts)
      }
    }
  }

  private func paths(_ pattern: String) -> [URL] {
    let absolute: String
    if pattern.hasPrefix("~/") {
      absolute = root.deletingLastPathComponent().appendingPathComponent(String(pattern.dropFirst(2))).path
    } else if pattern.hasPrefix("/") {
      absolute = pattern
    } else {
      absolute = root.appendingPathComponent(pattern).path
    }
    var paths = [URL(fileURLWithPath: "/")]
    for part in absolute.split(separator: "/").map(String.init) {
      if part.contains(where: { "*?[".contains($0) }) {
        var next: [URL] = []
        for base in paths {
          let files = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
          for name in files.sorted() where fnmatch(part, name, FNM_PERIOD) == 0 {
            next.append(base.appendingPathComponent(name))
            if next.count >= 256 { break }
          }
          if next.count >= 256 { break }
        }
        paths = next
      } else {
        paths = paths.map { $0.appendingPathComponent(part) }
      }
    }
    return paths
  }

  private static func split(_ line: Substring) -> [String] {
    var quote: Character?
    var escaped = false
    var words: [String] = []
    var token = ""
    for character in line {
      if escaped {
        token.append(character)
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if let current = quote {
        if character == current { quote = nil } else { token.append(character) }
      } else if character == "\"" || character == "'" {
        quote = character
      } else if character == "#" {
        break
      } else if character.isWhitespace || (character == "=" && words.count < 2) {
        if !token.isEmpty {
          words.append(token)
          token = ""
        }
      } else {
        token.append(character)
      }
    }
    if !token.isEmpty { words.append(token) }
    return words
  }
}
