import Foundation
import OrcaProtocol
import SwiftUI

public struct ComposerToken: Equatable, Sendable {
  public let category: OrcaComposerCommand.Category
  public let query: String
  public let prefix: String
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
    let suffix = draft[start...]
    guard let first = suffix.first, let category = OrcaComposerCommand.Category(rawValue: String(first)),
      suffix.utf8.count <= 512, !suffix.hasPrefix("@\""), !suffix.hasPrefix("$(")
    else { return nil }
    let prefix = String(draft[..<start])
    guard category != .command || prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    self.category = category
    query = String(suffix.dropFirst())
    self.prefix = prefix
    let tail = following.drop(while: { !$0.isWhitespace })
    remainder = String(tail)
    replacementRange = NSRange(start..<tail.startIndex, in: source)
  }
  public func filter(_ entries: [OrcaComposerCommand]) -> [OrcaComposerCommand] {
    entries.filter { entry in
      entry.category == category
        && (query.isEmpty || entry.name.localizedCaseInsensitiveContains(query)
          || entry.description?.localizedCaseInsensitiveContains(query) == true)
    }.prefix(16).map { $0 }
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

public struct ComposerContextCategory: Equatable, Sendable {
  public let name: String
  public let tokens: Int
  public let deferred: Bool

  public init(name: String, tokens: Int, deferred: Bool = false) {
    self.name = name
    self.tokens = tokens
    self.deferred = deferred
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
  public var contextWindow: Int?
  public var contextCategories: [ComposerContextCategory] = []
  public var dictating: Bool?
  public var commands: [OrcaComposerCommand] = []
  public var images: [ComposerImage] = []
  public var textAttachments: [ComposerTextAttachment] = []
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
  public var files: (String) async -> [OrcaComposerCommand] = { _ in [] }
  public var compact: () async -> Void = {}
  public init() {}
}

@MainActor
public struct QueueActions {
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
