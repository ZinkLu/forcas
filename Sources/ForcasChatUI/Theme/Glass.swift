import SwiftUI

/// Resolved light and dark Elyx color tokens shared by chat surfaces and their embedding client.
public struct Glass: Sendable {
  public let dark: Bool
  public init(_ scheme: ColorScheme) { dark = scheme == .dark }

  public func ink(_ light: UInt32, _ night: UInt32, _ alpha: Double = 1, _ opacity: Double? = nil) -> Color {
    let rgb = dark ? night : light
    return Color(
      .sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255, opacity: dark ? opacity ?? alpha : alpha)
  }
  public var primary: Color { ink(0x14161A, 0xF5F7FB) }
  public var secondary: Color { ink(0x525866, 0xA1A8B7) }
  public var tertiary: Color { ink(0x868D9C, 0x717888) }
  public var disabled: Color { ink(0xB3B9C5, 0x494F5C) }
  public var agent: Color { ink(0x585F6E, 0xB9C0CE) }
  public var accent: Color { ink(0x15171D, 0xF5F7FB) }
  public var inverted: Color { ink(0xFFFFFF, 0x111318) }
  public var amber: Color { ink(0xE07B00, 0xFF9F0A) }
  var needsYouSoft: Color { amber.opacity(dark ? 0.15 : 0.095) }
  var needsYouBorder: Color { amber.opacity(dark ? 0.34 : 0.22) }
  var sheetShadow: Color { ink(0x0F172A, 0x000000, 0.05, 0.30) }
  public var warning: Color { ink(0xD3780F, 0xF5A12A, 0.82, 0.85) }
  public var error: Color { ink(0xDC2626, 0xF87171) }
  public var errorSoft: Color { ink(0xDC2626, 0xF87171, 0.085, 0.14) }
  public var added: Color { ink(0x15803D, 0x4ADE80) }
  public var deleted: Color { ink(0xB91C1C, 0xFCA5A5) }
  public var addedBackground: Color { ink(0x16A34A, 0x22C55E, 0.10, 0.14) }
  public var deletedBackground: Color { ink(0xDC2626, 0xF87171, 0.09, 0.14) }
  public var shell: Color { ink(0xECF0F6, 0x1B1D23) }
  public var rim: Color { ink(0xC9D3E2, 0xFFFFFF, 0.64, 0.11) }
  public var sheet: Color { ink(0xFFFFFF, 0x13151A, 0.94, 1) }
  public var sheetEdge: Color { ink(0xD5DCE6, 0xFFFFFF, 0.62, 0.08) }
  public var sheetSubtle: Color { ink(0xF5F7FB, 0x1C1F26) }
  public var card: Color { sheetSubtle }
  public var code: Color { ink(0xF3F5F9, 0x101216) }
  public var hover: Color { ink(0x0F172A, 0xFFFFFF, 0.045, 0.055) }
  public var selected: Color { ink(0xFFFFFF, 0xFFFFFF, 0.84, 0.12) }
  public var overlay: Color { ink(0xFCFDFE, 0x1E2128, 0.965) }
  public var scrim: Color { ink(0x0F172A, 0, 0.2, 0.52) }
  public var pill: Color { ink(0xFBFCFF, 0x1C1E25, 0.82, 0.84) }
  public var track: Color { ink(0x0F172E, 0xFFFFFF, 0.065) }
  public var thumb: Color { Color.white.opacity(dark ? 0.14 : 0.96) }
  public var hairline: Color { ink(0x0F172A, 0xFFFFFF, 0.04, 0.045) }
  public var subtle: Color { ink(0x0F172A, 0xFFFFFF, 0.055, 0.065) }
  public var strong: Color { ink(0x0F172A, 0xFFFFFF, 0.105, 0.12) }
  public var focus: Color { ink(0x15171D, 0xFFFFFF, 0.14, 0.24) }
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
  @Environment(\.isEnabled) private var enabled
  public init() {}
  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Rectangle())
      .scaleEffect(configuration.isPressed ? 0.96 : 1)
      .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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

public struct ActivityDot: View {
  @Environment(\.pauseActivityAnimation) private var paused
  public let mark: ActivityMark
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  public init(_ mark: ActivityMark) { self.mark = mark }

  public var body: some View {
    let colors = Glass(scheme)
    ZStack {
      switch mark {
      case .idle: Color.clear
      case .unread: Circle().fill(colors.secondary).frame(width: 4.5, height: 4.5)
      case .needsYou: Circle().fill(colors.amber).frame(width: 6, height: 6)
      case .working:
        let ring = Circle().strokeBorder(colors.amber, lineWidth: 2).frame(width: 8, height: 8)
        if reduce || paused {
          ring
        } else {
          ring.phaseAnimator([false, true]) { content, dim in
            content.scaleEffect(dim ? 0.88 : 1).opacity(dim ? 0.35 : 1)
          } animation: { _ in
            .easeInOut(duration: 1.5)
          }
        }
      }
    }.frame(width: 12, height: 12).accessibilityHidden(true)
  }
}
