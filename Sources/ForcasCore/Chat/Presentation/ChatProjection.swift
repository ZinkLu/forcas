import Foundation
import OrcaProtocol

/// Project after journal upserts. A result can be revised, removed, or paged
/// before its call. Replaying the same material must produce identical rows.
struct ChatProjection {
  struct Entry {
    var item: OrcaChatItem
    var images: [OrcaChatImage] = []
    var answered = false
    var boundary = false
  }

  private struct Owner: Hashable {
    let scope: OrcaChatScope
    // Before explicit turn attribution, a new human turn separated call IDs.
    let legacyTurn: String?
  }

  private struct Key: Hashable {
    var owner: Owner
    var call: String?
  }

  private var entries: [Entry] = []
  /// Every call enters its owner's FIFO and, if named, a per-ID FIFO.
  /// Either queue can consume a call. A cursor visits an answered slot only
  /// once, including for interleaved named and unnamed results.
  private struct Pending {
    var slots: [Int] = []
    var head = 0

    mutating func take(in entries: [Entry]) -> Int? {
      while head < slots.count {
        let slot = slots[head]
        head += 1
        if !entries[slot].answered { return slot }
      }
      return nil
    }
  }

  private var waiting: [Key: Pending] = [:]
  private var legacyUser: String?
  private var compactCommands = Set<String>()
  private var compactTurns = Set<String>()
  private var settled = Set<String>()

  mutating func project(
    _ items: [OrcaChatItem], bot: Bool = false, working: Bool? = nil, aliases: [String: String] = [:]
  ) -> [Entry] {
    let quiet = QuietBotAnswers(items, aliases: aliases)
    let frontier =
      working != false
      ? items.last(where: { row in
        row.fragments.contains { part in
          switch part.kind {
          case .assistantMessage, .toolCall, .diff, .userMessage: return !row.detail.noise
          default: return false
          }
        }
      })?.id : nil
    // A workflow can finish under a later turn than the one that launched it.
    var limits: [String: OrcaWorkflowLimit] = [:]
    // Command outcomes and dividers can be revisions of rows far from the tail.
    for item in items {
      for block in item.blocks {
        if let limit = block.card?.workflowLimit, let turn = limit.turnItemID, turn != item.scope.turn {
          limits[turn] = limit
        }
      }
      if case .compactCommand = item.annotation { compactCommands.insert(item.id) }
      if case .notice(let note) = item.annotation, let turn = item.scope.turn,
        [.compacted, .skipped, .failure, .stopped].contains(note)
      {
        settled.insert(turn)
      }
    }
    for item in items {
      if case .turn(let user?, _, _) = item.annotation, compactCommands.contains(user) {
        compactTurns.insert(item.id)
      }
    }
    for row in items {
      if row.detail.noise {
        if row.detail.interrupt {
          waiting.removeAll()
          entries.append(Entry(item: row, boundary: true))
        }
        continue
      }
      let live =
        frontier == row.id
        && (working == true
          || row.fragments.contains {
            if case .assistantMessage(_, true) = $0.kind { return true }
            return false
          })
      for item in bot ? QuietBotAnswers.fragments(row, streaming: live) : row.fragments {
        guard quiet.visible(item) else { continue }
        if case .userMessage = item.kind, item.scope.agent == nil { legacyUser = item.origin }
        switch item.annotation {
        case .tool(let data): integrate(item, data)
        case .turn(_, let state, let outcome):
          if let limit = limits[item.id], state != "running" {
            appendNotice(item, .warning, limit.message)
            continue
          }
          guard compactTurns.contains(item.id), !settled.contains(item.id) else { continue }
          // A completed turn without an explicit success verdict is not proof
          // that the provider compacted anything.
          if outcome == "failure" {
            appendNotice(item, .failure, "Compaction failed")
          } else if state == "interrupted" || outcome == "cancellation" || outcome == "interruption" {
            appendNotice(item, .stopped, "Compaction stopped")
          } else if state == "unverifiable" {
            appendNotice(item, .warning, "Compaction unconfirmed")
          }
        case .image(let ref): entries.append(Entry(item: item, images: [ref]))
        default:
          if case .systemNote(let text) = item.kind, text.isEmpty {
            switch item.annotation {
            case .notice(.failure): appendNotice(item, .failure, "Turn failed")
            case .notice(.skipped), .notice(.cleared), .notice(.compacted), .notice(.stopped):
              entries.append(Entry(item: item))
            default: break
            }
          } else {
            entries.append(Entry(item: item))
          }
        }
      }
    }
    return uniquePreviews()
  }

  // Some hosts report a tool preview, an imageView operation, then that
  // same image in the answer. Keep its first place in the flow. A human
  // attachment, a new user turn, or a different producer is independent.
  private func uniquePreviews() -> [Entry] {
    var seen: [OrcaChatScope: Set<OrcaChatImage.Source>] = [:]
    return entries.compactMap { entry in
      if case .userMessage = entry.item.kind, entry.item.scope.agent == nil {
        seen.removeAll(keepingCapacity: true)
      }
      guard !entry.images.isEmpty else { return entry }
      var result = entry
      result.images = entry.images.filter { image in
        if image.origin == .reference || image.source == .unavailable { return true }
        return seen[entry.item.scope, default: []].insert(image.source).inserted
      }
      if case .image = entry.item.annotation, result.images.isEmpty { return nil }
      return result
    }
  }

  private mutating func appendNotice(_ item: OrcaChatItem, _ notice: OrcaChatNotice, _ text: String) {
    entries.append(Entry(item: item.part(OrcaChatBlock(.systemNote(text: text), .notice(notice)))))
  }

  private mutating func integrate(_ item: OrcaChatItem, _ data: OrcaToolBlock) {
    let owner = Owner(scope: item.scope, legacyTurn: item.scope.turn == nil ? legacyUser : nil)
    let all = Key(owner: owner, call: nil)
    let key = Key(owner: owner, call: data.callID)
    guard data.result else {
      let index = entries.endIndex
      if !data.pairedInline {
        waiting[all, default: Pending()].slots.append(index)
        if data.callID != nil { waiting[key, default: Pending()].slots.append(index) }
      }
      var entry = Entry(item: item)
      if case .toolCall(_, let state, _, _) = item.kind {
        entry.images = Self.previews(data, state: state)
      }
      entries.append(entry)
      return
    }
    guard let index = waiting[key]?.take(in: entries),
      case .toolCall(_, let state, _, let output) = item.kind,
      case .toolCall(let name, let previous, let input, let preview) = entries[index].item.kind,
      case .tool(let call) = entries[index].item.annotation
    else {
      // A named orphan cannot consume an unrelated call, overwrite an
      // earlier answer, or reserve the next call bearing the same ID.
      entries.append(Entry(item: item))
      return
    }
    let resolved: String
    if OrcaToolStatus(previous) == .stopped || OrcaToolStatus(state) == .stopped {
      resolved = "interrupted"
    } else if state == "failed" || previous == "failed" {
      resolved = "failed"
    } else {
      resolved = state
    }
    let text = previous == "failed" && state != "failed" ? preview ?? output : output ?? preview
    let combined = OrcaChatBlock(
      .toolCall(name: name, state: resolved, inputSummary: input, outputPreview: text),
      .tool(call.mergingResult(data)))
    entries[index].item = entries[index].item.part(combined)
    entries[index].answered = true
    entries[index].images = Self.previews(call, state: resolved)
  }

  private static func previews(_ call: OrcaToolBlock, state: String) -> [OrcaChatImage] {
    if let path = call.readPath {
      return state == "completed" ? [OrcaChatImage(path: path, origin: .tool)] : []
    }
    return call.outputPaths.map { OrcaChatImage(path: $0, origin: .tool) }
  }
}
