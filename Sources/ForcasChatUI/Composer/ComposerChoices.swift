import OrcaProtocol
import SwiftUI

enum ComposerMenu: Equatable {
  case permission, model, context

  var title: String {
    switch self {
    case .permission: "Permission mode"
    case .model: "Model & effort"
    case .context: "Context usage"
    }
  }
}

func permissionLabel(_ mode: String) -> String {
  switch mode {
  case "ask": "Ask"
  case "auto": "Auto"
  case "full-access": "Full access"
  case "accept-edits": "Accept edits"
  default: mode
  }
}

func permissionIcon(_ mode: String) -> String {
  switch mode {
  case "accept-edits": "checkmark.shield"
  case "full-access": "lock.open"
  default: "shield"
  }
}

struct ComposerChoices: View {
  let menu: ComposerMenu
  let state: ChatComposerState
  let actions: ChatComposerActions
  let dismiss: () -> Void
  @State private var hover: String?
  @State private var modelQuery = ""
  @State private var modelIndex = 0
  @FocusState private var searching: Bool
  @Environment(\.glassPalette) private var glass
  private var options: OrcaComposerOptions { state.currentOptions }
  private var current: OrcaModel? { state.currentModel }
  private var matches: [OrcaModel] {
    let catalog = state.catalog?.models ?? []
    guard !modelQuery.isEmpty else { return catalog }
    return catalog.filter {
      $0.label.localizedCaseInsensitiveContains(modelQuery)
        || $0.id.localizedCaseInsensitiveContains(modelQuery)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        Text(verbatim: menu.title).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
        Spacer(minLength: 0)
        if menu == .model {
          iconButton("arrow.clockwise", "Refresh models") { Task { await actions.reload() } }
        }
        iconButton("xmark", "Close", dismiss)
      }.padding(.leading, 8).frame(height: 24)
      switch menu {
      case .permission: permissions
      case .model: models
      case .context: context
      }
    }.composerPopup().onExitCommand(perform: dismiss)
  }

  private func iconButton(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 11)).foregroundStyle(glass.secondary)
        .frame(width: 24, height: 24).glassBox(hover == icon ? glass.hover : .clear, radius: 5)
    }.composerControl().help(title).accessibilityLabel(title)
      .onHover { hover = $0 ? icon : nil }
  }

  private var permissions: some View {
    let modes = OrcaComposerOptions.permissions(state.agent)
    return VStack(spacing: 0) {
      ForEach(modes.isEmpty ? [options.permission].compactMap { $0 } : modes, id: \.self) { value in
        option(
          permissionLabel(value), icon: permissionIcon(value), selected: options.permission == value,
          enabled: state.changeOptions && modes.contains(value)
        ) {
          await actions.change("permissionMode", value)
        }
      }
      if let interaction = options.interaction {
        separator.frame(height: 8)
        option("Plan mode", icon: "checklist", selected: interaction == "plan", enabled: state.changeOptions)
        {
          await actions.change("interactionMode", interaction == "plan" ? "default" : "plan")
        }
      }
    }
  }

  @ViewBuilder
  private var models: some View {
    let entries = matches
    let tiers = current?.serviceTiers ?? []
    let effort = state.effort ?? (state.customSelection ? nil : state.catalog?.currentEffort)
    let fast = current?.supportsFastMode == false ? nil : options.fastMode
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(glass.tertiary)
      TextField("", text: $modelQuery, prompt: Text("Search models").foregroundColor(glass.tertiary))
        .glassInput(size: 12).focused($searching).foregroundStyle(glass.primary)
        .accessibilityLabel("Search models")
        .onAppear { searching = true }
        .onSubmit {
          if entries.indices.contains(modelIndex) { chooseModel(entries[modelIndex]) }
        }
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
          guard !entries.isEmpty, (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
          else { return .ignored }
          modelIndex = (modelIndex + (key.key == .upArrow ? entries.count - 1 : 1)) % entries.count
          return .handled
        }
      if !modelQuery.isEmpty { iconButton("xmark.circle.fill", "Clear search") { modelQuery = "" } }
    }.padding(.horizontal, 8).frame(height: 28)
      .glassBox(glass.card, radius: 8, stroke: searching ? glass.focus : glass.subtle, width: 0.75)
    modelList(entries)
    if state.customSelection {
      option("Session default", icon: "arrow.uturn.backward", selected: false, enabled: state.changeModel) {
        await actions.chooseModel(nil)
      }
    }
    if let current, current.effortsKnown, !current.efforts.isEmpty {
      separator
      Text("Reasoning effort").padding(.leading, 8).font(.system(size: 11)).foregroundStyle(glass.secondary)
        .frame(height: 20)
      segments(
        current.efforts.map { ($0.id, $0.label) }, selected: effort ?? current.defaultEffort,
        enabled: state.changeModel
      ) { id in
        await actions.chooseModel(.init(model: current.id, effort: id))
      }
    }
    if !tiers.isEmpty {
      segments(
        tiers.map { ($0, $0.capitalized) }, selected: options.serviceTier, enabled: state.changeOptions
      ) {
        await actions.change("serviceTier", $0)
      }.accessibilityLabel("Service tier")
    }
    if let fast {
      Button {
        Task { await actions.change("fastMode", String(!fast)) }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: fast ? "bolt.fill" : "bolt").foregroundStyle(fast ? glass.amber : glass.secondary)
          Text("Fast mode")
          Spacer(minLength: 4)
          Capsule(style: .continuous).fill(fast ? glass.accent : glass.strong).frame(width: 28, height: 16)
            .overlay(alignment: fast ? .trailing : .leading) {
              Circle().fill(fast ? glass.inverted : glass.sheet).frame(width: 12, height: 12).padding(2)
            }.animation(.spring(duration: 0.18), value: fast)
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(glass.primary)
          .padding(.horizontal, 8).frame(height: 28).glassBox(glass.card, radius: 8, stroke: glass.subtle)
      }.composerControl().disabled(!state.changeOptions).accessibilityValue(fast ? "On" : "Off")
    }
  }

  private func modelList(_ entries: [OrcaModel]) -> some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(spacing: 0) {
          if entries.isEmpty {
            Text(state.catalog?.loading == true ? "Loading models…" : "No models found")
              .foregroundStyle(glass.secondary).font(.system(size: 11)).frame(height: 28)
          }
          ForEach(Array(entries.enumerated()), id: \.element.id) { index, row in
            Button {
              chooseModel(row)
            } label: {
              HStack(spacing: 8) {
                Text(verbatim: row.label).font(.chat(12)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if current?.id == row.id {
                  Image(systemName: "checkmark").font(.system(size: 11, weight: .medium))
                }
              }.padding(.horizontal, 8).frame(height: 28).foregroundStyle(glass.primary)
                .glassBox(
                  modelIndex == index ? glass.active : .clear, radius: 6,
                  stroke: modelIndex == index ? glass.subtle : .clear)
            }.composerControl().disabled(!state.changeModel).id(index)
              .onHover { if $0 { modelIndex = index } }
          }
        }
      }.frame(height: 28 * CGFloat(max(1, min(entries.count, state.customSelection ? 3 : 4))))
        .scrollIndicators(.never, axes: [.vertical, .horizontal])
        .onAppear {
          modelIndex = entries.firstIndex { $0.id == current?.id } ?? 0
          reader.scrollTo(modelIndex, anchor: .center)
        }
        .onChange(of: modelQuery) {
          modelIndex = modelQuery.isEmpty ? entries.firstIndex { $0.id == current?.id } ?? 0 : 0
          reader.scrollTo(modelIndex)
        }
        .onChange(of: current?.id) {
          if let selected = entries.firstIndex(where: { $0.id == current?.id }) { modelIndex = selected }
        }
        .onChange(of: modelIndex) { reader.scrollTo(modelIndex) }
    }
  }

  private func chooseModel(_ model: OrcaModel) {
    guard state.changeModel else { return }
    modelQuery = ""
    if model.id != current?.id { Task { await actions.chooseModel(.init(model: model.id)) } }
  }

  private func segments(
    _ items: [(String, String)], selected: String?, enabled: Bool,
    choose: @escaping @MainActor (String) async -> Void
  ) -> some View {
    let row = HStack(spacing: 4) {
      ForEach(items.indices, id: \.self) { index in
        let (id, label) = items[index]
        let active = id == selected
        Button {
          Task { await choose(id) }
        } label: {
          Text(verbatim: label).font(.chat(11, medium: active))
            .lineLimit(1).truncationMode(.tail).foregroundStyle(active ? glass.primary : glass.secondary)
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 24)
            .glassBox(
              active ? glass.thumb : hover == id ? glass.hover : .clear, radius: 5,
              stroke: active ? glass.subtle : .clear)
        }.composerControl().disabled(!enabled).onHover { hover = $0 ? id : nil }
          .accessibilityAddTraits(active ? .isSelected : [])
      }
    }
    return ViewThatFits(in: .horizontal) {
      row
      ScrollView(.horizontal) { row.fixedSize() }.scrollIndicators(.never, axes: [.vertical, .horizontal])
    }.frame(height: 24).padding(2).glassBox(glass.track, radius: 8)
  }

  @ViewBuilder
  private var context: some View {
    if let usage = state.contextUsage {
      let percent = usage.percent
      let tint = ComposerContextRing.tint(percent, glass)
      let rows = usage.categories.filter { $0.tokens > 0 }.sorted { $0.tokens > $1.tokens }
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 4) {
          if let used = usage.tokens {
            if let window = usage.window, window > 0 {
              Text("\(used) / \(window) tokens")
            } else {
              Text("Used · \(used) tokens")
            }
          } else {
            Text("Used")
          }
          Spacer(minLength: 0)
          Text(verbatim: "\(max(0, percent))%").foregroundStyle(tint).fontWeight(.medium)
        }.font(.system(size: 11)).monospacedDigit().foregroundStyle(glass.primary)
        Capsule(style: .continuous).fill(glass.strong).frame(height: 4)
          .overlay(alignment: .leading) {
            GeometryReader { proxy in
              Capsule(style: .continuous).fill(tint).frame(
                width: proxy.size.width * ComposerContextRing.fraction(percent))
            }
          }
        if !rows.isEmpty {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                  Text(verbatim: row.name).lineLimit(1).truncationMode(.tail)
                  if row.deferred { Text("Deferred").font(.system(size: 10)).foregroundStyle(glass.tertiary) }
                  Spacer(minLength: 0)
                  Text("\(row.tokens)").foregroundStyle(glass.primary).monospacedDigit()
                }.font(.system(size: 11)).foregroundStyle(glass.secondary).frame(height: 24)
              }
            }
          }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: CGFloat(min(6, rows.count) * 24))
        }
      }.padding(.horizontal, 8).padding(.vertical, 8)
    }
    if state.supportsCompact {
      separator
      option(
        "Compact", icon: "arrow.down.right.and.arrow.up.left", selected: false,
        enabled: state.canSend || state.canQueue
      ) {
        await actions.compact()
      }
    }
  }

  private var separator: some View {
    Rectangle().fill(glass.strong).frame(height: 0.5).padding(.horizontal, 8)
  }

  private func option(
    _ title: String, icon: String, selected: Bool, enabled: Bool,
    _ action: @escaping @MainActor () async -> Void
  ) -> some View {
    Button {
      dismiss()
      Task { await action() }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: icon).frame(width: 14).foregroundStyle(glass.secondary)
        Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)) }
      }.font(.chat(12, medium: selected)).foregroundStyle(glass.primary)
        .padding(.horizontal, 8).frame(height: 28).glassBox(
          hover == title ? glass.hover : selected ? glass.active : .clear,
          radius: 6, stroke: selected && hover != title ? glass.subtle : .clear)
    }.composerControl().disabled(!enabled).onHover { hover = $0 ? title : nil }
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
