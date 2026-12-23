import AppKit
import Combine
import ForcasCore
import SwiftUI

/// What macOS lets an app know about the menu bar. Nothing here is kept: it changes with the space, with a
/// full screen app and with System Settings.
@MainActor
enum MenuBar {
  static let macOS = ProcessInfo.processInfo.operatingSystemVersion.majorVersion

  static func state(on display: DisplayGeometry) -> MenuBarState {
    // The global preference is not documented. Without it the menu bar counts as shown.
    let hides = UserDefaults.standard.bool(forKey: "_HIHideMenuBar")
    let isFullScreen = NSApplication.shared.currentSystemPresentationOptions.contains(.fullScreen)
    return MenuBarState(
      on: display, isShown: NSMenu.menuBarVisible() && !hides && !isFullScreen, macOS: macOS,
      reducesTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
  }
}

/// The wallpaper decides whether the words in the menu bar are light or dark. An empty item in it is told.
@MainActor
final class MenuBarInk {
  var onChange: () -> Void = {}
  private(set) var scheme: ColorScheme?
  private var item: NSStatusItem?
  private var observer: AnyCancellable?

  /// Only a notch in the menu bar needs the item.
  func follow(_ isNeeded: Bool) {
    guard isNeeded != (item != nil) else { return }
    guard isNeeded else {
      observer = nil
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      scheme = nil
      return
    }
    let next = NSStatusBar.system.statusItem(withLength: 0)
    item = next
    observer = next.button?.publisher(for: \.effectiveAppearance).sink { [weak self] appearance in
      self?.read(appearance)
    }
  }

  private func read(_ appearance: NSAppearance) {
    let match = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
    let next: ColorScheme = match == .darkAqua || match == .vibrantDark ? .dark : .light
    guard next != scheme else { return }
    scheme = next
    onChange()
  }
}

extension NSScreen {
  var displayGeometry: DisplayGeometry {
    .init(
      id: stableID, frame: frame, visible: visibleFrame, scale: backingScaleFactor,
      safeTop: safeAreaInsets.top, leftArea: auxiliaryTopLeftArea, rightArea: auxiliaryTopRightArea)
  }

  /// The number of a display changes with a restart. This does not.
  private var stableID: String {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let number = deviceDescription[key] as? CGDirectDisplayID,
      let id = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
    else { return "" }
    return CFUUIDCreateString(nil, id) as String
  }
}

extension NSWindow.Level {
  static let aboveMenuBar = Self(rawValue: NSWindow.Level.statusBar.rawValue + 1)

  /// Only the hardware-notch host overlaps the physical camera housing above the Menu Bar.
  /// Menu Bar and edge capsules sit below `visibleFrame.maxY` as floating Liquid Glass pills so
  /// they stay above app windows without ever conflicting with Menu Bar icons or system dropdowns.
  static func notch(on host: DockHost) -> Self {
    switch host {
    case .hardware: .aboveMenuBar
    case .menuBar, .glass: .floating
    }
  }
}
