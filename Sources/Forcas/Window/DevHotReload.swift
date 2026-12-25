#if DEBUG
  import AppKit
  import Combine
  import Darwin
  import ForcasCore
  import Foundation

  /// Coordinates `make dev` hot-restart snapshots and graceful reload signals (`SIGUSR1` / `SIGTERM`).
  /// Active only in DEBUG builds when `FORCAS_DEV_STATE_FILE` is configured.
  @MainActor
  final class DevHotReloadCoordinator {
    private let store: DevSessionSnapshotStore
    private weak var controller: IslandWindowController?
    private weak var ui: CompanionUI?
    private var observers = Set<AnyCancellable>()
    private var restoreObservers = Set<AnyCancellable>()
    private var saveTask: Task<Void, Never>?
    private var restoreTimeoutTask: Task<Void, Never>?
    private var restoreInFlight = false
    private var pendingReloadAfterSave = false
    private var reloadHandler: (@MainActor () -> Void)?
    private var signalSources: [any DispatchSourceSignal] = []

    var dirtyGuardURL: URL { store.fileURL.appendingPathExtension("dirty") }

    init(store: DevSessionSnapshotStore) {
      self.store = store
    }

    static func fromEnvironment() -> Self? {
      DevSessionSnapshotStore.fromEnvironment().map(Self.init(store:))
    }

    func consumeInitialSnapshot() -> DevSessionSnapshot? {
      store.consume()
    }

    func attach(
      controller: IslandWindowController,
      ui: CompanionUI,
      pendingSnapshot: DevSessionSnapshot?,
      onReloadSignal: @escaping @MainActor () -> Void
    ) {
      self.controller = controller
      self.ui = ui
      self.reloadHandler = onReloadSignal

      controller.onDevStateChange = { [weak self] in
        self?.scheduleSave()
      }

      ui.store.$selection.dropFirst().map { _ in () }
        .merge(
          with: ui.store.$mode.dropFirst().map { _ in () },
          ui.store.$minimal.dropFirst().map { _ in () },
          ui.store.$showingFiles.dropFirst().map { _ in () },
          ui.store.$sidebarWidth.dropFirst().map { _ in () },
          ui.store.$drawerWidth.dropFirst().map { _ in () },
          ui.store.$notchPlace.dropFirst().map { _ in () }
        )
        .sink { [weak self] in self?.scheduleSave() }
        .store(in: &observers)

      ui.store.files.$dirty.map { _ in () }
        .merge(with: ui.store.files.$saving.map { _ in () })
        .sink { [weak self] in self?.handleEditorDirtyStateChange() }
        .store(in: &observers)
      syncUnsavedEditGuard(dirty: ui.store.files.dirty, saving: ui.store.files.saving)

      installSignalHandlers(onReloadSignal: onReloadSignal)

      if let pendingSnapshot, pendingSnapshot.selection != nil {
        beginSelectionRestore(pendingSnapshot)
      }
    }

    var hasUnsavedEdits: Bool {
      guard let files = ui?.store.files else { return false }
      return files.dirty || files.saving
    }

    func deferReloadUntilSaved() {
      pendingReloadAfterSave = true
      if let files = ui?.store.files {
        syncUnsavedEditGuard(dirty: files.dirty, saving: files.saving)
      }
    }

    private func handleEditorDirtyStateChange() {
      guard let files = ui?.store.files else { return }
      syncUnsavedEditGuard(dirty: files.dirty, saving: files.saving)
      if pendingReloadAfterSave, !files.dirty, !files.saving {
        pendingReloadAfterSave = false
        saveNow()
        reloadHandler?()
      }
    }

    private func syncUnsavedEditGuard(dirty: Bool, saving: Bool) {
      let path = dirtyGuardURL.path
      if dirty || saving {
        let reason = saving ? "saving" : "dirty"
        let directory = dirtyGuardURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("\(reason)\n".utf8).write(to: dirtyGuardURL, options: .atomic)
      } else {
        Darwin.unlink(path)
      }
    }

    func scheduleSave() {
      saveTask?.cancel()
      saveTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        self?.saveNow()
      }
    }

    func saveNow() {
      saveTask?.cancel()
      saveTask = nil
      guard let controller, let ui else { return }
      let windowState = controller.devWindowSnapshotState()
      let snapshot = ui.store.devSnapshot(
        presentation: windowState.presentation,
        windowFrame: windowState.frame,
        isEnlarged: windowState.isEnlarged,
        hasCustomSize: windowState.hasCustomSize
      )
      try? store.save(snapshot)
    }

    func stop() {
      saveTask?.cancel()
      saveTask = nil
      pendingReloadAfterSave = false
      reloadHandler = nil
      cancelSelectionRestore()
      observers.removeAll()
      controller?.onDevStateChange = nil
      for source in signalSources {
        source.cancel()
      }
      signalSources.removeAll()
      Darwin.unlink(dirtyGuardURL.path)
    }

    private func installSignalHandlers(onReloadSignal: @escaping @MainActor () -> Void) {
      guard signalSources.isEmpty else { return }
      let handledSignals: [(Int32, Bool)] = [(SIGUSR1, true), (SIGTERM, false)]
      for (sig, isReload) in handledSignals {
        Darwin.signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler { [weak self] in
          Task { @MainActor [weak self] in
            guard let self else { return }
            if isReload {
              if self.hasUnsavedEdits {
                self.deferReloadUntilSaved()
                return
              }
              self.saveNow()
              onReloadSignal()
            } else {
              self.saveNow()
              NSApp.terminate(nil)
            }
          }
        }
        source.resume()
        signalSources.append(source)
      }
    }

    private func beginSelectionRestore(_ snapshot: DevSessionSnapshot) {
      guard let ui, let target = snapshot.selection?.companionTarget else { return }
      cancelSelectionRestore()

      restoreTimeoutTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(15))
        guard !Task.isCancelled else { return }
        self?.cancelSelectionRestore()
      }

      ui.store.$snapshot.map { _ in () }
        .merge(with: ui.store.$onlineRevision.map { _ in () })
        .sink { [weak self] in
          self?.attemptSelectionRestore(snapshot, target: target)
        }
        .store(in: &restoreObservers)

      attemptSelectionRestore(snapshot, target: target)
    }

    private func attemptSelectionRestore(_ snapshot: DevSessionSnapshot, target: CompanionTarget) {
      guard !restoreInFlight, let ui else { return }
      // Never override an explicit user selection made during startup.
      if let current = ui.store.selection, current != target {
        cancelSelectionRestore()
        return
      }
      guard ui.store.isDevTargetReady(target) else { return }
      restoreInFlight = true
      Task { @MainActor [weak self] in
        guard let self, let ui = self.ui else { return }
        let restored = await ui.store.restoreDevTarget(snapshot)
        self.restoreInFlight = false
        if restored {
          self.cancelSelectionRestore()
          self.scheduleSave()
        }
      }
    }

    private func cancelSelectionRestore() {
      restoreTimeoutTask?.cancel()
      restoreTimeoutTask = nil
      restoreObservers.removeAll()
      restoreInFlight = false
    }
  }
#endif
