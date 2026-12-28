import Foundation
import Observation
import OrcaProtocol

/// Encoded pixels only. Names are local display labels, never paths or wire fields.
public struct ChatDraftImage: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public let name: String
  public let data: Data
  public init(name: String, data: Data) {
    self.name = String(name.prefix(120))
    self.data = data
  }
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// Owned by precisely one draft, including while an importer finishes in another chat.
/// An incomplete import blocks delivery until acknowledged. Never send a partial batch.
@MainActor
@Observable
public final class ChatAttachments {
  @ObservationIgnored var onChange: (() -> Void)?
  public private(set) var items: [ChatDraftImage] = [] {
    didSet { if oldValue != items { onChange?() } }
  }
  public private(set) var importing = false
  public private(set) var issue: String?
  public internal(set) var uploading: Int?
  public var busy: Bool { importing || uploading != nil }
  public var pending: Bool { !items.isEmpty || busy || issue != nil }
  public var ready: Bool { !busy && issue == nil }
  public var remaining: Int { max(0, OrcaChatUpload.maxCount - items.count) }
  public init() {}

  public func begin(count: Int) -> Bool {
    guard !busy, count > 0 else { return false }
    guard count <= remaining else {
      issue = "Up to 20 images per message."
      return false
    }
    importing = true
    issue = nil
    return true
  }
  public func finish(_ batch: [ChatDraftImage]) {
    guard importing else { return }
    defer { importing = false }
    guard !batch.isEmpty, batch.count <= remaining,
      batch.allSatisfy({ !$0.data.isEmpty && $0.data.count <= OrcaChatImageRead.limit })
    else {
      issue = "Couldn’t add these images. Try smaller PNGs or JPEGs."
      return
    }
    guard (items + batch).reduce(0, { $0 + $1.data.count }) <= OrcaChatUpload.maxBytes else {
      issue = "The images exceed 64 MB."
      return
    }
    items.append(contentsOf: batch)
  }
  public func dismissIssue() { issue = nil }
  public func remove(id: UUID) {
    guard !busy else { return }
    items.removeAll { $0.id == id }
  }
  func replace(_ batch: [ChatDraftImage]) { items = batch }
}

extension ForcasStore {
  /// agentSession.options is authoritative. Agent-level support is a fallback for older peers.
  public var acceptsImages: Bool {
    guard let followUps, followUps.capabilities?.attachments == true,
      allowsChatActions, chatReady, activeDraft.models.epoch == connectionID,
      !activeDraft.models.loading
    else { return false }
    if let next = nextAgent { return activeDraft.imageAgents.contains(next.target.agent) }
    return activeDraft.models.catalog?.acceptsImages ?? followUps.images
  }

  func prepareImages(
    _ images: [ChatDraftImage], for draft: ChatDraft, client: any OrcaUnaryRpcTransport,
    session: String, text: String, delivery: OrcaChatDelivery
  ) async throws -> [OrcaChatUpload.Reference] {
    let epoch = connectionID
    let selection = selectionID
    let context = chatModelContext
    let target = nextAgent?.target
    let turn = liveTurn.turnID
    let model = draft.models.request
    let valid: @MainActor @Sendable () -> Bool = { [weak self] in
      guard let self, self.selectionID == selection, self.connectionID == epoch,
        self.chatModelContext == context, self.nextAgent?.target == target,
        self.activeSessionId == session, self.activeDraft === draft, self.acceptsImages,
        self.navigation.surface == .gui, !self.waitingForAction, !draft.stopping,
        self.activeSessionStatus?.stopping != true, draft.attachments.items == images,
        draft.messageText == text, draft.models.request == model
      else { return false }
      // The turn may end during the upload. Orca decides what a steer or a queued message means then.
      return switch delivery {
      case .message: !self.isActiveSessionWorking && self.liveTurn.turnID == turn
      case .steer: !self.compacting
      case .queue: true
      }
    }
    guard valid() else { throw OrcaChatUpload.Failure.changed }
    draft.attachments.uploading = 1
    defer { draft.attachments.uploading = nil }
    var refs: [OrcaChatUpload.Reference] = []
    do {
      let scope = runtimeScope
      let options = try await client.call(
        method: "agentSession.options", params: ["sessionId": .string(session)], timeoutSeconds: 7)
      guard context.matches(options),
        options["ok"]?.boolValue != false,
        options["acceptsImages"]?.boolValue ?? (followUps?.images == true), valid()
      else { throw OrcaChatUpload.Failure.changed }
      acceptRuntimeOptions(OrcaComposerOptions(options), scope: scope)
      guard delivery != .steer || followUps?.steer == true else { throw OrcaChatUpload.Failure.changed }
      for image in images {
        draft.attachments.uploading = refs.count + 1
        let reference = try await OrcaChatUpload.commit(
          image.data, to: client, session: session,
          check: { await valid() })
        refs.append(reference)
      }
      guard valid() else { throw OrcaChatUpload.Failure.changed }
      return refs
    } catch let error as OrcaChatUpload.Failure {
      throw error
    } catch {
      throw OrcaChatUpload.Failure.upload
    }
  }
}
