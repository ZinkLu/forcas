import OrcaProtocol
import SwiftUI

struct BotQuestionCard: View {
  let note: BotItemNote
  let visit: UUID?
  let generation: Int?
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let questions = note.questions
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(questions.enumerated()), id: \.offset) { _, question in
        if let entry = note.entries.last(where: { $0.uid == question.uid }) {
          BotQuestionRow(
            question: question, entry: entry, owner: note.ownerName, visit: visit,
            generation: generation, callbacks: callbacks)
        }
      }
      // A single note can contain questions, ordinary comments and changes to other items.
      ForEach(Array(note.entries.enumerated()), id: \.offset) { _, entry in
        let asks = questions.filter { $0.uid == entry.uid }
        if asks.isEmpty
          || entry.question == nil && entry.event == .commented
            && !asks.contains(where: { $0.text == entry.text })
        {
          VStack(alignment: .leading, spacing: 4) {
            BotItemChip(entry: entry, open: callbacks.openOrca)
            Text(verbatim: entry.text ?? entry.status.replacingOccurrences(of: "_", with: " "))
              .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }.font(.chat(11)).foregroundStyle(glass.secondary)
        }
      }
    }
  }
}

private struct BotQuestionRow: View {
  struct Key: Equatable {
    let visit: UUID?
    let generation: Int?
    let question: BotItemNote.Question
  }

  let question: BotItemNote.Question
  let entry: BotItemNote.Entry
  let owner: String?
  let visit: UUID?
  let generation: Int?
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass
  @State private var state: BotItemQuestionState?

  var body: some View {
    let answered = state?.answered(question) == true
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          WorkerStatus(
            badge: answered ? WorkerBadge(label: "Answered", completed: true) : .needsYou, compact: true
          )
          .fixedSize()
          if let owner { Text(verbatim: owner).foregroundStyle(glass.secondary) }
          Text(verbatim: "#\(entry.number) · \(entry.title)").foregroundStyle(glass.secondary).help(
            entry.title)
        }.lineLimit(1).truncationMode(.tail).frame(height: 16)
        Text(verbatim: question.text).textSelection(.enabled)
          .font(.chat(13)).foregroundStyle(answered ? glass.secondary : glass.primary)
          .fixedSize(horizontal: false, vertical: true).frame(minHeight: 20)
      }
      Spacer(minLength: 0)
      OpenInOrca(size: .regular, action: callbacks.openOrca)
    }
    .font(.chat(11)).foregroundStyle(glass.primary)
    .padding(12)
    .glassBox(
      answered ? glass.sheetSubtle : glass.sheet, radius: 12,
      stroke: answered ? glass.subtle : glass.needsYouBorder, width: answered ? 0.5 : 1
    )
    .task(id: Key(visit: visit, generation: generation, question: question)) {
      guard let read = callbacks.botQuestion else {
        state = nil
        return
      }
      if let result = await read(question.uid), !Task.isCancelled, result.uid == question.uid {
        state = result
      }
    }
  }
}
