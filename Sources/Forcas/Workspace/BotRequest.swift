import ForcasChatUI
import ForcasCore
import OrcaProtocol

/// Only resolve item IDs from the current, connected session. Other chats expose an aggregate status.
struct BotRequest: Identifiable, Equatable {
  struct ID: Hashable {
    let chat: CompanionTarget
    let item: ChatReveal.Destination?
    var uid: String? = nil
  }
  let id: ID
  let title: String
  var heading: String? = nil
  var section: String? = nil
  var symbol: String = "chat-bubble"

  @MainActor static func list(for group: CompanionGroup, in store: CompanionStore) -> [Self] {
    guard group.id.mode == .bots else { return [] }
    let session = store.session
    var requests: [Self] = []
    for row in group.entries {
      let count = requests.count
      if store.detailTarget == row.id, let chat = row.id.session, session.activeSessionId == chat {
        for entry in session.chat.workerFeeds?.approvals.pinned ?? [] {
          requests.append(
            Self(
              id: .init(chat: row.id, item: .approval(entry.id)),
              title: entry.approval.summary.title, heading: entry.worker.label + " · Approval",
              section: row.title, symbol: "shield"))
        }
        var seen = Set<String>()
        for prompt in session.presentedRows.reversed() {
          let item = prompt.item
          if let note = item.card.flatMap(BotItemNote.init) {
            for ask in note.questions where seen.insert(ask.uid).inserted {
              guard let entry = note.entries.first(where: { $0.uid == ask.uid }),
                let live = session.chat.workerFeeds?.questions.knownState(for: ask.uid),
                live.status == "needs_you", !live.answered(ask)
              else { continue }
              requests.append(
                Self(
                  id: .init(chat: row.id, item: .message(item.id), uid: ask.uid),
                  title: ask.text, heading: "Question", section: "Item #\(entry.number) · \(entry.title)"))
            }
          }
          guard session.canAnswer(item) else { continue }
          let name: String
          let approval: Bool
          switch item.kind {
          case .approval(let title, _, _, _, _):
            name = title
            approval = true
          case .question(let question, _, _, _):
            name = question
            approval = false
          default: continue
          }
          requests.append(
            Self(
              id: .init(chat: row.id, item: .message(item.id)), title: name,
              heading: approval ? "Approval" : "Question", section: row.title,
              symbol: approval ? "shield" : "chat-bubble"))
        }
      }
      if count == requests.count, row.activity == .needsYou {
        requests.append(Self(id: .init(chat: row.id, item: nil), title: row.title))
      }
    }
    if requests.isEmpty, group.header.activity == .needsYou {
      requests.append(Self(id: .init(chat: group.id, item: nil), title: group.header.title))
    }
    return requests
  }

  @MainActor func open(in ui: CompanionUI) {
    if let item = id.item, ui.store.detailTarget == id.chat,
      ui.store.session.activeSessionId == id.chat.session
    {
      ui.show(nil)
      ui.chatReveal = ChatReveal(item)
    } else {
      ui.select(id.chat)
    }
  }
}
