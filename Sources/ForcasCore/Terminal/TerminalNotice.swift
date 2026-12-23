import OrcaProtocol

/// What there is to say about a terminal that does not simply run.
public enum TerminalNotice: Equatable, Sendable {
  case connecting
  /// The last frame stays while the connection comes back.
  case reconnecting
  case syncing
  case lost
  /// Its output goes on, or it ended when typing was refused.
  case readOnly(isLive: Bool)
  case exited
  /// Another process took its place.
  case changed

  public var message: String {
    switch self {
    case .connecting: "Connecting…"
    case .reconnecting: "Reconnecting…"
    case .syncing: "Syncing snapshot…"
    case .lost: "Connection lost"
    case .readOnly: "Read-only"
    case .exited: "Process exited"
    case .changed: "Session changed"
    }
  }

  /// What that means for the frame below it.
  public var reason: String? {
    switch self {
    case .reconnecting, .syncing: "Input paused"
    case .readOnly(let isLive): isLive ? "Live output" : "Previous output only"
    case .exited: "History only"
    case .connecting, .lost, .changed: nil
    }
  }

  /// It can be over in a moment.
  public var isBrief: Bool {
    switch self {
    case .connecting, .reconnecting, .syncing: true
    case .lost, .readOnly, .exited, .changed: false
    }
  }
}

extension TerminalSession {
  /// What is behind the text. A program can change it, so this is not always the palette's.
  public var background: TerminalColor {
    (screen ?? finalFrame)?.background ?? TerminalColor(palette.background)
  }

  public var notice: TerminalNotice? {
    if syncingSnapshot { return .syncing }
    // Without a frame there is nothing to go on with, so offer to try again at once.
    if reconnecting { return screen == nil ? .lost : .reconnecting }
    switch issue {
    case .ended: return .exited
    case .mismatch: return .changed
    case .readOnly: return .readOnly(isLive: false)
    case .noStream, .overloaded, .timedOut, .unavailable: return .lost
    case nil: break
    }
    if isConnecting { return .connecting }
    if selection?.writable == false { return .readOnly(isLive: true) }
    return listError == nil ? nil : .lost
  }
}
