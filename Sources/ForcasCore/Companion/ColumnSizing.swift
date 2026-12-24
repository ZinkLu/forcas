import CoreGraphics
import Foundation

/// Width bounds, auto-collapse thresholds, and dynamic column resolution for the main window's
/// resizable left sidebar and right drawer.
public enum CompanionColumnSizing {
  /// Collapsed minimal rail width.
  public static let rail: CGFloat = 36
  /// Minimum comfortable reading width reserved for the center chat/terminal/document pane.
  public static let centerMin: CGFloat = 360

  /// Left sidebar default, resizable range, and over-narrow auto-collapse threshold.
  public static let sidebarDefault: CGFloat = 240
  public static let sidebarMin: CGFloat = 180
  public static let sidebarMax: CGFloat = 360
  public static let sidebarCollapseThreshold: CGFloat = 136

  /// Right drawer default, resizable range, and over-narrow auto-collapse threshold.
  public static let drawerDefault: CGFloat = 208
  public static let drawerMin: CGFloat = 200
  public static let drawerMax: CGFloat = 560
  public static let drawerCollapseThreshold: CGFloat = 156

  /// Half-width of the invisible drag hot zone centered on each column seam (8 pt total).
  public static let dividerHitHalfWidth: CGFloat = 4

  public static let sidebarWidthKey = "companion.sidebarWidth"
  public static let drawerWidthKey = "companion.drawerWidth"

  public enum DividerSide: Equatable, Sendable {
    case left
    case right
  }

  public struct Resolved: Equatable, Sendable {
    public let leading: CGFloat
    public let drawer: CGFloat
    /// Width at which `StandardSidebar` lays out its content (frozen during rail transitions).
    public let expandedSidebar: CGFloat
    /// Width at which `RightDrawer` lays out its content (frozen during drawer transitions).
    public let expandedDrawer: CGFloat
    public let center: CGFloat
  }

  public struct DragResult: Equatable, Sendable {
    /// Live column width displayed during drag (never narrower than the readable minimum).
    public let width: CGFloat
    /// Progress from 0 at `minWidth` to 1 at `collapseThreshold` for subtle visual anticipation.
    public let collapseProgress: CGFloat
    /// True once the pointer crosses the collapse threshold.
    public let shouldCollapse: Bool
  }

  public static func clampSidebar(_ value: CGFloat) -> CGFloat {
    guard value.isFinite else { return sidebarDefault }
    return min(sidebarMax, max(sidebarMin, value.rounded()))
  }

  public static func clampDrawer(_ value: CGFloat) -> CGFloat {
    guard value.isFinite else { return drawerDefault }
    return min(drawerMax, max(drawerMin, value.rounded()))
  }

  /// Resolves live column widths for `totalWidth` without mutating the caller's saved preferences.
  /// Always keeps at least `centerMin` for the center column whenever the window width permits.
  public static func resolve(
    totalWidth: CGFloat, minimal: Bool, files: Bool,
    preferredSidebar: CGFloat = sidebarDefault,
    preferredDrawer: CGFloat = drawerDefault
  ) -> Resolved {
    let wantedSidebar = clampSidebar(preferredSidebar)
    let wantedDrawer = clampDrawer(preferredDrawer)
    let total = max(0, totalWidth)

    if minimal && !files {
      let leading = min(rail, total)
      return Resolved(
        leading: leading, drawer: 0,
        expandedSidebar: wantedSidebar, expandedDrawer: wantedDrawer,
        center: max(0, total - leading))
    }

    if minimal && files {
      let leading = min(rail, total)
      let maxDrawer = max(0, total - leading - centerMin)
      let drawer: CGFloat
      if maxDrawer >= drawerMin {
        drawer = min(wantedDrawer, maxDrawer).rounded(.down)
      } else {
        drawer = min(wantedDrawer, max(0, total - leading)).rounded(.down)
      }
      return Resolved(
        leading: leading, drawer: drawer,
        expandedSidebar: wantedSidebar, expandedDrawer: max(drawerMin, drawer),
        center: max(0, total - leading - drawer))
    }

    if !minimal && !files {
      let maxSidebar = max(0, total - centerMin)
      let leading: CGFloat
      if maxSidebar >= sidebarMin {
        leading = min(wantedSidebar, maxSidebar).rounded(.down)
      } else {
        leading = min(wantedSidebar, max(rail, maxSidebar)).rounded(.down)
      }
      return Resolved(
        leading: leading, drawer: 0,
        expandedSidebar: max(sidebarMin, leading), expandedDrawer: wantedDrawer,
        center: max(0, total - leading))
    }

    let budget = max(0, total - centerMin)
    let leading: CGFloat
    let drawer: CGFloat
    if wantedSidebar + wantedDrawer <= budget {
      leading = wantedSidebar
      drawer = wantedDrawer
    } else if budget >= sidebarMin + drawerMin {
      let sidebarExcess = max(0, wantedSidebar - sidebarMin)
      let drawerExcess = max(0, wantedDrawer - drawerMin)
      let totalExcess = sidebarExcess + drawerExcess
      let availableExcess = budget - (sidebarMin + drawerMin)
      if totalExcess > 0 {
        let scale = availableExcess / totalExcess
        leading = (sidebarMin + sidebarExcess * scale).rounded(.down)
        drawer = min(wantedDrawer, max(drawerMin, budget - leading)).rounded(.down)
      } else {
        leading = sidebarMin
        drawer = drawerMin
      }
    } else {
      let combinedMin = sidebarMin + drawerMin
      let ratio = combinedMin > 0 ? budget / combinedMin : 0
      leading = max(0, (sidebarMin * ratio).rounded(.down))
      drawer = max(0, (budget - leading).rounded(.down))
    }
    return Resolved(
      leading: leading, drawer: drawer,
      expandedSidebar: max(sidebarMin, leading), expandedDrawer: max(drawerMin, drawer),
      center: max(0, total - leading - drawer))
  }

  /// Computes the live column width and collapse state for a single pointer sample during a drag.
  public static func drag(
    side: DividerSide, rawWidth: CGFloat, initialWidth: CGFloat,
    totalWidth: CGFloat, otherWidth: CGFloat
  ) -> DragResult {
    let minWidth: CGFloat
    let maxCap: CGFloat
    let threshold: CGFloat
    switch side {
    case .left:
      minWidth = sidebarMin
      maxCap = sidebarMax
      threshold = sidebarCollapseThreshold
    case .right:
      minWidth = drawerMin
      maxCap = drawerMax
      threshold = drawerCollapseThreshold
    }
    let floorWidth = min(minWidth, max(0, initialWidth))
    let available = (totalWidth - otherWidth - centerMin).rounded(.down)
    let dynamicMax = min(maxCap, max(floorWidth, available))
    if rawWidth <= threshold {
      return DragResult(width: minWidth, collapseProgress: 1, shouldCollapse: true)
    }
    if rawWidth < minWidth {
      let span = max(1, minWidth - threshold)
      let progress = min(1, max(0, (minWidth - rawWidth) / span))
      return DragResult(
        width: min(dynamicMax, max(floorWidth, minWidth)), collapseProgress: progress, shouldCollapse: false)
    }
    let clamped = min(dynamicMax, max(floorWidth, rawWidth))
    return DragResult(width: clamped, collapseProgress: 0, shouldCollapse: false)
  }
}
