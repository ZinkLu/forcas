import Foundation
import OSLog
import os

public enum DiagnosticLogLevel: String, Sendable, Equatable {
  case debug = "DEBUG"
  case info = "INFO"
  case warning = "WARN"
  case error = "ERROR"
}

public struct DiagnosticLogEntry: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let timestamp: Date
  public let level: DiagnosticLogLevel
  public let category: String
  public let message: String

  public init(
    id: UUID = UUID(),
    timestamp: Date = Date(),
    level: DiagnosticLogLevel,
    category: String,
    message: String
  ) {
    self.id = id
    self.timestamp = timestamp
    self.level = level
    self.category = category
    self.message = message
  }

  public var formattedLine: String {
    let ts = Self.formatTimestamp(timestamp)
    return "[\(ts)] [\(level.rawValue)] [\(category)] \(message)"
  }

  private static func formatTimestamp(_ date: Date) -> String {
    date.ISO8601Format(.iso8601(timeZone: .current, includingFractionalSeconds: true))
  }
}

/// Thread-safe bounded ring buffer capturing recent non-secret diagnostic events
/// alongside OSLog output so users can inspect or copy diagnostics from Settings.
public final class DiagnosticLogBuffer: Sendable {
  public let capacity: Int
  private let entries: OSAllocatedUnfairLock<[DiagnosticLogEntry]>

  public init(capacity: Int = 250) {
    self.capacity = max(1, capacity)
    self.entries = OSAllocatedUnfairLock(initialState: [])
  }

  public func append(_ entry: DiagnosticLogEntry) {
    entries.withLock { state in
      state.append(entry)
      if state.count > capacity {
        state.removeFirst(state.count - capacity)
      }
    }
  }

  public func snapshot() -> [DiagnosticLogEntry] {
    entries.withLock { $0 }
  }

  public func clear() {
    entries.withLock { $0.removeAll() }
  }

  public func exportReport(connectionSummary: String) -> String {
    let lines = snapshot().map(\.formattedLine)
    var header = [
      "Forcas Diagnostics Report",
      "Version: \(AppVersion.displayString) (build \(AppVersion.buildNumber))",
      "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
      "Connection: \(connectionSummary)",
      "Entries: \(lines.count)",
      String(repeating: "-", count: 60)
    ]
    header.append(contentsOf: lines)
    return header.joined(separator: "\n")
  }
}

public struct CategoryLogger: Sendable {
  private let logger: Logger
  private let category: String
  private let buffer: DiagnosticLogBuffer

  public init(subsystem: String, category: String, buffer: DiagnosticLogBuffer) {
    self.logger = Logger(subsystem: subsystem, category: category)
    self.category = category
    self.buffer = buffer
  }

  public func debug(_ message: String) {
    logger.debug("\(message, privacy: .public)")
    buffer.append(DiagnosticLogEntry(level: .debug, category: category, message: message))
  }

  public func info(_ message: String) {
    logger.info("\(message, privacy: .public)")
    buffer.append(DiagnosticLogEntry(level: .info, category: category, message: message))
  }

  public func notice(_ message: String) {
    logger.notice("\(message, privacy: .public)")
    buffer.append(DiagnosticLogEntry(level: .info, category: category, message: message))
  }

  public func warning(_ message: String) {
    logger.warning("\(message, privacy: .public)")
    buffer.append(DiagnosticLogEntry(level: .warning, category: category, message: message))
  }

  public func error(_ message: String) {
    logger.error("\(message, privacy: .public)")
    buffer.append(DiagnosticLogEntry(level: .error, category: category, message: message))
  }
}

public enum AppLogger {
  public static let subsystem = "ai.forcas.app"
  public static let buffer = DiagnosticLogBuffer(capacity: 250)

  public static let app = CategoryLogger(subsystem: subsystem, category: "app", buffer: buffer)
  public static let store = CategoryLogger(subsystem: subsystem, category: "store", buffer: buffer)
  public static let chat = CategoryLogger(subsystem: subsystem, category: "chat", buffer: buffer)
  public static let transport = CategoryLogger(
    subsystem: subsystem,
    category: "transport",
    buffer: buffer
  )
  public static let credentials = CategoryLogger(
    subsystem: subsystem,
    category: "credentials",
    buffer: buffer
  )
  public static let process = CategoryLogger(
    subsystem: subsystem,
    category: "process",
    buffer: buffer
  )
}
