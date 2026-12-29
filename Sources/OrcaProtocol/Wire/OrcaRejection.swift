import Foundation

/// Why a message never reached its Agent, and what to do about it.
///
/// Orca names the cause by a fixed kind, and the usual kinds have short words here. For any other kind the
/// host wrote a sentence for people, so that one is shown. A provider’s log never is.
public struct OrcaRejection: Equatable, Sendable {
  public let reason: String
  /// The next step. Nil when there is nothing to do from here.
  public let advice: String?

  public var explanation: String { advice.map { reason + " " + $0 } ?? reason }

  /// Reads a rejected submission.
  /// - Parameter agent: The Agent of this chat. A message for another one names that one itself.
  public init(_ record: JSONValue, agent: String? = nil) {
    let fact = record["rejection"]
    let kind = fact?.nonemptyString("kind")
    let written = Self.sentence(record["reason"]?.stringValue)
    // This start fails again until a setting changes, and only the host’s own sentence names the setting.
    let isFinal =
      Self.starts.contains(kind ?? "")
      && (fact?["startFinal"]?.boolValue == true || fact?["argumentProblem"]?.objectValue != nil)
    if isFinal, let written {
      self.init(reason: written)
    } else if let known = Self(
      kind: kind, agent: record["targetSelection"]?.nonemptyString("agent") ?? agent,
      detail: Self.detail(fact))
    {
      self.init(
        reason: known.reason, advice: isFinal ? "Check the agent’s settings in Orca first." : known.advice)
    } else {
      self.init(reason: written ?? "Orca couldn’t deliver the message.")
    }
  }

  /// Nil for a kind without words of its own.
  init?(kind: String?, agent: String? = nil, detail: String? = nil) {
    let again = "Send it again."
    let later = "Send it again in a moment."
    switch kind {
    case "providerExited", "providerStartFailed":
      self.init(reason: "The agent stopped before it got your message.", advice: again)
    case "notDelivered", "hostRestarted", "hostStopped":
      self.init(reason: "Your message didn’t reach the agent.", advice: again)
    case "startFailed" where detail?.hasPrefix("Antigravity lost track of its models.") == true:
      self.init(reason: "Antigravity returned no models.", advice: "Send again to restart it.")
    case "startFailed", "restartFailed", "launchPreparationFailed":
      self.init(reason: "The agent couldn’t start.", advice: again)
    case "writeFailed", "hostFault":
      self.init(reason: "Orca couldn’t hand your message to the agent.", advice: again)
    case "antigravityAuthUnreachable":
      self.init(reason: "Antigravity couldn’t reach Google to verify your sign-in.", advice: again)
    case "accountSwitchInProgress":
      self.init(reason: "The agent’s account is changing on this host.", advice: later)
    case "usageLimitReached":
      self.init(reason: "Usage limit reached.", advice: "Wait for the limit to reset or switch Agents.")
    case "queueFull":
      self.init(reason: "The chat queue is full.", advice: later)
    case "conversationOpenElsewhere":
      self.init(
        reason: "This chat is open in another window or terminal.",
        advice: "Close it there, then send again.")
    // Orca 1.4.307 and earlier also say this when Antigravity can’t reach Google. The sign-in may be fine.
    case "notSignedIn" where agent == "antigravity":
      self.init(
        reason: "Antigravity isn’t signed in on this host, or it couldn’t reach Google.",
        advice: "Send it again. If that fails too, run agy on the host to sign in.")
    case "notSignedIn":
      self.init(reason: "Sign in to the agent on this host.", advice: "Then send it again.")
    case "cliMissing", "agentCommandNotRunnable", "runtimeNotInstalled":
      self.init(
        reason: "The agent isn’t installed or can’t run on this host.",
        advice: "Check it in Orca’s agent settings.")
    case "launchFolderMissing":
      self.init(reason: "The working folder is missing.", advice: "Restore it, then send again.")
    case "modelUnavailable", "modelNotSelected":
      self.init(reason: "Choose an available model.", advice: "Then send it again.")
    case "claudeEffortInvalid":
      self.init(reason: "Choose a supported reasoning effort.", advice: "Then send it again.")
    case "providerRejected":
      self.init(
        reason: detail.map { "The agent refused the message: " + $0 } ?? "The agent refused the message.")
    case "contextFull":
      self.init(reason: "This chat’s context is full.", advice: "Compact it or start a new chat.")
    case "chatClosed":
      self.init(reason: "This chat was closed.")
    case "cancelled":
      self.init(reason: "Delivery was cancelled.")
    default:
      return nil
    }
  }

  private init(reason: String, advice: String? = nil) {
    self.reason = reason
    self.advice = advice
  }

  private static let starts: Set<String> = [
    "providerStartFailed", "startFailed", "restartFailed", "agentSwitchFailed", "launchPreparationFailed"
  ]

  /// What the provider said, if it said it to a person and not to its log.
  private static func detail(_ fact: JSONValue?) -> String? {
    guard let detail = fact?["detail"], detail["audience"]?.stringValue == "person",
      let words = detail["text"]?.stringValue?.split(whereSeparator: \.isWhitespace), !words.isEmpty
    else { return nil }
    let text = String(words.joined(separator: " ").prefix(300))
    return text.last.map { ".!?…".contains($0) } == true ? text : text + "."
  }

  /// Older hosts keep a marker such as `provider_write_failed` in this field. Only a sentence is shown.
  private static func sentence(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), text.count <= 400,
      text.first?.isUppercase == true, text.last.map({ ".!?".contains($0) }) == true,
      text.contains(" "), !text.contains(where: \.isNewline)
    else { return nil }
    return text
  }
}
