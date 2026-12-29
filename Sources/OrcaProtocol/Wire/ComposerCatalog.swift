import Foundation

/// A skill on a host's disk. A chat reports its own once its Agent has loaded them.
public struct OrcaScannedSkill: Equatable, Sendable {
  enum Scope: Int, Sendable { case repo, home, bundled, plugin, unknown }

  let name: String
  let description: String?
  let path: String
  let scope: Scope
  let sourceID: String?
  let copies: [String]

  init?(_ raw: JSONValue, roots: [String]) {
    guard let file = raw.nonemptyString("skillFilePath") else { return nil }
    if let index = raw["rootIndex"]?.intValue {
      guard roots.indices.contains(index) else { return nil }
      path = roots[index] + file
    } else {
      path = file
    }
    // A full scan groups byte-identical installations. Their paths are aliases for
    // matching a session skill, not additional commands in the menu.
    let aliases = raw["copies"]?.arrayValue ?? []
    copies = aliases.compactMap { $0.nonemptyString("skillFilePath") }
    sourceID = raw.nonemptyString("id") ?? aliases.compactMap { $0.nonemptyString("id") }.sorted().first
    switch raw["sourceKind"]?.stringValue {
    case "repo": scope = .repo
    case "home": scope = .home
    case "bundled": scope = .bundled
    case "plugin": scope = .plugin
    default: scope = .unknown
    }
    let folder = raw["directoryPath"]?.stringValue?.split { $0 == "/" || $0 == "\\" }.last.map(String.init)
    // Claude runs a plugin's skill by its folder, under the plugin's name.
    let named = raw.nonemptyString("pluginName").flatMap { plugin in folder.map { plugin + ":" + $0 } }
    guard
      let name = [raw.nonemptyString("invocationName"), named, raw["name"]?.stringValue, folder].lazy
        .compactMap({ $0 })
        .first(where: OrcaDisplayText.isToken)
    else { return nil }
    self.name = name
    description = OrcaDisplayText.line(raw["description"]?.stringValue, limit: 240)
  }
}

/// An answer of `skills.discover`.
public struct OrcaSkillScan: Equatable, Sendable {
  /// Send it with the next scan, so an unchanged host answers without the list.
  public let snapshot: String?
  /// Nil when nothing changed since the snapshot that was sent.
  public let skills: [OrcaScannedSkill]?

  public init(_ raw: JSONValue) {
    snapshot = raw.nonemptyString("snapshotId")
    guard raw["unchanged"] != true else {
      skills = nil
      return
    }
    let roots = raw["roots"]?.stringArrayValue ?? []
    skills = raw.entries("skills") { OrcaScannedSkill($0, roots: roots) }
  }
}

/// Everything the `/` menu lists for one chat, commands before skills.
public struct OrcaComposerCatalog: Equatable, Sendable {
  public static let mostSkills = 500
  /// Runs in Forcas and never reaches the Agent.
  public static let resume = OrcaComposerCommand(
    .command, name: "resume", description: "Reopen a past chat", argumentHint: "[search]")

  public let entries: [OrcaComposerCommand]

  /// - Parameters:
  ///   - reported: The chat's own list. Once it holds a skill, the scan only fills in descriptions.
  ///   - resumes: This host can open past chats in Forcas, taking over the Agent's history commands.
  public init(
    agent: String?, reported: [OrcaComposerCommand], scanned: [OrcaScannedSkill] = [], resumes: Bool = false
  ) {
    let commands = reported.filter {
      $0.category == .command && ($0.isMCP || !resumes || !OrcaResumeText.isName($0.name))
    }
    let skills = Self.skills(
      agent: agent, reported: reported.filter { $0.category == .skill }, scanned: scanned,
      unclassified: commands.filter(\.isUnclassified))
    // `/review` and `$review` are two things. With one sigil only one of them can be meant.
    let shared = OrcaSkillSyntax.sigil(agent) == "/"
    let skillNames = Set(skills.map(\.name))
    let kept = commands.filter { !(shared && $0.isUnclassified && skillNames.contains($0.name)) }
    let commandNames = Set(kept.map(\.name))
    entries =
      (resumes ? [Self.resume] : []) + kept
      + skills.filter { $0.isMCP || !(shared && commandNames.contains($0.name)) }
  }

  private static func skills(
    agent: String?, reported: [OrcaComposerCommand], scanned: [OrcaScannedSkill],
    unclassified: [OrcaComposerCommand]
  ) -> [OrcaComposerCommand] {
    let sigil = OrcaSkillSyntax.sigil(agent)
    let prefix = OrcaSkillSyntax.scannedPrefix(agent)
    let files = scanned.sorted {
      ($0.scope.rawValue, $0.name.lowercased(), $0.path) < ($1.scope.rawValue, $1.name.lowercased(), $1.path)
    }
    func name(_ skill: OrcaScannedSkill) -> String {
      skill.name.hasPrefix(prefix) ? skill.name : prefix + skill.name
    }
    let byName = Dictionary(files.map { (name($0), $0) }, uniquingKeysWith: { first, _ in first })
    var byPath: [String: OrcaScannedSkill] = [:]
    for file in files.reversed() {
      for path in [file.path] + file.copies { byPath[path] = file }
    }
    let hints = Dictionary(unclassified.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    var rows: [(row: OrcaComposerCommand, scope: OrcaScannedSkill.Scope)] = reported.map { skill in
      let file = skill.path.flatMap { byPath[$0] } ?? (skill.path == nil ? byName[skill.name] : nil)
      return (skill.described(by: file?.description), file?.scope ?? .unknown)
    }
    let known = Set(reported.map(\.name))
    var seen = known
    for file in files {
      let name = name(file)
      guard reported.isEmpty || hints[name] != nil, seen.insert(name).inserted else { continue }
      let hint = hints[name]
      rows.append(
        (
          OrcaComposerCommand(
            .skill, name: name, description: file.description ?? hint?.description, token: sigil + name,
            argumentHint: hint?.argumentHint, isMCP: hint?.isMCP == true,
            unavailableReason: hint?.unavailableReason, sourceID: file.sourceID), file.scope
        ))
    }
    return rows.enumerated().sorted { left, right in
      let (a, b) = (left.element, right.element)
      if a.row.isAvailable != b.row.isAvailable { return a.row.isAvailable }
      if a.scope != b.scope { return a.scope.rawValue < b.scope.rawValue }
      let (x, y) = (a.row.name.lowercased(), b.row.name.lowercased())
      return x == y ? left.offset < right.offset : x < y
    }.map(\.element.row)
  }

  // MARK: - Searching

  /// The rows for what was typed. Names come before descriptions, and rows that can't be picked come last.
  public static func rows(_ entries: [OrcaComposerCommand], for trigger: OrcaComposerTrigger)
    -> [OrcaComposerCommand]
  {
    let query = trigger.query.lowercased()
    func ranked(_ rows: [OrcaComposerCommand], descriptions: Bool) -> [OrcaComposerCommand] {
      guard !query.isEmpty else { return rows }
      return rows.enumerated().compactMap { offset, row in
        rank(row, query, descriptions: descriptions).map { (row: row, rank: $0, offset: offset) }
      }.sorted {
        if $0.row.isAvailable != $1.row.isAvailable { return $0.row.isAvailable }
        return ($0.rank, $0.offset) < ($1.rank, $1.offset)
      }.map(\.row)
    }
    switch trigger.category {
    case .file: return entries.filter { $0.category == .file }
    case .skill:
      let skills = entries.filter { $0.category == .skill && $0.token.hasPrefix("$") }
      return Array(ranked(skills, descriptions: false).prefix(mostSkills))
    case .command:
      let usable = entries.filter { trigger.isLeading || !$0.isMCP }
      let commands = ranked(usable.filter { $0.category == .command }, descriptions: true)
      let skills = ranked(usable.filter { $0.category == .skill }, descriptions: true)
      return commands + skills.prefix(mostSkills)
    }
  }

  /// The row Return picks: the best match, which can be a skill below every command. Nil when no row works.
  public static func preferred(_ rows: [OrcaComposerCommand], query: String) -> Int? {
    let query = query.lowercased()
    var best: (index: Int, rank: Double)?
    for (index, row) in rows.enumerated() where row.isAvailable {
      let rank = query.isEmpty ? 0 : rank(row, query, descriptions: true) ?? 9
      if best.map({ rank < $0.rank }) ?? true { best = (index, rank) }
    }
    return best?.index
  }

  /// The next row an arrow key reaches, past the ones that can't be picked.
  public static func step(from index: Int?, by offset: Int, in rows: [OrcaComposerCommand]) -> Int? {
    guard rows.contains(where: \.isAvailable), offset != 0 else { return index }
    var next = index ?? (offset > 0 ? -1 : rows.count)
    repeat { next = (next + (offset > 0 ? 1 : -1) + rows.count) % rows.count } while !rows[next].isAvailable
    return next
  }

  private static func rank(_ row: OrcaComposerCommand, _ query: String, descriptions: Bool) -> Double? {
    let name = rank(row.name.lowercased(), query)
    let alias = row == resume ? rank("sessions", query).map { $0 + 0.5 } : nil
    if let best = [name, alias].compactMap({ $0 }).min() { return best }
    return descriptions && row.description?.lowercased().contains(query) == true ? 4 : nil
  }

  private static func rank(_ name: String, _ query: String) -> Double? {
    if name == query { return 0 }
    if name.hasPrefix(query) { return 1 }
    if name.contains(query) { return 2 }
    var rest = query[...]
    for character in name where character == rest.first { rest = rest.dropFirst() }
    return rest.isEmpty ? 3 : nil
  }
}

extension OrcaComposerCommand {
  /// Fill gaps in a host row without displacing its wording or identity.
  public func described(by text: String?, hint: String? = nil) -> Self {
    guard (description == nil && text != nil) || (argumentHint == nil && hint != nil) else { return self }
    return Self(
      category, name: name, description: description ?? text, path: path, token: token,
      argumentHint: argumentHint ?? hint,
      isBuiltin: isBuiltin, isUnclassified: isUnclassified, isMCP: isMCP,
      unavailableReason: unavailableReason, sourceID: sourceID)
  }
}

/// The word before the caret, when it asks for a menu.
public struct OrcaComposerTrigger: Equatable, Sendable {
  public let category: OrcaComposerCommand.Category
  public let query: String
  /// It starts the draft. Only there does a command run; elsewhere a pick inserts text.
  public let isLeading: Bool

  /// - Parameters:
  ///   - word: From the last space to the caret.
  ///   - before: The draft up to that word.
  public init?(word: some StringProtocol, before: some StringProtocol) {
    guard let first = word.first, let category = OrcaComposerCommand.Category(rawValue: String(first)),
      word.utf8.count <= 512
    else { return nil }
    let query = String(word.dropFirst())
    switch category {
    // A second slash makes it a path.
    case .command where query.contains("/"): return nil
    case .skill where !query.isEmpty && Self.isShell(query): return nil
    case .file where query.hasPrefix("\""): return nil
    default: break
    }
    self.category = category
    self.query = query
    isLeading = before.allSatisfy(\.isWhitespace)
  }

  /// `$HOME`, `$5`, `$(pwd)` and `$?` are shell, not a skill. A skill named `home` still completes.
  private static func isShell(_ query: String) -> Bool {
    let name = query.unicodeScalars.prefix {
      $0.isASCII
        && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_" || $0 == ":" || $0 == "-")
    }
    guard let first = name.first, String(name) != "_", first != "-", !("0"..."9").contains(first) else {
      return true
    }
    return !name.contains { ("a"..."z").contains($0) } && variables.contains(String(name))
  }

  private static let variables: Set<String> = [
    "PATH", "HOME", "USER", "SHELL", "PWD", "TMPDIR", "TEMP", "TMP", "LANG", "TERM", "XDG_CONFIG_HOME"
  ]
}

/// `/resume` and `/sessions` open past chats where Forcas has a history panel.
public enum OrcaResumeText {
  static let names: Set<String> = ["resume", "sessions"]

  public static func isName(_ name: String) -> Bool { names.contains(name.lowercased()) }

  /// What to search for, or nil when the draft is an ordinary message.
  public static func query(_ draft: String) -> String? {
    let text = draft.drop(while: \.isWhitespace)
    let word = text.prefix { !$0.isWhitespace }
    guard word.first == "/", names.contains(word.dropFirst().lowercased()) else { return nil }
    return text.dropFirst(word.count).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

/// What a stream frame says about a chat's commands.
public enum OrcaCommandUpdate: Equatable, Sendable {
  case unchanged
  /// The whole new list. Empty when the Agent went away.
  case replace([OrcaComposerCommand])
  /// Something changed. Read `agentSession.commands` again.
  case reread

  public init(frame: JSONValue, agent: String?) {
    if let commands = frame["commands"] {
      self = .replace(commands == .null ? [] : OrcaComposerCommand.parse(frame, agent: agent))
    } else {
      self = frame["commandsChanged"] == true ? .reread : .unchanged
    }
  }
}
