import Darwin
import Foundation
import OrcaProtocol
import SQLite3

/// Electron's listPortForwards is IPC-only. Read the authoritative saved routes without
/// starting a tunnel, claiming an SSH connection, or invoking renderer code.
struct OrcaProfileReader: Sendable {
  let root: URL

  struct Routes: Sendable {
    var ssh: [JSONValue]?
    var paired: [String: JSONValue]?
  }

  struct Environment: Decodable, Sendable {
    struct Endpoint: Decodable {
      let id: String?
      let publicKeyB64: String?
      var endpoint: String? = nil
    }
    let id: String
    let name: String
    let endpoints: [Endpoint]?
    let preferredEndpointId: String?
    var createdAt: Double? = nil
    var pairingRevision: Double? = nil
    var connectionDependency: String? = nil
    var tunnel: Tunnel? = nil
    var staleLink = false

    enum CodingKeys: CodingKey {
      case id, name, endpoints, preferredEndpointId, createdAt, pairingRevision, connectionDependency
    }

    struct Tunnel: Sendable {
      let target: String
      let generation: Int
    }

    // An Orca sidecar link is only meaningful for this exact pairing revision. A
    // restarted runtime ID, a hostname or a loopback listener cannot prove ownership.
    mutating func bind(_ entry: JSONValue) {
      tunnel = nil
      staleLink = entry["orcadDeployment"] != nil || entry["sshAccess"] != nil
      guard let createdAt, let preferredEndpointId else { return }
      func matches(_ row: JSONValue?) -> Bool {
        row?["createdAt"]?.doubleValue == createdAt
          && row?["pairingRevision"]?.doubleValue == (pairingRevision ?? createdAt)
          && row?["preferredEndpointId"]?.stringValue == preferredEndpointId
      }
      let pending = !matches(entry["binding"]) && matches(entry["pendingBinding"])
      guard matches(entry["binding"]) || pending, entry["pendingSshAccessOperation"] == nil,
        let link = entry["orcadDeployment"] ?? entry["sshAccess"],
        let target = link["sshTargetId"]?.stringValue, !target.isEmpty,
        let generation = link["sshTargetGeneration"]?.intValue, generation > 0,
        let remote = link["remotePort"]?.intValue, (1...65535).contains(remote),
        let local = link["localPort"]?.intValue, (1...65535).contains(local)
      else { return }
      let address: String?
      if let access = entry["sshAccess"] {
        guard entry["orcadDeployment"] == nil,
          let new = access["endpointId"]?.stringValue, !new.isEmpty,
          access["endpoint"]?["id"]?.stringValue == new,
          let prior = access["previousPreferredEndpointId"]?.stringValue, prior != new,
          endpoints?.contains(where: { $0.id == prior }) == true
        else { return }
        address = access["endpoint"]?["endpoint"]?.stringValue
      } else {
        guard connectionDependency == "ssh-tunnel" else { return }
        address = endpoints?.first(where: { $0.id == preferredEndpointId })?.endpoint
      }
      guard let address, let parts = URLComponents(string: address),
        ["ws", "wss"].contains(parts.scheme?.lowercased()),
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(parts.host?.lowercased()),
        let port = parts.port, (1...65535).contains(port),
        port == local || (pending && entry["orcadDeployment"] != nil)
      else { return }
      tunnel = Tunnel(target: target, generation: generation)
      staleLink = false
    }

    var identity: Data? {
      let endpoint = endpoints?.first(where: { $0.id == preferredEndpointId }) ?? endpoints?.first
      guard let key = endpoint?.publicKeyB64, !key.isEmpty else { return nil }
      return RegisteredRuntime.fingerprint(key)
    }

    var fingerprint: String? {
      identity?.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
  }

  struct Registry: Decodable {
    var environments: [Environment]
    let partial: Bool

    init(environments: [Environment]) {
      self.environments = environments
      partial = false
    }

    enum CodingKeys: CodingKey { case environments }
    init(from decoder: any Decoder) throws {
      var values = try decoder.container(keyedBy: CodingKeys.self).nestedUnkeyedContainer(
        forKey: .environments)
      var result: [Environment] = []
      var skipped = false
      while !values.isAtEnd {
        let record = try values.superDecoder()
        guard let host = try? Environment(from: record),
          !host.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !host.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          skipped = true
          continue
        }
        result.append(host)
      }
      environments = result
      partial = skipped
    }
  }
  private struct Index: Decodable { let activeProfileId: String }
  private struct Legacy: Decodable {
    let sshTargets: [JSONValue]?
    let pairedPortForwards: [String: JSONValue]?

    enum CodingKeys: CodingKey { case sshTargets, pairedPortForwards }
    init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      sshTargets =
        values.contains(.sshTargets) ? try? values.decode([JSONValue].self, forKey: .sshTargets) : []
      pairedPortForwards =
        values.contains(.pairedPortForwards)
        ? try? values.decode([String: JSONValue].self, forKey: .pairedPortForwards) : [:]
    }
  }

  func environments() throws -> Registry {
    let url = root.appendingPathComponent("orca-environments.json")
    do {
      let registry = try JSONDecoder().decode(Registry.self, from: Data(contentsOf: url))
      let sidecar = root.appendingPathComponent("orca-environment-sidecar.json")
      guard let size = try? sidecar.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        size <= 1_048_576, let raw = try? JSONValue.decode(from: Data(contentsOf: sidecar)),
        raw["version"]?.intValue == 1, let entries = raw["entries"]?.objectValue
      else { return registry }
      var linked = registry
      for index in linked.environments.indices {
        let id = linked.environments[index].id
        if let entry = entries[id] { linked.environments[index].bind(entry) }
      }
      return linked
    } catch CocoaError.fileReadNoSuchFile {
      return Registry(environments: [])
    }
  }

  func routes() throws -> Routes {
    var dir = root
    let indexURL = root.appendingPathComponent("orca-profile-index.json")
    if FileManager.default.fileExists(atPath: indexURL.path) {
      let id = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL)).activeProfileId
      guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\0") else {
        throw OrcaRpcError.invalidResponse
      }
      dir = root.appendingPathComponent("profiles", isDirectory: true).appendingPathComponent(id)
    }
    let db = dir.appendingPathComponent("profile-state.db")
    let marker = db.appendingPathExtension("authority")
    if FileManager.default.fileExists(atPath: marker.path) {
      let authority = try String(contentsOf: marker, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard authority == "sqlite" else { throw OrcaRpcError.invalidResponse }
      return try readSQLite(db)
    }
    if FileManager.default.fileExists(atPath: db.path) { return try readSQLite(db) }
    let legacy = try JSONDecoder().decode(
      Legacy.self, from: Data(contentsOf: dir.appendingPathComponent("orca-data.json"))
    )
    return Routes(ssh: legacy.sshTargets, paired: legacy.pairedPortForwards)
  }

  private func readSQLite(_ url: URL) throws -> Routes {
    // Apple SQLite cannot open a quiescent WAL database read-only when the writer has
    // already removed its sidecars. Only read the base file in that exact situation.
    let wal = url.path + "-wal"
    if FileManager.default.fileExists(atPath: wal) { return try query(url.path) }
    let before = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileResourceIdentifierKey])
    let snapshot = try query(url.absoluteString + "?immutable=1", uri: true)
    let check = URL(fileURLWithPath: url.path)
    let after = try check.resourceValues(forKeys: [.contentModificationDateKey, .fileResourceIdentifierKey])
    guard !FileManager.default.fileExists(atPath: wal),
      before.contentModificationDate == after.contentModificationDate,
      before.fileResourceIdentifier?.isEqual(after.fileResourceIdentifier) == true
    else { return try query(url.path) }
    return snapshot
  }

  private func query(_ path: String, uri: Bool = false) throws -> Routes {
    var handle: OpaquePointer?
    defer { if let handle { sqlite3_close(handle) } }
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | (uri ? SQLITE_OPEN_URI : 0)
    guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK,
      let handle
    else { throw OrcaRpcError.invalidResponse }

    sqlite3_busy_timeout(handle, 250)
    var statement: OpaquePointer?
    let sql = """
      SELECT domain,payload FROM profile_state_documents
      WHERE domain IN ('sshTargets','pairedPortForwards')
      """
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw OrcaRpcError.invalidResponse
    }
    defer { sqlite3_finalize(statement) }
    var routes = Routes(ssh: [], paired: [:])
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW:
        guard let key = sqlite3_column_text(statement, 0) else { throw OrcaRpcError.invalidResponse }
        let count = Int(sqlite3_column_bytes(statement, 1))
        guard count > 0, count <= 16_777_216, let bytes = sqlite3_column_blob(statement, 1) else {
          if String(cString: key) == "sshTargets" { routes.ssh = nil } else { routes.paired = nil }
          continue
        }
        let data = Data(bytes: bytes, count: count)
        if String(cString: key) == "sshTargets" {
          routes.ssh = try? JSONValue.decode(from: data).arrayValue
        } else {
          routes.paired = try? JSONValue.decode(from: data).objectValue
        }
      case SQLITE_DONE: return routes
      default: throw OrcaRpcError.invalidResponse
      }
    }
  }
}

/// Inspect the owning process (Orca or a Forcas SSH child), without connecting to the service.
enum LoopbackListeners {
  static func ports(pid: Int) -> Set<Int>? {
    guard let pid = Int32(exactly: pid), pid > 0 else { return nil }
    let stride = MemoryLayout<proc_fdinfo>.stride
    let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard bytes > 0, bytes < 32_000_000 else { return nil }
    var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 32)
    let used = descriptors.withUnsafeMutableBytes { buffer in
      proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
    }
    guard used > 0, Int(used) < descriptors.count * stride else { return nil }
    var ports = Set<Int>()
    for entry in descriptors.prefix(Int(used) / stride) where entry.proc_fdtype == PROX_FDTYPE_SOCKET {
      var info = socket_fdinfo()
      let size = Int32(MemoryLayout<socket_fdinfo>.size)
      guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else {
        if errno == EPERM || errno == EACCES { return nil }
        continue
      }
      let socket = info.psi
      guard socket.soi_family == AF_INET, socket.soi_kind == SOCKINFO_TCP,
        socket.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
      else { continue }
      let endpoint = socket.soi_proto.pri_tcp.tcpsi_ini
      guard endpoint.insi_laddr.ina_46.i46a_addr4.s_addr == INADDR_LOOPBACK.bigEndian else { continue }
      ports.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: endpoint.insi_lport))))
    }
    return ports
  }
}
