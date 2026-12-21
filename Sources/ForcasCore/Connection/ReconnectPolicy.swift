import Foundation

/// Capped exponential backoff with symmetric jitter for connection recovery.
public struct ReconnectBackoff: Sendable, Equatable {
  public let baseDelaySeconds: TimeInterval
  public let maxDelaySeconds: TimeInterval
  public let multiplier: Double
  public let jitterFraction: Double
  public private(set) var attempt: Int = 0

  public init(
    baseDelaySeconds: TimeInterval = 1.0,
    maxDelaySeconds: TimeInterval = 15.0,
    multiplier: Double = 2.0,
    jitterFraction: Double = 0.2
  ) {
    self.baseDelaySeconds = max(0.1, baseDelaySeconds)
    self.maxDelaySeconds = max(self.baseDelaySeconds, maxDelaySeconds)
    self.multiplier = max(1.0, multiplier)
    self.jitterFraction = min(max(jitterFraction, 0.0), 0.5)
  }

  /// Advances attempt counter and returns the next wait interval in seconds.
  /// `randomUnit` returns a value in `[0.0, 1.0]` (injectable for deterministic tests).
  public mutating func nextDelaySeconds(
    randomUnit: () -> Double = { Double.random(in: 0.0...1.0) }
  ) -> TimeInterval {
    let raw = baseDelaySeconds * pow(multiplier, Double(attempt))
    let capped = min(raw, maxDelaySeconds)
    attempt += 1
    guard jitterFraction > 0 else { return capped }
    let unit = min(max(randomUnit(), 0.0), 1.0)
    let jitterScale = 1.0 + ((unit * 2.0 - 1.0) * jitterFraction)
    return max(0.1, capped * jitterScale)
  }

  public mutating func reset() {
    attempt = 0
  }
}
