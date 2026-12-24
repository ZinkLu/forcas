import Foundation
import Observation
import OrcaProtocol

/// How each Agent was started last on each host. The next form begins with it.
@MainActor
final class LaunchMemory {
  struct Use: Codable, Equatable {
    let host: String
    let agent: String
    let surface: AgentSurface
    /// Nil was left to the host.
    var model: String?
    /// The model's name, until the host has listed its models.
    var label: String?
    var effort: String?
  }

  private static let key = "companion.launches"
  private static let limit = 128
  private let preferences: any PreferencesStoring
  /// The newest first.
  private var uses: [Use] = []

  init(_ preferences: any PreferencesStoring) {
    self.preferences = preferences
    for record in (preferences.stringArray(forKey: Self.key) ?? []).prefix(Self.limit)
    where record.utf8.count <= 1024 {
      guard let use = try? JSONDecoder().decode(Use.self, from: Data(record.utf8)),
        last(of: use.agent, on: use.host) == nil
      else { continue }
      uses.append(use)
    }
  }

  func last(on host: String) -> Use? { uses.first { $0.host == host } }

  func last(of agent: String, on host: String) -> Use? {
    uses.first { $0.host == host && $0.agent == agent }
  }

  func record(_ use: Use) {
    uses.removeAll { $0.host == use.host && $0.agent == use.agent }
    uses = Array(([use] + uses).prefix(Self.limit))
    let rows = uses.compactMap { try? String(decoding: JSONEncoder().encode($0), as: UTF8.self) }
    preferences.save(rows, key: Self.key)
  }
}

/// The last answers about Agents and models. A form shows them at once and asks again behind them.
@MainActor
@Observable
final class LaunchCache {
  struct Known<Value> {
    let value: Value
    let connection: UUID
    /// The model whose efforts were asked for.
    var model: String?
    private let at = ContinuousClock.now

    init(_ value: Value, on connection: UUID, model: String? = nil) {
      self.value = value
      self.connection = connection
      self.model = model
    }

    /// Panels open and close within seconds, and a host's own check of its Agents can take ten.
    func isFresh(on connection: UUID) -> Bool {
      self.connection == connection && at.duration(to: .now) < .seconds(15)
    }
  }

  struct Repository: Hashable {
    let host: String
    let id: String?
  }

  struct Agent: Hashable {
    let host: String
    let id: String
  }

  var agents: [Repository: Known<LaunchAgents>] = [:]
  var models: [Agent: Known<OrcaModelCatalog>] = [:]
}
