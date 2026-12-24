import AppKit
import SwiftUI

/// Inject once on the host window. Accessibility can lower the tier, never raise it.
public enum GlassTier: Sendable, Equatable {
  case liquid, frost, solid

  public static var supported: Self {
    #if compiler(>=6.2)
      if #available(macOS 26, *) { return .liquid }
    #endif
    return .frost
  }

  public func resolved(reduceTransparency: Bool, runtime: Bool = true) -> Self {
    guard runtime && !reduceTransparency else { return .solid }
    return self == .liquid ? .supported : self
  }
}

public extension EnvironmentValues {
  @Entry var glassTier: GlassTier = .supported

  var effectiveGlassTier: GlassTier {
    glassTier.resolved(reduceTransparency: accessibilityReduceTransparency)
  }

  var glassPalette: Glass { Glass(colorScheme, contrast: colorSchemeContrast) }
}

/// Independent materials. Inside a lens, use flat ink, raised or selection fills.
public enum GlassSurface: Equatable, Sendable {
  case sidebar, notch, panel, compactPanel, hover, control
  /// The lower edge of a notch in the menu bar, a piece of the bar itself.
  case menuBar
  /// A panel that belongs to a terminal and takes its colors.
  case terminal
  case composer(focused: Bool)

  public var radius: CGFloat {
    switch self {
    case .sidebar: 24
    case .compactPanel, .terminal: 12
    case .menuBar: 4
    case .notch, .panel, .hover, .composer: 16
    case .control: 1000
    }
  }

  var light: Double {
    switch self {
    case .menuBar: 0
    case .sidebar: 0.26
    case .panel, .compactPanel, .hover, .terminal: 0.32
    case .notch, .composer(false): 0.36
    case .control, .composer(true): 0.42
    }
  }

  var edgeWidth: CGFloat { self == .composer(focused: true) ? 1 : 0.5 }

  func fill(_ glass: Glass, solid: Bool) -> Color {
    let colors = glass.atLeast(solid ? 1 : glass.increased ? 0.9 : 0)
    switch self {
    case .sidebar: return colors.surfaceSidebar
    case .menuBar: return solid ? colors.surfaceMenubar : glass.surfaceMenubar.opacity(0.52)
    case .notch: return colors.ink(0xFBFCFF, 0x1C1E25, 0.3936, 0.4032)
    case .panel, .compactPanel, .hover: return colors.surfacePopover
    case .terminal: return colors.terminalOverlay
    case .composer(false): return colors.surfaceComposer
    case .composer(true): return colors.surfaceComposerFocus
    case .control: return solid || glass.increased ? glass.sheetHover : glass.lens
    }
  }

  /// A popover can open over a dark terminal, so it keeps its own fill on every tier.
  var isPopover: Bool { [.panel, .compactPanel, .hover, .terminal].contains(self) }

  func edge(_ glass: Glass) -> Color {
    self == .terminal && !glass.increased ? glass.terminalOverlayEdge : glass.glassEdge
  }

  var shadow: (radius: CGFloat, y: CGFloat, inset: CGFloat) {
    switch self {
    case .sidebar, .menuBar: (0, 0, 0)
    // The notch hugs an edge of the screen. The window draws its shadow around the visible part.
    case .notch: (0, 0, 0)
    case .panel, .compactPanel, .hover, .terminal: (10, 8, 4)
    case .composer(let focused): (focused ? 8 : 6, 4, 4)
    case .control: (2, 1, 0)
    }
  }
}

public extension View {
  /// System-native macOS 26+ Liquid Glass for floating controls, pills, toolbars, and composers.
  /// Responds automatically to system Liquid Glass settings (Clear/Tinted), Reduce Transparency,
  /// Increase Contrast, and Dark/Light mode, with frost/solid fallbacks on earlier macOS versions.
  func liquidGlass<S: InsettableShape>(
    in shape: S = Capsule(),
    interactive: Bool = true,
    tint: Color? = nil,
    focused: Bool = false,
    fallback: GlassSurface = .control
  ) -> some View {
    modifier(
      LiquidGlassModifier(
        shape: shape, interactive: interactive, tint: tint, focused: focused, fallback: fallback))
  }

  /// Surface material for chrome backplates, popovers, notch, sidebar backdrop, and controls.
  func glassSurface<S: InsettableShape>(_ role: GlassSurface, in shape: S, showRim: Bool = true)
    -> some View
  {
    modifier(GlassSurfaceModifier(role: role, shape: shape, showRim: showRim))
  }

  func glassSurface(_ role: GlassSurface) -> some View {
    let radius = role.radius
    return glassSurface(
      role,
      in: UnevenRoundedRectangle(
        topLeadingRadius: radius, bottomLeadingRadius: radius,
        bottomTrailingRadius: role == .sidebar ? 0 : radius,
        topTrailingRadius: role == .sidebar ? 0 : radius, style: .continuous))
  }

  func glassGroup(spacing: CGFloat = 4) -> some View {
    modifier(GlassGroup(spacing: spacing))
  }

  /// Floats a glass control bar over scrolling content using macOS 26+ `safeAreaBar`, falling back
  /// to `safeAreaInset` on earlier macOS versions.
  func floatingGlassBar<Bar: View>(
    edge: VerticalEdge, spacing: CGFloat = 0, @ViewBuilder content: @escaping () -> Bar
  ) -> some View {
    modifier(FloatingGlassBar(edge: edge, spacing: spacing, bar: content))
  }

  /// Softens scroll content edges beneath floating Liquid Glass bars on macOS 26+.
  func softScrollEdges(_ edges: Edge.Set = [.top, .bottom]) -> some View {
    modifier(SoftScrollEdges(edges: edges))
  }
}

private struct LiquidGlassModifier<S: InsettableShape>: ViewModifier {
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.glassPalette) private var glass
  let shape: S
  let interactive: Bool
  let tint: Color?
  let focused: Bool
  let fallback: GlassSurface

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *), tier == .liquid {
        let base: SwiftUI.Glass = .regular
        let tinted = tint.map { base.tint($0) } ?? base
        let effect = interactive ? tinted.interactive() : tinted
        content
          .overlay {
            if focused || glass.increased {
              shape.strokeBorder(focused ? glass.focus : glass.strong, lineWidth: 1)
                .allowsHitTesting(false)
            } else if case .composer = fallback {
              shape.strokeBorder(glass.glassEdge, lineWidth: 0.5)
                .allowsHitTesting(false)
            }
          }
          .glassEffect(effect, in: shape)
      } else {
        fallbackView(content)
      }
    #else
      fallbackView(content)
    #endif
  }

  private func fallbackView(_ content: Content) -> some View {
    content.background {
      ZStack {
        GlassBackplate(role: fallback, shape: shape)
        if let tint { shape.fill(tint) }
      }
      .allowsHitTesting(false)
    }
  }
}

private struct GlassSurfaceModifier<S: InsettableShape>: ViewModifier {
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.glassPalette) private var glass
  let role: GlassSurface
  let shape: S
  var showRim = true

  private var isNativeFloatingGlass: Bool {
    if role == .control { return true }
    if case .composer = role { return true }
    return false
  }

  private var isFocusedComposer: Bool { role == .composer(focused: true) }

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *), tier == .liquid, isNativeFloatingGlass {
        content
          .overlay {
            if isFocusedComposer || glass.increased {
              shape.strokeBorder(isFocusedComposer ? glass.focus : glass.strong, lineWidth: 1)
                .allowsHitTesting(false)
            }
          }
          .glassEffect(.regular, in: shape)
      } else {
        content.background {
          GlassBackplate(role: role, shape: shape, showRim: showRim).allowsHitTesting(false)
        }
      }
    #else
      content.background {
        GlassBackplate(role: role, shape: shape, showRim: showRim).allowsHitTesting(false)
      }
    #endif
  }
}

private struct GlassGroup: ViewModifier {
  @Environment(\.effectiveGlassTier) private var tier
  let spacing: CGFloat
  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *), tier == .liquid {
        GlassEffectContainer(spacing: spacing) { content }
      } else {
        content
      }
    #else
      content
    #endif
  }
}

private struct FloatingGlassBar<Bar: View>: ViewModifier {
  let edge: VerticalEdge
  let spacing: CGFloat
  @ViewBuilder let bar: () -> Bar

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *) {
        content.safeAreaBar(edge: edge, spacing: spacing, content: bar)
      } else {
        content.safeAreaInset(edge: edge, spacing: spacing, content: bar)
      }
    #else
      content.safeAreaInset(edge: edge, spacing: spacing, content: bar)
    #endif
  }
}

private struct SoftScrollEdges: ViewModifier {
  let edges: Edge.Set

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *) {
        content.scrollEdgeEffectStyle(.soft, for: edges)
      } else {
        content
      }
    #else
      content
    #endif
  }
}

private struct WindowFrost: NSViewRepresentable {
  let behind: Bool
  var material: NSVisualEffectView.Material?
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.blendingMode = behind ? .behindWindow : .withinWindow
    view.material = material ?? (behind ? .underWindowBackground : .popover)
    view.state = .active
    return view
  }
  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    let target = material ?? (behind ? .underWindowBackground : .popover)
    if view.material != target { view.material = target }
    view.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
  }
}

private struct GlassBackplate<S: InsettableShape>: View {
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.glassPalette) private var glass
  @Environment(\.controlActiveState) private var activation
  let role: GlassSurface
  let shape: S
  var showRim = true

  var body: some View {
    let shadow = role.shadow
    ZStack {
      if shadow.radius > 0 {
        shape.inset(by: shadow.inset).fill(.black)
          .shadow(
            color: shadow.radius == 10 ? glass.panelShadow : glass.sheetShadow,
            radius: shadow.radius, y: shadow.y
          )
          .overlay { shape.fill(.black).blendMode(.destinationOut) }
          .compositingGroup()
      }
      surface
      if showRim {
        rim.opacity(activation == .inactive && !glass.increased ? 0.56 : 1)
          .mask { Rectangle().fill(.black).padding(.trailing, role == .sidebar ? 1 : 0) }
      }
    }
  }

  private var external: Bool { [.sidebar, .notch, .menuBar].contains(role) }

  @ViewBuilder private var surface: some View {
    if role == .sidebar {
      // Sidebar uses a clean native macOS sidebar backdrop, never Liquid Glass on the full slab,
      // so floating Liquid Glass controls above it stand out cleanly without glass-on-glass mud.
      if tier == .solid {
        shape.fill(role.fill(glass, solid: true))
      } else {
        WindowFrost(behind: true, material: .sidebar).clipShape(shape)
        shape.fill(sidebarBackdropTint)
      }
    } else {
      #if compiler(>=6.2)
        if #available(macOS 26, *), tier == .liquid, role != .menuBar {
          if external {
            WindowFrost(behind: true).clipShape(shape)
          }
          // Isolate the empty glass backplate inside its own container so an enclosing
          // GlassEffectContainer never hoists the backdrop layer above foreground content.
          GlassEffectContainer(spacing: 0) {
            Color.clear.glassEffect(role == .notch ? .clear : .regular, in: shape)
          }
          shape.fill(liquidTint)
        } else {
          fallback
        }
      #else
        fallback
      #endif
    }
  }

  private var sidebarBackdropTint: Color {
    if glass.increased { return role.fill(glass, solid: false) }
    return glass.surfaceSidebar.opacity(glass.dark ? 0.28 : 0.34)
  }

  private var liquidTint: Color {
    if role.isPopover { return role.fill(glass, solid: false) }
    return role.fill(glass, solid: true).opacity(glass.increased ? 0.34 : external ? 0.26 : 0.1)
  }

  @ViewBuilder private var fallback: some View {
    if tier == .solid {
      shape.fill(role.fill(glass, solid: true))
    } else {
      WindowFrost(behind: external).clipShape(shape)
      shape.fill(role.fill(glass, solid: false))
    }
  }

  @ViewBuilder private var rim: some View {
    let focused = role == .composer(focused: true)
    if role == .menuBar {
      // A line of its own would show where the bar ends and the notch begins.
      if glass.increased { shape.strokeBorder(glass.inkSecondary, lineWidth: 1) }
    } else if role == .sidebar {
      shape.strokeBorder(
        glass.increased ? glass.strong : glass.glassEdge, lineWidth: glass.increased ? 1 : 0.5)
    } else if glass.increased {
      shape.strokeBorder(focused ? glass.primary : glass.strong, lineWidth: 1)
    } else {
      let angle = Angle.degrees(325).radians
      let start = UnitPoint(x: 0.5 + sin(angle) / 2, y: 0.5 - cos(angle) / 2)
      let peak = role.light * (glass.dark ? 0.45 : 1)
      if role != .notch && !isComposer {
        shape.inset(by: -0.5).strokeBorder(role.edge(glass), lineWidth: 0.5)
      }
      shape.strokeBorder(
        focused ? glass.focus : isComposer ? glass.subtle : glass.rim, lineWidth: role.edgeWidth)
      shape.inset(by: role.edgeWidth).strokeBorder(
        LinearGradient(
          stops: [
            .init(color: .white.opacity(peak), location: 0),
            .init(color: .clear, location: 0.4), .init(color: .clear, location: 0.6),
            .init(color: .white.opacity(peak * 0.6), location: 1)
          ],
          startPoint: start, endPoint: .init(x: 1 - start.x, y: 1 - start.y)), lineWidth: 0.5)
    }
  }

  private var isComposer: Bool {
    if case .composer = role { return true }
    return false
  }
}
