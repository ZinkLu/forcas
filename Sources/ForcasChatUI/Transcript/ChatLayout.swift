import SwiftUI

/// Keep a readable tail when both the roster and the decision list are open.
struct ChatDockMetrics: Equatable {
  let roster: CGFloat
  let approvals: CGFloat

  init(height: CGFloat, composer: CGFloat, workers: Bool, expanded: Bool, requests: Int) {
    let room = max(0, height - composer - (workers ? 40 : 0) - 80)
    let shared = expanded && workers && requests > 0
    approvals = requests == 0 ? 0 : min(196, max(48, shared ? room * 0.55 : room))
    roster = min(280, max(48, room - approvals))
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
  @State private var localExpansion = false
  @State private var composerHeight: CGFloat = 0
  private var hasComposer: Bool { Composer.self != EmptyView.self }

  private var expansion: Binding<Bool> {
    guard let disclosures = history.callbacks.disclosures else { return $localExpansion }
    return Binding(
      get: { disclosures.wrappedValue["workerDock"] ?? false },
      set: { disclosures.wrappedValue["workerDock"] = $0 })
  }

  var body: some View {
    let visuals = parentVisuals ?? localVisuals
    let turn = history.turn
    let state = turn.workerState
    let roster = WorkerRoster(turn)
    GeometryReader { proxy in
      let limits = ChatDockMetrics(
        height: proxy.size.height, composer: composerHeight, workers: roster.visible,
        expanded: expansion.wrappedValue, requests: state.pinned.count)
      VStack(spacing: 0) {
        if roster.visible {
          WorkerDock(
            roster: roster, state: state, callbacks: history.callbacks,
            limit: limits.roster, expanded: expansion)
        }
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
      localExpansion = false
    }
    .onChange(of: roster.visible) { _, visible in if !visible { expansion.wrappedValue = false } }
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
