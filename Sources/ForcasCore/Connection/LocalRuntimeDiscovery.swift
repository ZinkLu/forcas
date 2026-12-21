import Foundation
import OrcaProtocol

public struct SystemLocalRuntimeDiscoverer: LocalRuntimeDiscovering {
  public init() {}

  public func discoverLocal() -> DiscoveredLocalRuntime? {
    OrcaRuntimeMetadata.discoverLocal()
  }
}
