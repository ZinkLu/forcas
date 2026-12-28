import SwiftUI

/// The names the views use for the design's colors. `DesignTokens.swift` holds the values and is
/// generated from `design/elyx`. Increase Contrast is not in the design, so it is decided here.
public struct Glass: Sendable {
  public let dark: Bool
  public let increased: Bool
  private var floor = 0.0
  public init(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) {
    dark = scheme == .dark
    increased = contrast == .increased
  }

  /// The same colors, at least this opaque. A surface needs that when there is no blur behind it.
  func atLeast(_ opacity: Double) -> Glass {
    var copy = self
    copy.floor = opacity
    return copy
  }

  public func ink(_ light: UInt32, _ night: UInt32, _ alpha: Double = 1, _ opacity: Double? = nil) -> Color {
    let rgb = dark ? night : light
    return Color(
      .sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255, opacity: max(floor, dark ? opacity ?? alpha : alpha))
  }

  public var primary: Color { inkPrimary }
  public var secondary: Color { increased ? primary : inkSecondary }
  public var tertiary: Color { increased ? ink(0x465064, 0xC2C8D5) : inkTertiary }
  public var disabled: Color { inkDisabled }
  public var agent: Color { inkAgentIcon }
  public var accent: Color { accentPrimary }
  public var inverted: Color { inkOnAccent }
  public var amber: Color { accentNeedsYou }
  var needsYouBorder: Color { increased ? amber : accentNeedsYouBorder }
  public var warning: Color { accentQuotaWarn }
  public var error: Color { accentError }
  public var errorSoft: Color { accentErrorSoft }
  /// `surface.shell` without its transparency.
  public var shell: Color { atLeast(1).surfaceShell }
  public var rim: Color { borderShellRim }
  public var sheet: Color { surfaceSheet }
  public var sheetEdge: Color { borderSheetEdge }
  public var sheetSubtle: Color { surfaceSheetSubtle }
  public var card: Color { surfaceSheetSubtle }
  public var code: Color { surfaceSheetCode }
  public var sheetHover: Color { surfaceSheetHover }
  public var hover: Color { surfaceShellHover }
  public var selected: Color {
    increased ? ink(0xFFFFFF, 0xF2F7FF, 1, 0.24) : surfaceShellSelected
  }
  public var lens: Color { surfaceLens }
  /// The fill of a chosen or highlighted row in a menu or on the sheet.
  public var active: Color { surfaceLensActive }
  public var raised: Color { surfaceLensRaised }
  public var inkButton: Color { surfaceLensTint }
  public var groupInset: Color { surfaceGroupInset }
  public var overlay: Color { surfacePopover }
  public var scrim: Color { surfaceScrim }
  public var pill: Color { surfacePillBg }
  /// The recess behind a segmented choice. It never marks a selection.
  public var track: Color { surfaceSegmentTrack }
  public var thumb: Color { surfaceSegmentThumb }
  public var hairline: Color { borderHairline }
  public var subtle: Color { increased ? strong : borderSubtle }
  public var strong: Color { increased ? primary.opacity(0.45) : borderStrong }
  public var glassEdge: Color { increased ? strong : borderGlassEdge }
  public var focus: Color { increased ? primary : accentPrimaryBorder }
  /// Selected segment highlight inside a native Liquid Glass capsule (readable in Clear and Tinted modes).
  public var glassSegmentSelected: Color {
    dark ? .white.opacity(increased ? 0.24 : 0.16) : .black.opacity(increased ? 0.16 : 0.085)
  }
  /// Subtle hover sheen inside a native Liquid Glass capsule.
  public var glassSegmentHover: Color {
    dark ? .white.opacity(increased ? 0.12 : 0.08) : .black.opacity(increased ? 0.08 : 0.045)
  }
  public var quota: Color { accentQuotaTrack }
  public var sheetShadow: Color { chromeShadowSheet }
  public var panelShadow: Color { chromeShadowPill }

  /// A worktree's color. `line` is the stronger one for its marker, which has to stand out at 2 pt.
  public func rail(_ index: Int, line: Bool = false) -> Color {
    switch index % 3 {
    case 0: line ? accentWtRail1Line : accentWtRail1
    case 1: line ? accentWtRail2Line : accentWtRail2
    default: line ? accentWtRail3Line : accentWtRail3
    }
  }
}

public struct GlassButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.isEnabled) private var enabled
  private let disabled: Double

  /// - Parameter disabled: How strong the label stays while the button is disabled.
  public init(disabled: Double = 0.45) { self.disabled = disabled }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Rectangle())
      .scaleEffect(!reduce && configuration.isPressed ? 0.96 : 1)
      .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : disabled)
      .animation(reduce ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

/// Button style for standalone Liquid Glass controls. On macOS 26+ `.liquid` tier, lets native
/// `.glassEffect(.regular.interactive())` drive press response without double-scaling or dimming.
public struct LiquidGlassButtonStyle: ButtonStyle {
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.isEnabled) private var enabled
  private let disabled: Double

  public init(disabled: Double = 0.45) { self.disabled = disabled }

  public func makeBody(configuration: Configuration) -> some View {
    let fallback = tier != .liquid
    configuration.label
      .scaleEffect(fallback && !reduce && configuration.isPressed ? 0.96 : 1)
      .opacity(enabled ? (fallback && configuration.isPressed ? 0.78 : 1) : disabled)
      .animation(fallback && !reduce ? .easeOut(duration: 0.12) : nil, value: configuration.isPressed)
  }
}

public extension View {
  func glassBox(_ color: Color, radius: CGFloat = 8, stroke: Color = .clear, width: CGFloat = 0.5)
    -> some View
  {
    let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return background(color, in: outline).overlay {
      outline.strokeBorder(stroke, lineWidth: width).allowsHitTesting(false)
    }
  }

  func glassControl(disabled: Double = 0.45) -> some View {
    buttonStyle(GlassButtonStyle(disabled: disabled)).focusEffectDisabled()
  }

  func liquidGlassControl(disabled: Double = 0.45) -> some View {
    buttonStyle(LiquidGlassButtonStyle(disabled: disabled)).focusEffectDisabled()
  }

  func glassInput(size: CGFloat = 12) -> some View {
    textFieldStyle(.plain).font(.system(size: size)).focusEffectDisabled().tint(.primary)
  }
}

public enum ActivityMark: String, Sendable, Equatable, Hashable {
  case idle, working, needsYou, unread
}

public extension EnvironmentValues {
  @Entry var pauseActivityAnimation = false
}

public extension ActivityMark {
  static var done: Self { .unread }
  var diameter: CGFloat {
    switch self {
    case .working: 8
    case .needsYou: 6
    case .unread: 4.5
    case .idle: 0
    }
  }
}

/// A fixed optical slot. Idle rows keep their text aligned with marked rows.
public struct ActivityDot: View {
  public static let slot: CGFloat = 12

  @Environment(\.pauseActivityAnimation) private var paused
  public let mark: ActivityMark
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  public init(_ mark: ActivityMark) { self.mark = mark }

  public var body: some View {
    let colors = glass
    ZStack {
      switch mark {
      case .idle: Circle().hidden()
      case .unread: Circle().fill(colors.secondary).frame(width: mark.diameter, height: mark.diameter)
      case .needsYou: Circle().fill(colors.amber).frame(width: mark.diameter, height: mark.diameter)
      case .working:
        if reduce || paused {
          Circle().strokeBorder(colors.amber, lineWidth: 2).frame(
            width: mark.diameter, height: mark.diameter)
        } else {
          WorkingRing(color: colors.amber, diameter: mark.diameter)
        }
      }
    }
    .frame(width: Self.slot, height: Self.slot)
    .geometryGroup()
    .accessibilityHidden(true)
  }
}

private struct WorkingRing: View {
  let color: Color
  let diameter: CGFloat
  @State private var dim = false

  var body: some View {
    Circle()
      .strokeBorder(color, lineWidth: 2)
      .frame(width: diameter, height: diameter)
      .scaleEffect(dim ? 0.88 : 1)
      .opacity(dim ? 0.35 : 1)
      .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: dim)
      .onAppear { dim = true }
  }
}

public extension Font {
  /// Proportional SF Pro text with tabular figures, including mixed status strings.
  static func chat(_ size: CGFloat, medium: Bool = false) -> Font {
    .system(size: size, weight: medium ? .medium : .regular).monospacedDigit()
  }
  static func chatMono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}
