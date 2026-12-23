import Foundation
import OrcaProtocol
import SwiftUI

/// Identity-stable reference wrapper so row views can conform to `Equatable` without comparing closures,
/// while always invoking the host's latest callback snapshot.
@MainActor
final class ChatCallbackBox {
  var current: ChatCallbacks

  init(_ callbacks: ChatCallbacks = .init()) {
    self.current = callbacks
  }
}

/// Explicit embedding boundary. The renderer has no access to sessions, credentials, or a shell controller.
@MainActor
public struct ChatCallbacks {
  public var cancelPrompt: ((OrcaChatItem) async -> Void)?
  public var canCancelPrompt: (OrcaChatItem) -> Bool = { _ in false }
  public var decide: (OrcaChatItem, OrcaPromptOption) async -> Void = { _, _ in }
  public var answer: (OrcaChatItem, [OrcaQuestionAnswer]) async -> Void = { _, _ in }
  public var loadImage: (OrcaChatImage) async -> Data? = { _ in nil }
  public var readVisual: (String) async -> String? = { _ in nil }
  /// Let a window that routes key equivalents before SwiftUI close the topmost visual or panel first.
  public var visualEscape: ((@MainActor () -> Bool)?) -> Void = { _ in }
  /// How much room the composer takes at the bottom, with what is stacked above it.
  public var dockHeight: (CGFloat) -> Void = { _ in }
  public var openOrca: () -> Void = {}
  public var copy: (String) -> Void = { _ in }
  public var disclosures: Binding<[String: Bool]>?
  public var submissionProblems: [String: String] = [:]
  public var earlier: (() async -> Void)?
  public var openFile: ((String) -> Void)?
  public var viewDetails: ((OrcaChatItem) async -> OrcaChatItem?)?
  public var openURL: ((URL) -> Void)?
  /// Supplied only by hosts with the corresponding command. A child stop
  /// must never fall through to cancellation of the parent turn.
  public var workerIcon: ((String, CGFloat) async -> Image?)?
  public var openWorker: ((WorkerLink) -> Void)?
  public var stopWorker: ((WorkerDockEntry) async -> Void)?
  public var clearWorker: ((WorkerDockEntry) async -> Void)?
  public var botQuestion: ((String) async -> BotItemQuestionState?)?
  /// Sends what was chosen for a question of a Bot's item. Nil: only Orca can take the answer.
  public var answerItem: ((String, BotItemQuestion, [BotItemPick]) async -> Void)?
  /// How the answer to that question stands. Nil: it can be chosen.
  public var itemAnswer: (String, BotItemQuestion) -> BotItemAnswerStatus? = { _, _ in nil }
  public var workerResult: ((String) async -> WorkerDockResult?)?
  public var answerWorker: ((WorkerApprovalEntry, WorkerApprovalDecision) async -> Void)?
  public var stopBackgroundTask: ((String) async -> Void)?
  public var stopAllBackgroundTasks: (() async -> Void)?
  public var backgroundCommand: ((ChildInvocation) async -> String?)?
  public var rewindableItems: Set<String>?
  public var rewind: ((OrcaChatItem) -> Void)?
  public init() {}
}
