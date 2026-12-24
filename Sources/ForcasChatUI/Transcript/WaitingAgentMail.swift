import Foundation
import OrcaProtocol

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

enum WaitingAgentMail {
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
}
