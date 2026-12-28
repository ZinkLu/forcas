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
    var control: UUID?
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

  /// - Parameter withPane: As earlier versions saved it. A terminal can lose its pane and run on, so the
  ///   pane is no part of the name any more.
  private static func identity(_ tty: OrcaTerminal, runtime: String?, withPane: Bool = false) -> String? {
    guard tty.workspace == .floating, tty.connected, let runtime, !runtime.isEmpty, let pty = tty.ptyID,
      let instance = tty.incarnation
    else { return nil }
    let pane = withPane ? [tty.tabID ?? "", tty.leafID ?? ""] : []
    let material = ([runtime, tty.id, pty, instance] + pane).map { "\($0.utf8.count):\($0)" }.joined()
    return Data(SHA256.hash(data: Data(material.utf8))).base64EncodedString()
  }

  func record(_ tty: OrcaTerminal, runtime: String?, alias: String, control: TerminalSSHControl? = nil) {
    guard SSHHost.isSafeAlias(alias), let process = Self.identity(tty, runtime: runtime) else { return }
    saved.removeAll { $0.process == process }
    saved.insert(.init(process: process, alias: alias, control: control?.id), at: 0)
    if saved.count > 256 { saved.removeLast(saved.count - 256) }
    persist()
  }

  func control(for tty: OrcaTerminal, runtime: String?) -> TerminalSSHControl? {
    guard let process = Self.identity(tty, runtime: runtime),
      let id = saved.first(where: { $0.process == process })?.control
    else { return nil }
    return TerminalSSHControl(id: id)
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
    var active: [String: Link] = [:]
    for tty in inventory {
      guard let process = Self.identity(tty, runtime: runtime) else { continue }
      let names = [process, Self.identity(tty, runtime: runtime, withPane: true)]
      guard let link = saved.first(where: { names.contains($0.process) }) else { continue }
      active[link.process] = .init(process: process, alias: link.alias, control: link.control)
      aliases[tty.id] = link.alias
    }
    let kept = saved.compactMap { active[$0.process] }
    if kept != saved {
      saved = kept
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
