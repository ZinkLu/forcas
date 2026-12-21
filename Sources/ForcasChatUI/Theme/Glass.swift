import SwiftUI

/// Resolved light and dark Elyx color tokens shared by chat surfaces and their embedding client.
public struct Glass: Sendable {
  public let dark: Bool
  public let increased: Bool
  public init(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) {
    dark = scheme == .dark
    increased = contrast == .increased
  }

  public func ink(_ light: UInt32, _ night: UInt32, _ alpha: Double = 1, _ opacity: Double? = nil) -> Color {
    let rgb = dark ? night : light
    return Color(
      .sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255, opacity: dark ? opacity ?? alpha : alpha)
  }
  public var primary: Color { ink(0x14161A, 0xF5F7FB) }
  public var secondary: Color { increased ? primary : ink(0x525866, 0xA1A8B7) }
  public var tertiary: Color { increased ? ink(0x465064, 0xC2C8D5) : ink(0x868D9C, 0x717888) }
  public var disabled: Color { ink(0xB3B9C5, 0x494F5C) }
  public var agent: Color { ink(0x585F6E, 0xB9C0CE) }
  public var accent: Color { ink(0x15171D, 0xF5F7FB) }
  public var inverted: Color { ink(0xFFFFFF, 0x111318) }
  public var amber: Color { ink(0xE07B00, 0xFF9F0A) }
  var needsYouSoft: Color { amber.opacity(dark ? 0.15 : 0.095) }
  var needsYouBorder: Color { increased ? amber : amber.opacity(dark ? 0.34 : 0.22) }
  var sheetShadow: Color { ink(0x0F172A, 0x000000, 0.05, 0.30) }
  public var warning: Color { ink(0xD3780F, 0xF5A12A, 0.82, 0.85) }
  public var error: Color { ink(0xDC2626, 0xF87171) }
  public var errorSoft: Color { ink(0xDC2626, 0xF87171, 0.085, 0.14) }
  public var added: Color { ink(0x15803D, 0x4ADE80) }
  public var deleted: Color { ink(0xB91C1C, 0xFCA5A5) }
  public var addedBackground: Color { ink(0x16A34A, 0x22C55E, 0.10, 0.14) }
  public var deletedBackground: Color { ink(0xDC2626, 0xF87171, 0.09, 0.14) }
  public var shell: Color { ink(0xECF0F6, 0x1B1D23) }
  public var rim: Color { ink(0xFFFFFF, 0xFFFFFF, 0.92, 0.18) }
  public var sheet: Color { ink(0xFFFFFF, 0x13151A, 0.94, 1) }
  public var sheetEdge: Color { ink(0xD5DCE6, 0xFFFFFF, 0.62, 0.08) }
  public var sheetSubtle: Color { ink(0xF5F7FB, 0x1C1F26) }
  public var card: Color { sheetSubtle }
  public var code: Color { ink(0xF3F5F9, 0x101216) }
  public var hover: Color { ink(0x0F172A, 0xFFFFFF, 0.045, 0.055) }
  public var selected: Color { ink(0xFFFFFF, 0xF2F7FF, increased ? 1 : 0.69, increased ? 0.24 : 0.115) }
  public var lens: Color { ink(0xE6EDFA, 0xD4E3FF, 0.53, 0.09) }
  public var raised: Color { ink(0xFFFFFF, 0xF0F5FF, 0.67, 0.11) }
  public var inkButton: Color { ink(0x12141C, 0xF5F7FC, 0.94) }
  public var groupInset: Color { ink(0x293B5E, 0x000308, 0.045, 0.16) }
  public var sheetHover: Color { ink(0xEFF2F8, 0x232730) }
  public var glassEdge: Color { increased ? strong : ink(0x1C2B4A, 0xFFFFFF, 0.11, 0.13) }
  var panelShadow: Color { ink(0x0F172A, 0, 0.14, 0.48) }
  public var overlay: Color { ink(0xFCFDFE, 0x1E2128, 0.84, 0.88) }
  public var scrim: Color { ink(0x0F172A, 0, 0.2, 0.52) }
  public var pill: Color { ink(0xFBFCFF, 0x1C1E25, 0.82, 0.84) }
  public var track: Color { ink(0x0F172E, 0xFFFFFF, 0.065) }
  public var thumb: Color { ink(0xFFFFFF, 0xF2F7FF, 0.76, 0.15) }
  public var hairline: Color { ink(0x0F172A, 0xFFFFFF, 0.04, 0.045) }
  public var subtle: Color { increased ? strong : ink(0x0F172A, 0xFFFFFF, 0.055, 0.065) }
  public var strong: Color { increased ? primary.opacity(0.45) : ink(0x0F172A, 0xFFFFFF, 0.105, 0.12) }
  public var focus: Color { increased ? primary : ink(0x15171D, 0xFFFFFF, 0.14, 0.24) }
  public var quota: Color { ink(0x0F172A, 0xFFFFFF, 0.07, 0.09) }
  public func rail(_ index: Int, line: Bool = false) -> Color {
    let opacity = line ? 0.2 : 0.52
    switch index % 3 {
    case 0: return ink(0x6E72A8, 0x9498C8, opacity)
    case 1: return ink(0x3C8494, 0x60ACBA, opacity)
    default: return ink(0x916996, 0xB68DBD, opacity)
    }
  }
}

public struct GlassButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.isEnabled) private var enabled
  public init() {}
  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Rectangle())
      .scaleEffect(!reduce && configuration.isPressed ? 0.96 : 1)
      .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
      .animation(reduce ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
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

  func glassControl() -> some View {
    buttonStyle(GlassButtonStyle()).focusEffectDisabled()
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
        let ring = Circle().strokeBorder(colors.amber, lineWidth: 2).frame(
          width: mark.diameter, height: mark.diameter)
        if reduce || paused {
          ring
        } else {
          ring.phaseAnimator([false, true]) { content, dim in
            content.scaleEffect(dim ? 0.88 : 1).opacity(dim ? 0.35 : 1)
          } animation: { _ in
            .easeInOut(duration: 0.75)
          }
        }
      }
    }.frame(width: Self.slot, height: Self.slot).accessibilityHidden(true)
  }
}

public extension Font {
  /// Proportional SF Pro text with tabular figures, including mixed status strings.
  static func chat(_ size: CGFloat, medium: Bool = false) -> Font {
    .system(size: size, weight: medium ? .medium : .regular).monospacedDigit()
  }
  static func chatMono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}
