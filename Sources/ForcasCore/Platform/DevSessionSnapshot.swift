#if DEBUG
  import CoreGraphics
  import Darwin
  import Foundation
  import OrcaProtocol

  /// Ephemeral window and navigation state persisted across `make dev` hot-restarts.
  /// Enabled only in DEBUG builds when `FORCAS_DEV_STATE_FILE` is set.
  public struct DevSessionSnapshot: Codable, Equatable, Sendable {
    public static let envKey = "FORCAS_DEV_STATE_FILE"
    public static let defaultMaxAge: TimeInterval = 60
    public static let currentVersion = 1

    public enum Presentation: String, Codable, Equatable, Sendable {
      case window
      case notch
      case sticky
      case hidden
    }

    public struct Rect: Codable, Equatable, Sendable {
      public var x: Double
      public var y: Double
      public var width: Double
      public var height: Double

      public init(_ rect: CGRect) {
        x = Double(rect.origin.x)
        y = Double(rect.origin.y)
        width = Double(rect.size.width)
        height = Double(rect.size.height)
      }

      public var cgRect: CGRect? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else {
          return nil
        }
        return CGRect(x: x, y: y, width: width, height: height)
      }
    }

    public struct NotchPlacement: Codable, Equatable, Sendable {
      public var edge: String
      public var position: Double
      public var display: String
      public var onHousing: Bool

      public init(_ placement: DockPlacement) {
        edge = placement.edge.rawValue
        position = placement.position
        display = placement.display
        onHousing = placement.onHousing
      }

      public var dockPlacement: DockPlacement? {
        guard let dockEdge = DockEdge(rawValue: edge), position.isFinite else { return nil }
        return DockPlacement(edge: dockEdge, position: position, display: display, onHousing: onHousing)
      }
    }

    public enum Target: Codable, Equatable, Sendable {
      case bot(source: String, bot: String, chat: String?)
      case project(source: String, id: String)
      case worktree(source: String, host: String, worktree: String, tabKind: String?, tabValue: String?)
      case host(String)
      case terminal(host: String, handle: String)

      public init(_ target: CompanionTarget) {
        switch target {
        case .bot(let source, let bot, let chat):
          self = .bot(source: source, bot: bot, chat: chat)
        case .project(let source, let id):
          self = .project(source: source, id: id)
        case .worktree(let source, let key, let tab):
          let encoded = Self.encodeTab(tab)
          self = .worktree(
            source: source, host: key.host, worktree: key.worktree,
            tabKind: encoded?.kind, tabValue: encoded?.value)
        case .host(let id):
          self = .host(id)
        case .terminal(let host, let handle):
          self = .terminal(host: host, handle: handle)
        }
      }

      public var companionTarget: CompanionTarget {
        switch self {
        case .bot(let source, let bot, let chat):
          return .bot(source: source, bot: bot, chat: chat)
        case .project(let source, let id):
          return .project(source: source, id: id)
        case .worktree(let source, let host, let worktree, let tabKind, let tabValue):
          return .worktree(
            source: source, key: .init(host: host, worktree: worktree),
            tab: Self.decodeTab(kind: tabKind, value: tabValue))
        case .host(let id):
          return .host(id)
        case .terminal(let host, let handle):
          return .terminal(host: host, handle: handle)
        }
      }

      private static func encodeTab(_ tab: OrcaWorkspaceTab.Key?) -> (kind: String, value: String)? {
        guard let tab else { return nil }
        switch tab {
        case .chat(let value): return ("chat", value)
        case .pane(let value): return ("pane", value)
        case .handle(let value): return ("handle", value)
        case .surface(let value): return ("surface", value)
        case .unavailableAgent(let value): return ("unavailableAgent", value)
        }
      }

      private static func decodeTab(kind: String?, value: String?) -> OrcaWorkspaceTab.Key? {
        guard let kind, let value else { return nil }
        switch kind {
        case "chat": return .chat(value)
        case "pane": return .pane(value)
        case "handle": return .handle(value)
        case "surface": return .surface(value)
        case "unavailableAgent": return .unavailableAgent(value)
        default: return nil
        }
      }
    }

    public var version: Int
    public var savedAt: TimeInterval
    public var presentation: Presentation
    public var windowFrame: Rect?
    public var isEnlarged: Bool
    public var hasCustomSize: Bool
    public var notchPlacement: NotchPlacement?
    public var mode: String
    public var minimal: Bool
    public var showingFiles: Bool
    public var sidebarWidth: Double?
    public var drawerWidth: Double?
    public var drawerPane: String?
    public var selection: Target?
    public var activeHostID: String?

    public init(
      version: Int = DevSessionSnapshot.currentVersion,
      savedAt: TimeInterval = Date().timeIntervalSince1970,
      presentation: Presentation,
      windowFrame: Rect? = nil,
      isEnlarged: Bool = false,
      hasCustomSize: Bool = false,
      notchPlacement: NotchPlacement? = nil,
      mode: String = CompanionMode.bots.rawValue,
      minimal: Bool = false,
      showingFiles: Bool = false,
      sidebarWidth: Double? = nil,
      drawerWidth: Double? = nil,
      drawerPane: String? = nil,
      selection: Target? = nil,
      activeHostID: String? = nil
    ) {
      self.version = version
      self.savedAt = savedAt
      self.presentation = presentation
      self.windowFrame = windowFrame
      self.isEnlarged = isEnlarged
      self.hasCustomSize = hasCustomSize
      self.notchPlacement = notchPlacement
      self.mode = mode
      self.minimal = minimal
      self.showingFiles = showingFiles
      self.sidebarWidth = sidebarWidth
      self.drawerWidth = drawerWidth
      self.drawerPane = drawerPane
      self.selection = selection
      self.activeHostID = activeHostID
    }

    public func isFresh(at now: Date = Date(), maxAge: TimeInterval = defaultMaxAge) -> Bool {
      guard version == Self.currentVersion, savedAt.isFinite else { return false }
      let age = now.timeIntervalSince1970 - savedAt
      return age >= -5 && age <= maxAge
    }
  }

  /// Atomic `0600` JSON file persistence for `DevSessionSnapshot`. Never uses the system password store.
  public struct DevSessionSnapshotStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
      self.fileURL = fileURL
    }

    public static func fromEnvironment(
      _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Self? {
      guard let raw = environment[DevSessionSnapshot.envKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
        !raw.isEmpty
      else { return nil }
      return Self(fileURL: URL(fileURLWithPath: raw))
    }

    public func save(_ snapshot: DevSessionSnapshot) throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(snapshot)

      let directory = fileURL.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

      let draft = directory.appendingPathComponent(".dev-state-\(UUID().uuidString)")
      let descriptor = Darwin.open(draft.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard descriptor >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      defer { Darwin.unlink(draft.path) }

      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()

      guard Darwin.rename(draft.path, fileURL.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }

    /// Reads, validates freshness, and always unlinks the snapshot file so stale restarts never re-apply it.
    public func consume(
      now: Date = Date(), maxAge: TimeInterval = DevSessionSnapshot.defaultMaxAge
    ) -> DevSessionSnapshot? {
      let data: Data
      do {
        data = try Data(contentsOf: fileURL)
      } catch {
        return nil
      }
      Darwin.unlink(fileURL.path)
      guard let snapshot = try? JSONDecoder().decode(DevSessionSnapshot.self, from: data),
        snapshot.isFresh(at: now, maxAge: maxAge)
      else { return nil }
      return snapshot
    }
  }

  extension CompanionStore {
    public func devSnapshot(
      presentation: DevSessionSnapshot.Presentation,
      windowFrame: CGRect?,
      isEnlarged: Bool,
      hasCustomSize: Bool,
      now: Date = Date()
    ) -> DevSessionSnapshot {
      DevSessionSnapshot(
        savedAt: now.timeIntervalSince1970,
        presentation: presentation,
        windowFrame: windowFrame.map(DevSessionSnapshot.Rect.init),
        isEnlarged: isEnlarged,
        hasCustomSize: hasCustomSize,
        notchPlacement: notchPlace.map(DevSessionSnapshot.NotchPlacement.init),
        mode: mode.rawValue,
        minimal: minimal,
        showingFiles: showingFiles,
        sidebarWidth: Double(sidebarWidth),
        drawerWidth: Double(drawerWidth),
        drawerPane: drawerBot != nil ? drawerPane.rawValue : nil,
        selection: selection.map(DevSessionSnapshot.Target.init),
        activeHostID: source?.id ?? selection?.owner
      )
    }

    /// Applies sidebar mode, drawer toggle, and notch dock placement before the window first paints.
    public func applyDevLayoutSnapshot(_ snapshot: DevSessionSnapshot) {
      if let restoredMode = CompanionMode(rawValue: snapshot.mode) {
        mode = restoredMode
      }
      minimal = snapshot.minimal
      showingFiles = snapshot.showingFiles
      if let savedSidebar = snapshot.sidebarWidth {
        setSidebarWidth(CGFloat(savedSidebar))
      }
      if let savedDrawer = snapshot.drawerWidth {
        setDrawerWidth(CGFloat(savedDrawer))
      }
      if let placement = snapshot.notchPlacement?.dockPlacement {
        keepNotch(at: placement)
      }
    }

    /// Whether the target's host/workspace/session inventory has arrived so `select(_:)` can succeed.
    public func isDevTargetReady(_ target: CompanionTarget) -> Bool {
      switch target {
      case .bot(let sourceID, let id, _):
        guard let host = source(sourceID), host.available, host.session.connectionStatus.isConnected else {
          return false
        }
        return host.session.bots.contains { $0.id == id && $0.hostId == "local" }
      case .project(let sourceID, let id):
        return snapshot.projects.contains { $0.id == .project(source: sourceID, id: id) }
      case .worktree(let sourceID, let key, let tab):
        guard let row = tree(sourceID, key), row.source.session.navigation.routeIssue(for: key) == nil else {
          return false
        }
        if tab != nil, target.isTerminal {
          return inventories[sourceID] != nil || row.source.session.outline.tabs[key] != nil
        }
        return true
      case .host(let id):
        return hosts.contains { $0.id == id }
      case .terminal:
        return instance(target) != nil
      }
    }

    /// Restores the previously active target and drawer pane once the backing source is connected.
    @discardableResult
    public func restoreDevTarget(_ snapshot: DevSessionSnapshot) async -> Bool {
      guard let target = snapshot.selection?.companionTarget else { return true }
      guard isDevTargetReady(target) else { return false }
      await select(target, sidebar: false)
      if snapshot.showingFiles {
        if !showingFiles { await toggleFiles() }
        if let paneName = snapshot.drawerPane, let pane = BotItemsStore.Pane(rawValue: paneName),
          drawerBot != nil, drawerPane != pane
        {
          await showDrawer(pane)
        }
      }
      return true
    }
  }
#endif
