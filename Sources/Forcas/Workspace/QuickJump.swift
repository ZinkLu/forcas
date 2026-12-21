import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// Keep selection on the same destination when a host refresh inserts or reorders results.
struct JumpSelection {
  var id: QuickDestination.ID?

  func current(in items: [QuickDestination]) -> QuickDestination? {
    items.first { $0.id == id } ?? items.first
  }

  mutating func move(_ step: Int, in items: [QuickDestination]) {
    guard !items.isEmpty else {
      id = nil
      return
    }
    let index = items.firstIndex { $0.id == id } ?? 0
    id = items[(index + step % items.count + items.count) % items.count].id
  }
}

/// A worktree inherits its project's artwork. A chat has its own provider identity even when the
/// search destination uses the parent bot's avatar.
struct JumpIdentity {
  var avatar: CompanionRow?
  var icon: CompanionIcon
  var detail: String
  var isTerminal = false

  @MainActor init(_ item: QuickDestination, store: CompanionStore) {
    icon = item.icon
    detail = item.detail
    guard case .show(let target) = item.id else { return }
    isTerminal = target.isTerminal || target.mode == .term
    switch target {
    case .bot(let source, let bot, let chat):
      let group = store.snapshot.bots.first { $0.id == .bot(source: source, bot: bot, chat: nil) }
      let agent = group?.rows.first { $0.id == target }?.agent ?? group?.header.agent
      if chat != nil, let name = CommandIcons.agent(agent) {
        icon = .asset(name)
      } else {
        avatar = group?.header
      }
      detail = store.hosts.first { $0.id == source }?.title ?? item.detail
    case .project(let source, _):
      avatar = store.snapshot.projects.first { $0.id == target }?.header
      detail = store.hosts.first { $0.id == source }?.title ?? item.detail
    case .worktree(_, _, nil):
      avatar =
        store.snapshot.projects.first { group in
          store.worktrees(for: group.id).contains { $0.id == target }
        }?.header
    case .worktree, .terminal, .host:
      // The projected icon uses the actual foreground command, which can differ from the tab title.
      break
    }
  }
}

struct QuickJump: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var ports: PortForwardCenter
  @State var query = ""
  @State private var selection = JumpSelection()
  @State private var keyboardPointer: CGPoint?
  @State private var presented = false
  @FocusState private var focused: Bool
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var matches: [QuickDestination] {
    let items = store.quickJump(query)
    return items.filter(\.primary) + items.filter { !$0.primary }
  }

  var body: some View {
    let current = matches
    let active = selection.current(in: current)
    let visible = presented || !runtime || reduceMotion
    VStack(spacing: 0) {
      search
      results(current, active: active?.id)
      footer
    }.frame(width: 528).panelSurface(radius: 16)
      .scaleEffect(visible ? 1 : 0.97).opacity(visible ? 1 : 0)
      .defaultFocus($focused, true)
      .onAppear {
        if runtime { focused = true }
        withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.88)) {
          presented = true
        }
        ui.onNavigate = { step in
          // Scrolling a keyboard selection under a stationary pointer must not reselect that row.
          keyboardPointer = NSEvent.mouseLocation
          selection.move(step, in: matches)
        }
      }
      .onDisappear {
        if ui.overlay == .quickJump { ui.onNavigate = nil }
      }
      .onExitCommand { ui.show(nil) }
      .task { if runtime { await store.prefetchAll() } }
  }

  private var search: some View {
    HStack(spacing: 12) {
      Glyph("search", size: 16).foregroundStyle(glass.accent)
      TextField("", text: $query, prompt: Text("Quick jump…").foregroundColor(glass.tertiary))
        .textFieldStyle(.plain).focusEffectDisabled().tint(glass.accent).font(CompanionType.title.regular)
        .foregroundStyle(glass.primary).focused($focused).accessibilityLabel("Quick Jump")
        .onSubmit {
          if let item = selection.current(in: matches) { ui.navigate(item) }
        }
      Button {
        ui.show(nil)
      } label: {
        Text("Esc").font(CompanionType.micro.medium).foregroundStyle(glass.tertiary).padding(.horizontal, 4)
          .frame(height: 20).glassBox(glass.sheetSubtle, radius: 4, stroke: glass.subtle)
          .highlightOnHover(radius: 4)
      }.glassControl().accessibilityLabel("Close")
    }.padding(.horizontal, 16).frame(height: 44)
      .overlay(alignment: .bottom) { divider }
  }

  private func results(_ current: [QuickDestination], active: QuickDestination.ID?) -> some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(Array(current.enumerated()), id: \.element.id) { offset, item in
            if offset == 0 || current[offset - 1].primary != item.primary {
              Text(item.primary ? "Bots & Project Worktrees" : "Terminals, SSH Hosts & Ports")
                .font(CompanionType.micro.medium).foregroundStyle(glass.tertiary)
                .padding(.horizontal, 8).frame(height: 22)
            }
            row(item, active: active == item.id).id(item.id)
              .onContinuousHover(coordinateSpace: .global) { phase in
                guard case .active = phase, keyboardPointer != NSEvent.mouseLocation,
                  selection.id != item.id
                else { return }
                keyboardPointer = nil
                selection.id = item.id
              }
          }
        }.padding(8).id("results")
      }.scrollIndicators(.never, axes: [.vertical, .horizontal]).frame(height: 268)
        .overlay {
          if current.isEmpty {
            Text("No results").font(CompanionType.label.regular).foregroundStyle(glass.tertiary)
          }
        }
        .onChange(of: query) {
          keyboardPointer = NSEvent.mouseLocation
          selection.id = nil
          reader.scrollTo("results", anchor: .top)
        }
        .onChange(of: selection.id) { _, next in
          if keyboardPointer != nil, let next { reader.scrollTo(next) }
        }
        .onChange(of: current.map(\.id)) { _, ids in
          if let id = selection.id, !ids.contains(id) { selection.id = nil }
        }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if !store.hosts.isEmpty {
        Text(verbatim: "Hosts: " + store.hosts.map(\.title).joined(separator: " · "))
      }
      Spacer(minLength: 0)
      Text("↑↓ Navigate · ↩ Open").fixedSize()
    }.font(CompanionType.micro.regular).foregroundStyle(glass.tertiary).lineLimit(1).truncationMode(.tail)
      .padding(.horizontal, 16).frame(height: 32).background(glass.sheetSubtle)
      .overlay(alignment: .top) { divider }
  }

  private var divider: some View {
    Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline)
  }

  private func row(_ item: QuickDestination, active: Bool) -> some View {
    let identity = JumpIdentity(item, store: store)
    return Button {
      ui.navigate(item)
    } label: {
      HStack(spacing: 8) {
        if let row = identity.avatar {
          Avatar(row: row, size: 18, highlighted: active, pip: false).frame(width: 16, height: 16)
        } else {
          IdentityGlyph(icon: identity.icon, size: 16).foregroundStyle(
            active ? glass.primary : glass.secondary)
        }
        Text(verbatim: item.title).font(
          !identity.isTerminal && item.activity.emphasized
            ? CompanionType.label.medium : CompanionType.label.regular
        )
        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(
          glass.primary)
        JumpTag(detail: identity.detail, primary: item.primary)
        if !identity.isTerminal && item.activity != .idle { ActivityDot(item.activity.mark) }
      }.padding(.horizontal, 8).frame(height: 36)
        .glassBox(active ? (glass.dark ? glass.selected : glass.subtle) : .clear)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
    }.glassControl().accessibilityAddTraits(active ? .isSelected : [])
  }
}

/// A result's host or kind. A short tag keeps its own width and a long one ends in an ellipsis
/// within 132 pt, so the title keeps the rest of the row.
struct JumpTag: View {
  static let limit: CGFloat = 132
  let detail: String
  let primary: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    TagWidth(limit: Self.limit) {
      Text(verbatim: detail).font(CompanionType.micro.mono).lineLimit(1).truncationMode(.tail)
        .foregroundStyle(primary ? glass.secondary : glass.tertiary)
        .padding(.horizontal, primary ? 8 : 0).frame(height: 20)
        .glassBox(primary ? glass.sheetSubtle : .clear, radius: 4, stroke: primary ? glass.subtle : .clear)
    }.help(detail)
  }
}

/// Offers its content at most `limit` points and keeps the content's own width. A max-width frame
/// would stretch a short tag to the limit, and a fixed size would let a long one overflow.
private struct TagWidth: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    return content.sizeThatFits(.init(width: min(proposal.width ?? limit, limit), height: proposal.height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
      proposal: .init(width: bounds.width, height: bounds.height))
  }
}
