import Foundation

public struct OrcaComposerCommand: Identifiable, Equatable, Sendable, Hashable {
  public enum Category: String, Sendable {
    case command = "/"
    case skill = "$"
    case file = "@"
  }
  public var id: String { category.rawValue + name + "\0" + (path ?? "") }
  public var token: String { category.rawValue + name }
  public let category: Category
  public let name: String
  public let description: String?
  public let path: String?
  public init(_ category: Category, name: String, description: String? = nil, path: String? = nil) {
    self.category = category
    self.name = name
    self.description = description
    self.path = path
  }
  public static func parse(_ value: JSONValue) -> [Self] {
    var seen = Set<String>()
    return (value["commands"]?.arrayValue ?? []).compactMap { row in
      guard let name = row["name"]?.stringValue?.nonEmpty else { return nil }
      let entry = Self(
        row["kind"] == "skill" ? .skill : .command, name: name,
        description: row["description"]?.stringValue ?? row["argumentHint"]?.stringValue,
        path: row["path"]?.stringValue)
      return seen.insert(entry.id).inserted ? entry : nil
    }
  }
}

public struct OrcaComposerOptions: Equatable, Sendable {
  public let permission: String?
  public let fastMode: Bool?
  public let serviceTier: String?
  public let interaction: String?
  public let hostGoal: Bool
  public let rewind: Bool
  /// The host's newest facts from the whole journal at the time of this answer. A chat's current reading
  /// also comes from its rows and live pushes, so never draw this one directly.
  public let context: OrcaContextFacts?
  public let contextFloorEpoch: String?
  public let contextFloorSequence: Int?
  public let goal: String?
  public init(_ raw: JSONValue = .null) {
    let current = raw["current"]
    permission = current?["permissionMode"]?.stringValue
    fastMode =
      raw["fastModeSupport"]?["supported"]?.boolValue == true
      ? (current?["fastMode"]?.boolValue ?? false) : nil
    serviceTier = current?["serviceTier"]?.stringValue
    interaction = current?["interactionMode"]?.stringValue
    let active = raw["threadGoal"]?["current"] ?? raw["reportedThreadGoal"]?["current"]
    rewind = raw["rewind"]?["supported"] == true
    let floor =
      raw["contextUsage"]?["contextFloor"] ?? raw["threadGoal"]?["contextFloor"]
      ?? raw["reportedThreadGoal"]?["contextFloor"]
    contextFloorEpoch = floor?["epoch"]?.stringValue
    contextFloorSequence = floor?["sequence"]?.intValue
    hostGoal = raw["threadGoal"]?.objectValue != nil
    goal = active?["objective"]?.stringValue?.nonEmpty
    context = OrcaContextFacts(raw["contextUsage"]?["current"])
  }
  public static func permissions(_ agent: String?) -> [String] {
    switch agent {
    case "claude", "qwen-code", "devin", "codebuddy": ["ask", "accept-edits", "auto", "full-access"]
    case "codex", "kimi", "goose", "droid": ["ask", "auto", "full-access"]
    case "antigravity", "hermes": ["ask", "accept-edits", "full-access"]
    case "pi", "aug", nil: []
    default: ["ask", "full-access"]
    }
  }
}
