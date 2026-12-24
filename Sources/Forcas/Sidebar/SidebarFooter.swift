import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// The buttons keep their place whatever Usage shows.
// elyx: blocks/sidebar.elyx#sidebarFooter
struct SidebarFooter: View {
  let ui: CompanionUI
  var width: CGFloat = CompanionLayout.sidebar

  var body: some View {
    HStack(spacing: 0) {
      HStack(spacing: 8) {
        GlassIconButton("Collapse Sidebar", "sidebar-toggle", side: 28, action: ui.toggleMinimal)
          .saveAnchor("sidebarToggle", in: ui)
        GlassIconButton("Quick Jump ⌘K", "search", side: 28, action: ui.quickJump)
          .saveAnchor("search", in: ui)
      }
      .fixedSize()
      .layoutPriority(2)
      Spacer(minLength: 8)
      // Usage fills remaining space after the fixed buttons and scrolls cleanly when narrow.
      UsageStrip(ui: ui, center: ui.store.subscriptions, maxWidth: max(48, width - 96))
        .layoutPriority(1)
    }
    .glassGroup(spacing: 0)
    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
    .frame(height: CompanionLayout.footer)
  }
}

/// How full every shown account is. It hugs its accounts up to a limit and scrolls beyond.
// elyx: blocks/sidebar.elyx#sidebarFooterOverflow
struct UsageStrip: View {
  static let widest: CGFloat = 144

  @ObservedObject var ui: CompanionUI
  @ObservedObject var center: SubscriptionCenter
  @ObservedObject private var hover: RailHover
  let rail: Bool
  let maxWidth: CGFloat
  @State private var frame: CGRect = .zero
  @Environment(\.glassPalette) private var glass

  init(
    ui: CompanionUI, center: SubscriptionCenter, rail: Bool = false, maxWidth: CGFloat = UsageStrip.widest
  ) {
    self.ui = ui
    self.center = center
    self.rail = rail
    self.maxWidth = maxWidth
    hover = ui.hover
  }

  private var isOpen: Bool { ui.overlay == .subscriptions }

  /// On the rail every account is 25 pt high, so its capsule needs no measuring.
  static func height(_ count: Int) -> CGFloat { min(120, CGFloat(count) * 33 + 4) }

  var body: some View {
    let entries = center.pinned
    if entries.isEmpty {
      GlassIconButton("Subscriptions", "chart", side: 28, active: isOpen, action: open)
        .frameInCompanion(place)
    } else if rail {
      capsule(FadingScroll(axis: .vertical, leading: 18, trailing: 18) { items(entries) })
        .frame(height: Self.height(entries.count))
    } else {
      ViewThatFits(in: .horizontal) {
        capsule(items(entries).frame(minWidth: 48))
        capsule(FadingScroll(axis: .horizontal, leading: 20, trailing: 28) { items(entries) })
      }.frame(maxWidth: maxWidth, alignment: .trailing)
    }
  }

  private func open() { ui.toggle(.subscriptions, from: frame) }

  private func place(_ box: CGRect) {
    frame = box
    ui.anchors["usage"] = box
  }

  private func items(_ entries: [Subscription]) -> some View {
    let layout = rail ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
    return layout {
      ForEach(entries) { entry in UsageItem(ui: ui, entry: entry, rail: rail, open: open) }
    }.padding(rail ? .vertical : .horizontal, rail ? 6 : 8)
  }

  /// Usage stays one floating Liquid Glass surface. Its panel and its tooltips light up all of it.
  private func capsule(_ content: some View) -> some View {
    let isLit = isOpen || hover.account != nil
    return
      content
      .frame(width: rail ? 28 : nil, height: rail ? nil : 28)
      .clipShape(Capsule())
      .contentShape(Capsule())
      .liquidGlass(
        in: Capsule(), interactive: true, tint: isLit ? glass.accent.opacity(0.14) : nil,
        focused: isOpen
      )
      .frameInCompanion(place)
  }
}

/// One account: its provider and the percentage of its fullest window.
// elyx: controls/badge.elyx#usageItem
private struct UsageItem: View {
  let ui: CompanionUI
  let entry: Subscription
  let rail: Bool
  let open: () -> Void
  @State private var box: CGRect = .zero
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let layout = rail ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 3))
    Button(action: open) {
      layout {
        IdentityGlyph(icon: AgentLabel.icon(entry.account.provider)).foregroundStyle(glass.agent)
        Text(verbatim: entry.fill.map(String.init) ?? "—").font(CompanionType.micro.medium).fixedSize()
          .foregroundStyle(glass.usage(entry.fill ?? 0))
          .frame(height: rail ? 11 : 12)
      }.frame(minWidth: 28).frame(height: rail ? 25 : 28).contentShape(Rectangle())
    }.glassControl().accessibilityLabel(summary)
      .frameInCompanion { frame in
        box = frame
        ui.hover.moveAccount(entry.id, to: frame)
      }
      .onHover { inside in
        if inside, ui.overlay == nil, ui.rowDrag == nil {
          ui.hover.enterAccount(entry.id, anchor: box)
        } else {
          ui.hover.leaveAccount(entry.id)
        }
      }
      .onDisappear { ui.hover.leaveAccount(entry.id) }
  }

  private var summary: String {
    [entry.title, entry.mainLine()?.value, entry.hosts.joined(separator: ", ")].compactMap { $0 }
      .joined(separator: " · ")
  }
}

extension ForcasChatUI.Glass {
  /// The number of a window that is this full.
  func usage(_ percent: Int) -> Color {
    percent >= 90 ? error : percent >= 80 ? accentQuotaWarnInk : secondary
  }
}

/// A scroller without bars. An edge fades while there is more behind it.
struct FadingScroll<Content: View>: View {
  let axis: Axis
  let leading: CGFloat
  let trailing: CGFloat
  @ViewBuilder let content: Content
  /// What is out of sight before and after the part on screen.
  @State private var hidden = (before: CGFloat.zero, after: CGFloat.zero)
  @State private var length: CGFloat = 0

  init(axis: Axis, leading: CGFloat, trailing: CGFloat, @ViewBuilder content: () -> Content) {
    self.axis = axis
    self.leading = leading
    self.trailing = trailing
    self.content = content()
  }

  var body: some View {
    let isRow = axis == .horizontal
    ScrollView(isRow ? .horizontal : .vertical) {
      content
        .overlay { if isRow { WheelBridge() } }
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .scrollView)
        } action: { box in
          let start = isRow ? box.minX : box.minY
          hidden = (max(0, -start), max(0, start + (isRow ? box.width : box.height) - length))
        }
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .onGeometryChange(for: CGFloat.self) {
        isRow ? $0.size.width : $0.size.height
      } action: { size in
        hidden.after = max(0, hidden.after + length - size)
        length = size
      }
      .mask {
        let layout = isRow ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
          fade(leading, hidden.before, from: isRow ? .leading : .top, to: isRow ? .trailing : .bottom)
          Rectangle().fill(.black)
          fade(trailing, hidden.after, from: isRow ? .trailing : .bottom, to: isRow ? .leading : .top)
        }
      }
  }

  private func fade(_ size: CGFloat, _ hidden: CGFloat, from start: UnitPoint, to end: UnitPoint) -> some View
  {
    LinearGradient(
      colors: [.black.opacity(1 - min(1, hidden / max(1, size))), .black], startPoint: start, endPoint: end
    ).frame(width: axis == .horizontal ? size : nil, height: axis == .horizontal ? nil : size)
  }
}

/// A mouse has a wheel for up and down only. Over a row that scrolls sideways it moves the row.
private struct WheelBridge: NSViewRepresentable {
  func makeNSView(context: Context) -> Wheel { Wheel() }
  func updateNSView(_ view: Wheel, context: Context) {}

  final class Wheel: NSView {
    /// Clicks and hovering go to the buttons below.
    override func hitTest(_ point: NSPoint) -> NSView? {
      NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
    }

    override func scrollWheel(with event: NSEvent) {
      guard let scroller = enclosingScrollView, let document = scroller.documentView,
        abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
      else { return super.scrollWheel(with: event) }
      let clip = scroller.contentView
      let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 12)
      let end = max(0, document.frame.width - clip.bounds.width)
      clip.scroll(to: NSPoint(x: min(end, max(0, clip.bounds.minX - step)), y: clip.bounds.minY))
      scroller.reflectScrolledClipView(clip)
    }
  }
}
