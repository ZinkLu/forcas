import Carbon.HIToolbox
import Foundation

/// Register only Option-Space. No event tap, keyboard monitoring or Accessibility grant.
@MainActor
final class GlobalHotKey {
  private var registration: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private let action: () -> Void
  private nonisolated static let signature: OSType = 0x4652_4353
  init(action: @escaping () -> Void) { self.action = action }

  func install() -> Bool {
    if registration != nil { return true }
    var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, opaque in
        guard let opaque, let event else { return OSStatus(eventNotHandledErr) }
        var received = EventHotKeyID()
        let result = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &received)
        guard result == noErr, received.signature == GlobalHotKey.signature, received.id == 1 else {
          return OSStatus(eventNotHandledErr)
        }
        MainActor.assumeIsolated { Unmanaged<GlobalHotKey>.fromOpaque(opaque).takeUnretainedValue().action() }
        return noErr
      }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    guard status == noErr else { return false }
    let id = EventHotKeyID(signature: Self.signature, id: 1)
    let registered = RegisterEventHotKey(
      UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &registration)
    guard registered == noErr else {
      invalidate()
      return false
    }
    return true
  }

  func invalidate() {
    if let registration { UnregisterEventHotKey(registration) }
    if let handler { RemoveEventHandler(handler) }
    registration = nil
    handler = nil
  }
}
