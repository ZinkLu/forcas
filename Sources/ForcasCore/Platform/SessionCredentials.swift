import Foundation
import OrcaProtocol
import os

/// Pair for this process only, e.g. when viewing a disposable Orca profile.
public final class SessionCredentials: CredentialStoring {
  private let offer = OSAllocatedUnfairLock<OrcaPairingOffer?>(initialState: nil)
  public init() {}
  public func loadPairingOffer() -> OrcaPairingOffer? { offer.withLock { $0 } }
  public func savePairingOffer(_ offer: OrcaPairingOffer) throws { self.offer.withLock { $0 = offer } }
  public func clearPairingOffer() { offer.withLock { $0 = nil } }
}
