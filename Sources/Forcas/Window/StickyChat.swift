import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// The small panel that unfolds from the notch: the rail, one chat and one line to answer. Everything else
/// is behind Expand.
// elyx: blocks/notch-dock.elyx#stickyPanel
struct StickyChat: View {
  /// The black strip beside the camera housing. It has the title and Expand in place of the header.
  struct Band: Equatable {
    let height: CGFloat
    let housing: CGFloat
  }

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  var band: Band?
  /// The panel stands still. Until then nothing here takes the keyboard.
  var ready = true
  @Environment(\.glassPalette) private var glass
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(spacing: 0) {
      if let band { StickyBand(ui: ui, store: store, band: band) }
      HStack(spacing: 0) {
        StickyRail(ui: ui, store: store)
        VStack(spacing: 0) {
          if band == nil {
            StickyHeader(ui: ui, store: store)
              .modifier(TerminalHeader(terminal: session.terminal, isOn: store.showsTerminal))
          }
          content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { problem }
        }
        .background(tier == .solid ? glass.ink(0xFFFFFF, 0x13151A) : glass.sheet)
        .overlay(alignment: .leading) {
          Rectangle().fill(glass.sheetEdge).frame(width: glass.increased ? 1 : CompanionLayout.hairline)
            .allowsHitTesting(false)
        }
      }
    }
    .font(CompanionType.body.regular).focusEffectDisabled().tint(glass.accent)
    .onChange(of: scheme, initial: true) { store.terminalMode = scheme == .dark ? .dark : .light }
  }

  @ViewBuilder private var content: some View {
    if store.showsTerminal {
      ShownTerminal(ui: ui, store: store, session: session, watches: true)
    } else if let id = store.shownSession, id == session.activeSessionId {
      SessionChat(ui: ui, session: session, draft: session.activeDraft, isCompact: true, isReady: ready)
        .id(SurfaceID(store))
    } else if !session.connectionStatus.isConnected {
      note(session.connectionStatus.badgeText)
    } else if let problem = session.lastErrorMessage {
      note(problem)
    } else if store.selection?.isLeaf != true {
      note("No Chat Selected")
    }
  }

  private func note(_ text: String) -> some View {
    Text(verbatim: text).font(CompanionType.label.regular).foregroundStyle(glass.secondary)
      .multilineTextAlignment(.center).lineLimit(3).padding(16)
  }

  @ViewBuilder private var problem: some View {
    if let issue = store.error {
      HStack(spacing: 8) {
        Text(verbatim: issue).font(CompanionType.caption.regular).foregroundStyle(glass.primary).lineLimit(2)
        IconAction("Dismiss", "x-close", side: 20, size: 12, svg: true) { store.error = nil }
      }.padding(.horizontal, 12).frame(minHeight: 32).panelSurface().padding(8)
    }
  }
}

/// The chat's title. It never names a Bot or a project.
struct PanelTitle: View {
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      if let agent = store.panelAgent {
        IdentityGlyph(icon: AgentLabel.icon(agent)).foregroundStyle(glass.agent)
      }
      Text(verbatim: store.panelTitle).font(CompanionType.label.medium).foregroundStyle(glass.secondary)
        .lineLimit(1).truncationMode(.tail)
    }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }
}

/// Leaves the Worker for the chat that started it. There is only room for the arrow.
private struct StickyBack: View {
  let store: CompanionStore

  var body: some View {
    IconAction("Back to Chat", "arrow-left", side: 20, size: 12, svg: true) {
      Task { await store.closeWorker() }
    }
  }
}

// elyx: blocks/notch-dock.elyx#stickyHeader
private struct StickyHeader: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 12) {
      HStack(spacing: 4) {
        if store.workerView != nil { StickyBack(store: store) }
        PanelTitle(store: store)
      }.frame(maxWidth: .infinity, alignment: .leading)
      ExpandButton(ui: ui)
    }.padding(.leading, store.workerView == nil ? 16 : 8).padding(.trailing, 8).frame(height: 40)
      .overlay(alignment: .bottom) {
        Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline)
      }
  }
}

/// Always dark, like the housing. A click beside the title and the button folds the panel.
// elyx: blocks/notch-dock.elyx#stickyHardware
private struct StickyBand: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let band: StickyChat.Band

  var body: some View {
    HStack(spacing: 0) {
      HStack(spacing: 4) {
        if store.workerView != nil { StickyBack(store: store) }
        PanelTitle(store: store)
      }.padding(.leading, 12).padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
      Color.clear.frame(width: band.housing)
      ExpandButton(ui: ui, onBlack: true).padding(.trailing, 12).padding(.leading, 8)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }.frame(height: band.height).contentShape(Rectangle()).onTapGesture { ui.onSticky() }
      .environment(\.colorScheme, .dark)
  }
}

/// Opens the window on the same chat.
// elyx: blocks/notch-dock.elyx#expandButton
struct ExpandButton: View {
  let ui: CompanionUI
  var onBlack = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button {
      ui.onExpand()
    } label: {
      let content = HStack(spacing: 4) {
        Glyph("move-diagonal")
        Text("Expand").font(CompanionType.caption.medium).fixedSize()
      }.foregroundStyle(glass.primary).padding(.leading, 8).padding(.trailing, 10)
      if onBlack {
        content.frame(height: 20).background(.white.opacity(0.12), in: Capsule())
      } else {
        content.frame(height: 24).glassSurface(.control, in: Capsule())
      }
    }.glassControl().fixedSize().help("Open Window ⌘O").accessibilityLabel("Expand")
  }
}

/// The three modes and their avatars. A name would cover the chat, so only VoiceOver has them.
// elyx: blocks/notch-dock.elyx#stickyRail
private struct StickyRail: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 0) {
      ModeStrip(ui: ui, mode: store.mode, rail: true)
      Rectangle().fill(glass.strong).frame(width: 28, height: 1).frame(height: 8)
      FadingScroll(axis: .vertical, leading: 18, trailing: 18) {
        VStack(spacing: 4) {
          ForEach(store.snapshot.railGroups(store.mode)) { group in
            StickyRailItem(ui: ui, group: group, selected: store.group?.id == group.id)
          }
        }.frame(width: CompanionLayout.rail).padding(.bottom, 8)
      }
    }.padding(.top, 8).frame(width: CompanionLayout.rail).frame(maxHeight: .infinity, alignment: .top)
  }
}

private struct StickyRailItem: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let selected: Bool
  @State private var hovered = false

  var body: some View {
    let activity = group.header.visibleActivity()
    let name = [group.header.title, activity.label].compactMap { $0 }.joined(separator: " · ")
    Button {
      ui.select(ui.store.snapshot.railTarget(group))
    } label: {
      SidebarAvatar(row: group.header, size: 18, mark: activity.mark)
        .frame(width: 28, height: 28).rowSurface(selected: selected, hovered: hovered)
        .contentShape(Rectangle())
    }.glassControl().onHover { hovered = $0 }
      .accessibilityLabel(Text(verbatim: name)).accessibilityAddTraits(selected ? .isSelected : [])
  }
}
