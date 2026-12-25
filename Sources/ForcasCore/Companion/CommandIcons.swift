import Foundation
import OrcaProtocol

public enum CommandIcons {
  /// Bundled resource names keyed to their ACP entry, or the product ID for non-ACP marks.
  public static let agents: [String: String] = [
    "aider": "aider",
    "amazon-q": "amazon-q",
    "amp": "amp-acp",
    "ante": "ante",
    "antigravity": "antigravity-acp",
    "augment": "auggie",
    "autohand": "autohand",
    "blackbox": "blackbox",
    "bob": "bob",
    "claude": "claude-acp",
    "cline": "cline",
    "codebuddy": "codebuddy-code",
    "codebuff": "codebuff",
    "codex": "codex-acp",
    "command-code": "command-code",
    "continue": "continue",
    "copilot": "github-copilot-cli",
    "cortex-code": "cortex-code",
    "corust-agent": "corust-agent",
    "crow-cli": "crow-cli",
    "crush": "crush",
    "cursor": "cursor",
    "deepagents": "deepagents",
    "devin": "devin",
    "dimcode": "dimcode",
    "dirac": "dirac",
    "droid": "factory-droid",
    "dsh": "dsh",
    "fast-agent": "fast-agent",
    "freebuff": "freebuff",
    "gemini": "gemini",
    "gitlab-duo": "gitlab-duo",
    "glm-acp-agent": "glm-acp-agent",
    "goose": "goose",
    "grok": "grok-build",
    "harn": "harn",
    "hermes": "hermes",
    "jcode": "jcode",
    "junie": "junie",
    "kilo": "kilo",
    "kimchi": "kimchi",
    "kimi": "kimi-code",
    "kiro": "kiro",
    "mimo-code": "mimo-code",
    "minimax-code": "minimax-code",
    "minion-code": "minion-code",
    "mistral-vibe": "mistral-vibe",
    "muse": "muse-code",
    "nova": "nova",
    "omp": "omp",
    "openclaude": "openclaude",
    "openclaw": "openclaw",
    "opencode": "opencode",
    "openhands": "openhands",
    "pi": "pi-acp",
    "plandex": "plandex",
    "poolside": "poolside",
    "prime-agent": "prime-agent",
    "qoder": "qoder",
    "qwen": "qwen-code",
    "roo": "roo",
    "rovo": "rovo",
    "sigit": "sigit",
    "stakpak": "stakpak",
    "sweep": "sweep",
    "tabby": "tabby",
    "trae": "trae",
    "v0": "v0",
    "vtcode": "vtcode",
    "warp": "warp",
    "windsurf": "windsurf",
    "zcode": "zcode",
    "zed": "zed"
  ]

  private static let aliases = [
    "dst": "dsh", "zcode-cli": "zcode", "cbc": "codebuddy", "traecli": "trae",
    "qoderclicn": "qoder", "qodercn": "qoder", "mimo": "mimo-code",
    "claude-code": "claude", "claudecode": "claude", "claude-agent-teams": "claude",
    "claude-cli": "claude", "anthropic": "claude", "codex-cli": "codex", "openai": "codex",
    "openai-codex": "codex", "cursor-agent": "cursor", "cursor-cli": "cursor", "gemini-cli": "gemini",
    "google-gemini": "gemini", "gemini-code": "gemini", "agy": "antigravity", "agy-cli": "antigravity",
    "google-agy": "antigravity", "google-antigravity": "antigravity", "anti-gravity": "antigravity",
    "antigravity-cli": "antigravity", "antigravity-agent": "antigravity", "antigravity-ide": "antigravity",
    "github-copilot": "copilot", "copilot-cli": "copilot", "opencode-go": "opencode",
    "opencode-cli": "opencode", "opencode2": "opencode", "opencode-2": "opencode",
    "opencode-v2": "opencode", "open-code": "opencode", "pi-coding-agent": "pi", "pi-cli": "pi",
    "pi-agent": "pi", "oh-my-pi": "omp",
    "deepseek": "dsh", "deepseek-harness": "dsh", "dsh-tui": "dsh", "dsb": "dsh",
    "zai": "zcode", "z.ai": "zcode", "z-code": "zcode", "grok-cli": "grok", "xai": "grok",
    "aug": "augment", "augment-code": "augment", "ampcode": "amp", "amp-cli": "amp",
    "sourcegraph-amp": "amp", "factory": "droid",
    "factory-cli": "droid", "kilocode": "kilo", "kilo-code": "kilo", "kiro-cli": "kiro",
    "roo-code": "roo", "roocode": "roo", "mistral": "mistral-vibe", "vibe": "mistral-vibe",
    "qoder-cn": "qoder", "qodercli": "qoder", "qoder-cli": "qoder", "qoder-cli-china": "qoder",
    "kimi-cli": "kimi", "moonshot": "kimi", "moonshot-ai": "kimi", "charm": "crush",
    "autohand-code": "autohand", "omp-cli": "omp", "claude-code-cli": "claude",
    "qwen-cli": "qwen", "rovo-dev": "rovo", "rovodev": "rovo", "amazonq": "amazon-q",
    "amazon-q-developer": "amazon-q", "q-chat": "amazon-q", "blackbox-ai": "blackbox",
    "open-hands": "openhands", "hermes-agent": "hermes", "minimax": "minimax-code",
    "glm": "glm-acp-agent", "cn": "continue", "continue-cli": "continue"
  ]

  private static let registryNames = Dictionary(uniqueKeysWithValues: agents.map { ($1, $0) })

  public static func agent(_ id: String?) -> String? {
    guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty else {
      return nil
    }
    let key = id.replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
    return agents[key] != nil ? key : aliases[key] ?? registryNames[key]
  }

  /// Unrecognized IDs are eligible only for registry lookup, never arbitrary bundle paths.
  public static func registryID(_ agent: String) -> String? {
    if let key = self.agent(agent) { return agents[key] }
    let id = agent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard (1...96).contains(id.utf8.count),
      id.allSatisfy({
        $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0))
      })
    else { return nil }
    return id
  }

  /// Generic interpreter/runtime executables that commonly host a TUI agent process.
  /// Live agent identity overrides these runtimes, while explicit non-runtime commands
  /// (e.g. swift, docker, vite, git, vim, another agent) retain their own program icon.
  private static let agentRuntimes: Set<String> = [
    "node", "nodejs", "bun", "bunx", "deno", "npx", "tsx",
    "python", "python3", "python2", "uv", "uvx", "electron", "mainthread"
  ]

  private static func isAgentRuntime(_ name: String) -> Bool {
    agentRuntimes.contains(name) || name.hasPrefix("python3.")
  }

  private static let commandWrappers: Set<String> = [
    "sudo", "command", "exec", "env", "time", "nohup", "nice", "arch", "caffeinate"
  ]

  public static func name(_ command: String?, detectedAgent: String? = nil) -> String {
    let provider = agent(detectedAgent)
    guard let command else { return provider ?? "terminal" }
    if isShell(command) { return "terminal" }
    let parts = command.split(whereSeparator: \.isWhitespace)
    for (index, part) in parts.enumerated() {
      if part.contains("=") || part.hasPrefix("-") { continue }
      let name = (String(part) as NSString).lastPathComponent.lowercased()
      if index + 1 < parts.count {
        let subcommand = parts[index + 1]
        switch (name, subcommand) {
        case ("orca", "claude-teams"), ("orca-dev", "claude-teams"), ("orca-ide", "claude-teams"):
          return "claude"
        case ("acli", "rovodev"): return "rovo"
        case ("gh", "copilot"): return "copilot"
        case ("q", "chat"): return "amazon-q"
        default: break
        }
      }
      if ["npx", "bunx", "uvx"].contains(name),
        let package = parts.dropFirst(index + 1).first(where: { !$0.hasPrefix("-") })
      {
        let tool = package.split(separator: "/").last?.split(separator: "@").first
        if let tool, let explicit = agent(String(tool)) { return explicit }
      }
      if let explicit = agent(name) { return explicit }
      if isAgentRuntime(name), let provider { return provider }
      switch name {
      case let wrapper where commandWrappers.contains(wrapper): continue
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
      default:
        if name.hasPrefix("python3.") { return "python" }
        if shells.contains(name) || utilityIcon(for: name) != nil { return "terminal" }
        return provider ?? "terminal"
      }
    }
    return provider ?? "terminal"
  }

  static func utility(_ command: String) -> String? {
    for part in command.split(whereSeparator: \.isWhitespace) {
      if part.contains("=") || part.hasPrefix("-") { continue }
      let name = (String(part) as NSString).lastPathComponent.lowercased()
      if commandWrappers.contains(name) { continue }
      return utilityIcon(for: name)
    }
    return nil
  }

  private static func utilityIcon(for name: String) -> String? {
    switch name {
    case "vi", "vim", "nvim", "nano", "emacs", "hx", "micro": "pencil"
    case "fzf", "fd", "find", "ag": "search"
    case "ssh", "mosh", "sftp", "scp": "server"
    case "curl", "wget", "http": "globe"
    case "psql", "sqlite3", "mysql", "redis-cli": "database"
    case "make", "cmake", "ninja", "just": "wrench"
    default: nil
    }
  }

  static func isShell(_ command: String) -> Bool {
    let parts = command.split(whereSeparator: \.isWhitespace)
    guard parts.count == 1, let first = parts.first else { return false }
    let raw = (String(first) as NSString).lastPathComponent.lowercased()
    let normalized = raw.hasPrefix("-") ? String(raw.dropFirst()) : raw
    return shells.contains(normalized)
  }

  private static let shells: Set<String> = [
    "zsh", "bash", "fish", "sh", "tcsh", "csh", "dash", "ksh", "nu", "pwsh", "login", "terminal", "shell"
  ]

  private static func executable(_ command: String) -> String? {
    let input = command.drop(while: \.isWhitespace)
    guard let first = input.first else { return nil }
    let token: Substring
    if first == "\"" || first == "'" {
      guard let end = input.dropFirst().firstIndex(of: first) else { return nil }
      token = input[input.index(after: input.startIndex)..<end]
    } else {
      token = input.prefix { !$0.isWhitespace }
    }
    let name = (String(token) as NSString).lastPathComponent
    guard !name.isEmpty, !name.hasPrefix("-"), !name.contains("@"), !name.contains("="),
      !shells.contains(name.lowercased())
    else { return nil }
    return name
  }

  private static func folder(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    let parts = path.split(separator: "/")
    guard let last = parts.last else { return "/" }
    if path.hasPrefix("/"), parts.count == 2, parts[0] == "Users" || parts[0] == "home" { return "~" }
    if path == "/root" || path == "/root/" { return "~" }
    return String(last)
  }

  private static func promptDirectory(_ title: String) -> String? {
    guard let separator = title.firstIndex(of: ":") else { return nil }
    let address = title[..<separator].split(separator: "@", omittingEmptySubsequences: false)
    guard address.count == 2,
      address.allSatisfy({ part in
        !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
      })
    else { return nil }
    let path = title[title.index(after: separator)...].trimmingCharacters(in: .whitespaces)
    guard !path.contains(where: \.isNewline), path == "~" || path.hasPrefix("~/") || path.hasPrefix("/")
    else { return nil }
    return path
  }

  public static func title(
    _ terminal: OrcaTerminal, process: String? = nil, cwd: String? = nil, worktree: String? = nil
  ) -> String {
    if let command = process ?? terminal.command, let name = executable(command) { return name }
    return folder(cwd) ?? folder(terminal.currentDirectory) ?? folder(promptDirectory(terminal.title))
      ?? folder(terminal.worktreePath) ?? folder(worktree) ?? "Terminal"
  }
}

/// Resolve icons through the registry. Only files on its HTTPS origin are eligible for disk caching.
public actor AgentIconRegistry {
  public static let shared = AgentIconRegistry()
  public static let endpoint: URL = {
    guard let url = URL(string: "https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json")
    else {
      preconditionFailure("Invalid ACP registry endpoint")
    }
    return url
  }()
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
      urls[id.lowercased()] = url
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
    guard let id = CommandIcons.registryID(agent) else { return nil }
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
