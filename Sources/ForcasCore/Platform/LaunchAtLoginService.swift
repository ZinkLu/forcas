import Foundation
import ServiceManagement

public enum LaunchAtLoginState: Equatable, Sendable {
  case enabled
  case disabled
  case requiresApproval
  case unavailable

  public var isEnabled: Bool {
    self == .enabled
  }

  public var statusLabel: String {
    switch self {
    case .enabled: return "Enabled"
    case .disabled: return "Off"
    case .requiresApproval: return "Approve in System Settings"
    case .unavailable: return "Requires .app bundle"
    }
  }
}

public protocol LaunchAtLoginControlling: Sendable {
  var isSupportedBundle: Bool { get }
  func currentState() -> LaunchAtLoginState
  func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginState
}

public struct SystemLaunchAtLoginService: LaunchAtLoginControlling {
  public init() {}

  public var isSupportedBundle: Bool {
    Bundle.main.bundleURL.pathExtension == "app"
  }

  public func currentState() -> LaunchAtLoginState {
    guard isSupportedBundle else { return .unavailable }
    switch SMAppService.mainApp.status {
    case .enabled:
      return .enabled
    case .requiresApproval:
      return .requiresApproval
    case .notRegistered, .notFound:
      return .disabled
    @unknown default:
      return .disabled
    }
  }

  public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginState {
    guard isSupportedBundle else { return .unavailable }
    if enabled {
      try SMAppService.mainApp.register()
      AppLogger.app.info("Registered Forcas for Launch at Login")
    } else {
      try SMAppService.mainApp.unregister()
      AppLogger.app.info("Unregistered Forcas from Launch at Login")
    }
    return currentState()
  }
}
