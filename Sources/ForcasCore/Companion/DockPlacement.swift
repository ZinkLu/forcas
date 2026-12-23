import CoreGraphics
import Foundation

public enum DockEdge: String, CaseIterable, Sendable {
  case top, bottom, left, right

  /// The left and the right edge carry a column instead of a row.
  public var isVertical: Bool { self == .left || self == .right }
}

/// What the notch rests on. Each one has its own material and outline.
public enum DockHost: Equatable, Sendable {
  /// The camera housing of a MacBook.
  case hardware
  /// Docked beneath the macOS Menu Bar on displays without a notch or away from the camera housing.
  case menuBar
  /// A bare screen edge (left, right, bottom, or top when the Menu Bar is hidden).
  case glass(DockEdge)

  public var edge: DockEdge {
    if case .glass(let edge) = self { return edge }
    return .top
  }
}

public enum MenuBarState: Sendable, CaseIterable {
  case opaque
  /// There, but with nothing behind its words. From macOS 26 on this is how it comes.
  case clear
  /// Hidden by the person or by a full screen app.
  case hidden

  /// - Parameters:
  ///   - isShown: What the system says. Only a display with a housing needs it, because there the strip
  ///     beside the camera stays out of `visible` even without a menu bar.
  ///   - macOS: The major version.
  public init(
    on display: DisplayGeometry, isShown: Bool, macOS: Int, reducesTransparency: Bool
  ) {
    if display.barHeight == 0 || (display.notch != nil && !isShown) {
      self = .hidden
    } else {
      self = macOS < 26 || reducesTransparency ? .opaque : .clear
    }
  }
}

/// Where the person put the notch. The place along the edge is a ratio, so it still makes sense after the
/// resolution changed.
public struct DockPlacement: Equatable, Sendable {
  public var edge: DockEdge
  /// The middle of the notch, 0 to 1, from the left or from the top.
  public var position: Double
  /// The display's UUID, which outlasts a restart.
  public var display: String
  public var onHousing: Bool

  public init(edge: DockEdge, position: Double = 0.5, display: String, onHousing: Bool = false) {
    self.edge = edge
    self.position = min(1, max(0, position))
    self.display = display
    self.onHousing = onHousing && edge == .top
  }

  /// Before the person moved it: on the housing, or in the middle of the top edge.
  public static func first(on display: DisplayGeometry) -> Self {
    .init(edge: .top, display: display.id, onHousing: display.notch != nil)
  }

  public func host(on display: DisplayGeometry, bar: MenuBarState) -> DockHost {
    guard edge == .top else { return .glass(edge) }
    if onHousing, display.notch != nil { return .hardware }
    return bar != .hidden && display.barHeight > 0 ? .menuBar : .glass(.top)
  }

  /// While the display of this place is away, the same place on another one stands in for it. The stored
  /// value stays, so the notch goes back when the display does.
  public func resolved(on displays: [DisplayGeometry], main: DisplayGeometry) -> (
    display: DisplayGeometry, placement: DockPlacement
  ) {
    let screen = displays.first { $0.id == display } ?? main
    var next = self
    next.display = screen.id
    if onHousing, screen.notch == nil {
      next.onHousing = false
      next.position = 0.5
    }
    return (screen, next)
  }
}

public extension DockPlacement {
  static let key = "notch.place"

  /// Preferences hold lists of words, nothing nested.
  init?(stored words: [String]) {
    guard words.count == 4, let edge = DockEdge(rawValue: words[0]), let position = Double(words[1]),
      position.isFinite
    else { return nil }
    self.init(edge: edge, position: position, display: words[2], onHousing: words[3] == "housing")
  }

  var stored: [String] { [edge.rawValue, String(position), display, onHousing ? "housing" : "edge"] }
}
