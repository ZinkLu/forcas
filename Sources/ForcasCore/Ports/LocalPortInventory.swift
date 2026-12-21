import Foundation
import OrcaProtocol

/// The registry belongs to the local desktop even when chat is paired to another machine.
public actor LocalPortInventory: PortInventoryReading {
  private let discoverer: any LocalRuntimeDiscovering
  private let factory: any OrcaTransportCreating

  public init(
    discoverer: any LocalRuntimeDiscovering = SystemLocalRuntimeDiscoverer(),
    factory: any OrcaTransportCreating = LiveOrcaTransportFactory()
  ) {
    self.discoverer = discoverer
    self.factory = factory
  }

  public func read() async -> PortSnapshot {
    await read(using: nil)
  }

  public func read(using session: LocalPortSession?) async -> PortSnapshot {
    let runtime = discoverer.discoverLocal()
    let paths = OrcaRuntimeMetadata.defaultUserDataPaths()
    let root =
      runtime?.userDataPath ?? paths.first(where: { FileManager.default.fileExists(atPath: $0.path) })
      ?? paths[0]
    let reader = OrcaProfileReader(root: root)
    let unix = Self.unixClient(runtime, factory: factory)
    let catalog = session?.runtimeID == runtime?.metadata.runtimeId ? session?.client ?? unix : unix
    async let status = loadSSH(runtime, client: unix)
    let routes = (try? reader.routes()) ?? .init()
    let environments = try? reader.environments()
    async let health = Self.pairedHealth(environments?.environments, client: catalog)
    let (running, summaries) = await status
    let paired = await health
    let listeners = running ? runtime.flatMap { LoopbackListeners.ports(pid: $0.metadata.pid) } : nil
    return Self.combine(
      running: running, summaries: summaries, routes: routes,
      environments: environments?.environments, listeners: listeners,
      partialRegistry: environments?.partial == true, pairedHealth: running ? paired : [:]
    )
  }

  private static func unixClient(_ runtime: DiscoveredLocalRuntime?, factory: any OrcaTransportCreating)
    -> (any OrcaUnaryRpcTransport)?
  {
    guard let meta = runtime?.metadata, let path = meta.unixSocketPath, let token = meta.authToken else {
      return nil
    }
    return factory.makeUnixClient(socketPath: path, authToken: token)
  }

  /// This RPC describes the desktop's last known host health. It never requests a
  /// worktree refresh, dials an environment, or pairs a device. Unix may return an empty catalog.
  private static func pairedHealth(
    _ environments: [OrcaProfileReader.Environment]?, client: (any OrcaUnaryRpcTransport)?
  ) async -> [String: PortServer.Connection]? {
    guard environments?.isEmpty == false, let client, !Task.isCancelled else { return [:] }
    let result = try? await client.call(method: "mobileRelay.hosts.list", timeoutSeconds: 3)
    guard let rows = result?["hosts"]?.arrayValue else { return nil }
    var statuses: [String: PortServer.Connection] = [:]
    for row in rows {
      guard let id = row["hostId"]?.stringValue, id.hasPrefix("runtime:") else { continue }
      let key = String(id.dropFirst("runtime:".count))
      let state = PortServer.Connection.paired(row)
      if let existing = statuses[key], existing != state {
        statuses[key] = .unknown
      } else {
        statuses[key] = state
      }
    }
    return statuses
  }

  private func loadSSH(_ runtime: DiscoveredLocalRuntime?, client: (any OrcaUnaryRpcTransport)?) async
    -> (Bool, [JSONValue]?)
  {
    guard let meta = runtime?.metadata, let client else { return (false, nil) }
    let result = try? await client.call(method: "ssh.listTargetSummaries", timeoutSeconds: 3)
    if let targets = result?["targets"]?.arrayValue { return (true, targets) }
    // A live PID alone is insufficient after a crash or a PID reuse. A failed
    // SSH query must not classify a dead runtime as online, or hide other hosts.
    guard !Task.isCancelled else { return (false, nil) }
    let status = try? await client.call(method: "status.get", params: ["probe": true], timeoutSeconds: 2)
    return (status?["runtimeId"]?.stringValue == meta.runtimeId, nil)
  }

  static func combine(
    running: Bool, summaries: [JSONValue]?, routes: OrcaProfileReader.Routes,
    environments: [OrcaProfileReader.Environment]?, listeners: Set<Int>?, partialRegistry: Bool = false,
    pairedHealth: [String: PortServer.Connection]? = [:]
  ) -> PortSnapshot {
    var issues: [String] = []
    var missingSources = routes.ssh == nil || routes.paired == nil || environments == nil || partialRegistry
    if summaries == nil { issues.append(running ? "SSH status unavailable" : "Local Orca offline") }
    if routes.ssh == nil { issues.append("Could not read SSH mappings") }
    if routes.paired == nil { issues.append("Could not read paired mappings") }
    if environments == nil { issues.append("Could not load paired servers") }
    if partialRegistry { issues.append("Some paired servers couldn’t be loaded") }
    if pairedHealth == nil { issues.append("Paired status unavailable") }
    if running && listeners == nil { issues.append("Listener status unavailable") }

    var sources = [
      PortSnapshot.Source(
        id: "local", name: "This Mac", kind: .local,
        connection: running ? .online : .offline, entries: []
      )
    ]
    let saved = Dictionary(
      (routes.ssh ?? []).compactMap { raw in raw["id"]?.stringValue.map { ($0, raw) } },
      uniquingKeysWith: { _, latest in latest }
    )
    // A successful runtime list is authoritative. Never resurrect a removed server from disk.
    var generations: [String: Int] = [:]
    for target in summaries ?? routes.ssh ?? [] {
      guard let id = target["id"]?.stringValue, !id.isEmpty else {
        missingSources = true
        issues.append("Invalid SSH target skipped")
        continue
      }
      let label = (target["label"]?.stringValue ?? saved[id]?["label"]?.stringValue)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let name = label.flatMap { $0.isEmpty ? nil : $0 } ?? "SSH server"
      let connection: PortServer.Connection =
        summaries != nil ? .ssh(target) : (running ? .failed : .unknown)
      let record = saved[id]
      let raw = record?["portForwards"]
      var issue: String?
      if record == nil || (raw != nil && raw?.arrayValue == nil) {
        issue = "Saved mappings unavailable"
      } else if let live = target["generation"]?.intValue, let disk = record?["generation"]?.intValue,
        live != disk
      {
        issue = "Server identity changed"
      }
      if let generation = target["generation"]?.intValue ?? record?["generation"]?.intValue,
        generation == record?["generation"]?.intValue || record == nil
      {
        generations[id] = generation
      }
      sources.append(
        .init(
          id: "ssh:\(id)", name: name, kind: .ssh, connection: connection,
          entries: issue == nil ? raw?.arrayValue ?? [] : [], issue: issue
        ))
    }
    for env in environments ?? [] {
      let record = routes.paired?[env.id]
      let matches = env.fingerprint != nil && record?["hostKeyFingerprint"]?.stringValue == env.fingerprint
      var issue: String?
      if routes.paired == nil || (record != nil && record?["forwards"]?.arrayValue == nil) {
        issue = "Saved mappings unavailable"
      } else if record != nil && !matches {
        issue = "Server identity changed"
      }
      let target = env.tunnel.flatMap { tunnel -> String? in
        guard generations[tunnel.target] == tunnel.generation else { return nil }
        return "ssh:" + tunnel.target
      }
      sources.append(
        .init(
          id: "environment:\(env.id)", name: env.name, kind: .environment,
          connection: pairedHealth?[env.id] ?? (pairedHealth == nil ? .failed : .unknown),
          entries: matches ? (record?["forwards"]?.arrayValue ?? []) : [], issue: issue,
          identity: env.identity, linkedSSH: target,
          linkConflict: env.staleLink || (env.tunnel != nil && target == nil)
        ))
    }
    return .merge(sources, listeners: listeners, issues: issues, missingMappingSources: missingSources)
  }
}
