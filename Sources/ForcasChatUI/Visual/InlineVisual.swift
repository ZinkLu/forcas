import OrcaProtocol
import SwiftUI

enum VisualGeometry {
  static let trigger: CGFloat = 32
  static let hover = CGSize(width: 320, height: 220)
  static let popup = CGSize(width: 560, height: 420)

  static func position(for trigger: CGRect, in size: CGSize) -> CGPoint {
    let x = min(size.width - hover.width - 8, trigger.maxX - hover.width)
    let above = trigger.minY - hover.height - 8
    let y = above >= 8 ? above : min(size.height - hover.height - 8, trigger.maxY + 8)
    return CGPoint(x: max(8, x) + hover.width / 2, y: max(8, y) + hover.height / 2)
  }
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

/// A single overlay above the viewport keeps WebKit out of the transcript's measured height.
/// Multiple messages can embed the same file, so focus and placement use the trigger identity.
@MainActor @Observable
final class VisualPresenter {
  private(set) var hover: VisualTarget?
  private(set) var popup: VisualTarget?

  func preview(_ target: VisualTarget) {
    guard popup == nil else { return }
    hover = target
  }

  func leave(_ id: UUID) {
    if hover?.id == id { hover = nil }
  }

  func open(_ target: VisualTarget) {
    if let open = target.callbacks.openPreview {
      hover = nil
      open(target.file, target.title)
      return
    }
    guard popup == nil else { return }
    hover = nil
    popup = target
    target.callbacks.visualEscape { [weak self] in
      guard let self, popup != nil else { return false }
      dismiss()
      return true
    }
  }

  func dismiss() {
    hover = nil
    popup?.callbacks.visualEscape(nil)
    popup = nil
  }
}

extension EnvironmentValues {
  @Entry var visualPresenter: VisualPresenter?
}

struct VisualAnchors: PreferenceKey {
  static let defaultValue: [UUID: Anchor<CGRect>] = [:]
  static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
    value.merge(nextValue()) { _, next in next }
  }
}

struct ChatVisual: View {
  let file: String
  let title: String?
  let callbacks: ChatCallbacks
  @State private var id = UUID()
  @State private var standalone = VisualPresenter()
  @State private var hovering = false
  @State private var restoring = false
  @FocusState private var focused: Bool
  @Environment(\.visualPresenter) private var host
  @Environment(\.glassPalette) private var glass

  private var presenter: VisualPresenter { host ?? standalone }
  private var target: VisualTarget {
    VisualTarget(id: id, file: file, title: title ?? file, callbacks: callbacks)
  }

  var body: some View {
    if host == nil {
      // A standalone ChatMessage has no chat viewport to own its overlay.
      trigger.overlay(alignment: .bottomTrailing) {
        if let visual = standalone.hover {
          VisualPreview(target: visual).offset(y: -40).allowsHitTesting(false)
        }
      }
      .sheet(item: Binding(get: { standalone.popup }, set: { _ in standalone.dismiss() })) { visual in
        VisualPopup(target: visual, close: standalone.dismiss)
          .frame(width: VisualGeometry.popup.width, height: VisualGeometry.popup.height)
      }
    } else {
      trigger
    }
  }

  private var trigger: some View {
    Button {
      presenter.open(target)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "chart.xyaxis.line").frame(width: 16, height: 16)
        Text(verbatim: target.title).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        Text("HTML").font(.chat(10)).fixedSize()
        Text("Preview").font(.chat(11, medium: true)).fixedSize()
      }
      .font(.chat(12)).foregroundStyle(glass.secondary)
      .padding(.horizontal, 12).frame(height: VisualGeometry.trigger)
      .glassBox(
        hovering ? glass.sheetHover : glass.sheetSubtle, radius: 8,
        stroke: focused ? glass.focus : glass.subtle, width: focused ? 1 : 0.5)
    }
    .glassControl().focusable().focused($focused)
    .anchorPreference(key: VisualAnchors.self, value: .bounds) { [id: $0] }
    .onKeyPress(.return) {
      presenter.open(target)
      return .handled
    }
    .onKeyPress(.escape) {
      guard presenter.hover?.id == id else { return .ignored }
      presenter.leave(id)
      return .handled
    }
    .onHover { inside in
      hovering = inside
      if inside && !restoring { presenter.preview(target) }
      if !inside {
        restoring = false
        if !focused { presenter.leave(id) }
      }
    }
    .onChange(of: focused) { _, active in
      if active && !restoring { presenter.preview(target) }
      if !active {
        restoring = false
        if !hovering { presenter.leave(id) }
      }
    }
    .onChange(of: presenter.popup?.id) { old, next in
      if old == id && next == nil {
        restoring = true
        focused = true
      }
    }
    .onDisappear {
      presenter.leave(id)
      if host == nil { standalone.dismiss() }
    }
  }
}

struct VisualOverlays: ViewModifier {
  let presenter: VisualPresenter
  @Environment(\.glassPalette) private var glass

  func body(content: Content) -> some View {
    content
      .environment(\.visualPresenter, presenter)
      .disabled(presenter.popup != nil)
      .accessibilityHidden(presenter.popup != nil)
      .overlayPreferenceValue(VisualAnchors.self) { anchors in
        if let target = presenter.hover, let anchor = anchors[target.id] {
          GeometryReader { proxy in
            VisualPreview(target: target).id(target.id)
              .position(VisualGeometry.position(for: proxy[anchor], in: proxy.size))
          }.allowsHitTesting(false).accessibilityHidden(true)
        }
      }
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

private struct VisualPreview: View {
  let target: VisualTarget
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 8) {
        Text(verbatim: target.title).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        Text("HTML").font(.chat(10)).fixedSize()
      }.frame(height: 20)
      VisualDocument(target: target)
      Text("Click or press Return to interact").font(.chat(11, medium: true))
        .frame(maxWidth: .infinity, alignment: .trailing).frame(height: 20)
    }
    .foregroundStyle(glass.secondary).padding(12)
    .frame(width: VisualGeometry.hover.width, height: VisualGeometry.hover.height)
    .glassSurface(.hover)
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
