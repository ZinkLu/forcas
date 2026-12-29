import Foundation

/// Something the composer can insert: a command, a skill or a file.
public struct OrcaComposerCommand: Identifiable, Equatable, Sendable, Hashable {
  /// The raw value opens the menu. A skill is not always written with it, see `token`.
  public enum Category: String, Sendable {
    case command = "/"
    case skill = "$"
    case file = "@"
  }
  public var id: String {
    let key = sourceID.map { "id\0" + $0 } ?? (name + "\0" + (path ?? ""))
    return category.rawValue + (isMCP ? "mcp\0" : "") + key
  }
  let sourceID: String?
  public let category: Category
  public let name: String
  /// Exactly what a pick writes. Only Codex runs `$name`; other Agents read that as prose.
  public let token: String
  public let description: String?
  /// How the Agent sketches its arguments, such as `<issue-url>`.
  public let argumentHint: String?
  /// The file of a skill. It tells two skills with one name apart.
  public let path: String?
  /// The Agent's own command.
  public let isBuiltin: Bool
  /// The Agent has not said yet whether this is a command or a skill.
  public let isUnclassified: Bool
  /// From an MCP server. It runs only at the start of a message.
  public let isMCP: Bool
  /// It is listed, but can't be picked now.
  public let unavailableReason: String?

  public init(
    _ category: Category, name: String, description: String? = nil, path: String? = nil,
    token: String? = nil, argumentHint: String? = nil, isBuiltin: Bool = false,
    isUnclassified: Bool = false, isMCP: Bool = false, unavailableReason: String? = nil,
    sourceID: String? = nil
  ) {
    self.sourceID = sourceID
    self.category = category
    self.name = name
    self.token = token ?? category.rawValue + name
    self.description = description
    self.argumentHint = argumentHint
    self.path = path
    self.isBuiltin = isBuiltin
    self.isUnclassified = isUnclassified
    self.isMCP = isMCP
    self.unavailableReason = unavailableReason
  }

  public var isAvailable: Bool { unavailableReason == nil }

  /// The words at the end of a row that can't be picked: `Needs sign-in` or `Connecting…`.
  public var unavailableNote: String? {
    guard let unavailableReason else { return nil }
    let end = unavailableReason.firstIndex { ".:…".contains($0) }
    let ellipsis = end.map { unavailableReason[$0] == "…" } ?? false
    let note = unavailableReason[..<(end ?? unavailableReason.endIndex)] + (ellipsis ? "…" : "")
    return note.isEmpty || note.count > 24 ? "Unavailable" : String(note)
  }

  /// The rows of `agentSession.commands`, or of a stream frame with a `commands` list.
  /// - Parameter agent: Decides how a skill is written.
  public static func parse(_ value: JSONValue, agent: String?) -> [Self] {
    var seen = Set<String>()
    return (value["commands"]?.arrayValue ?? []).compactMap { row in
      guard let reported = row["name"]?.stringValue else { return nil }
      let name = row["kind"] == "skill" ? row.nonemptyString("invocationName") ?? reported : reported
      guard OrcaDisplayText.isToken(name) else { return nil }
      // Older OMP sessions classify /skill:name as a command.
      let skill =
        row["kind"] == "skill"
        || (agent == "omp" && name.hasPrefix("skill:") && name != "skill:")
      let entry = Self(
        skill ? .skill : .command, name: name,
        description: OrcaDisplayText.line(row["description"]?.stringValue, limit: 240),
        path: row.nonemptyString("path"),
        token: (skill ? OrcaSkillSyntax.sigil(agent) : "/") + name,
        argumentHint: OrcaDisplayText.line(row["argumentHint"]?.stringValue, limit: 80),
        isBuiltin: row["builtin"] == true, isUnclassified: !skill && row["kindUnspecified"] == true,
        isMCP: row["mcp"] == true,
        unavailableReason: OrcaDisplayText.line(row["unavailableReason"]?.stringValue, limit: 240),
        sourceID: row.nonemptyString("id"))
      return seen.insert(entry.id).inserted ? entry : nil
    }
  }
}

/// How each Agent is told to run a skill.
public enum OrcaSkillSyntax {
  public static func sigil(_ agent: String?) -> String { agent == "codex" ? "$" : "/" }

  /// These Agents expand only `/skill:name`. Their sessions report names that way; a disk scan does not.
  static func scannedPrefix(_ agent: String?) -> String {
    ["pi", "aug", "omp"].contains(agent) ? "skill:" : ""
  }
}

/// Text another program wrote, made safe to show on one line or to insert as one word.
enum OrcaDisplayText {
  static func line(_ text: String?, limit: Int) -> String? {
    guard let text else { return nil }
    let words = String(
      String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.isWhitespace ? " " : $0 })
    )
    .split(separator: " ").joined(separator: " ")
    let clean = String(String.UnicodeScalarView(words.unicodeScalars.filter { !hides($0) }))
    guard clean.utf16.count > limit else { return clean.nonEmpty }
    var end = clean.startIndex
    var length = 0
    while end < clean.endIndex {
      length += clean[end].utf16.count
      if length > limit { break }
      end = clean.index(after: end)
    }
    return String(clean[..<end]).nonEmpty
  }

  /// A name goes into the draft as it is, so an unsafe one is left out instead of cut.
  static func isToken(_ name: String) -> Bool {
    !name.isEmpty && name.utf16.count <= 200
      && !name.unicodeScalars.contains { $0.properties.isWhitespace || hides($0) }
  }

  /// Controls and characters that reorder or hide text. ZWNJ and ZWJ stay, as scripts and emoji need them.
  private static func hides(_ scalar: Unicode.Scalar) -> Bool {
    if scalar.value == 0x200C || scalar.value == 0x200D { return false }
    switch scalar.properties.generalCategory {
    case .control, .format, .surrogate, .lineSeparator, .paragraphSeparator: return true
    default: return false
    }
  }
}

/// Keep observed modes separate from the configured choice and its allowed write values.
public struct OrcaPermissionState: Equatable, Sendable {
  public let configured: String?
  public let launched: String?
  public let running: String?
  public let reported: String?
  public var effective: String? { reported ?? running ?? launched ?? configured }

  public init(options: OrcaComposerOptions?, runtime: OrcaSessionRuntime?, saved: String? = nil) {
    configured = options?.permission ?? runtime?.permission ?? saved
    launched = runtime?.launchPermission
    running = runtime?.runningPermission
    reported = runtime?.reportedPermission ?? options?.reportedPermission
  }
}

public struct OrcaComposerOptions: Equatable, Sendable {
  public let permission: String?
  public let reportedPermission: String?
  public let fastMode: Bool?
  public let serviceTier: String?
  public let interaction: String?
  public let hostGoal: Bool
  public let steering: OrcaSteering?
  public let accountUsage: Bool?
  public let rewindReason: String?
  public let rewindSupported: Bool?
  public var rewind: Bool { rewindSupported == true }
  /// The host's newest facts from the whole journal at the time of this answer. A chat's current reading
  /// also comes from its rows and live pushes, so never draw this one directly.
  public let context: OrcaContextFacts?
  public let contextFloorEpoch: String?
  public let contextFloorSequence: Int?
  public let goal: String?
  public init(_ raw: JSONValue = .null) {
    let current = raw["current"]
    permission = current?.nonemptyString("permissionMode")
    reportedPermission =
      current?.nonemptyString("reportedPermissionMode") ?? raw.nonemptyString("reportedPermissionMode")
    fastMode =
      raw["fastModeSupport"]?["supported"]?.boolValue == true
      ? (current?["fastMode"]?.boolValue ?? false) : nil
    serviceTier = current?["serviceTier"]?.stringValue
    interaction = current?["interactionMode"]?.stringValue
    let active = raw["threadGoal"]?["current"] ?? raw["reportedThreadGoal"]?["current"]
    steering = raw["steering"]?.stringValue.flatMap(OrcaSteering.init)
    accountUsage = raw["accountUsage"]?.boolValue
    rewindSupported = raw["rewind"]?["supported"]?.boolValue
    rewindReason = raw["rewind"]?.nonemptyString("reason")
    let floor =
      raw["contextUsage"]?["contextFloor"] ?? raw["threadGoal"]?["contextFloor"]
      ?? raw["reportedThreadGoal"]?["contextFloor"]
    contextFloorEpoch = floor?["epoch"]?.stringValue
    contextFloorSequence = floor?["sequence"]?.intValue
    hostGoal = raw["threadGoal"]?.objectValue != nil
    goal = active?["objective"]?.stringValue?.nonEmpty
    context = OrcaContextFacts(raw["contextUsage"]?["current"])
  }
  /// The options reply reports the current mode, not an enumeration. Only setOption
  /// on a host advertising permission-own accepts the Agent's own configuration.
  public static func permissions(_ agent: String?, supportsOwn: Bool = false) -> [String] {
    guard let agent else { return [] }
    let modes = ChatAgentSupport.permissions(of: agent)
    guard !modes.isEmpty else { return [] }
    return (supportsOwn ? [.own] + modes : modes).map(\.rawValue)
  }
}
