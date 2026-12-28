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
  private var owned: [String: (destination: PortDestination, mapping: PortMapping)] = [:]
  private var pending: [PortDestination: (port: UInt16, task: Task<PortMapping, any Error>)] = [:]
  var startupTimeout: Duration = .seconds(15)
  var makePaired: (ForcasStore, @escaping @Sendable () -> Void) -> PairedPortTunnel? = {
    $0.portTunnel(onFailure: $1)
  }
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
    var result = owned.values.map(\.mapping)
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
    let current = ticket
    starting = true
    issue = nil
    defer { if ticket == current { starting = false } }
    do {
      guard host.executionHost == "local" else { throw PortIssue.unavailable }
      let destination = try PortDestination(source: source, alias: host.sshAlias, port: remote)
      guard pending[destination] == nil else { throw PortIssue.inUse }
      _ = try await start(destination, on: source, title: host.title, local: local)
    } catch {
      if current == ticket, !Task.isCancelled {
        issue = (error as? PortIssue ?? .unavailable).localizedDescription
      }
    }
  }

  /// Clicks join a launch already in progress, including one started in Ports. An external inventory
  /// row describes a saved route, but we cannot verify or control the lifetime of its listener.
  func forward(_ destination: PortDestination, on source: WorkspaceSource, title: String) async throws
    -> PortMapping
  {
    guard destination.host != .local else { throw PortIssue.unavailable }
    let current = ticket
    let epoch = source.session.connectionID
    do {
      return try await joinOrStart(destination, on: source, title: title)
    } catch PortIssue.inUse {
      // Another process may bind after the probe while the remote handshake is in progress.
      try Task.checkCancellation()
      guard ticket == current else { throw CancellationError() }
      guard source.session.connectionID == epoch, source.isReachable else { throw PortIssue.disconnected }
      return try await joinOrStart(destination, on: source, title: title)
    }
  }

  private func joinOrStart(
    _ destination: PortDestination, on source: WorkspaceSource, title: String
  ) async throws -> PortMapping {
    if let existing = owned.values.first(where: { $0.destination == destination }) {
      return existing.mapping
    }
    if let launch = pending[destination] { return try await launch.task.value }
    return try await start(destination, on: source, title: title, local: nil)
  }

  private func start(
    _ destination: PortDestination, on source: WorkspaceSource, title: String, local requested: UInt16?
  ) async throws -> PortMapping {
    try Task.checkCancellation()
    let local = try requested ?? choosePort(preferred: destination.port)
    guard !taken(local) else { throw PortIssue.inUse }
    let key = UUID().uuidString
    let current = ticket
    let epoch = source.session.connectionID
    let task = Task {
      defer { if current == ticket { pending[destination] = nil } }
      do {
        try await withThrowingTaskGroup(of: Void.self) { group in
          group.addTask { [startupTimeout] in
            try await Task.sleep(for: startupTimeout)
            throw PortIssue.timedOut
          }
          group.addTask {
            try await self.listen(key, destination: destination, on: source, epoch: epoch, local: local)
          }
          defer { group.cancelAll() }
          _ = try await group.next()
        }
        try Task.checkCancellation()
        guard source.session.connectionID == epoch, destination.host == .local || source.isReachable,
          listeners[key] != nil || ssh[key]?.isRunning == true
        else { throw PortIssue.disconnected }
        let mapping = PortMapping(id: key, host: title, local: local, remote: destination.port, managed: true)
        owned[key] = (destination, mapping)
        merge(inventory.snapshot)
        return mapping
      } catch {
        await close(key)
        throw error
      }
    }
    pending[destination] = (local, task)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func taken(_ port: UInt16) -> Bool {
    pending.values.contains { $0.port == port } || active.contains { $0.local == port }
  }

  private func choosePort(preferred: UInt16) throws -> UInt16 {
    if !taken(preferred), let port = try? LoopbackPort.available(preferred) { return port }
    for _ in 0..<8 {
      let port = try LoopbackPort.available(0)
      if !taken(port) { return port }
    }
    throw PortIssue.inUse
  }

  private func listen(
    _ key: String, destination: PortDestination, on source: WorkspaceSource, epoch: UUID, local: UInt16
  ) async throws {
    try Task.checkCancellation()
    guard source.session.connectionID == epoch else { throw PortIssue.disconnected }
    let remote = destination.port
    let failure: @Sendable () -> Void = { [weak self] in Task { @MainActor in await self?.failed(key) } }
    if case .ssh(let alias) = destination.host {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
      process.arguments = [
        "-N", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ExitOnForwardFailure=yes",
        "-o", "ControlMaster=no", "-o", "PermitLocalCommand=no", "-o", "ForkAfterAuthentication=no",
        "-S", "none",
        "-L", "127.0.0.1:\(local):127.0.0.1:\(remote)", "--", alias
      ]
      process.standardOutput = FileHandle.nullDevice
      process.standardInput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      process.terminationHandler = { _ in failure() }
      try process.run()
      ssh[key] = process
      while !Self.listens(process, on: local) {
        guard process.isRunning, ssh[key] === process else {
          if (try? LoopbackPort.available(local)) == nil { throw PortIssue.inUse }
          throw PortIssue.unavailable
        }
        try await Task.sleep(for: .milliseconds(80))
      }
    } else {
      let paired: PairedPortTunnel?
      if case .paired(let identity) = destination.host {
        guard source.session.remoteIdentity == identity, let tunnel = makePaired(source.session, failure)
        else { throw PortIssue.unavailable }
        paired = tunnel
      } else {
        paired = nil
      }
      let listener = LoopbackTunnel(local: local, remote: remote, paired: paired, onFailure: failure)
      listeners[key] = listener
      try await paired?.start()
      try await listener.start()
      guard listeners[key] === listener else { throw PortIssue.disconnected }
    }
  }

  private static func listens(_ process: Process, on port: UInt16) -> Bool {
    process.isRunning
      && LoopbackListeners.ports(pid: Int(process.processIdentifier))?.contains(Int(port)) == true
  }

  func isReady(_ mapping: PortMapping) async -> Bool {
    guard owned[mapping.id]?.mapping == mapping else { return false }
    if let process = ssh[mapping.id] { return Self.listens(process, on: mapping.local) }
    guard let listener = listeners[mapping.id], await listener.isReady() else { return false }
    return listeners[mapping.id] === listener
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
    for launch in pending.values { launch.task.cancel() }
    pending.removeAll()
    for process in ssh.values where process.isRunning { process.terminate() }
    ssh.removeAll()
    for listener in listeners.values { Task { await listener.stop() } }
    listeners.removeAll()
    owned.removeAll()
    merge(inventory.snapshot)
  }
}
