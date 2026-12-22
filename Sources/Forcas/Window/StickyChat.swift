import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// The small and full composers use the same session-owned draft and delivery gate.
struct StickyChat: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime
  @FocusState private var focused: Bool
  var ready = true

  private var current: Bool {
    store.detailTarget != nil && store.shownSession != nil && store.shownSession == session.activeSessionId
  }

  private var currentID: String? { current && ready ? session.activeSessionId : nil }

  private var editable: Bool {
    current && session.chatGate.editable && session.activeDraft.attachments.items.isEmpty
      && session.activeDraft.textAttachments.isEmpty && !session.activeDraft.attachments.busy
  }

  private var canSend: Bool {
    guard editable, let action = session.replyActions.primary, session.canSubmit(action) else { return false }
    return !session.activeDraft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func submit() {
    guard canSend else { return }
    let draft = session.activeDraft
    Task { await session.submit(draft) }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      VStack(spacing: 0) {
        if current {
          StickyHistory(items: session.presentedRows.suffix(48).map(\.item))
        } else {
          Spacer()
        }
        if store.snapshot.indicator.waitingCount > 0 || (current && session.waitingForAction) {
          Button {
            let target = store.snapshot.indicator.needs.first
            ui.onExpand()
            if let target, store.selection != target { ui.select(target) }
          } label: {
            HStack(spacing: 6) {
              ActivityDot(.needsYou)
              Text("Needs You").font(.chat(12, medium: true))
              Text(verbatim: String(max(1, store.snapshot.indicator.waitingCount))).font(.chat(11))
              Spacer()
              Glyph("chevron-right")
            }.foregroundStyle(glass.primary).padding(.horizontal, 10).frame(height: 32)
              .glassBox(glass.amber.opacity(0.12))
          }.glassControl().padding(.horizontal, 12).padding(.bottom, 4)
        }
        if current, let error = session.activeDraft.failedSubmission ?? session.activeDraft.deliveryWarning {
          Text(verbatim: error).font(.chat(11)).foregroundStyle(glass.error).lineLimit(2).padding(
            .horizontal, 12)
        }
      }.frame(height: 232)
      input
    }
    .frame(width: 384, height: 336)
    .glassSurface(.panel)
    .task(id: editable ? currentID : nil) {
      guard runtime, currentID != nil, editable else { return }
      await Task.yield()
      if !Task.isCancelled { focused = true }
    }
    .task(id: session.activeDraft.awaitingDispatch) {
      if runtime, current, session.activeDraft.awaitingDispatch {
        await session.limitPendingDispatch(for: session.activeDraft)
      }
    }
    .task(id: session.chatReady ? currentID : nil) {
      if runtime, let id = currentID, session.chatReady {
        let draft = session.activeDraft
        if store.mode == .bots {
          await session.markViewedBotChat(session: id, focused: true)
        }
        if !Task.isCancelled, draft === session.activeDraft { await session.prepareComposer(draft) }
      }
    }
  }

  private var header: some View {
    HStack(spacing: 16) {
      let state = store.snapshot.indicator
      if current, store.mode == .bots, let row = store.selected, let group = store.group {
        target(row, title: group.header.title, icon: group.header.icon)
      } else if let bot = state.bot {
        target(bot, title: bot.title)
      }
      if let agent = current && store.mode == .projects ? store.selected : state.agent {
        target(agent, title: agent.agent.map { AgentLabel.name($0, short: true) } ?? agent.title)
      }
      Spacer(minLength: 0)
      if current && session.isActiveSessionWorking {
        HStack(spacing: 4) {
          ActivityDot(.working)
          Text("Working").font(.chat(11))
        }.fixedSize()
      }
      IconAction("Open Window", "arrow.up.left.and.arrow.down.right", action: ui.onExpand)
    }.padding(.horizontal, 16).frame(height: 48).foregroundStyle(glass.secondary)
  }

  private func target(_ row: CompanionRow, title: String, icon: CompanionIcon? = nil) -> some View {
    Button {
      if store.selection == row.id { ui.onExpand() } else { ui.select(row.id) }
    } label: {
      HStack(spacing: 4) {
        IdentityGlyph(icon: icon ?? row.icon, size: 16)
        Text(verbatim: title).font(.chat(12, medium: true)).lineLimit(1).truncationMode(.tail)
        Glyph("chevron-right")
      }.frame(height: 32).highlightOnHover()
    }.glassControl()
  }

  @ViewBuilder private var input: some View {
    @Bindable var draft = session.activeDraft
    HStack(spacing: 4) {
      if current && draft.attachments.items.isEmpty && draft.textAttachments.isEmpty {
        TextField("Message…", text: $draft.text).glassInput(size: 13)
          .focused($focused).disabled(!editable).onSubmit(submit)
        Button(action: submit) {
          Image(systemName: session.isActiveSessionWorking ? "text.badge.plus" : "arrow.up")
            .font(.system(size: 16, weight: .medium)).foregroundStyle(glass.inverted)
            .frame(width: 32, height: 32).background(glass.accent, in: Circle())
        }.glassControl().disabled(!canSend).accessibilityLabel(
          session.isActiveSessionWorking ? "Queue" : "Send")
      } else {
        Button("Open Window", action: ui.onExpand).glassControl().frame(maxWidth: .infinity)
      }
    }.padding(.leading, 12).padding(.trailing, 4).frame(width: 360, height: 40)
      .glassBox(
        glass.raised, radius: 16, stroke: focused ? glass.focus : glass.subtle, width: focused ? 1 : 0.5
      )
      .padding(.top, 4).padding(.bottom, 12)
  }
}

struct StickyHistory: View {
  let items: [OrcaChatItem]
  @Environment(\.glassPalette) private var glass

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        ForEach(items) { item in
          switch item.kind {
          case .userMessage(let text):
            Text(verbatim: text).font(.chat(13)).padding(.horizontal, 12).padding(.vertical, 8)
              .glassBox(glass.groupInset, radius: 16).frame(maxWidth: .infinity, alignment: .trailing)
          case .assistantMessage(let text, _):
            HStack(alignment: .top, spacing: 8) {
              Glyph("sparkles", size: 16)
              Text(verbatim: text).font(.chat(13)).lineSpacing(3)
            }
          case .toolCall(let name, _, let input, _):
            HStack(spacing: 8) {
              Glyph("terminal", size: 16)
              Text(verbatim: input ?? name).font(.chatMono(11)).lineLimit(1).truncationMode(.tail)
            }.foregroundStyle(glass.secondary)
          default: EmptyView()
          }
        }
      }.foregroundStyle(glass.primary).padding(16)
    }.defaultScrollAnchor(.bottom).scrollIndicators(.never)
  }
}
