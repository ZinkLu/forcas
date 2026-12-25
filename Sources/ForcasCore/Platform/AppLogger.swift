import OSLog

public struct CategoryLogger: Sendable {
  private let logger: Logger

  public init(subsystem: String, category: String) {
    self.logger = Logger(subsystem: subsystem, category: category)
  }

  public func info(_ message: String) {
    logger.info("\(message, privacy: .public)")
  }

  public func notice(_ message: String) {
    logger.notice("\(message, privacy: .public)")
  }

  public func warning(_ message: String) {
    logger.warning("\(message, privacy: .public)")
  }

  public func error(_ message: String) {
    logger.error("\(message, privacy: .public)")
  }
}

public enum AppLogger {
  public static let subsystem = "ai.forcas.app"

  public static let app = CategoryLogger(subsystem: subsystem, category: "app")
  public static let store = CategoryLogger(subsystem: subsystem, category: "store")
  public static let chat = CategoryLogger(subsystem: subsystem, category: "chat")
  public static let transport = CategoryLogger(subsystem: subsystem, category: "transport")
  public static let credentials = CategoryLogger(subsystem: subsystem, category: "credentials")
  public static let process = CategoryLogger(subsystem: subsystem, category: "process")
}
