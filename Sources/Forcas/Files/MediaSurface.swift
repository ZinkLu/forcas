import AVKit
import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct MediaSurface: View {
  let document: WorkspaceDocument
  let resolveBinary: @MainActor () async -> URL?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Group {
      if let url = document.url, url.isFileURL, document.content != .binary {
        switch document.content {
        case .pdf: PDFSurface(document: document, url: url)
        case .image: ImageSurface(document: document, url: url)
        case .audio, .video: PlayerSurface(document: document, url: url)
        default: DefaultAppCard(document: document) { url }
        }
      } else {
        DefaultAppCard(document: document, resolve: resolveBinary)
      }
    }.id(document.id).frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Glass(scheme).code)
  }
}

enum PreviewMetrics {
  static let zoomRange: ClosedRange<CGFloat> = 0.25...6

  static func size(_ bytes: Int) -> String {
    let size = Double(bytes)
    if bytes >= 1_048_576 { return String(format: "%.1f MB", size / 1_048_576) }
    if bytes >= 1024 { return "\(Int((size / 1024).rounded())) KB" }
    return "\(bytes) B"
  }

  static func fit(_ size: CGSize, in viewport: CGSize) -> CGFloat {
    min(max(1, viewport.width) / max(1, size.width), max(1, viewport.height) / max(1, size.height), 1)
  }
}

struct PreviewControls<Content: View>: View {
  @Binding var scale: CGFloat
  let bytes: Int
  @ViewBuilder var extra: () -> Content
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.allowsRuntimeRequests) private var runtime

  var body: some View {
    let glass = Glass(scheme)
    let limits = PreviewMetrics.zoomRange
    HStack(spacing: 8) {
      extra()
      HStack(spacing: 2) {
        IconAction("Zoom Out", "minus", side: 22, size: 10) { scale = max(limits.lowerBound, scale - 0.25) }
          .disabled(scale <= limits.lowerBound)
        Button {
          scale = 1
        } label: {
          Text(verbatim: "\(Int((scale * 100).rounded()))%")
            .frame(width: 40, height: 22).highlightOnHover(radius: 5)
        }.glassControl().help("Reset Zoom").accessibilityLabel("Reset Zoom")
        IconAction("Zoom In", "plus", side: 22, size: 10) { scale = min(limits.upperBound, scale + 0.25) }
          .disabled(scale >= limits.upperBound)
      }
      Rectangle().fill(glass.strong).frame(width: 0.5, height: 12)
      Text(verbatim: PreviewMetrics.size(bytes)).font(CompanionType.micro.mono)
        .foregroundStyle(glass.tertiary).padding(.leading, 4)
    }.foregroundStyle(glass.secondary).font(CompanionType.caption.mono)
      .padding(.leading, 10).padding(.trailing, 16).frame(height: 28)
      .background {
        if runtime && !reduceTransparency {
          Frost().clipShape(Capsule()).allowsHitTesting(false)
        }
        Capsule().fill(glass.overlay)
          .shadow(color: .black.opacity(glass.dark ? 0.24 : 0.06), radius: 6, y: 3)
      }
      .overlay { Capsule().strokeBorder(glass.strong, lineWidth: 0.5).allowsHitTesting(false) }
  }
}

private struct PlayerSurface: View {
  let document: WorkspaceDocument
  let url: URL
  @State private var player = AVPlayer()
  @State private var failed = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let audio = document.content == .audio
    let glass = Glass(scheme)
    let edge = RoundedRectangle(cornerRadius: 12, style: .continuous)
    Group {
      if failed {
        DefaultAppCard(document: document) { url }
      } else {
        VStack(spacing: 0) {
          if audio {
            Image(systemName: "waveform").font(.system(size: 28, weight: .light))
              .foregroundStyle(glass.tertiary).frame(height: 80).accessibilityHidden(true)
          }
          PlayerView(player: player, audio: audio)
            .frame(maxWidth: .infinity, maxHeight: audio ? 48 : .infinity)
        }
        .frame(maxWidth: audio ? 380 : .infinity)
        .background(audio ? glass.sheet : .black, in: edge)
        .clipShape(edge)
        .overlay { edge.strokeBorder(glass.strong, lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(glass.dark ? 0.26 : 0.10), radius: 12, y: 6)
        .padding(32)
      }
    }.task(id: url) {
      guard !failed else { return }
      let item = AVPlayerItem(url: url)
      do {
        guard try await item.asset.load(.isPlayable) else {
          failed = true
          return
        }
        guard !Task.isCancelled else { return }
        player.replaceCurrentItem(with: item)
      } catch { if !Task.isCancelled { failed = true } }
    }.onReceive(
      player.publisher(for: \.currentItem).compactMap { $0 }.flatMap { $0.publisher(for: \.status) }
    ) { status in
      if status == .failed && !failed {
        failed = true
        player.replaceCurrentItem(with: nil)
      }
    }.onDisappear {
      player.pause()
      player.replaceCurrentItem(with: nil)
    }
  }
}

private struct PlayerView: NSViewRepresentable {
  let player: AVPlayer
  let audio: Bool

  final class Surface: AVPlayerView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
  }

  func makeNSView(context: Context) -> Surface {
    let view = Surface()
    view.controlsStyle = audio ? .inline : .floating
    view.showsFullScreenToggleButton = false
    view.allowsPictureInPicturePlayback = false
    view.focusRingType = .none
    view.wantsLayer = true
    view.layer?.cornerRadius = audio ? 0 : 12
    view.layer?.masksToBounds = true
    return view
  }
  func updateNSView(_ view: Surface, context: Context) {
    if view.player !== player { view.player = player }
  }
  static func dismantleNSView(_ view: Surface, coordinator: ()) { view.player = nil }
}

struct DefaultAppCard: View {
  let document: WorkspaceDocument
  let resolve: @MainActor () async -> URL?
  @State private var failed = false
  @State private var opening = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    VStack(spacing: 16) {
      HStack(spacing: 10) {
        Glyph("file", size: 26).foregroundStyle(glass.secondary)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: document.name).font(.system(size: 12, weight: .medium))
            .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.middle).help(document.name)
          Text(verbatim: PreviewMetrics.size(document.bytes)).font(CompanionType.micro.mono)
            .foregroundStyle(glass.tertiary)
        }
        Spacer(minLength: 0)
      }
      Button {
        failed = false
        opening = true
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "arrow.up.forward").font(.system(size: 10))
          Text("Open in Default App").font(.system(size: 11, weight: .medium))
        }.frame(maxWidth: .infinity).frame(height: 28)
          .foregroundStyle(glass.secondary)
          .glassBox(glass.pill, radius: 8, stroke: glass.strong)
          .highlightOnHover()
      }.glassControl().disabled(opening)
        .overlay(alignment: .bottom) { if opening { FileLoadingBar().padding(.horizontal, 8) } }
        .task(id: opening) {
          guard opening else { return }
          defer { opening = false }
          let url = await resolve()
          guard !Task.isCancelled else { return }
          guard let url else {
            failed = true
            return
          }
          failed = !Self.open(url) { NSWorkspace.shared.open($0) }
        }
      if failed {
        Text("Couldn’t open this file").font(.system(size: 11)).foregroundStyle(glass.secondary)
      }
    }.frame(width: 180).padding(18)
      .background {
        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(glass.sheet)
          .shadow(color: .black.opacity(glass.dark ? 0.2 : 0.045), radius: 10, y: 4)
      }
      .glassBox(.clear, radius: 12, stroke: glass.strong)
      .padding(.bottom, 24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// Recheck the file on click. A cache entry can be evicted or replaced while the card is visible.
  static func open(_ url: URL, using openFile: (URL) -> Bool) -> Bool {
    guard url.isFileURL,
      let info = try? url.standardizedFileURL.resourceValues(forKeys: [
        .isRegularFileKey, .isReadableKey, .isExecutableKey, .isSymbolicLinkKey, .isAliasFileKey,
        .isPackageKey
      ]), info.isRegularFile == true, info.isReadable == true, info.isExecutable == false,
      info.isSymbolicLink == false, info.isAliasFile != true, info.isPackage != true
    else { return false }
    return openFile(url)
  }
}
