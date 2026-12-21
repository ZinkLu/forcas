import Foundation

/// Coordinates visibility-gated background refresh loops for `CompanionStore`
/// with sleep tolerances so macOS can coalesce timer wakeups when collapsed.
@MainActor
public final class CompanionScheduler {
  public struct Intervals: Sendable, Equatable {
    public var outlineVisible: Duration = .seconds(12)
    public var outlineHidden: Duration = .seconds(45)
    public var terminalFast: Duration = .seconds(4)
    public var terminalVisible: Duration = .seconds(12)
    public var terminalHidden: Duration = .seconds(30)
    public var subscriptions: Duration = .seconds(180)

    public init() {}
  }

  private var tasks: [Task<Void, Never>] = []
  public private(set) var isRunning = false
  public let intervals: Intervals

  public init(intervals: Intervals = .init()) {
    self.intervals = intervals
  }

  public func start(
    isVisible: @escaping @MainActor () -> Bool,
    isFastTerminalMode: @escaping @MainActor () -> Bool,
    shouldRefreshSubscriptions: @escaping @MainActor () -> Bool,
    loadInitialDirectory: @escaping @MainActor () async -> Void,
    refreshOutlines: @escaping @MainActor () async -> Void,
    refreshTerminals: @escaping @MainActor () async -> Void,
    refreshSubscriptions: @escaping @MainActor () async -> Void
  ) {
    guard !isRunning else { return }
    isRunning = true
    let cfg = intervals
    tasks = [
      Task {
        await loadInitialDirectory()
      },
      Task {
        while !Task.isCancelled {
          let visible = isVisible()
          do {
            try await Task.sleep(
              for: visible ? cfg.outlineVisible : cfg.outlineHidden,
              tolerance: visible ? .seconds(2) : .seconds(6))
          } catch { return }
          if isVisible() { await refreshOutlines() }
        }
      },
      Task {
        while !Task.isCancelled {
          let visible = isVisible()
          let fast = visible && isFastTerminalMode()
          do {
            try await Task.sleep(
              for: fast ? cfg.terminalFast : (visible ? cfg.terminalVisible : cfg.terminalHidden),
              tolerance: fast ? .milliseconds(500) : (visible ? .milliseconds(1_500) : .seconds(5)))
          } catch { return }
          if isVisible() { await refreshTerminals() }
        }
      },
      Task {
        while !Task.isCancelled {
          do {
            try await Task.sleep(for: cfg.subscriptions, tolerance: .seconds(20))
          } catch { return }
          if shouldRefreshSubscriptions() {
            await refreshSubscriptions()
          }
        }
      }
    ]
  }

  public func stop() {
    isRunning = false
    for task in tasks { task.cancel() }
    tasks.removeAll()
  }
}
