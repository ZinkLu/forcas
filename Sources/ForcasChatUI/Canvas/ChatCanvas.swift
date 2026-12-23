import OrcaProtocol
import SwiftUI

/// The messages of the main window, drawn by the bundled page in a transparent web view. Its lower edge is
/// the upper edge of the composer, so nothing in the page has to know how tall the composer is.
struct ChatCanvas: View {
  let source: CanvasProjection.Source
  let session: String?
  let isLoaded: Bool
  let details: WorkerPanelPresenter
  @State private var screen = CanvasScreen()
  @State private var visuals = VisualPresenter()
  @Environment(\.visualPresenter) private var host
  @Environment(\.chatReveal) private var reveal
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.pauseActivityAnimation) private var paused
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let look = CanvasBridge.Look(
      isDark: scheme == .dark, hasContrast: contrast == .increased, isSolid: tier == .solid, isPaused: paused)
    CanvasHost(
      screen: screen,
      update: .init(
        session: session, isLoaded: isLoaded, source: source, look: look, visuals: host ?? visuals,
        details: details)
    )
    .overlay(alignment: .bottom) {
      if screen.isAway {
        Button {
          screen.bridge?.jumpToLatest()
        } label: {
          Image(systemName: "arrow.down").font(.system(size: 12, weight: .medium))
            .foregroundStyle(glass.secondary).frame(width: 28, height: 28)
            .glassSurface(.control, in: Circle())
        }.glassControl().accessibilityLabel("Latest message").help("Latest message").padding(.bottom, 8)
      }
    }
    .onChange(of: reveal) { _, request in
      if case .message(let id) = request?.destination { screen.bridge?.jump(to: id) }
    }
    .sheet(item: $screen.lightbox) { box in
      ImageLightbox(images: box.images, callbacks: source.callbacks, index: box.index)
    }
  }
}

private struct CanvasHost: NSViewRepresentable {
  let screen: CanvasScreen
  let update: CanvasBridge.Update

  func makeCoordinator() -> CanvasBridge { CanvasBridge(screen: screen) }
  func makeNSView(context: Context) -> CanvasWebView { context.coordinator.makeView() }
  func updateNSView(_ view: CanvasWebView, context: Context) { context.coordinator.show(update) }
  static func dismantleNSView(_ view: CanvasWebView, coordinator: CanvasBridge) {
    coordinator.dismantle(view)
  }
}
