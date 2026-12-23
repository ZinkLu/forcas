import SwiftUI

/// Keeps a readable tail while decisions of Workers wait above the composer.
struct ChatDockMetrics: Equatable {
  let approvals: CGFloat

  init(height: CGFloat, composer: CGFloat, requests: Int) {
    approvals = requests == 0 ? 0 : min(196, max(48, height - composer - 80))
  }
}

struct ChatLayout<Composer: View>: View {
  let history: ChatHistory
  let transcriptID: String?
  let tailReady: Bool
  let composer: Composer
  @Environment(\.visualPresenter) private var parentVisuals
  @State private var localVisuals = VisualPresenter()
  @State private var presenter = WorkerPanelPresenter()
  @State private var composerHeight: CGFloat = 0
  private var hasComposer: Bool { Composer.self != EmptyView.self }

  var body: some View {
    let visuals = parentVisuals ?? localVisuals
    let turn = history.turn
    let state = turn.workerState
    GeometryReader { proxy in
      // A small panel names the Workers that wait and leaves the answers to the window.
      let requests = history.isCompact ? 0 : state.pinned.count
      let limits = ChatDockMetrics(
        height: proxy.size.height, composer: composerHeight, requests: requests)
      VStack(spacing: 0) {
        if let source = history.canvas {
          ChatCanvas(source: source, session: transcriptID, isLoaded: tailReady, details: presenter)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          bar(state, limits)
        } else {
          ZStack {
            if tailReady {
              history.id(transcriptID).transition(.identity)
            } else {
              Color.clear
            }
          }
          .modifier(HistoryBar { bar(state, limits) })
        }
      }
    }
    .disabled(presenter.detail != nil)
    .accessibilityHidden(presenter.detail != nil)
    .overlay {
      WorkerDetails(presenter: presenter, turn: turn, threads: history.threads, callbacks: history.callbacks)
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
    .onChange(of: transcriptID) { _, _ in visuals.dismiss() }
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
