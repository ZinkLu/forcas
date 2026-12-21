import OrcaProtocol
import SwiftUI

/// Split only the presentation. The host retains one ordered queue, including its real head,
/// version, edit lease and hand-off suppression.
public struct QueuePresentation: Equatable, Sendable {
  public let composer: [OrcaQueueCard]
  public let mail: [OrcaQueueCard]

  public init(_ cards: [OrcaQueueCard], editing: String? = nil, transcript: Bool) {
    var composer: [OrcaQueueCard] = []
    var mail: [OrcaQueueCard] = []
    for card in cards {
      if transcript && card.waitingAgentMail && card.id != editing {
        mail.append(card)
      } else {
        composer.append(card)
      }
    }
    self.composer = composer
    self.mail = mail
  }
}

struct WaitingAgentMail: View {
  let card: OrcaQueueCard
  let turn: ChatTurnIndicator
  let actions: QueueActions
  let callbacks: ChatCallbacks
  var resume = false
  @State private var pending = false

  static func preview(_ card: OrcaQueueCard) -> (item: OrcaChatItem, images: [OrcaChatImage])? {
    guard card.waitingAgentMail, let body = card.body,
      let parsed = OrcaChatItem.parse([
        "itemId": .string("\u{1f}queued:" + card.id), "body": body
      ])
    else { return nil }
    let images = parsed.blocks.compactMap { block -> OrcaChatImage? in
      guard case .image(let image) = block.annotation else { return nil }
      return image
    }
    // A queued message has no journal timestamp. In particular a reused chat is not matched
    // to the newest dispatch merely because we are looking at the queue now.
    let text = parsed.detail.textBlocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n")
    let item = OrcaChatItem(
      itemId: parsed.id, sequence: 0, observedAt: 0,
      kind: .userMessage(text: text), detail: parsed.detail)
    return (item, images)
  }

  var body: some View {
    if let preview = Self.preview(card) {
      VStack(alignment: .trailing, spacing: 6) {
        AgentMessageCard(
          parts: AgentMessagePart.parts(preview.item, workers: turn.workerState.sessions),
          items: [], callbacks: callbacks, waiting: true)
        if !preview.images.isEmpty {
          ChatGallery(images: preview.images, callbacks: callbacks).frame(maxWidth: 456)
        }
        HStack(spacing: 6) {
          if resume, let action = actions.resume {
            WorkerAction(title: "Resume") { perform { await action() } }
          }
          if actions.removable(card) {
            WorkerAction(title: "Delete", destructive: true) { perform { await actions.remove(card) } }
          }
          if actions.editable(card) {
            WorkerAction(title: "Edit") { actions.edit(card) }
          }
          if actions.sendable(card) {
            WorkerAction(title: turn.working ? "Steer" : "Send", prominent: true) {
              perform { await actions.send(card) }
            }
          } else if !actions.removable(card) && !actions.editable(card) {
            WorkerAction(title: "Open in Orca", action: actions.openOrca)
          }
        }.disabled(pending)
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
      .opacity(pending ? 0.65 : 1)
    }
  }

  private func perform(_ action: @escaping @MainActor () async -> Void) {
    guard !pending else { return }
    pending = true
    Task {
      defer { pending = false }
      await action()
    }
  }
}
