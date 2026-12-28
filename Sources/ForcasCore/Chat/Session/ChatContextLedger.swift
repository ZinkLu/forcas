import Foundation
import OrcaProtocol

/// The newest thing Orca has said about one chat's context window.
///
/// Orca says it on turn rows, on the latest turn of every page and batch, in the options answer, and in
/// live pushes between two journal writes. These refresh at different times and can overtake each other,
/// so the host's time of measurement decides, never the order of arrival.
struct ChatContextLedger {
  private(set) var epoch: String?
  /// The newest context clear in sight. Nothing up to it counts.
  private var cleared = 0
  private var journal = OrcaContextFacts()
  /// A reading the host hasn't written down yet. It sends null once it has.
  private var live: OrcaContextFacts?
  private var reported = false
  private var counted = false

  var usage: OrcaContextUsage? { journal.updated(by: live).usage }

  /// This agent reports its context, but the newest turn has no count of its own yet.
  var needsRecount: Bool { reported && !counted }

  /// Reads a history page or a live batch. Only a page can open another epoch, and only a batch can
  /// carry a push.
  mutating func observe(_ payload: JSONValue, rows: [OrcaChatItem], epoch next: String? = nil) {
    if let next, next != epoch {
      if epoch != nil { restart(after: 0) }
      epoch = next
    }
    let clear = rows.filter(\.detail.contextClear).map(\.sequence).max() ?? 0
    if clear > cleared { restart(after: clear) }
    for row in rows where row.sequence > cleared {
      journal = journal.updated(by: row.detail.context)
    }
    if let latest = payload["latestTurn"] {
      let facts = OrcaContextFacts(latest["turn"]?["contextUsage"])
      counted = facts?.counted == true
      journal = journal.updated(by: facts)
    }
    if let push = payload["contextUsage"] { live = OrcaContextFacts(push) }
  }

  /// Reads the host's whole-journal answer, which also covers turns above the loaded rows. `asked` is the
  /// epoch at the time of the request: a clear or a rewind since then voids the answer.
  mutating func answer(_ options: OrcaComposerOptions, asked: String?) {
    guard let facts = options.context else { return }
    reported = true
    guard asked == nil || asked == epoch, (options.contextFloorSequence ?? 0) >= cleared else { return }
    journal = journal.updated(by: facts)
  }

  /// Drops a push that a new or reset stream no longer vouches for. The host repeats it if it still holds.
  mutating func withdraw() { live = nil }

  private mutating func restart(after clear: Int) {
    cleared = clear
    journal = OrcaContextFacts()
    live = nil
  }
}

extension ForcasStore {
  /// Polling samples the journal, so the last count of a long turn can fall between two pages and leave
  /// with its row. Ask for the whole-journal answer when the next turn opens without a count of its own.
  /// This stays clear of `loadModels`, which locks the model menu and voids a send in progress.
  func recountContext() {
    let draft = activeDraft
    guard draft.contextLedger.needsRecount, let client = transport, let session = activeSessionId else {
      return
    }
    let selection = selectionID
    let asked = draft.contextLedger.epoch
    let scope = runtimeScope
    Task { [weak self] in
      let reply = try? await client.call(
        method: "agentSession.options", params: ["sessionId": .string(session)], timeoutSeconds: 7)
      guard let self, selection == selectionID, let reply,
        reply["sessionId"]?.stringValue.map({ $0 == session }) != false
      else { return }
      guard reply["ok"] != false, scope == runtimeScope else { return }
      let options = OrcaComposerOptions(reply)
      acceptRuntimeOptions(options, scope: scope)
      draft.contextLedger.answer(options, asked: asked)
    }
  }
}
