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
      Task { [weak self] in
        guard let self, self.isRunning, !Task.isCancelled else { return }
        await loadInitialDirectory()
      },
      Task { [weak self] in
        while !Task.isCancelled {
          let visible = isVisible()
          let interval = visible ? cfg.outlineVisible : cfg.outlineHidden
          let tolerance = Self.boundedTolerance(
            for: interval, preferred: visible ? .seconds(2) : .seconds(6))
          do {
            try await Task.sleep(for: interval, tolerance: tolerance)
          } catch { return }
          guard let self, self.isRunning, !Task.isCancelled else { return }
          if isVisible() { await refreshOutlines() }
        }
      },
      Task { [weak self] in
        while !Task.isCancelled {
          let visible = isVisible()
          let fast = visible && isFastTerminalMode()
          let interval =
            fast ? cfg.terminalFast : (visible ? cfg.terminalVisible : cfg.terminalHidden)
          let preferred: Duration =
            fast ? .milliseconds(500) : (visible ? .milliseconds(1_500) : .seconds(5))
          do {
            try await Task.sleep(
              for: interval,
              tolerance: Self.boundedTolerance(for: interval, preferred: preferred))
          } catch { return }
          guard let self, self.isRunning, !Task.isCancelled else { return }
          if isVisible() { await refreshTerminals() }
        }
      },
      Task { [weak self] in
        while !Task.isCancelled {
          do {
            try await Task.sleep(
              for: cfg.subscriptions,
              tolerance: Self.boundedTolerance(for: cfg.subscriptions, preferred: .seconds(20)))
          } catch { return }
          guard let self, self.isRunning, !Task.isCancelled else { return }
          if shouldRefreshSubscriptions() {
            await refreshSubscriptions()
          }
        }
      }
    ]
  }

  private static func boundedTolerance(for interval: Duration, preferred: Duration) -> Duration {
    min(preferred, interval / 4)
  }

  public func stop() {
    isRunning = false
    for task in tasks { task.cancel() }
    tasks.removeAll()
  }
}
