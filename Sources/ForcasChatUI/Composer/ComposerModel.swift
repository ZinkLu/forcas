import Foundation
import OrcaProtocol
import SwiftUI

public struct ComposerToken: Equatable, Sendable {
  let trigger: OrcaComposerTrigger
  public let prefix: String
  public var category: OrcaComposerCommand.Category { trigger.category }
  public var query: String { trigger.query }
  /// Only at the start of the draft does a command run. Elsewhere a pick inserts text.
  public var isLeading: Bool { trigger.isLeading }
  let remainder: String
  let replacementRange: NSRange

  public init?(_ draft: String) {
    self.init(draft, caret: draft.utf16.count)
  }

  /// AppKit selections are UTF-16 offsets. Reject a caret inside a composed character.
  init?(_ source: String, caret: Int) {
    guard caret >= 0, caret <= source.utf16.count,
      let end = Range(NSRange(location: caret, length: 0), in: source)?.lowerBound
    else { return nil }
    let draft = source[..<end]
    let following = source[end...]

    guard let last = draft.last, !last.isWhitespace else { return nil }
    let start = draft.lastIndex(where: \.isWhitespace).map { draft.index(after: $0) } ?? draft.startIndex
    guard let trigger = OrcaComposerTrigger(word: draft[start...], before: draft[..<start]) else {
      return nil
    }
    self.trigger = trigger
    prefix = String(draft[..<start])
    let tail = following.drop(while: { !$0.isWhitespace })
    remainder = String(tail)
    replacementRange = NSRange(start..<tail.startIndex, in: source)
  }
  public func filter(_ entries: [OrcaComposerCommand]) -> [OrcaComposerCommand] {
    OrcaComposerCatalog.rows(entries, for: trigger)
  }
  public func inserting(_ command: OrcaComposerCommand) -> String {
    prefix + insertion(command) + remainder
  }

  func insertion(_ command: OrcaComposerCommand) -> String {
    let delimiter = remainder.isEmpty ? " " : ""
    guard category == .file, command.name.contains(where: { $0.isWhitespace || $0 == "\"" }) else {
      return command.token + delimiter
    }
    let quoted = command.name.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return "@\"" + quoted + "\"" + delimiter
  }
}

public struct ComposerImage: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let title: String
  public let data: Data?

  public init(id: UUID, title: String) {
    self.init(id: id, title: title, data: nil)
  }

  public init(id: UUID, title: String, data: Data?) {
    self.id = id
    self.title = title
    self.data = data
  }
}

/// A staged text attachment is owned by the host, just like an image.
public struct ComposerTextAttachment: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let title: String

  public init(id: UUID, title: String) {
    self.id = id
    self.title = title
  }
}

/// A host's one-shot request for the composer to take the keyboard.
///
/// The host issues one when the user arrives at a chat, for example by expanding the companion onto
/// it or choosing it in the sidebar. The composer acts on a request once and only while it is fresh.
/// It never takes the keyboard from a prompt that asks for an answer, from another text field, or
/// in a chat that can't be written to (see `ComposerFocus`).
public struct ChatFocusRequest: Equatable, Sendable {
  /// A composer that becomes ready later than this leaves the keyboard where the user put it.
  public static let lifetime: Duration = .seconds(2)
  public let id: Int
  let issued: ContinuousClock.Instant

  public init(id: Int, issued: ContinuousClock.Instant = .now) {
    self.id = id
    self.issued = issued
  }

  func live(at now: ContinuousClock.Instant) -> Bool { now - issued < Self.lifetime }
}

/// What the composer does with a focus request.
enum ComposerFocus: Equatable {
  /// No request, or this composer already handled it.
  case idle
  /// The chat may still become writable. Keep the request until then, or until it lapses.
  case wait
  /// Take the keyboard now.
  case claim
  /// Retire the request and leave the keyboard alone.
  case decline

  static func decide(
    _ request: ChatFocusRequest?, handled: Int?, writable: Bool, promptOwnsFocus: Bool,
    now: ContinuousClock.Instant = .now
  ) -> Self {
    guard let request, request.id != handled else { return .idle }
    // A question waiting for an answer here keeps the keyboard for its options or text field.
    guard request.live(at: now), !promptOwnsFocus else { return .decline }
    return writable ? .claim : .wait
  }
}

public struct ChatComposerState: Equatable, Sendable {
  public var catalog: OrcaModelCatalog?
  public var agent: String?
  public var model: String?
  public var effort: String?
  public var modelLabel: String?
  public var effortLabel: String?
  public var customSelection = false
  public var editable = true
  public var changeOptions = false
  public var changeModel = false
  public var working = false
  public var stopping = false
  public var waiting = false
  public var canStop = false
  public var canAttach = false
  public var supportsCompact = false
  public var canSend = false
  public var canQueue = false
  public var canSteer = false
  public var offersQueue = false
  public var offersSteer = false
  /// The chat's newest reading. The ring and its panel hide while there is none.
  public var contextUsage: OrcaContextUsage?
  public var dictating: Bool?
  public var commands: [OrcaComposerCommand] = []
  public var images: [ComposerImage] = []
  public var textAttachments: [ComposerTextAttachment] = []
  public var focusRequest: ChatFocusRequest?
  public init() {}
  public var currentModel: OrcaModel? { catalog?.model(model ?? catalog?.currentModel) }
  public var currentOptions: OrcaComposerOptions { catalog?.options ?? .init() }
  public var availableCommands: [OrcaComposerCommand] {
    if supportsCompact && !commands.contains(where: { $0.token == "/compact" }) {
      return commands + [.init(.command, name: "compact")]
    }
    return commands
  }
  public func delivery(command: Bool) -> OrcaChatDelivery? {
    if !working { return canSend ? .message : nil }
    if command || !offersSteer { return canQueue ? .queue : nil }
    return canSteer ? .steer : nil
  }
}

@MainActor
public struct ChatComposerActions {
  public var steerHead: (() async -> Void)?
  public var send: (OrcaChatDelivery) async -> Void = { _ in }
  public var stop: () async -> Void = {}
  public var attach: () -> Void = {}
  /// Return true only when the host has accepted this paste in place of the UTF-16 selection.
  public var pasteTextAttachment: ((String, NSRange) -> Bool)?
  public var removeTextAttachment: ((UUID) -> Void)?
  public var pasteImages: (([Data]) -> Void)?
  public var importImages: (([URL]) -> Void)?
  public var clearGoal: (() async -> Void)?
  public var removeImage: (UUID) -> Void = { _ in }
  public var dictate: (() -> Void)?
  public var chooseModel: (OrcaChatSelection?) async -> Void = { _ in }
  public var change: (String, String) async -> Void = { _, _ in }
  public var reload: () async -> Void = {}
  public var selectSkill: (OrcaComposerCommand) -> Void = { _ in }
  /// Keeps the commands fresh. It runs while their menu is open and is cancelled when that closes.
  public var followCommands: () async -> Void = {}
  /// Opens the past chats that the draft asks for with `/resume`.
  public var openPastChats: () -> Void = {}
  public var files: (String) async -> [OrcaComposerCommand] = { _ in [] }
  public var compact: () async -> Void = {}
  /// A menu opened above the composer, with what closes it. Nil: it is closed.
  public var menuChanged: ((@MainActor () -> Void)?) -> Void = { _ in }
  /// The composer took or declined a focus request. Clear it so it never applies twice.
  public var focusHandled: (ChatFocusRequest) -> Void = { _ in }
  public init() {}
}

@MainActor
public struct QueueActions {
  public var editingID: String?
  public var editable: (OrcaQueueCard) -> Bool = { _ in false }
  public var removable: (OrcaQueueCard) -> Bool = { _ in false }
  public var sendable: (OrcaQueueCard) -> Bool = { _ in false }
  public var remove: (OrcaQueueCard) async -> Void = { _ in }
  public var send: (OrcaQueueCard) async -> Void = { _ in }
  public var edit: (OrcaQueueCard) -> Void = { _ in }
  /// The last argument places the dragged card after the anchor if true, or before it if false.
  public var move: ((OrcaQueueCard, OrcaQueueCard, Bool) async -> Void)?
  public var pause: (() async -> Void)?
  public var resume: (() async -> Void)?
  public var openOrca: () -> Void = {}
  public init() {}
}
