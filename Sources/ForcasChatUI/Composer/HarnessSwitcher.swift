import OrcaProtocol
import SwiftUI

/// The text view keeps the keyboard while a panel is open. It hands its keys to the panel first.
@MainActor
final class ComposerMenuKeys {
  private var owner: UUID?
  private var handler: (@MainActor (ComposerKey) -> Bool)?

  func install(_ owner: UUID, _ handler: @escaping @MainActor (ComposerKey) -> Bool) {
    self.owner = owner
    self.handler = handler
  }

  /// A panel that fades out must not take the keys of the one that replaced it.
  func remove(_ owner: UUID) {
    guard self.owner == owner else { return }
    self.owner = nil
    handler = nil
  }

  func handle(_ key: ComposerKey) -> Bool { handler?(key) ?? false }
}

/// As wide as its content, up to a limit.
struct WidthCap: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    let ideal = view.sizeThatFits(.unspecified)
    let width = min(proposal.width ?? limit, limit)
    return ideal.width <= width ? ideal : view.sizeThatFits(.init(width: width, height: proposal.height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
  }
}

/// The Agent, model and effort of the next message.
struct HarnessControl: View {
  let state: ChatComposerState
  let isOpen: Bool
  let icon: ((String, CGFloat) async -> Image?)?
  let open: () -> Void
  @State private var isHovered = false
  @Environment(\.glassPalette) private var glass

  static func effort(_ state: ChatComposerState) -> String? { state.effortLabel ?? state.effort }
  static func model(_ state: ChatComposerState) -> String {
    state.modelLabel ?? state.currentModel?.label ?? "Model"
  }
  static func title(_ state: ChatComposerState) -> String {
    [model(state), effort(state)].compactMap(\.self).joined(separator: " · ")
  }

  var body: some View {
    let title = Self.title(state)
    Group {
      if state.opensHarness {
        Button(action: open) { label }
          .composerControl().accessibilityLabel(ComposerMenu.harness.title).accessibilityValue(title)
          .onHover { isHovered = $0 }
      } else {
        label.accessibilityElement(children: .ignore).accessibilityLabel(title)
      }
    }.help(title)
  }

  private var label: some View {
    let isFixed = !state.opensHarness
    return WidthCap(limit: 200) {
      HStack(spacing: 4) {
        if let agent = state.harness?.current ?? state.agent { AgentIcon(agent: agent, load: icon) }
        if let next = state.harness?.next {
          DesignIcon("chevron-right").foregroundStyle(glass.secondary)
          AgentIcon(agent: next, load: icon)
        }
        HStack(spacing: 0) {
          Text(verbatim: Self.model(state)).lineLimit(1).truncationMode(.tail)
          if let effort = Self.effort(state) {
            Text(verbatim: " · " + effort).lineLimit(1).fixedSize()
          }
        }.font(.chat(11, medium: true)).foregroundStyle(isFixed ? glass.secondary : glass.primary)
        if !isFixed {
          DesignIcon("chevron-down").rotationEffect(.degrees(isOpen ? 180 : 0))
            .foregroundStyle(isOpen ? glass.primary : glass.secondary)
        }
      }.padding(.horizontal, 8).frame(height: 24)
        .glassBox(isOpen ? glass.active : isHovered && !isFixed ? glass.accentPrimarySoft : .clear, radius: 8)
    }
  }
}

/// The panel above the composer: Agents, then models, then effort. A click stages the choice, and the next
/// message carries it.
struct HarnessPanel: View {
  static let width: CGFloat = 288
  let state: ChatComposerState
  let actions: ChatComposerActions
  let keys: ComposerMenuKeys
  let dismiss: () -> Void

  var body: some View {
    if let harness = state.harness, let question = harness.question {
      HarnessConfirm(from: harness.current, question: question, actions: actions, keys: keys)
    } else {
      HarnessMenu(state: state, actions: actions, keys: keys, dismiss: dismiss)
    }
  }
}

struct HarnessMenu: View {
  /// What the arrow keys go through.
  enum Stop: Hashable {
    case agent(String)
    case more
    case model(String)
  }

  let state: ChatComposerState
  let actions: ChatComposerActions
  let keys: ComposerMenuKeys
  let dismiss: () -> Void
  @State private var owner = UUID()
  @State private var highlighted: Stop?
  @State private var showsMore = false
  @Environment(\.glassPalette) private var glass

  private var models: [OrcaModel] { state.pickerModels }

  static func stops(_ state: ChatComposerState, more: Bool) -> [Stop] {
    let layout = state.harness?.layout ?? (cells: [], more: [])
    let isOpen: (ComposerHarness.Agent) -> Bool = { allows($0, in: state.harness) }
    if more { return layout.more.filter(isOpen).map { .agent($0.id) } }
    let models = state.changeModel ? state.pickerModels : []
    let agents = layout.cells.filter(isOpen).map { Stop.agent($0.id) }
    let list: [Stop] = layout.more.isEmpty || state.harness?.canSwitch != true ? [] : [.more]
    return agents + list + models.map { .model($0.id) }
  }

  static func allows(_ agent: ComposerHarness.Agent, in harness: ComposerHarness?) -> Bool {
    agent.id == harness?.current || (harness?.canSwitch == true && agent.note == nil)
  }

  var body: some View {
    let layout = state.harness?.layout ?? (cells: [], more: [])
    VStack(alignment: .leading, spacing: 8) {
      if !layout.cells.isEmpty {
        agents(layout.cells, hasMore: !layout.more.isEmpty)
        rule
      }
      modelList
      tuning
      if let problem = state.harness?.problem {
        footer(problem).foregroundStyle(glass.error)
      } else if let note = state.harness?.note {
        footer(note).foregroundStyle(glass.secondary)
      }
    }
    .padding(12).frame(width: HarnessPanel.width).glassSurface(.panel)
    .overlay(alignment: .topLeading) { if showsMore { moreAgents(layout.more) } }
    .accessibilityElement(children: .contain).accessibilityLabel(ComposerMenu.harness.title)
    .onChange(of: state, initial: true) { keys.install(owner, handle) }
    .onDisappear { keys.remove(owner) }
  }

  // MARK: - Agents

  private func agents(_ cells: [ComposerHarness.Agent], hasMore: Bool) -> some View {
    let column = GridItem(.flexible(), spacing: 4)
    return LazyVGrid(columns: [column, column], spacing: 4) {
      ForEach(cells) { row($0) }
      if hasMore {
        let isLocked = state.harness?.canSwitch != true
        HarnessRow(
          title: "More Agents…", isHighlighted: showsMore || highlighted == .more, isEnabled: !isLocked,
          opacity: isLocked ? 0.45 : 1
        ) {
          pick(.more)
        } icon: {
          DesignIcon("plug").foregroundStyle(glass.secondary)
        }.onHover { hover(.more, $0) }
      }
    }
  }

  private func row(_ agent: ComposerHarness.Agent) -> some View {
    let harness = state.harness
    let isCurrent = agent.id == harness?.current
    let isLocked = harness?.canSwitch != true && !isCurrent
    let isOpen = Self.allows(agent, in: harness)
    let note = isCurrent && harness?.next != nil ? "Current" : isLocked || isCurrent ? nil : agent.note
    return HarnessRow(
      title: agent.name, note: note, isChosen: agent.id == harness?.chosen,
      isHighlighted: highlighted == .agent(agent.id), isEnabled: isOpen, opacity: isLocked ? 0.45 : 1
    ) {
      pick(.agent(agent.id))
    } icon: {
      AgentIcon(agent: agent.id, load: actions.agentIcon)
    }.onHover { hover(.agent(agent.id), $0 && isOpen) }
  }

  private func moreAgents(_ rest: [ComposerHarness.Agent]) -> some View {
    ScrollView {
      VStack(spacing: 0) { ForEach(rest) { row($0) } }
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .frame(height: CGFloat(min(6, rest.count) * 28))
      .padding(4).frame(width: 264).glassSurface(.compactPanel).padding(.leading, 12).padding(.top, 76)
  }

  // MARK: - Models

  /// Four rows, then it scrolls. The panel grows upward, so a long list would leave a small window.
  private var modelList: some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(spacing: 0) {
          if models.isEmpty {
            let isLoading = state.shownCatalog?.loading == true || state.harness?.isLoading == true
            Text(isLoading ? "Loading models…" : "No models found").font(.chat(11))
              .foregroundStyle(glass.secondary).padding(.horizontal, 8)
              .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
          }
          ForEach(models) { model in
            let isChosen = model.id == state.currentModel?.id
            HarnessRow(
              title: model.label,
              note: model.legacy ? "Legacy" : model.effortsKnown && model.efforts.isEmpty ? "No effort" : nil,
              isChosen: isChosen, isHighlighted: highlighted == .model(model.id),
              isEnabled: state.changeModel, opacity: state.changeModel ? 1 : 0.45, checks: isChosen
            ) {
              pick(.model(model.id))
            } icon: {
              EmptyView()
            }.id(model.id).onHover { hover(.model(model.id), $0) }
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: CGFloat(max(1, min(4, models.count)) * 28))
        .onChange(of: state.currentModel?.id, initial: true) { _, id in
          if let id { reader.scrollTo(id, anchor: .center) }
        }
        .onChange(of: highlighted) { _, stop in if case .model(let id)? = stop { reader.scrollTo(id) } }
    }
  }

  // MARK: - Effort and speed

  @ViewBuilder
  private var tuning: some View {
    let model = state.currentModel
    let efforts = model?.effortsKnown == true ? model?.efforts ?? [] : []
    // These two belong to the Agent that runs now.
    let isStaged = state.harness?.next != nil
    let tiers = isStaged ? [] : model?.serviceTiers ?? []
    let fast = isStaged || model?.supportsFastMode == false ? nil : state.currentOptions.fastMode
    if !efforts.isEmpty || !tiers.isEmpty || fast != nil {
      rule
      VStack(alignment: .leading, spacing: 4) {
        if let model, !efforts.isEmpty {
          caption("Effort")
          HarnessLevels(
            levels: efforts.map { .init(id: $0.id, label: $0.label) },
            selected: Self.effort(of: model, in: state), isEnabled: state.changeModel
          ) { id in
            await actions.chooseModel(.init(model: model.id, effort: id))
          }
        }
        if !tiers.isEmpty {
          caption("Service Tier")
          HarnessLevels(
            levels: tiers.map { .init(id: $0, label: $0.capitalized) },
            selected: state.currentOptions.serviceTier, isEnabled: state.changeOptions
          ) { id in
            await actions.change("serviceTier", id)
          }
        }
        if let fast { fastMode(fast) }
      }
    }
  }

  static func effort(of model: OrcaModel, in state: ChatComposerState) -> String? {
    if let effort = state.effort { return effort }
    let inherited = state.customSelection ? nil : state.shownCatalog?.currentEffort
    return inherited ?? model.defaultEffort
  }

  private func fastMode(_ isOn: Bool) -> some View {
    Button {
      Task { await actions.change("fastMode", String(!isOn)) }
    } label: {
      HStack(spacing: 8) {
        Text("Fast Mode").font(.chat(11)).foregroundStyle(glass.primary)
        Spacer(minLength: 0)
        Capsule(style: .continuous).fill(isOn ? glass.inkButton : glass.strong).frame(width: 32, height: 16)
          .overlay(alignment: isOn ? .trailing : .leading) {
            Circle().fill(isOn ? glass.inverted : glass.primary).frame(width: 12, height: 12).padding(2)
          }
      }.padding(.horizontal, 8).frame(height: 28)
    }.composerControl().disabled(!state.changeOptions).accessibilityValue(isOn ? "On" : "Off")
  }

  private func caption(_ text: String) -> some View {
    Text(verbatim: text).font(.chat(11)).foregroundStyle(glass.secondary)
      .padding(.horizontal, 8).frame(height: 16)
  }

  private func footer(_ text: String) -> some View {
    Text(verbatim: text).font(.chat(10)).lineLimit(2).padding(.horizontal, 8)
      .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
  }

  private var rule: some View {
    Rectangle().fill(glass.strong).frame(height: 0.5).frame(height: 4)
  }

  // MARK: - Choosing

  private func hover(_ stop: Stop, _ isOver: Bool) {
    if isOver { highlighted = stop } else if highlighted == stop { highlighted = nil }
  }

  private func pick(_ stop: Stop) {
    guard Self.stops(state, more: showsMore).contains(stop) else { return }
    switch stop {
    case .more:
      showsMore.toggle()
      highlighted = nil
    case .agent(let id):
      showsMore = false
      Task { await actions.chooseAgent(id) }
    case .model(let id):
      showsMore = false
      guard id != state.currentModel?.id else { return }
      Task { await actions.chooseModel(.init(model: id)) }
    }
  }

  private func handle(_ key: ComposerKey) -> Bool {
    switch key {
    case .up, .down:
      let stops = Self.stops(state, more: showsMore)
      guard !stops.isEmpty else { return true }
      let step = key == .down ? 1 : stops.count - 1
      let start = key == .down ? stops.count - 1 : 0
      let index = highlighted.flatMap { stops.firstIndex(of: $0) } ?? start
      highlighted = stops[(index + step) % stops.count]
      return true
    case .submit(command: false):
      if let highlighted { pick(highlighted) } else { dismiss() }
      return true
    case .escape:
      guard showsMore else { return false }
      showsMore = false
      highlighted = nil
      return true
    case .tab: return true
    case .submit, .steerHead: return false
    }
  }
}

private struct HarnessRow<Icon: View>: View {
  let title: String
  var note: String?
  var isChosen = false
  let isHighlighted: Bool
  let isEnabled: Bool
  var opacity = 1.0
  var checks = false
  let action: () -> Void
  @ViewBuilder let icon: () -> Icon
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        icon()
        Text(verbatim: title).font(.chat(12, medium: isChosen)).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(isEnabled ? glass.primary : glass.secondary)
        Spacer(minLength: 0)
        if let note {
          Text(verbatim: note).font(.chat(10)).foregroundStyle(glass.secondary).lineLimit(1).fixedSize()
        }
        if checks { DesignIcon("check").foregroundStyle(glass.primary) }
      }.padding(.horizontal, 8).frame(height: 28)
        .glassBox(isChosen ? glass.active : isHighlighted ? glass.hover : .clear, radius: 8)
    }.composerControl(disabled: opacity).disabled(!isEnabled)
      .accessibilityAddTraits(isChosen ? .isSelected : [])
  }
}

/// A few levels side by side. It scrolls when their names need more room.
struct HarnessLevels: View {
  struct Level: Identifiable, Equatable {
    let id: String
    let label: String
  }

  let levels: [Level]
  let selected: String?
  let isEnabled: Bool
  let choose: (String) async -> Void
  @State private var hovered: String?
  @Environment(\.glassPalette) private var glass

  var body: some View {
    ViewThatFits(in: .horizontal) {
      row
      ScrollView(.horizontal) { row.fixedSize() }.scrollIndicators(.never, axes: [.vertical, .horizontal])
    }.padding(4).frame(height: 28).background(glass.track, in: Capsule(style: .continuous))
      .overlay { Capsule(style: .continuous).strokeBorder(glass.hairline, lineWidth: 0.5) }
  }

  private var row: some View {
    HStack(spacing: 0) {
      ForEach(levels) { level in
        let isOn = level.id == selected
        Button {
          Task { await choose(level.id) }
        } label: {
          Text(verbatim: level.label).font(.chat(11, medium: isOn)).lineLimit(1)
            .foregroundStyle(isOn ? glass.primary : glass.secondary)
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
            .background(
              isOn ? glass.thumb : hovered == level.id ? glass.hover : .clear,
              in: Capsule(style: .continuous))
        }.composerControl().disabled(!isEnabled).onHover { hovered = $0 ? level.id : nil }
          .accessibilityAddTraits(isOn ? .isSelected : [])
      }
    }
  }
}

/// Main Chat's Agent is also the Bot's default, so its switch asks once.
struct HarnessConfirm: View {
  let from: String
  let question: ComposerHarness.Question
  let actions: ChatComposerActions
  let keys: ComposerMenuKeys
  @State private var owner = UUID()
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 4) {
        AgentIcon(agent: from, load: actions.agentIcon, size: 16).opacity(0.6)
        DesignIcon("chevron-right").foregroundStyle(glass.secondary)
        AgentIcon(agent: question.agent, load: actions.agentIcon, size: 16)
      }.frame(height: 16)
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: question.title).font(.system(size: 13, weight: .semibold))
          .foregroundStyle(glass.primary)
        Text(verbatim: question.detail).font(.chat(12)).foregroundStyle(glass.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Cancel", action: actions.dismissAgentQuestion).buttonStyle(ChatActionStyle())
        Button("Switch") { confirm() }.buttonStyle(ChatActionStyle(prominent: true))
      }
    }
    .padding(16).frame(width: HarnessPanel.width).glassSurface(.panel)
    .accessibilityElement(children: .contain).accessibilityLabel(question.title)
    .onAppear { keys.install(owner, handle) }
    .onDisappear { keys.remove(owner) }
  }

  private func confirm() { Task { await actions.confirmAgent() } }

  private func handle(_ key: ComposerKey) -> Bool {
    switch key {
    case .submit(command: false): confirm()
    case .escape: actions.dismissAgentQuestion()
    case .up, .down, .tab: break
    case .submit, .steerHead: return false
    }
    return true
  }
}
