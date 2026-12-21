import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

typealias Glass = ForcasChatUI.Glass

/// Elyx point sizes with the native macOS UI and monospaced faces, including system CJK fallback.
enum CompanionType: CGFloat, CaseIterable {
  case micro = 10
  case caption = 11
  case label = 12
  case body = 13
  case title = 14
  case heading = 16

  var regular: Font { .system(size: rawValue, weight: .regular) }
  var medium: Font { .system(size: rawValue, weight: .medium) }
  var mono: Font { .system(size: rawValue, weight: .regular, design: .monospaced) }
}

extension Glass {
  var shellHighlight: Color { .white.opacity(dark ? 0.18 : 0.92) }
  var paperShadow: Color { ink(0x0F172A, 0, 0.05, 0.30) }
  var floatingShadow: Color { ink(0x0F172A, 0, 0.14, 0.45) }
  var attentionEdge: Color { amber.opacity(dark ? 0.34 : 0.22) }
  var pillEdge: Color { .white.opacity(dark ? 0.15 : 0.78) }
  var notchInk: Color { ink(0xF5F7FA, 0xF5F7FA) }
  var notchBackground: Color { ink(0x07080B, 0x07080B) }
}

struct CompanionLayout: Equatable {
  static let height: CGFloat = 632
  static let header: CGFloat = 44
  static let inset: CGFloat = 8
  static let rail: CGFloat = 56
  static let sidebar: CGFloat = 240
  static let drawer: CGFloat = 208
  static let hairline: CGFloat = 0.5
  static let windowRadius: CGFloat = 24
  static let sheetRadius: CGFloat = 16
  var minimal: Bool
  var files: Bool

  var size: CGSize {
    .init(width: (minimal ? 720 : 864) + (files ? Self.drawer + Self.inset : 0), height: Self.height)
  }
  var leading: CGFloat { minimal ? Self.rail : Self.sidebar }
  var center: CGFloat { size.width - leading - Self.inset - (files ? Self.drawer : 0) }

  /// The top of a popover beside the rail: on the 4 pt grid and at least 12 pt inside the
  /// companion's top and bottom edges, whatever its height.
  static func railPopoverTop(_ proposed: CGFloat, height: CGFloat) -> CGFloat {
    let lowest = floor((Self.height - height - 12) / 4) * 4
    return max(12, min(lowest, floor(proposed / 4) * 4))
  }
}

/// Point dimensions of the live columns, sampled on the same clock as the panel frame.
struct CompanionViewport: Equatable {
  let size: CGSize
  let leading: CGFloat
  let drawer: CGFloat

  init(_ layout: CompanionLayout, size: CGSize? = nil) {
    self.size = size ?? layout.size
    leading = layout.leading
    drawer = layout.files ? CompanionLayout.drawer : 0
  }

  private init(size: CGSize, leading: CGFloat, drawer: CGFloat) {
    self.size = size
    self.leading = leading
    self.drawer = drawer
  }

  var railOpacity: CGFloat {
    (CompanionLayout.sidebar - leading) / (CompanionLayout.sidebar - CompanionLayout.rail)
  }

  func interpolated(to next: Self, size: CGSize, progress: CGFloat, screen: DisplayGeometry) -> Self {
    .init(
      size: size, leading: screen.pixel(leading + (next.leading - leading) * progress),
      drawer: screen.pixel(drawer + (next.drawer - drawer) * progress))
  }
}

struct Frost: NSViewRepresentable {
  var behind = false
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.state = .active
    view.isEmphasized = false
    return view
  }
  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    view.material = behind ? .underWindowBackground : .popover
    view.blendingMode = behind ? .behindWindow : .withinWindow
    view.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
  }
}

/// The specular rim belongs to the surface, so the text never enters a shadow or blur layer.
struct SurfaceRim: View {
  let radius: CGFloat
  let edge: Color
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let line = CompanionLayout.hairline
    shape.strokeBorder(edge, lineWidth: line)
      .overlay {
        shape.inset(by: line).strokeBorder(
          LinearGradient(
            colors: [Glass(scheme).shellHighlight, .clear], startPoint: .top, endPoint: .center),
          lineWidth: line)
      }
      .allowsHitTesting(false)
  }
}

struct PanelSurface: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  let radius: CGFloat
  func body(content: Content) -> some View {
    let colors = Glass(scheme)
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content.clipShape(shape).contentShape(shape)
      .background {
        ZStack {
          if runtime && !reduceTransparency {
            Frost()
          } else {
            // Hidden windows have no composited backdrop to blur.
            colors.sheetSubtle
          }
          colors.overlay
        }.clipShape(shape)
          .shadow(color: colors.floatingShadow, radius: 12, y: 6)
          .contentShape(shape).onTapGesture {}
      }
      .overlay { SurfaceRim(radius: radius, edge: colors.subtle) }
      .focusEffectDisabled()
  }
}

extension View {
  func panelSurface(radius: CGFloat = 12) -> some View { modifier(PanelSurface(radius: radius)) }

  func highlightOnHover(radius: CGFloat = 8) -> some View {
    modifier(HoverFill(radius: radius))
  }
  func frameInCompanion(_ action: @escaping (CGRect) -> Void) -> some View {
    onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named("Companion"))
    } action: { value in
      action(value)
    }
  }
}

private struct HoverFill: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @State private var hover = false
  let radius: CGFloat
  func body(content: Content) -> some View {
    content.contentShape(Rectangle()).glassBox(hover ? Glass(scheme).hover : .clear, radius: radius)
      .onHover { hover = $0 }
  }
}

struct IconAction: View {
  let label: String
  let icon: String
  var side: CGFloat
  var size: CGFloat
  var svg: Bool
  let action: () -> Void

  init(
    _ label: String, _ icon: String, side: CGFloat = 24, size: CGFloat = 14, svg: Bool = false,
    action: @escaping () -> Void
  ) {
    self.label = label
    self.icon = icon
    self.side = side
    self.size = size
    self.svg = svg
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Group {
        if svg {
          Glyph(icon, size: size)
        } else {
          Image(systemName: icon).font(.system(size: size, weight: .regular))
        }
      }.frame(width: side, height: side)
        .highlightOnHover(radius: side == 20 ? 4 : 8)
    }.glassControl().help(label).accessibilityLabel(label)
  }
}

struct PillButton: View {
  @Environment(\.glassPalette) private var glass
  var label: String
  var symbol: String?
  var primary: Bool
  var height: CGFloat
  var width: CGFloat?
  var action: () -> Void

  init(
    _ label: String, symbol: String? = nil, primary: Bool = false, height: CGFloat = 28,
    width: CGFloat? = nil,
    action: @escaping () -> Void
  ) {
    self.label = label
    self.symbol = symbol
    self.primary = primary
    self.height = height
    self.width = width
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
        Text(verbatim: label).font(CompanionType.caption.medium).lineLimit(1).truncationMode(.tail)
      }.padding(.horizontal, 12).frame(width: width, height: height)
        .foregroundStyle(primary ? glass.inverted : glass.secondary)
        .glassBox(primary ? glass.accent : glass.pill, radius: height / 2, stroke: glass.subtle)
        .highlightOnHover(radius: height / 2)
    }.glassControl()
  }
}

struct GlassSwitch: View {
  @Environment(\.colorScheme) private var scheme
  let name: String
  @Binding var value: Bool
  var body: some View {
    let glass = Glass(scheme)
    Button {
      withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) { value.toggle() }
    } label: {
      Capsule().fill(value ? glass.accent : glass.strong).frame(width: 32, height: 16)
        .overlay(alignment: value ? .trailing : .leading) {
          Circle().fill(value ? glass.inverted : glass.primary).frame(width: 12, height: 12).padding(
            .horizontal, 2)
        }
    }.glassControl().accessibilityLabel(name).accessibilityValue(value ? "On" : "Off")
  }
}

struct SlidingChoice<Value: Hashable, Label: View>: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var track
  var values: [Value]
  var selection: Value
  var vertical = false
  var height: CGFloat = 28
  let choose: (Value) -> Void
  @ViewBuilder var label: (Value) -> Label

  var body: some View {
    let glass = Glass(scheme)
    let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    layout {
      ForEach(values, id: \.self) { value in
        let active = selection == value
        Button {
          choose(value)
        } label: {
          label(value).foregroundStyle(active ? glass.primary : glass.secondary)
            .frame(maxWidth: .infinity).frame(height: height)
            .background {
              if active {
                Capsule().fill(glass.thumb)
                  .overlay {
                    Capsule().strokeBorder(
                      LinearGradient(
                        colors: [glass.shellHighlight, .clear], startPoint: .top, endPoint: .center),
                      lineWidth: CompanionLayout.hairline)
                  }
                  .shadow(color: glass.paperShadow, radius: 2, y: 1)
                  .matchedGeometryEffect(id: "thumb", in: track)
              }
            }.highlightOnHover(radius: height / 2)
        }.glassControl().accessibilityAddTraits(active ? .isSelected : [])
      }
    }.padding(vertical ? 4 : 2).glassBox(
      glass.track, radius: vertical ? 20 : (height + 4) / 2, stroke: glass.subtle
    )
    .animation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: selection)
  }
}

struct ChoiceRow: View {
  let title: String
  var icon: CompanionIcon?
  var suffix: String?
  var selected = false
  var destructive = false
  var action: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Button(action: action) {
      HStack(spacing: 8) {
        if let icon { IdentityGlyph(icon: icon).foregroundStyle(glass.agent) }
        Text(verbatim: title).font(selected ? CompanionType.caption.medium : CompanionType.caption.regular)
          .lineLimit(1)
        Spacer(minLength: 0)
        if let suffix {
          Text(verbatim: suffix).font(CompanionType.micro.regular).foregroundStyle(glass.tertiary).lineLimit(
            1)
        }
      }.foregroundStyle(destructive ? glass.error : selected ? glass.primary : glass.secondary)
        .frame(height: 28).padding(.horizontal, 8).glassBox(selected ? glass.selected : .clear)
        .highlightOnHover()
    }.glassControl()
  }
}

@MainActor @Observable
final class InlineChoices {
  var active: String?
  var frame: CGRect = .zero
}

extension EnvironmentValues {
  @Entry var inlineChoices: InlineChoices?
}

struct CustomSelection<Value: Hashable>: View {
  let label: String
  let values: [Value]
  @Binding var selection: Value
  let title: (Value) -> String
  @State private var local = InlineChoices()
  @Environment(\.inlineChoices) private var group
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    let glass = Glass(scheme)
    let choices = group ?? local
    let expanded = choices.active == label
    VStack(spacing: 4) {
      Button {
        choices.active = expanded ? nil : label
      } label: {
        HStack(spacing: 4) {
          Text(verbatim: title(selection)).lineLimit(1).font(CompanionType.label.regular)
          Spacer(minLength: 4)
          Glyph("chevron-down", size: 12).rotationEffect(.degrees(expanded ? 180 : 0))
        }.foregroundStyle(glass.secondary).padding(.horizontal, 8).frame(height: 28)
          .glassBox(glass.pill, stroke: glass.subtle).highlightOnHover()
      }.glassControl().accessibilityLabel(label)
      if expanded {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(values, id: \.self) { option in
              ChoiceRow(title: title(option), selected: selection == option) {
                selection = option
                choices.active = nil
              }
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: min(140, CGFloat(values.count) * 28))
          .padding(4).glassBox(glass.card)
      }
    }.frameInCompanion { frame in
      if choices.active == label { choices.frame = frame }
    }
    .animation(reduce ? nil : .spring(response: 0.22, dampingFraction: 0.86), value: expanded)
  }
}
