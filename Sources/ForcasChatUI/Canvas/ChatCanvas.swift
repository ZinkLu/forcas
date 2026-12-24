import OrcaProtocol
import SwiftUI

public extension EnvironmentValues {
  /// Controls whether a mounted chat view may claim the shared `CanvasPagePool` slot.
  /// Keeps the main window, StickyChat, and modal subagent/report details strictly mutually exclusive.
  @Entry var isCanvasSlotActive = true
}

/// The messages of a chat, drawn by the bundled React page in a transparent web view that fills the
/// middle pane. Pages come from the shared LRU pool, so revisiting a chat or moving between the main
/// window and StickyChat reuses its live DOM with zero rebuild and zero flash.
struct ChatCanvas: View {
  let source: CanvasProjection.Source
  let session: String?
  let isLoaded: Bool
  var insets: CanvasBridge.Insets
  var isCompact = false
  var isActive = true
  let entry: CanvasPageEntry
  let details: WorkerPanelPresenter
  @Environment(\.canvasPagePool) private var injectedPool
  @Environment(\.visualPresenter) private var hostVisuals
  @State private var localVisuals = VisualPresenter()
  @Environment(\.chatReveal) private var reveal
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.pauseActivityAnimation) private var paused
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let screen = entry.screen
    let pool = injectedPool ?? .shared
    let visuals = hostVisuals ?? localVisuals
    let look = CanvasBridge.Look(
      isDark: scheme == .dark, hasContrast: contrast == .increased, isSolid: tier == .solid,
      isPaused: paused, isCompact: isCompact)
    let lightbox = Binding<CanvasScreen.Lightbox?>(
      get: { screen.lightbox }, set: { screen.lightbox = $0 })
    ZStack {
      if isActive {
        CanvasHost(
          pool: pool, entry: entry, reduceMotion: reduceMotion,
          update: .init(
            session: session, isLoaded: isLoaded, source: source, look: look, visuals: visuals,
            details: details, insets: insets)
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay {
      if isActive, !screen.isRevealed {
        // Appears at once so there is never a half-transparent gap, then cross-fades into the page.
        CanvasLoadingVeil(insets: insets, isCompact: isCompact)
          .transition(.asymmetric(insertion: .identity, removal: .opacity))
          .allowsHitTesting(true)
      }
    }
    .animation(.easeOut(duration: 0.18), value: screen.isRevealed)
    .onChange(of: reveal) { _, request in
      if case .message(let id) = request?.destination { screen.bridge?.jump(to: id) }
    }
    .sheet(item: lightbox) { box in
      ImageLightbox(images: box.images, callbacks: source.callbacks, index: box.index)
    }
  }
}

private struct CanvasHost: NSViewRepresentable {
  typealias Coordinator = ()

  let pool: CanvasPagePool
  let entry: CanvasPageEntry
  let reduceMotion: Bool
  let update: CanvasBridge.Update

  func makeNSView(context _: Context) -> CanvasSlotView {
    let view = CanvasSlotView(frame: .zero)
    view.pool = pool
    pool.display(entry, in: view, update: update, reduceMotion: reduceMotion)
    return view
  }

  func updateNSView(_ view: CanvasSlotView, context _: Context) {
    view.pool = pool
    pool.display(entry, in: view, update: update, reduceMotion: reduceMotion)
  }

  static func dismantleNSView(_ view: CanvasSlotView, coordinator _: ()) {
    view.pool?.unhostSlot(view)
  }
}

/// Shown only until a cold page reports that its rows are drawn and positioned. Quiet, text-free and
/// still, so it costs no animation frames and cross-fades into the already settled stream.
private struct CanvasLoadingVeil: View {
  let insets: CanvasBridge.Insets
  var isCompact = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.effectiveGlassTier) private var tier

  var body: some View {
    GeometryReader { proxy in
      let margin: CGFloat = isCompact ? 20 : 32
      let column = min(max(0, proxy.size.width - margin), 848)
      VStack(alignment: .leading, spacing: isCompact ? 14 : 20) {
        bubble(alignment: .trailing, width: column * 0.42, lines: [0.76])
        bubble(alignment: .leading, width: column * 0.88, lines: [1, 0.93, 0.52])
        bubble(alignment: .leading, width: column * 0.76, lines: [1, 0.72])
        bubble(alignment: .trailing, width: column * 0.3, lines: [0.8])
      }
      .frame(width: proxy.size.width, alignment: .center)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .padding(.top, max(24, insets.top + 16))
    }
    .background(tier == .solid ? glass.ink(0xFFFFFF, 0x13151A) : glass.sheet)
    .accessibilityHidden(true)
  }

  private func bubble(alignment: Alignment, width: CGFloat, lines: [Double]) -> some View {
    let tint = glass.ink(0x465064, 0xC2C8D5, glass.dark ? 0.14 : 0.1)
    return VStack(alignment: alignment == .trailing ? .trailing : .leading, spacing: 7) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, part in
        Capsule().fill(tint).frame(width: max(24, width * part), height: 9)
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background {
      if alignment == .trailing {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(glass.ink(0x465064, 0xC2C8D5, glass.dark ? 0.07 : 0.045))
      }
    }
    .frame(maxWidth: .infinity, alignment: alignment)
  }
}
