import ForcasCore
import OrcaProtocol

extension CompanionUI {
  func openWorker(_ link: WorkerLink, source: String) {
    Task {
      await store.openWorker(link, source: source)
      // Its row says "Opening…" until it is there. A click on another row meanwhile keeps the list.
      if overlay == .workers, store.openingWorker == nil { show(nil) }
    }
  }
}
