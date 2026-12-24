import OrcaProtocol
import SwiftUI

enum VisualGeometry {
  static let popup = CGSize(width: 560, height: 420)
}

struct VisualTarget: Identifiable {
  let id: UUID
  let file: String
  let title: String
  let callbacks: ChatCallbacks

  @MainActor func load() async -> String? {
    guard ChatMarkdown.validVisualFile(file), let page = await callbacks.readVisual(file),
      !Task.isCancelled, page.utf8.count <= OrcaVisualImages.longestPage
    else { return nil }
    return page
  }
}

/// Fallback visual modal overlay when a host has no standalone preview window callback.
@MainActor @Observable
final class VisualPresenter {
  private(set) var popup: VisualTarget?

  func open(_ target: VisualTarget) {
    if let open = target.callbacks.openPreview {
      open(target.file, target.title)
      return
    }
    guard popup == nil else { return }
    popup = target
    target.callbacks.visualEscape { [weak self] in
      guard let self, popup != nil else { return false }
      dismiss()
      return true
    }
  }

  func dismiss() {
    popup?.callbacks.visualEscape(nil)
    popup = nil
  }
}

extension EnvironmentValues {
  @Entry var visualPresenter: VisualPresenter?
}

struct VisualOverlays: ViewModifier {
  let presenter: VisualPresenter
  @Environment(\.glassPalette) private var glass

  func body(content: Content) -> some View {
    content
      .environment(\.visualPresenter, presenter)
      .disabled(presenter.popup != nil)
      .accessibilityHidden(presenter.popup != nil)
      .overlay {
        if let target = presenter.popup {
          ZStack {
            glass.scrim.contentShape(Rectangle()).onTapGesture { presenter.dismiss() }
            VisualPopup(target: target, close: presenter.dismiss)
              .frame(maxWidth: VisualGeometry.popup.width, maxHeight: VisualGeometry.popup.height)
              .padding(8)
          }
        }
      }
      .onDisappear { presenter.dismiss() }
  }
}

private struct VisualPopup: View {
  let target: VisualTarget
  let close: () -> Void
  @Environment(\.glassPalette) private var glass
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: "chart.xyaxis.line").frame(width: 16, height: 16)
        Text(verbatim: target.title).font(.chat(14, medium: true)).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        Text("Esc").font(.chat(11))
        Button(action: close) {
          Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
            .frame(width: 28, height: 28).background(glass.hover, in: Circle())
        }.glassControl().accessibilityLabel("Close preview").keyboardShortcut(.cancelAction)
          .focusable().focused($focused)
      }.frame(height: 28)
      VisualDocument(target: target)
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .glassBox(glass.sheetSubtle, radius: 12, stroke: glass.subtle)
      HStack(spacing: 8) {
        Text(verbatim: target.file).font(.chatMono(11)).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        OpenInOrca(size: .regular, action: target.callbacks.openOrca)
      }.frame(height: 28)
    }
    .foregroundStyle(glass.secondary).padding(16).glassSurface(.panel)
    .accessibilityAddTraits(.isModal)
    .onAppear { focused = true }
    .onExitCommand(perform: close)
  }
}

private struct VisualDocument: View {
  let target: VisualTarget
  @State private var page: String?
  @State private var loaded = false

  var body: some View {
    ZStack {
      if let page {
        VisualFrame(html: page, openLink: target.callbacks.openURL)
      } else if loaded {
        VStack(spacing: 8) {
          Image(systemName: "exclamationmark.circle").font(.system(size: 20))
          Text("Preview unavailable").font(.chat(12, medium: true))
        }
      } else {
        ProgressView().controlSize(.small)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .task(id: target.id) {
        let html = await target.load()
        guard !Task.isCancelled else { return }
        page = html
        loaded = true
      }
  }
}
