import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// Elyx point sizes with the native macOS UI and monospaced faces, including system CJK fallback.
enum CompanionType: CGFloat, CaseIterable {
  case micro = 10
  case caption = 11
  case label = 12
  case body = 13
  case title = 14
  case heading = 16

  var regular: Font { .chat(rawValue) }
  var medium: Font { .chat(rawValue, medium: true) }
  var mono: Font { .system(size: rawValue, weight: .regular, design: .monospaced) }
  var monoBold: Font { .system(size: rawValue, weight: .bold, design: .monospaced) }
}

struct CompanionLayout: Equatable {
  static let height: CGFloat = 632
  static let header: CGFloat = 44
  /// The bottom of the sidebar with its two buttons and Usage.
  static let footer: CGFloat = 44
  static let drawerExpansion: CGFloat = 216
  static let rail: CGFloat = CompanionColumnSizing.rail
  static let sidebar: CGFloat = CompanionColumnSizing.sidebarDefault
  static let drawer: CGFloat = CompanionColumnSizing.drawerDefault
  static let hairline: CGFloat = 0.5
  static let windowRadius: CGFloat = 24
  var minimal: Bool
  var files: Bool
  /// The size of a centered window, or of one that the person pulled. Its columns take their room from
  /// each other.
  var enlarged: CGSize?
  var preferredSidebar: CGFloat = CompanionColumnSizing.sidebarDefault
  var preferredDrawer: CGFloat = CompanionColumnSizing.drawerDefault

  var size: CGSize {
    enlarged
      ?? .init(width: (minimal ? 720 : 864) + (files ? Self.drawerExpansion : 0), height: Self.height)
  }
  var columns: CompanionColumnSizing.Resolved {
    CompanionColumnSizing.resolve(
      totalWidth: size.width, minimal: minimal, files: files,
      preferredSidebar: preferredSidebar, preferredDrawer: preferredDrawer)
  }
  var leading: CGFloat { columns.leading }
  var drawer: CGFloat { columns.drawer }
  var center: CGFloat { columns.center }

  /// The top of a popover beside a row. It stays 8 pt inside the window, whatever its height.
  func popoverTop(_ proposed: CGFloat, height: CGFloat) -> CGFloat {
    floor(max(8, min(size.height - 8 - height, proposed)))
  }
}

/// Point dimensions of the live columns, sampled on the same clock as the panel frame.
struct CompanionViewport: Equatable {
  let size: CGSize
  let leading: CGFloat
  let drawer: CGFloat
  let expandedSidebar: CGFloat
  let expandedDrawer: CGFloat
  let railOpacity: CGFloat

  init(_ layout: CompanionLayout, size: CGSize? = nil) {
    let actualSize = size ?? layout.size
    let resolved = CompanionColumnSizing.resolve(
      totalWidth: actualSize.width, minimal: layout.minimal, files: layout.files,
      preferredSidebar: layout.preferredSidebar, preferredDrawer: layout.preferredDrawer)
    self.size = actualSize
    leading = resolved.leading
    drawer = resolved.drawer
    expandedSidebar = resolved.expandedSidebar
    expandedDrawer = resolved.expandedDrawer
    railOpacity = layout.minimal ? 1 : 0
  }

  init(
    size: CGSize, leading: CGFloat, drawer: CGFloat,
    expandedSidebar: CGFloat, expandedDrawer: CGFloat, railOpacity: CGFloat
  ) {
    self.size = size
    self.leading = leading
    self.drawer = drawer
    self.expandedSidebar = expandedSidebar
    self.expandedDrawer = expandedDrawer
    self.railOpacity = railOpacity
  }

  func interpolated(to next: Self, size: CGSize, progress: CGFloat, screen: DisplayGeometry) -> Self {
    let nextLeading = max(CompanionLayout.rail, screen.pixel(leading + (next.leading - leading) * progress))
    let nextDrawer = max(0, screen.pixel(drawer + (next.drawer - drawer) * progress))
    let nextRail = max(0, min(1, railOpacity + (next.railOpacity - railOpacity) * progress))
    let nextExpandedSidebar: CGFloat
    if next.railOpacity > railOpacity {
      nextExpandedSidebar = expandedSidebar
    } else if next.railOpacity < railOpacity {
      nextExpandedSidebar = next.expandedSidebar
    } else if nextRail == 0 {
      nextExpandedSidebar = max(CompanionColumnSizing.sidebarMin, nextLeading)
    } else {
      nextExpandedSidebar = next.expandedSidebar
    }
    let nextExpandedDrawer: CGFloat
    if drawer > 0 && next.drawer == 0 {
      nextExpandedDrawer = expandedDrawer
    } else if drawer == 0 && next.drawer > 0 {
      nextExpandedDrawer = next.expandedDrawer
    } else if drawer > 0 && next.drawer > 0 {
      nextExpandedDrawer = max(CompanionColumnSizing.drawerMin, nextDrawer)
    } else {
      nextExpandedDrawer = next.expandedDrawer
    }
    return .init(
      size: size, leading: nextLeading, drawer: nextDrawer,
      expandedSidebar: nextExpandedSidebar, expandedDrawer: nextExpandedDrawer,
      railOpacity: nextRail)
  }
}

extension View {
  func panelSurface(radius: CGFloat = 12) -> some View {
    panelSurface(radius == 12 ? .compactPanel : .panel, radius: radius)
  }

  func panelSurface(_ role: GlassSurface, radius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return clipShape(shape).contentShape(shape)
      .background { Color.clear.contentShape(shape).onTapGesture {} }
      .glassSurface(role, in: shape)
      .focusEffectDisabled()
  }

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
  @Environment(\.glassPalette) private var glass
  @State private var hover = false
  let radius: CGFloat
  func body(content: Content) -> some View {
    content.contentShape(Rectangle()).glassBox(hover ? glass.hover : .clear, radius: radius)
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

// elyx: blocks/subscriptions-popover.elyx#subscriptionsPopover.footerToggle.switchPill
struct GlassSwitch: View {
  @Environment(\.glassPalette) private var glass
  let name: String
  @Binding var value: Bool
  var body: some View {
    Button {
      withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) { value.toggle() }
    } label: {
      Circle().fill(value ? glass.inverted : glass.primary).frame(width: 12, height: 12)
        .padding(.horizontal, 2).frame(width: 32, height: 16, alignment: value ? .trailing : .leading)
        .controlLens(
          Capsule(), fill: value ? glass.inkButton : glass.strong, edge: glass.glassEdge,
          rim: glass.borderPillEdge)
    }.glassControl().accessibilityLabel(name).accessibilityValue(value ? "On" : "Off")
  }
}

/// Offers its content at most `limit` points and keeps the content's own width. A max-width frame
/// would stretch a short tag to the limit, and a fixed size would let a long one overflow.
struct TagWidth: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    return content.sizeThatFits(.init(width: min(proposal.width ?? limit, limit), height: proposal.height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
      proposal: .init(width: bounds.width, height: bounds.height))
  }
}

struct ChoiceRow: View {
  let title: String
  var icon: CompanionIcon?
  var suffix: String?
  var selected = false
  var destructive = false
  var action: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        if let icon { IdentityGlyph(icon: icon).foregroundStyle(glass.agent) }
        Text(verbatim: title).font(selected ? CompanionType.caption.medium : CompanionType.caption.regular)
          .lineLimit(1).truncationMode(.tail)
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
