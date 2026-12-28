import Darwin
import Foundation

/// Names are for the Ports panel. Reuse depends on the authenticated peer or the exact SSH destination.
struct PortDestination: Hashable, Sendable {
  enum Host: Hashable, Sendable {
    case local
    case paired(Data)
    case ssh(String)
  }

  let host: Host
  let port: UInt16

  @MainActor
  init(source: WorkspaceSource, alias: String?, port: UInt16) throws {
    self.port = port
    if let alias {
      guard source.isLocal, SSHHost.isSafeAlias(alias) else { throw PortIssue.unavailable }
      host = .ssh(alias)
    } else if source.isLocal {
      host = .local
    } else {
      guard let identity = source.session.remoteIdentity else { throw PortIssue.unavailable }
      host = .paired(identity)
    }
  }
}

enum LoopbackPort {
  /// SSH needs a concrete port in -L. The probe is only a suggestion. The actual listener must
  /// still prove ownership before we publish a mapping or let a browser connect.
  static func available(_ preferred: UInt16) throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw PortIssue.unavailable }
    defer { Darwin.close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    address.sin_port = preferred.bigEndian
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    try withUnsafeMutablePointer(to: &address) { pointer in
      try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
        guard Darwin.bind(fd, socketAddress, size) == 0, getsockname(fd, socketAddress, &size) == 0
        else { throw PortIssue.inUse }
      }
    }
    return UInt16(bigEndian: address.sin_port)
  }
}
