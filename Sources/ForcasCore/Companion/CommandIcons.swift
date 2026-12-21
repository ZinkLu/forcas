import Foundation
import OrcaProtocol

public enum CommandIcons {
  public static let agents: [String: String] = [
    "claude": "claude-acp", "codex": "codex-acp", "gemini": "gemini",
    "antigravity": "antigravity-acp", "cursor": "cursor", "kimi": "kimi",
    "copilot": "github-copilot-cli", "goose": "goose", "qwen": "qwen-code", "opencode": "opencode"
  ]
  private static let aliases = [
    "claude-code": "claude", "claudecode": "claude", "codex-cli": "codex",
    "cursor-agent": "cursor", "gemini-cli": "gemini", "agy": "antigravity",
    "github-copilot": "copilot", "opencode-go": "opencode"
  ]
  public static func agent(_ id: String?) -> String? {
    guard let id = id?.lowercased(), !id.isEmpty else { return nil }
    if agents[id] != nil { return id }
    if let alias = aliases[id] { return alias }
    return agents.first { $0.value == id }?.key
  }

  public static func name(_ command: String?, detectedAgent: String? = nil) -> String {
    if let provider = agent(detectedAgent) { return provider }
    guard let command else { return "terminal" }
    for part in command.split(whereSeparator: \.isWhitespace) {
      if part.contains("=") || part.hasPrefix("-") { continue }
      let name = (String(part) as NSString).lastPathComponent.lowercased()
      if let provider = agent(name) { return provider }
      switch name {
      case "sudo", "command", "exec", "env", "time", "nohup", "nice", "arch", "caffeinate": continue
      case "swift", "swiftc", "xcodebuild", "xcrun": return "swift"
      case "docker", "docker-compose", "kubectl", "helm", "podman": return "docker"
      case "vite", "vitest": return "vite"
      case "node", "nodejs", "yarn", "pnpm", "npm", "npx", "tsx": return "nodedotjs"
      case "git", "gh", "lazygit": return "branch"
      case "htop", "top", "btop", "nvidia-smi", "nvtop", "ps", "vm_stat": return "activity"
      case "tail", "less", "more", "cat", "bat", "head", "grep", "rg": return "file-text"
      case "cargo", "rustc", "rustup": return "rust"
      case "go", "gofmt": return "go"
      case "ruby", "bundle", "gem": return "ruby"
      case "python", "python3", "python2", "pip", "pip3", "uv", "uvx", "poetry", "pytest": return "python"
      case "bun", "bunx": return "bun"
      case "deno": return "deno"
      case "tsc": return "typescript"
      default: return name.hasPrefix("python3.") ? "python" : "terminal"
      }
    }
    return "terminal"
  }

  public static func title(_ terminal: OrcaTerminal, process: String? = nil, cwd: String? = nil) -> String {
    let shell = [
      "zsh", "bash", "fish", "sh", "tcsh", "nu", "pwsh", "login", "terminal", "shell", "-zsh", "-bash"
    ]
    let command = process ?? terminal.command ?? terminal.title
    let basename = (command as NSString).lastPathComponent.lowercased()
    if shell.contains(basename) || command.isEmpty {
      let path = cwd ?? terminal.workingDirectory ?? "~"
      let parts = path.split(separator: "/")
      if path.hasPrefix("/Users/") || path.hasPrefix("/home/"), parts.count >= 2 {
        return (["~"] + parts.dropFirst(2).map(String.init)).joined(separator: "/")
      }
      return path
    }
    if terminal.title.hasPrefix(command + " ") { return terminal.title }
    return command
  }
}

/// Resolve icons through the registry. Only files on its HTTPS origin are eligible for disk caching.
public actor AgentIconRegistry {
  public static let shared = AgentIconRegistry()
  public static let endpoint = URL(
    string: "https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json")!
  private let directory: URL
  private var index: [String: URL] = [:]
  private var catalog: Task<[String: URL], Never>?
  private var downloads: [String: Task<Data?, Never>] = [:]
  private var failed: [String: Date] = [:]

  public init(directory: URL = URL.cachesDirectory.appending(path: "ai.forcas.app/ACP")) {
    self.directory = directory
  }

  public nonisolated static func parse(_ raw: JSONValue) -> [String: URL] {
    var urls: [String: URL] = [:]
    for agent in raw["agents"]?.arrayValue ?? [] {
      guard let id = agent["id"]?.stringValue, let source = agent["icon"]?.stringValue,
        let url = URL(string: source), valid(url), url.pathExtension.lowercased() == "svg"
      else { continue }
      urls[id] = url
    }
    return urls
  }

  private nonisolated static func valid(_ url: URL) -> Bool {
    url.scheme == "https" && url.host == endpoint.host && url.port == nil && url.user == nil
      && url.password == nil && url.path.hasPrefix("/registry/")
  }

  public nonisolated static func isSVG(_ data: Data) -> Bool {
    guard data.count <= 262_144, let source = String(data: data, encoding: .utf8)?.lowercased(),
      source.contains("<svg"), source.contains("</svg>")
    else { return false }
    return ![
      "<script", "<!entity", "<!doctype", "javascript:", "<image", "<foreignobject", "href=", "@import",
      "onload="
    ]
    .contains(where: source.contains)
  }

  private nonisolated static func fetch(_ url: URL, limit: Int) async -> Data? {
    do {
      let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8))
      guard let actual = response.url, valid(actual), (response as? HTTPURLResponse)?.statusCode == 200,
        data.count <= limit
      else { return nil }
      return data
    } catch { return nil }
  }

  public func icon(for agent: String) async -> Data? {
    guard let key = CommandIcons.agent(agent), let id = CommandIcons.agents[key] else { return nil }
    if let request = downloads[id] { return await request.value }
    let url = directory.appendingPathComponent(id + ".svg")
    let saved = (try? Data(contentsOf: url)).flatMap { Self.isSVG($0) ? $0 : nil }
    if let saved,
      let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
      Date().timeIntervalSince(date) < 604_800
    {
      return saved
    }
    if let failure = failed[id], Date().timeIntervalSince(failure) < 600 { return saved }
    if index.isEmpty {
      if catalog == nil {
        catalog = Task {
          guard let data = await Self.fetch(Self.endpoint, limit: 4_194_304),
            let raw = try? JSONValue.decode(from: data)
          else { return [:] }
          return Self.parse(raw)
        }
      }
      index = await catalog?.value ?? [:]
      catalog = nil
    }
    guard let remote = index[id] else {
      failed[id] = Date()
      return saved
    }
    if let request = downloads[id] { return await request.value }
    let request = Task<Data?, Never> {
      guard let data = await Self.fetch(remote, limit: 262_144), Self.isSVG(data) else { return nil }
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try? data.write(to: url, options: .atomic)
      return data
    }
    downloads[id] = request
    let value = await request.value
    downloads[id] = nil
    if value == nil { failed[id] = Date() }
    return value ?? saved
  }
}
