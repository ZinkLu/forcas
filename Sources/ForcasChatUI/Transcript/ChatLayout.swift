import SwiftUI

public extension EnvironmentValues {
  /// Bottom edge of the floating header (and any top banner) inside the chat's own coordinate space.
  @Entry var canvasTopChromeInset: CGFloat = 0
}

/// Keeps a readable tail while decisions of Workers wait above the composer.
struct ChatDockMetrics: Equatable {
  let approvals: CGFloat

  init(height: CGFloat, composer: CGFloat, requests: Int) {
    approvals = requests == 0 ? 0 : min(196, max(48, height - composer - 80))
  }
}

private let latestButtonSize: CGFloat = 28

struct ChatLayout<Composer: View>: View {
  let history: ChatHistory
  let transcriptID: String?
  let tailReady: Bool
  var canvasKey: String? = nil
  let composer: Composer
  @Environment(\.visualPresenter) private var parentVisuals
  @State private var localVisuals = VisualPresenter()
  @State private var presenter = WorkerPanelPresenter()
  @State private var composerHeight: CGFloat = 0
  @State private var barHeight: CGFloat = 0
  @Environment(\.canvasPagePool) private var injectedPool
  @Environment(\.canvasTopChromeInset) private var topChromeInset
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var hasComposer: Bool { Composer.self != EmptyView.self }
  /// One shared bottom inset, measured from the pane's bottom edge, drives both the page's
  /// `padding-bottom` and the "Latest message" button so the two can never disagree.
  private var bottomInset: CGFloat { max(0, (barHeight + 16).rounded()) }
  private var insetAnimation: Animation? {
    reduce ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.23)
  }

  var body: some View {
    let visuals = parentVisuals ?? localVisuals
    let turn = history.turn
    let state = turn.workerState
    GeometryReader { proxy in
      // A small panel names the Workers that wait and leaves the answers to the window.
      let requests = history.isCompact ? 0 : state.pinned.count
      let limits = ChatDockMetrics(
        height: proxy.size.height, composer: composerHeight, requests: requests)
      if let source = history.canvas {
        let pool = injectedPool ?? .shared
        let key = canvasKey ?? transcriptID ?? "chat-canvas"
        let entry = pool.entry(forKey: key)
        let screen = entry.screen
        // The web view fills the whole pane from top to bottom. The bottom dock and the "Latest" button
        // float above it; the page pads its own stream from the measured dock height.
        ZStack(alignment: .bottom) {
          ChatCanvas(
            source: source, session: key, isLoaded: tailReady,
            insets: CanvasBridge.Insets(
              top: Double(max(0, topChromeInset + 8).rounded()), bottom: Double(bottomInset)),
            entry: entry, details: presenter)
          bar(state, limits)

          if screen.isAway {
            Button {
              screen.bridge?.jumpToLatest()
            } label: {
              Image(systemName: "arrow.down").font(.system(size: 12, weight: .medium))
                .foregroundStyle(glass.secondary).frame(width: 28, height: 28)
                .glassSurface(.control, in: Circle())
            }
            .glassControl().accessibilityLabel("Latest message").help("Latest message")
            .frame(width: latestButtonSize, height: latestButtonSize)
            // Bottom-aligned in the same ZStack: its bottom edge lands at `bottomInset` above the pane
            // bottom — the exact line of the web stream's bottom padding, and 16 pt above `bar`.
            .padding(.bottom, bottomInset)
            .animation(insetAnimation, value: bottomInset)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduce ? nil : .easeOut(duration: 0.16), value: screen.isAway)
      } else {
        ZStack {
          if tailReady {
            history.id(transcriptID).transition(.identity)
          } else {
            Color.clear
          }
        }
        .modifier(HistoryBar { bar(state, limits) })
        .safeAreaInset(edge: .top, spacing: 0) {
          Color.clear.frame(height: topChromeInset).allowsHitTesting(false)
        }
      }
    }
    .disabled(presenter.detail != nil)
    .accessibilityHidden(presenter.detail != nil)
    .overlay {
      WorkerDetails(presenter: presenter, turn: turn, threads: history.threads, callbacks: history.callbacks)
        .padding(.top, topChromeInset)
    }
    .environment(\.showWorkerDetail, presenter)
    .modifier(VisualOverlays(presenter: visuals))
    .onChange(of: presenter.detail != nil && visuals.popup == nil) { _, isFront in
      // A visual in the panel has said itself how it closes.
      if isFront {
        history.callbacks.visualEscape { [presenter] in
          presenter.close()
          return true
        }
      } else if presenter.detail == nil {
        history.callbacks.visualEscape(nil)
      }
    }
    .onChange(of: transcriptID) { _, _ in
      visuals.dismiss()
      presenter.close()
    }
    .onChange(of: state.visit) { _, _ in
      visuals.dismiss()
      presenter.close()
    }
  }

  /// What stays below the messages, down to the composer.
  private func bar(_ state: ChatWorkerState, _ limits: ChatDockMetrics) -> some View {
    let tasks = WorkerRoster(history.turn, source: .provider)
    return VStack(spacing: 8) {
      // The native list shows these after the last message.
      if history.canvas != nil, tasks.visible {
        ProviderTasks(roster: tasks, state: state, callbacks: history.callbacks).padding(.horizontal, 16)
      }
      if limits.approvals > 0 {
        WorkerApprovalStack(state: state, callbacks: history.callbacks, limit: limits.approvals)
          .id(state.visit).padding(.horizontal, 16)
      }
      if history.isCompact, !state.pinned.isEmpty {
        CompactApprovals(state: state, open: history.callbacks.openWindow).padding(.horizontal, 12)
      }
      composer.onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        composerHeight = $0
      }
    }
    .padding(.bottom, !hasComposer && limits.approvals > 0 ? 16 : 0)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      if history.canvas != nil { barHeight = $0 }
      history.callbacks.dockHeight($0)
    }
  }
}

private struct HistoryBar<Bar: View>: ViewModifier {
  @ViewBuilder let bar: () -> Bar

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *) {
        content.safeAreaBar(edge: .bottom, spacing: 0, content: bar)
      } else {
        content.safeAreaInset(edge: .bottom, spacing: 0, content: bar)
      }
    #else
      content.safeAreaInset(edge: .bottom, spacing: 0, content: bar)
    #endif
  }
}

struct HistoryEdge: ViewModifier {
  let bottom: CGFloat
  let following: Bool

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
      if #available(macOS 26, *) {
        content.scrollEdgeEffectStyle(.soft, for: .top)
          .scrollEdgeEffectStyle(.soft, for: .bottom)
      } else {
        fallback(content)
      }
    #else
      fallback(content)
    #endif
  }

  /// Keep controls out of this mask. At rest the last line stays fully opaque.
  private func fallback(_ content: Content) -> some View {
    content.mask {
      VStack(spacing: 0) {
        Rectangle().fill(.black)
        if bottom > 0 && !following {
          LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: 24)
        }
      }
    }
  }
}

/// The input always remains outside the bounded area for expanded tasks, queue and edit lease.
public struct ChatDockSummaries<Content: View>: View {
  private let content: Content
  public init(@ViewBuilder content: () -> Content) { self.content = content() }
  public var body: some View {
    WorkerScroll(limit: 148) {
      VStack(spacing: 8) { content }
    }
  }
}
