import Combine
import Foundation
import OrcaProtocol

public struct PortMapping: Identifiable, Equatable, Sendable {
  public let id: String
  public let host: String
  public let local: UInt16
  public let remote: UInt16
  public let managed: Bool
  public var endpoint: String { "127.0.0.1:\(local)" }
  public var target: String { "\(host):\(remote)" }
  public var url: URL? { URL(string: "http://\(endpoint)/") }

  public init(id: String, host: String, local: UInt16, remote: UInt16, managed: Bool) {
    self.id = id
    self.host = host
    self.local = local
    self.remote = remote
    self.managed = managed
  }

  public static func port(_ input: String) -> UInt16? {
    let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = clean.hasPrefix(":") ? clean.dropFirst() : clean[...]
    guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let port = UInt16(digits),
      port != 0
    else { return nil }
    return port
  }
}

@MainActor
public final class PortForwardCenter: ObservableObject {
  @Published public private(set) var active: [PortMapping] = []
  @Published public private(set) var starting = false
  @Published public var issue: String?
  private var owned: [String: PortMapping] = [:]
  private var listeners: [String: LoopbackTunnel] = [:]
  private var ssh: [String: Process] = [:]
  private let inventory: PortOverview
  private var observation: AnyCancellable?
  private var ticket = UUID()

  public init(_ inventory: PortOverview) {
    self.inventory = inventory
    observation = inventory.$snapshot.sink { [weak self] snapshot in self?.merge(snapshot) }
  }

  private func merge(_ snapshot: PortSnapshot?) {
    var result = Array(owned.values)
    for server in snapshot?.servers ?? [] {
      for row in server.forwards where row.state == .listening {
        guard let local = UInt16(exactly: row.localPort), let remote = UInt16(exactly: row.remotePort),
          !result.contains(where: { $0.local == local })
        else { continue }
        let id = "orca:\(server.id):\(local)"
        result.append(.init(id: id, host: server.name, local: local, remote: remote, managed: false))
      }
    }
    result.sort { $0.local < $1.local }
    if result != active { active = result }
  }

  public func refresh() async { await inventory.refreshIfStale() }

  public func add(host: CompanionHost, local: UInt16, remote: UInt16, directory: WorkspaceDirectory) async {
    guard !starting, local > 0, remote > 0 else {
      issue = PortIssue.invalidPort.localizedDescription
      return
    }
    guard !active.contains(where: { $0.local == local }) else {
      issue = PortIssue.inUse.localizedDescription
      return
    }
    guard let source = directory.sources.first(where: { $0.id == host.source }) else {
      issue = PortIssue.unavailable.localizedDescription
      return
    }
    let key = UUID().uuidString
    let current = UUID()
    ticket = current
    starting = true
    issue = nil
    defer { if ticket == current { starting = false } }
    let failure: @Sendable () -> Void = { [weak self] in Task { @MainActor in await self?.failed(key) } }
    do {
      if let alias = host.sshAlias {
        guard source.isLocal, SSHHost.isSafeAlias(alias) else { throw PortIssue.unavailable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
          "-N", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ExitOnForwardFailure=yes",
          "-o", "ControlMaster=no", "-o", "PermitLocalCommand=no", "-S", "none",
          "-L", "127.0.0.1:\(local):127.0.0.1:\(remote)", "--", alias
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in failure() }
        try process.run()
        ssh[key] = process
        try await Task.sleep(for: .milliseconds(400))
        guard process.isRunning else { throw PortIssue.unavailable }
      } else {
        guard host.executionHost == "local" else { throw PortIssue.unavailable }
        let paired = source.isLocal ? nil : source.session.portTunnel(onFailure: failure)
        if !source.isLocal, paired == nil { throw PortIssue.unavailable }
        let listener = LoopbackTunnel(local: local, remote: remote, paired: paired, onFailure: failure)
        listeners[key] = listener
        try await paired?.start()
        try await listener.start()
        guard listeners[key] === listener else { throw PortIssue.disconnected }
      }
      guard !Task.isCancelled, ticket == current else { throw CancellationError() }
      owned[key] = .init(id: key, host: host.title, local: local, remote: remote, managed: true)
      merge(inventory.snapshot)
    } catch {
      await close(key)
      if current == ticket, !Task.isCancelled {
        issue = (error as? PortIssue ?? .unavailable).localizedDescription
      }
    }
  }

  private func failed(_ key: String) async {
    guard owned[key] != nil || listeners[key] != nil || ssh[key] != nil else { return }
    await close(key)
    issue = PortIssue.disconnected.localizedDescription
  }

  public func close(_ id: String) async {
    owned[id] = nil
    if let process = ssh.removeValue(forKey: id), process.isRunning { process.terminate() }
    let listener = listeners.removeValue(forKey: id)
    merge(inventory.snapshot)
    await listener?.stop()
  }

  public func toggle(_ rule: PortMapping, host: CompanionHost, directory: WorkspaceDirectory) async {
    guard rule.managed else { return }
    if owned[rule.id] != nil {
      await close(rule.id)
    } else {
      await add(host: host, local: rule.local, remote: rule.remote, directory: directory)
    }
  }

  public func stop() {
    ticket = UUID()
    starting = false
    for process in ssh.values where process.isRunning { process.terminate() }
    ssh.removeAll()
    for listener in listeners.values { Task { await listener.stop() } }
    listeners.removeAll()
    owned.removeAll()
    merge(inventory.snapshot)
  }
}
