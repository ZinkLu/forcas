import ForcasCore
import OrcaProtocol

extension CompanionUI {
  func openWorker(_ link: WorkerLink, source: String) {
    Task { await store.openWorker(link, source: source) }
  }
}
