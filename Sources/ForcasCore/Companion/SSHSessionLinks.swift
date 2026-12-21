import CryptoKit
import Foundation
import OrcaProtocol

/// An OSC title, a host label or a recycled pane handle cannot establish an SSH destination.
/// Only remember local commands started by Forcas. Restore them for the same live PTY instance.
@MainActor
final class SSHSessionLinks {
  private struct Link: Codable, Equatable {
    let process: String
    let alias: String
  }
  private let preferences: any PreferencesStoring
  private let key = "companion.sshInstances"
  private var saved: [Link] = []

  init(_ preferences: any PreferencesStoring) {
    self.preferences = preferences
    var seen = Set<String>()
    saved = (preferences.stringArray(forKey: key) ?? []).prefix(256).compactMap { record in
      guard record.utf8.count <= 1024,
        let item = try? JSONDecoder().decode(Link.self, from: Data(record.utf8)),
        SSHHost.isSafeAlias(item.alias), seen.insert(item.process).inserted
      else { return nil }
      return item
    }
  }

  private static func identity(_ tty: OrcaTerminal, runtime: String?) -> String? {
    guard tty.workspace == .floating, tty.connected, let runtime, !runtime.isEmpty, let pty = tty.ptyID,
      let instance = tty.incarnation
    else { return nil }
    let components = [runtime, tty.id, pty, instance, tty.tabID ?? "", tty.leafID ?? ""]
    let material = components.map { "\($0.utf8.count):\($0)" }.joined()
    return Data(SHA256.hash(data: Data(material.utf8))).base64EncodedString()
  }

  func record(_ tty: OrcaTerminal, runtime: String?, alias: String) {
    guard SSHHost.isSafeAlias(alias), let process = Self.identity(tty, runtime: runtime) else { return }
    saved.removeAll { $0.process == process }
    saved.insert(.init(process: process, alias: alias), at: 0)
    if saved.count > 256 { saved.removeLast(saved.count - 256) }
    persist()
  }

  func forget(_ tty: OrcaTerminal, runtime: String?) {
    guard let process = Self.identity(tty, runtime: runtime),
      let index = saved.firstIndex(where: { $0.process == process })
    else { return }
    saved.remove(at: index)
    persist()
  }

  /// Call only on complete, successful responses from the local runtime. Never prune on
  /// network errors, partial inventories or a remote connection.
  func restore(_ inventory: [OrcaTerminal], runtime: String?) -> [String: String] {
    guard let runtime, !runtime.isEmpty, !saved.isEmpty else { return [:] }
    var aliases: [String: String] = [:]
    var active = Set<String>()
    for tty in inventory {
      guard let process = Self.identity(tty, runtime: runtime),
        let link = saved.first(where: { $0.process == process })
      else { continue }
      active.insert(process)
      aliases[tty.id] = link.alias
    }
    if saved.count != active.count {
      saved.removeAll { !active.contains($0.process) }
      persist()
    }
    return aliases
  }

  private func persist() {
    let rows = saved.compactMap { item -> String? in
      guard let bytes = try? JSONEncoder().encode(item) else { return nil }
      return String(decoding: bytes, as: UTF8.self)
    }
    preferences.save(rows, key: key)
  }
}
