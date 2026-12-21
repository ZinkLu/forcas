import AppKit
import ForcasCore
import OrcaProtocol

extension CompanionUI {
  func openWorker(_ link: WorkerLink, source: String) {
    Task {
      guard await store.openWorker(link, source: source) else { return }
      // openOrca() would reveal the coordinator again after activation.
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.stablyai.orca")
      else {
        store.error = "Orca not found"
        return
      }
      do {
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
      } catch {
        store.error = "Couldn’t open Orca"
      }
    }
  }
}
