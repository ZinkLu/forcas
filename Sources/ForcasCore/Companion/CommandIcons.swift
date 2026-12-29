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
    "mcode": "minimax-code", "minimax-code-cli": "minimax-code",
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

  static func isAgentRuntime(_ name: String) -> Bool {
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
      case "htop", "top", "btop", "btop++", "glances", "nvidia-smi", "nvtop", "ps", "vm_stat", "iostat",
        "dstat", "sar":
        return "activity"
      case "tail", "less", "more", "cat", "bat", "head", "grep", "rg", "journalctl", "man":
        return "file-text"
      case "cargo", "rustc", "rustup": return "rust"
      case "go", "gofmt": return "go"
      case "ruby", "bundle", "gem": return "ruby"
      case "python", "python3", "python2", "ipython", "pip", "pip3", "uv", "uvx", "poetry", "pytest":
        return "python"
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

  static func executable(_ command: String) -> String? {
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

  static func folder(_ path: String?) -> String? {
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

  enum RemoteTitleSignal: Equatable, Sendable {
    case command(String)
    case idle(directory: String?, insideMultiplexer: Bool = false)
  }

  /// Remote SSH sessions cannot be inspected via local PTY process tables (which only see `/usr/bin/ssh`).
  /// Parse in-band OSC 0/2 window titles emitted by remote shells, editors, multiplexers, and TUI agents.
  static func remoteTitleSignal(_ rawTitle: String?, sshAlias: String? = nil) -> RemoteTitleSignal? {
    guard let rawTitle else { return nil }
    let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { return nil }
    let lower = trimmed.lowercased()
    if lower == "terminal" { return nil }
    if let sshAlias, lower == sshAlias.lowercased() || isSSHLaunch(trimmed, alias: sshAlias) { return nil }
    if let mux = tmuxTitleSignal(trimmed, sshAlias: sshAlias) { return mux }
    if let idleOrPrefixed = userHostTitleSignal(trimmed, sshAlias: sshAlias) { return idleOrPrefixed }
    let stripped = stripLeadingStatusGlyphs(trimmed)
    if let sshAlias, stripped != trimmed, isSSHLaunch(stripped, alias: sshAlias) { return nil }
    if stripped != trimmed, let idleOrPrefixed = userHostTitleSignal(stripped, sshAlias: sshAlias) {
      return idleOrPrefixed
    }
    if isShell(stripped) { return .idle(directory: nil) }
    if let fishDirectory = shellDirectoryTitle(stripped) { return .idle(directory: fishDirectory) }
    if let dash = emDashTitleSignal(trimmed, sshAlias: sshAlias) { return dash }
    if isPathTitle(stripped) { return .idle(directory: stripped) }
    if let explicit = explicitProgramTitle(stripped) { return .command(explicit) }
    if let cli = directCommandTitle(stripped) { return .command(cli) }
    return nil
  }

  static func isSSHTransportCommand(_ command: String?) -> Bool {
    guard let command else { return false }
    for part in command.split(whereSeparator: \.isWhitespace) {
      if part.contains("=") || part.hasPrefix("-") { continue }
      let name = (String(part) as NSString).lastPathComponent.lowercased()
      if commandWrappers.contains(name) { continue }
      return name == "ssh"
    }
    return false
  }

  /// The local shell can report the entire exec line, including the control socket.
  /// Keep a subsequent SSH command to a different destination visible.
  static func isSSHLaunch(_ command: String, alias: String) -> Bool {
    guard isSSHTransportCommand(command) else { return false }
    let words = command.split(whereSeparator: \.isWhitespace)
    guard let last = words.last else { return false }
    return last.lowercased() == alias.lowercased() || (String(last) as NSString).lastPathComponent == "ssh"
  }

  private static func stripLeadingStatusGlyphs(_ text: String) -> String {
    let statusScalars: Set<Unicode.Scalar> = [
      "\u{2733}", "\u{2726}", "\u{2727}", "\u{25C7}", "\u{25C6}", "\u{25CF}", "\u{25CB}", "\u{25C9}",
      "\u{25D0}", "\u{25D1}", "\u{25D2}", "\u{25D3}", "\u{23F3}", "\u{231B}", "\u{2713}", "\u{2714}",
      "\u{2717}", "\u{2718}", "\u{270B}", "\u{26A1}", "\u{2728}", "\u{1F916}", "\u{1F525}", "\u{1F4A4}",
      "\u{25B6}", "\u{25B8}", "\u{2605}", "\u{2606}", "\u{2022}", "\u{00B7}", "\u{279C}", "\u{276F}",
      "\u{203A}", "\u{FE0F}"
    ]
    var index = text.unicodeScalars.startIndex
    while index < text.unicodeScalars.endIndex {
      let scalar = text.unicodeScalars[index]
      let isBraille = (0x2800...0x28FF).contains(scalar.value)
      if isBraille || statusScalars.contains(scalar) || scalar.properties.isWhitespace {
        index = text.unicodeScalars.index(after: index)
      } else {
        break
      }
    }
    return String(text.unicodeScalars[index...]).trimmingCharacters(in: .whitespaces)
  }

  /// Parses tmux `set-titles` formats: `<index>:<window>[flags]`, `<session>:<index>:<window>[flags]`,
  /// and `<prefix> - "<paneTitle>" [alerts]`.
  private static func tmuxTitleSignal(_ title: String, sshAlias: String?) -> RemoteTitleSignal? {
    var header = title
    var paneTitle: String?
    if let range = title.range(of: " - \"") {
      let afterOpen = range.upperBound
      if let close = title[afterOpen...].lastIndex(of: "\"") {
        header = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        paneTitle = String(title[afterOpen..<close])
      }
    }
    guard let window = tmuxWindowName(header) else { return nil }
    if let paneTitle, let inner = remoteTitleSignal(paneTitle, sshAlias: sshAlias) {
      switch inner {
      case .command:
        return inner
      case .idle(let directory, _):
        if !isShell(window), let known = directCommandTitle(window) ?? explicitProgramTitle(window) {
          return .command(known)
        }
        return .idle(directory: directory, insideMultiplexer: true)
      }
    }
    if isShell(window) { return .idle(directory: nil, insideMultiplexer: true) }
    if let known = directCommandTitle(window) ?? explicitProgramTitle(window) {
      return .command(known)
    }
    return nil
  }

  private static func tmuxWindowName(_ header: String) -> String? {
    guard !header.contains(" "), !header.contains("/") else { return nil }
    let parts = header.split(separator: ":", omittingEmptySubsequences: false)
    let indexPart: Substring
    let rawWindow: Substring
    if parts.count == 2 {
      indexPart = parts[0]
      rawWindow = parts[1]
    } else if parts.count == 3, !parts[0].isEmpty {
      indexPart = parts[1]
      rawWindow = parts[2]
    } else {
      return nil
    }
    guard (1...3).contains(indexPart.count), indexPart.allSatisfy(\.isASCII),
      indexPart.allSatisfy(\.isNumber)
    else { return nil }
    let flags: Set<Character> = ["*", "-", "!", "~", "#"]
    var cleaned = String(rawWindow)
    while let last = cleaned.last, flags.contains(last) { cleaned.removeLast() }
    guard let first = cleaned.first, !cleaned.isEmpty, !(cleaned.allSatisfy(\.isNumber)),
      first.isLetter || first == "_" || first == "-" || first == "."
    else { return nil }
    return cleaned
  }

  private static func isValidUserHost(_ prefix: Substring) -> Bool {
    let address = prefix.split(separator: "@", omittingEmptySubsequences: false)
    guard address.count == 2 else { return false }
    return address.allSatisfy { part in
      !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
    }
  }

  private static func userHostTitleSignal(_ title: String, sshAlias: String?) -> RemoteTitleSignal? {
    if !title.contains(":"), !title.contains(where: \.isWhitespace), isValidUserHost(Substring(title)) {
      return .idle(directory: nil)
    }
    guard let separator = title.firstIndex(of: ":") else { return nil }
    guard isValidUserHost(title[..<separator]) else { return nil }
    let rest = title[title.index(after: separator)...].trimmingCharacters(in: .whitespaces)
    guard !rest.isEmpty else { return .idle(directory: nil) }
    if isPathTitle(rest) { return .idle(directory: rest) }
    if isShell(rest) { return .idle(directory: nil) }
    if let fishDirectory = shellDirectoryTitle(rest) { return .idle(directory: fishDirectory) }
    if let nested = remoteTitleSignal(rest, sshAlias: sshAlias) { return nested }
    if !rest.contains(where: \.isWhitespace), rest != "." && rest != ".." {
      return .idle(directory: rest)
    }
    return .idle(directory: nil)
  }

  private static func shellDirectoryTitle(_ title: String) -> String? {
    let parts = title.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    guard parts.count == 2, isShell(String(parts[0])) else { return nil }
    let rest = parts[1].trimmingCharacters(in: .whitespaces)
    guard isPathLike(rest) else { return nil }
    return rest
  }

  /// Handles macOS / zsh em-dash titles such as `~/repo — -zsh — 120×34` or `Forcas — vim main.swift`.
  private static func emDashTitleSignal(_ title: String, sshAlias: String?) -> RemoteTitleSignal? {
    let rawParts = title.components(separatedBy: " — ").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard rawParts.count >= 2 else { return nil }
    var parts = rawParts
    while parts.count >= 2, let last = parts.last, isDimensionToken(last) { parts.removeLast() }
    guard parts.count >= 2, let last = parts.last else { return nil }
    if isShell(last) {
      let directory = parts.first.flatMap { isShell($0) ? nil : $0 }
      return .idle(directory: directory)
    }
    // Check explicit agent/editor titles across segments (e.g. `✳ Fix icons — Claude Code` or `Codex — app`).
    for part in parts.reversed() {
      let clean = stripLeadingStatusGlyphs(part)
      if let sshAlias, isSSHLaunch(clean, alias: sshAlias) { return nil }
      if let explicit = explicitProgramTitle(clean) { return .command(explicit) }
    }
    if let last = parts.last {
      let clean = stripLeadingStatusGlyphs(last)
      if let cli = directCommandTitle(clean) { return .command(cli) }
    }
    return nil
  }

  private static func isDimensionToken(_ text: String) -> Bool {
    let separator: Character? = text.contains("×") ? "×" : text.contains("x") ? "x" : nil
    guard let separator else { return false }
    let parts = text.split(separator: separator, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    return parts.allSatisfy { !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isNumber) }
  }

  private static func isPathLike(_ text: String) -> Bool {
    guard !text.isEmpty, !text.contains(where: \.isNewline), text != ".." else { return false }
    return text == "~" || text.hasPrefix("~/") || text.hasPrefix("/") || text.hasPrefix("..")
  }

  /// Path-like titles represent idle shell directories unless they invoke an executable in a bin path
  /// with arguments (e.g. `/usr/bin/python3 train.py`, `/opt/homebrew/bin/nvim init.lua`).
  private static func isPathTitle(_ text: String) -> Bool {
    guard isPathLike(text) else { return false }
    if text.hasPrefix("/"), text.contains(where: \.isWhitespace),
      let first = text.split(maxSplits: 1, whereSeparator: \.isWhitespace).first,
      first.contains("/bin/") || first.contains("/sbin/") || first.hasPrefix("/bin/")
        || first.hasPrefix("/sbin/"),
      directCommandTitle(text) != nil
    {
      return false
    }
    return true
  }

  /// Unambiguous Title-Case brand titles for TUI coding agents, safe to recognize in window titles
  /// without matching generic English words like "Continue" or "Bob".
  private static let explicitTitleAgents: Set<String> = [
    "aider", "amazon-q", "antigravity", "augment", "autohand", "blackbox", "claude", "cline", "codebuddy",
    "codebuff", "codex", "command-code", "copilot", "cortex-code", "corust-agent", "crow-cli", "crush",
    "cursor", "deepagents", "devin", "dimcode", "dirac", "droid", "fast-agent", "freebuff", "gemini",
    "gitlab-duo", "glm-acp-agent", "goose", "grok", "hermes", "jcode", "junie", "kilo", "kimchi", "kimi",
    "kiro", "mimo-code", "minimax-code", "minion-code", "mistral-vibe", "muse", "openclaude", "openclaw",
    "opencode", "openhands", "plandex", "poolside", "prime-agent", "qoder", "qwen", "roo", "rovo", "sigit",
    "stakpak", "trae", "vtcode", "warp", "windsurf", "zcode", "zed"
  ]

  private static func explicitProgramTitle(_ stripped: String) -> String? {
    let lower = stripped.lowercased()
    if lower.contains("claude code") { return "claude" }
    if lower == "opencode" || lower.hasPrefix("oc |") || lower.hasPrefix("oc|")
      || lower.hasSuffix("| opencode") || lower.hasSuffix("— opencode") || lower.hasSuffix("- opencode")
    {
      return "opencode"
    }
    if lower == "mcode" || lower.hasSuffix("| mcode") || lower.hasSuffix("— mcode")
      || lower.hasSuffix("- mcode") || lower.contains("minimax code") || lower.contains("minimax-code")
    {
      return "minimax-code"
    }
    if lower == "codex" || lower == "openai codex" || lower.hasSuffix("| codex")
      || lower.hasSuffix("— codex") || lower.hasSuffix("- codex")
      || hasCommandPrefix(lower, "codex")
    {
      return "codex"
    }
    if lower == "gemini" || lower == "gemini cli" || lower.hasSuffix("| gemini")
      || lower.hasSuffix("— gemini") || lower.hasSuffix("- gemini")
      || hasCommandPrefix(lower, "gemini")
    {
      return "gemini"
    }
    if stripped == "π" || stripped.hasPrefix("π ") || stripped.hasPrefix("π-") || stripped.hasPrefix("π—") {
      return "pi"
    }
    if lower == "aider" || hasCommandPrefix(lower, "aider") { return "aider" }
    if lower.hasSuffix(" - nvim") || lower.hasSuffix(" - neovim") { return "nvim" }
    if lower.hasSuffix(" - vim") || lower.hasSuffix(" - gvim") { return "vim" }
    if lower.hasPrefix("emacs@") || lower.hasPrefix("gnu emacs") { return "emacs" }
    if lower == "btop++" || lower.hasPrefix("btop++ ") { return "btop" }
    if let matched = agent(stripped), explicitTitleAgents.contains(matched) { return matched }
    for separator in [" | ", " — ", " - "] {
      let segments = stripped.components(separatedBy: separator).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard segments.count >= 2 else { continue }
      if let last = segments.last, let matched = agent(last),
        separator != " - " || explicitTitleAgents.contains(matched)
      {
        return matched
      }
      if let first = segments.first, let matched = agent(first), explicitTitleAgents.contains(matched) {
        return matched
      }
    }
    return nil
  }

  private static func hasCommandPrefix(_ lower: String, _ prefix: String) -> Bool {
    guard lower.hasPrefix(prefix), lower.count > prefix.count else { return false }
    let next = lower[lower.index(lower.startIndex, offsetBy: prefix.count)]
    return next.isWhitespace || ":·—-|(".contains(next)
  }

  /// Recognizes lowercase CLI invocations (from zsh `preexec`, fish `fish_title`, or direct process titles)
  /// only when they map to a known bundled icon so arbitrary folder names or prose never false-match.
  private static func directCommandTitle(_ text: String) -> String? {
    guard !text.isEmpty, !isShell(text) else { return nil }
    guard let firstToken = firstExecutableToken(text), firstToken == firstToken.lowercased() else {
      return nil
    }
    if name(text) != "terminal" || utility(text) != nil { return text }
    return nil
  }

  private static func firstExecutableToken(_ command: String) -> String? {
    for part in command.split(whereSeparator: \.isWhitespace) {
      if part.contains("=") || part.hasPrefix("-") { continue }
      let base = (String(part) as NSString).lastPathComponent
      guard !base.isEmpty else { continue }
      if commandWrappers.contains(base.lowercased()) { continue }
      return base
    }
    return nil
  }

  public static func title(
    _ terminal: OrcaTerminal, process: String? = nil, cwd: String? = nil, worktree: String? = nil,
    includeWorktreePath: Bool = true
  ) -> String {
    if let title = terminal.customTitle { return title }
    if let command = process ?? terminal.command, let name = executable(command) { return name }
    return folder(cwd) ?? folder(terminal.currentDirectory) ?? folder(promptDirectory(terminal.title))
      ?? (includeWorktreePath ? folder(terminal.worktreePath) : nil) ?? folder(worktree) ?? "Terminal"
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
