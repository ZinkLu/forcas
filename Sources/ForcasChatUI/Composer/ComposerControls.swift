import AppKit
import OrcaProtocol
import SwiftUI

struct ComposerPressStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.isEnabled) private var enabled
  @State private var hover = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Rectangle())
      .overlay {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(hover && enabled ? Color.primary.opacity(0.045) : Color.clear).allowsHitTesting(false)
      }
      .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.48)
      .scaleEffect(!reduce && configuration.isPressed ? 0.94 : 1)
      .animation(reduce ? nil : .spring(duration: 0.18, bounce: 0.22), value: configuration.isPressed)
      .onHover { hover = $0 }
  }
}

extension View {
  func composerControl() -> some View { buttonStyle(ComposerPressStyle()).focusEffectDisabled() }

  func composerPopup(_ glass: Glass) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    return padding(8)
      .background(glass.overlay, in: shape)
      .background(.ultraThinMaterial, in: shape)
      .overlay { shape.strokeBorder(glass.strong, lineWidth: 0.75).allowsHitTesting(false) }
      .compositingGroup()
      .shadow(color: .black.opacity(glass.dark ? 0.28 : 0.09), radius: 12, y: 5)
  }
}

struct ComposerContextRing: View {
  let value: Int
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  static func fraction(_ value: Int) -> CGFloat { CGFloat(min(100, max(0, value))) / 100 }

  static func tint(_ value: Int, _ glass: Glass) -> Color {
    if value >= 90 { return glass.ink(0xD94C3B, 0xFF8477) }
    return value >= 80 ? glass.amber : glass.accent
  }

  var body: some View {
    let glass = Glass(scheme)
    let tint = Self.tint(value, glass)
    HStack(spacing: 4) {
      let ring = Circle().inset(by: 0.875)
      ZStack {
        ring.stroke(glass.subtle, lineWidth: 1.75)
        if value > 0 {
          ring.trim(from: 0, to: Self.fraction(value))
            .stroke(tint, style: .init(lineWidth: 1.75, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
      }.frame(width: 15, height: 15)
        .animation(reduce ? nil : .easeOut(duration: 0.18), value: value)
      Text(verbatim: "\(max(value, 0))%").font(.system(size: 11)).monospacedDigit()
        .foregroundStyle(value >= 80 ? tint : glass.secondary)
    }.fixedSize().frame(height: 24).padding(.horizontal, 4)
  }
}

struct ComposerDeliveryControls: View {
  let state: ChatComposerState
  let hasContent: Bool
  let commandDown: Bool
  let escapeShortcut: Bool
  let submit: (OrcaChatDelivery) -> Void
  let stop: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var glass: Glass { Glass(scheme) }
  private var running: Bool { state.working && !state.waiting }
  private var ready: Bool { hasContent && state.canSend && state.editable }
  private var highlightQueue: Bool { state.canQueue && (commandDown || !state.offersSteer) }

  var body: some View {
    HStack(spacing: 4) {
      if running {
        Button(action: stop) {
          RoundedRectangle(cornerRadius: 1.8).fill(glass.secondary).frame(width: 9, height: 9)
            .frame(width: 28, height: 28).glassBox(glass.card, radius: 8, stroke: glass.subtle, width: 0.75)
            .scaleEffect(state.stopping ? 0.94 : 1)
        }.composerControl().disabled(!state.canStop || state.stopping).help("Stop (Esc)")
          .keyboardShortcut(escapeShortcut ? .cancelAction : nil).accessibilityLabel("Stop")
        if hasContent, state.offersQueue { deliveryButton(.queue, primary: highlightQueue) }
        if hasContent, state.offersSteer { deliveryButton(.steer, primary: !highlightQueue) }
      } else {
        Button {
          submit(.message)
        } label: {
          Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold))
            .foregroundStyle(ready ? glass.inverted : glass.tertiary)
            .frame(width: 28, height: 28)
            .background(ready ? glass.accent : glass.strong, in: Circle())
            .overlay { Circle().strokeBorder(ready ? .clear : glass.subtle, lineWidth: 0.75) }
        }.composerControl().disabled(!ready).accessibilityLabel("Send").help("Send (Return)")
      }
    }.fixedSize()
      .animation(reduce ? nil : .spring(duration: 0.2, bounce: 0.1), value: running)
      .animation(reduce ? nil : .spring(duration: 0.18, bounce: 0.12), value: hasContent)
      .animation(reduce ? nil : .easeOut(duration: 0.09), value: highlightQueue)
  }

  private func deliveryButton(_ delivery: OrcaChatDelivery, primary: Bool) -> some View {
    let queue = delivery == .queue
    let title = queue ? "Queue" : "Steer"
    return Button {
      submit(delivery)
    } label: {
      HStack(spacing: 5) {
        Text(verbatim: title).font(.chat(10, medium: true))
        if queue {
          HStack(spacing: 1.5) {
            if state.offersSteer { Image(systemName: "command") }
            Image(systemName: "return")
          }
          .font(.system(size: 10, weight: .medium)).foregroundStyle(
            primary ? glass.inverted : glass.secondary
          )
          .padding(.horizontal, 4).frame(height: 19)
          .glassBox(
            primary ? glass.inverted.opacity(0.12) : glass.sheet, radius: 4,
            stroke: primary ? glass.inverted.opacity(0.2) : glass.strong)
        } else {
          Image(systemName: "return").font(.system(size: 10, weight: .medium))
        }
      }.foregroundStyle(primary ? glass.inverted : glass.primary)
        .padding(.leading, 8).padding(.trailing, queue ? 6 : 8)
        .frame(height: 28).glassBox(
          primary ? glass.accent : glass.card, radius: queue ? 9 : 14,
          stroke: primary ? .clear : glass.strong, width: 0.75)
    }.composerControl().disabled(!state.editable || !(queue ? state.canQueue : state.canSteer))
      .accessibilityLabel(title).help(queue && state.offersSteer ? "Queue (⌘Return)" : title + " (Return)")
  }
}

/// Confine shortcut previews and outside-click dismissal to the window hosting this composer.
struct ComposerEventRegion: NSViewRepresentable {
  var onCommand: ((Bool) -> Void)?
  var outside: (() -> Void)?

  func makeNSView(context: Context) -> Region { Region() }
  func updateNSView(_ view: Region, context: Context) { view.input = self }
  static func dismantleNSView(_ view: Region, coordinator: ()) { view.detach() }

  final class Region: NSView {
    var input: ComposerEventRegion?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      detach()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .leftMouseDown, .rightMouseDown]) {
        [weak self] event in
        guard let self, (event.window ?? NSApp.keyWindow) === window else { return event }
        if event.type == .flagsChanged {
          input?.onCommand?(event.modifierFlags.contains(.command))
        } else if !bounds.contains(convert(event.locationInWindow, from: nil)) {
          input?.outside?()
        }
        return event
      }
    }

    func detach() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
  }
}
