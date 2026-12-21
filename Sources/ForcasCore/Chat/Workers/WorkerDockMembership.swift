import OrcaProtocol

/// Hosts predating currentOnly return archival records. Match Orca's four newest
/// failures and schedule one wake when a retained failure or unverified agent ages out.
struct WorkerDockMembership {
  let identities: [WorkerDockIdentity]
  let nextExpiry: Double?

  init(_ snapshot: WorkerDockSnapshot, now: Double) {
    guard !snapshot.currentOnly else {
      identities = snapshot.identities
      nextExpiry = nil
      return
    }
    let hour = 3_600_000.0
    var kept = Set<String>()
    var failures: [(id: String, expiry: Double)] = []
    var expiry: Double?
    for item in snapshot.identities {
      switch item.state {
      case .saving: continue
      case .failed, .unexpected:
        guard let time = item.changedAt, item.settlement != nil, time + 4 * hour > now else { continue }
        failures.append((item.id, time + 4 * hour))
      case .unavailable:
        if let time = item.changedAt {
          let until = time + 24 * hour
          guard until > now else { continue }
          expiry = min(expiry ?? until, until)
        }
        kept.insert(item.id)
      default: kept.insert(item.id)
      }
    }
    for item in failures.sorted(by: { $0.expiry > $1.expiry }).prefix(4) {
      kept.insert(item.id)
      expiry = min(expiry ?? item.expiry, item.expiry)
    }
    identities = snapshot.identities.filter { kept.contains($0.id) }
    nextExpiry = expiry
  }
}
