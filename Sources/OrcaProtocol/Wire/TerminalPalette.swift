import Foundation

/// One colour of a terminal, in sRGB.
public struct TerminalTint: Hashable, Sendable {
  public let red: UInt8
  public let green: UInt8
  public let blue: UInt8
  /// 255 when solid. Only a selection or a see-through background uses less.
  public let alpha: UInt8

  public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  init(_ hex: UInt32, alpha: UInt8 = 255) {
    self.init(
      red: UInt8(hex >> 16 & 0xFF), green: UInt8(hex >> 8 & 0xFF), blue: UInt8(hex & 0xFF), alpha: alpha)
  }

  /// Reads `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(…)` and `rgba(…)`. A host sends all of them.
  public init?(css text: String?) {
    guard let text = text?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
    if text.hasPrefix("#") {
      let digits = Array(text.dropFirst())
      let full = digits.count == 3 ? digits.flatMap { [$0, $0] } : digits
      let bytes = stride(from: 0, to: full.count - 1, by: 2).compactMap {
        UInt8(String(full[$0...$0 + 1]), radix: 16)
      }
      guard full.count == 6 || full.count == 8, bytes.count * 2 == full.count,
        full.allSatisfy(\.isHexDigit)
      else { return nil }
      self.init(red: bytes[0], green: bytes[1], blue: bytes[2], alpha: bytes.count == 4 ? bytes[3] : 255)
      return
    }
    guard text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), text.hasSuffix(")") else { return nil }
    let parts = text[text.index(after: open)...].dropLast().split { ", /".contains($0) }
    let values = parts.compactMap { part in
      part.hasSuffix("%") ? Double(part.dropLast()).map { $0 / 100 } : Double(part)
    }
    guard (3...4).contains(parts.count), values.count == parts.count, values.allSatisfy(\.isFinite) else {
      return nil
    }
    func channel(_ value: Double) -> UInt8 { UInt8(min(255, max(0, value.rounded()))) }
    self.init(
      red: channel(values[0]), green: channel(values[1]), blue: channel(values[2]),
      alpha: values.count == 4 ? channel(values[3] * 255) : 255)
  }

  public var hex: String {
    "#" + [red, green, blue].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
  }

  /// This colour laid over a solid one.
  public func over(_ base: Self) -> Self {
    let share = Double(alpha) / 255
    func mix(_ top: UInt8, _ below: UInt8) -> UInt8 {
      UInt8((Double(top) * share + Double(below) * (1 - share)).rounded())
    }
    return Self(red: mix(red, base.red), green: mix(green, base.green), blue: mix(blue, base.blue))
  }

  /// WCAG relative luminance, from 0 to 1.
  public var luminance: Double {
    func linear(_ value: UInt8) -> Double {
      let share = Double(value) / 255
      return share <= 0.03928 ? share / 12.92 : pow((share + 0.055) / 1.055, 2.4)
    }
    return linear(red) * 0.2126 + linear(green) * 0.7152 + linear(blue) * 0.0722
  }

  public func contrast(with other: Self) -> Double {
    let (a, b) = (luminance, other.luminance)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  /// Whether white can be read on it better than black.
  public var isDark: Bool { contrast(with: Self(0xFFFFFF)) > contrast(with: Self(0)) }

  /// The same text colour, moved just far enough to be read on `background`. The steps are the ones
  /// Orca's terminal takes, so both show one colour.
  public func readable(on background: Self, floor: Double) -> Self {
    guard contrast(with: background) < floor else { return self }
    let first = moved(darker: luminance < background.luminance, on: background, floor: floor)
    let reached = first.contrast(with: background)
    if reached >= floor { return first }
    let second = moved(darker: luminance >= background.luminance, on: background, floor: floor)
    return reached > second.contrast(with: background) ? first : second
  }

  private func moved(darker: Bool, on background: Self, floor: Double) -> Self {
    var color = self
    let end = darker ? Self(0) : Self(0xFFFFFF)
    func step(_ value: UInt8) -> UInt8 {
      darker
        ? value - UInt8((Double(value) * 0.1).rounded(.up))
        : UInt8(min(255, Double(value) + (Double(255 - value) * 0.1).rounded(.up)))
    }
    while color.contrast(with: background) < floor, color.hex != end.hex {
      color = Self(red: step(color.red), green: step(color.green), blue: step(color.blue))
    }
    return color
  }
}

/// The colours of one terminal.
public struct TerminalPalette: Equatable, Sendable {
  public enum Mode: String, Sendable { case light, dark }

  public let mode: Mode
  public let foreground: TerminalTint
  public let background: TerminalTint
  public let cursor: TerminalTint
  public let selection: TerminalTint
  /// Selected text, when a theme has a colour of its own for it.
  public let selectionText: TerminalTint?
  /// The sixteen ANSI colours, as blocks. Text goes through `text(_:on:)`.
  public let ansi: [TerminalTint]
  /// Text below this contrast is moved. A block of colour never is.
  public let minimumContrast: Double

  init(
    mode: Mode, foreground: TerminalTint, background: TerminalTint, cursor: TerminalTint,
    selection: TerminalTint, selectionText: TerminalTint? = nil, ansi: [TerminalTint],
    minimumContrast: Double? = nil
  ) {
    self.mode = mode
    self.foreground = foreground
    self.background = background
    self.cursor = cursor
    self.selection = selection
    self.selectionText = selectionText
    self.ansi = ansi
    // The background decides, not the mode: a dark theme can sit in the light slot.
    self.minimumContrast = minimumContrast ?? (background.isDark ? 3 : 4.5)
  }

  /// Builtin Tango Light, with Orca's own corrections.
  public static let light = Self(
    mode: .light, foreground: .init(0x2E3434), background: .init(0xFFFFFF), cursor: .init(0x2E3434),
    selection: .init(0xACCEF7),
    ansi: ([
      0x2E3436, 0xCC0000, 0x4E9A06, 0x8E7700, 0x3465A4, 0x75507B, 0x05727E, 0x6A6A6A,
      0x555753, 0xEF2929, 0x1B7A1B, 0x6D5A00, 0x204A87, 0xAD7FA8, 0x034B50, 0x3D3D3D
    ] as [UInt32]).map { TerminalTint($0) })

  public static let dark = Self(
    mode: .dark, foreground: .init(0xF5F7FA), background: .init(0x07080B), cursor: .init(0x30D158),
    selection: .init(0x63A6FF, alpha: 82),
    ansi: ([
      0x15171D, 0xFF9E94, 0x76DBA1, 0xFAC779, 0x91BDFC, 0xD7A6EF, 0x85D9DD, 0xC7CBD4,
      0x8B909B, 0xFF9E94, 0x76DBA1, 0xFAC779, 0x91BDFC, 0xD7A6EF, 0x85D9DD, 0xF5F7FA
    ] as [UInt32]).map { TerminalTint($0) })

  public static func builtin(_ mode: Mode) -> Self { mode == .light ? light : dark }

  private static let names = [
    "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white", "brightBlack", "brightRed",
    "brightGreen", "brightYellow", "brightBlue", "brightMagenta", "brightCyan", "brightWhite"
  ]

  /// Reads a terminal row's `terminalTheme`. The host sends only the colours of its own mode, so use this
  /// one through `current(_:mode:)`. A colour it leaves out comes from the built-in palette.
  public init?(_ raw: JSONValue?) {
    guard let raw, let mode = raw["mode"]?.stringValue.flatMap(Mode.init), let theme = raw["theme"],
      theme.objectValue?.isEmpty == false
    else { return nil }
    let base = Self.builtin(mode)
    func color(_ name: String) -> TerminalTint? { TerminalTint(css: theme[name]?.stringValue) }
    // A see-through background shows the same surface in Forcas and in Orca.
    let background = color("background")?.over(base.background) ?? base.background
    let foreground = color("foreground") ?? base.foreground
    let contrast = raw["minimumContrastRatio"]?.doubleValue.flatMap { $0.isFinite ? $0 : nil }
    self.init(
      mode: mode, foreground: foreground, background: background,
      cursor: color("cursor")?.over(background) ?? foreground,
      selection: color("selectionBackground") ?? base.selection,
      selectionText: color("selectionForeground"),
      ansi: zip(Self.names, base.ansi).map { color($0) ?? $1 },
      minimumContrast: contrast.map { min(21, max(1, $0)) })
  }

  /// The colours to draw with: the host's when it uses the same mode as Forcas, else the built-in ones.
  public static func current(_ host: Self?, mode: Mode) -> Self {
    host.flatMap { $0.mode == mode ? $0 : nil } ?? builtin(mode)
  }

  /// A text colour that can be read on `background`.
  public func text(_ color: TerminalTint, on background: TerminalTint? = nil) -> TerminalTint {
    color.readable(on: background ?? self.background, floor: minimumContrast)
  }
}
