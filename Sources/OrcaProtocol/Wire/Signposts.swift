import Foundation
import OSLog

/// Centralized Points of Interest instrumentation for Forcas.
/// Never include user content, file paths, session titles, tokens, or RPC parameters in signposts.
public enum ForcasSignposts {
  public static let signposter = OSSignposter(
    subsystem: "ai.forcas.app",
    category: .pointsOfInterest
  )

  public struct Interval: Sendable {
    let name: StaticString
    let state: OSSignpostIntervalState

    fileprivate init(name: StaticString, state: OSSignpostIntervalState) {
      self.name = name
      self.state = state
    }
  }

  public static func begin(_ name: StaticString) -> Interval {
    let id = signposter.makeSignpostID()
    let state = signposter.beginInterval(name, id: id)
    return Interval(name: name, state: state)
  }

  public static func beginRPC(method: String) -> Interval {
    let id = signposter.makeSignpostID()
    let state = signposter.beginInterval("rpc.call", id: id, "\(method, privacy: .public)")
    return Interval(name: "rpc.call", state: state)
  }

  public static func end(_ interval: Interval) {
    signposter.endInterval(interval.name, interval.state)
  }

  @inline(__always)
  public static func measure<T>(_ name: StaticString, body: () throws -> T) rethrows -> T {
    let interval = begin(name)
    defer { end(interval) }
    return try body()
  }

  @inline(__always)
  public static func measureAsync<T>(
    _ name: StaticString,
    isolation: isolated (any Actor)? = #isolation,
    body: () async throws -> T
  ) async rethrows -> T {
    let interval = begin(name)
    defer { end(interval) }
    return try await body()
  }
}
