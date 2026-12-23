import OrcaProtocol
import SwiftUI

public struct ChatComposer: View {
  public static let placeholder = "Message, /command, or @file…"
  @Binding private var text: String
  private let state: ChatComposerState
  private let actions: ChatComposerActions
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.controlActiveState) private var activation
  @State private var editor = ComposerEditorHandle()
  @State private var focused = false
  @State private var token: ComposerToken?
  @State private var dismissed: ComposerToken?
  @State private var files: [OrcaComposerCommand] = []
  @State private var highlighted = 0
  @State private var menu: ComposerMenu?
  @State private var hover: ComposerMenu?
  @State private var contextPreview = false
  @State private var insideContext = false
  @State private var commandDown = false
  @State private var dictating = false
  @State private var dropping = false
  @State private var handledFocus: Int?
  private var promptOwnsFocus = false
  private var running: Bool { state.working && !state.waiting }
  private var spring: Animation? { reduce ? nil : .spring(response: 0.22, dampingFraction: 0.88) }
  private var attached: Bool { !state.images.isEmpty || !state.textAttachments.isEmpty }
  private var hasContent: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attached
  }
  private var candidate: ComposerToken? {
    guard focused, state.editable, menu == nil, dismissed != token else { return nil }
    return token
  }
  private var suggestions: [OrcaComposerCommand] {
    guard let candidate else { return [] }
    return candidate.category == .file ? files : candidate.filter(state.availableCommands)
  }

  private var listsCommands: Bool { candidate.map { $0.category != .file } ?? false }

  /// The best match, which can be a skill below every command.
  private func preferredRow(for token: ComposerToken?) -> Int {
    guard let token, token.category != .file else { return 0 }
    return OrcaComposerCatalog.preferred(token.filter(state.availableCommands), query: token.query) ?? 0
  }

  public init(text: Binding<String>, state: ChatComposerState, actions: ChatComposerActions = .init()) {
    _text = text
    self.state = state
    self.actions = actions
  }

  init(
    text: Binding<String>, state: ChatComposerState, initialMenu: ComposerMenu,
    actions: ChatComposerActions = .init()
  ) {
    self.init(text: text, state: state, actions: actions)
    _menu = State(initialValue: initialMenu)
  }

  /// `promptOwnsFocus` is true while a question in this chat waits for an answer and holds the keyboard.
  public init(
    text: Binding<String>, state: ChatComposerState, actions: ChatComposerActions = .init(),
    promptOwnsFocus: Bool
  ) {
    self.init(text: text, state: state, actions: actions)
    self.promptOwnsFocus = promptOwnsFocus
  }

  /// The user could type and deliver a message here right now.
  private var writable: Bool { state.editable && (state.canSend || state.canQueue || state.canSteer) }

  private struct FocusKey: Equatable {
    let request: Int?
    let writable: Bool
    let prompt: Bool
  }
  private var focusKey: FocusKey {
    FocusKey(request: state.focusRequest?.id, writable: writable, prompt: promptOwnsFocus)
  }

  private var draft: some View {
    ComposerEditor(
      text: $text, handle: editor, editable: state.editable,
      placeholder: Self.placeholder,
      onFocus: { active in
        focused = active
        if active { close() } else { dictating = false }
      },
      onToken: { next in
        if token != next {
          token = next
          files = []
          highlighted = preferredRow(for: next)
          dismissed = nil
        }
      }, onKey: handleKey,
      onPaste: { board, selection in
        state.editable && actions.paste(board, selection: selection, images: state.canAttach)
      }
    )
    .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
    .animation(spring, value: text)
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 8) {
      if attached {
        ComposerAttachments(
          images: state.images, text: state.textAttachments, remove: actions.removeImage,
          removeText: actions.removeTextAttachment
        )
        .disabled(!state.editable).transition(.move(edge: .bottom).combined(with: .opacity))
      }
      draft
      ViewThatFits(in: .horizontal) {
        toolbar(compact: false)
        toolbar(compact: true)
      }.frame(height: 28)
    }.padding(12)
      .background {
        Color.clear.contentShape(.rect(cornerRadius: 16, style: .continuous)).onTapGesture {
          close()
          editor.focus()
        }
      }
      .glassSurface(
        .composer(focused: focused || dropping), in: RoundedRectangle(cornerRadius: 16, style: .continuous)
      )
      .animation(reduce ? nil : .easeOut(duration: 0.14), value: focused)
      .background {
        if running && hasContent {
          ComposerEventRegion(onCommand: { commandDown = $0 })
            .onDisappear { commandDown = false }
        }
      }
      .modifier(
        ComposerDrop(
          importImages: actions.importImages, enabled: state.canAttach && state.editable,
          targeted: $dropping)
      )
      .overlay(alignment: .topLeading) { popovers }
  }

  public var body: some View {
    let isListing = !suggestions.isEmpty
    content
      .animation(spring, value: menu)
      .animation(spring, value: isListing)
      .animation(spring, value: attached)
      .animation(spring, value: state.currentOptions.interaction)
      .animation(spring, value: state.currentOptions.goal)
      .onChange(of: activation) {
        if activation == .inactive {
          commandDown = false
          dismissAll()
        }
      }
      .onChange(of: text) { close() }
      // What the pointer alone holds open goes with it.
      .onChange(of: isListing || (menu != nil && !contextPreview)) { _, isOpen in
        if isOpen { actions.menuChanged { dismissAll() } } else { actions.menuChanged(nil) }
      }
      .onDisappear { actions.menuChanged(nil) }
      .onChange(of: state.contextUsage == nil) { _, hidden in
        // The ring leaves with its reading. Don't strand its panel or a hover it can no longer end.
        guard hidden else { return }
        if hover == .context { hover = nil }
        if menu == .context { close() }
      }
      .onChange(of: state.commands) { highlighted = preferredRow(for: token) }
      .task(id: candidate) { await findFiles() }
      .task(id: listsCommands) { if listsCommands { await actions.followCommands() } }
      .task(id: hover == .context || insideContext) { await showContextPreview() }
      .task(id: focusKey) { await claimFocus() }
  }

  private func toolbar(compact: Bool) -> some View {
    HStack(spacing: 4) {
      tool("paperclip", "Attach image", action: actions.attach).disabled(!state.canAttach || !state.editable)
      if let mode = state.currentOptions.permission {
        pickerButton(.permission, permissionLabel(mode), symbol: permissionIcon(mode), compact: compact)
      }
      if state.currentOptions.interaction == "plan" {
        modeChip(
          "/plan", detail: "Exit plan mode",
          remove: {
            await actions.change("interactionMode", "default")
          })
      }
      if let goal = state.currentOptions.goal {
        modeChip("/goal", detail: goal, remove: actions.clearGoal)
      }
      if !running { Spacer(minLength: 4) }
      if state.catalog != nil || state.modelLabel != nil {
        pickerButton(
          .model, modelTitle, symbol: state.currentOptions.fastMode == true ? "bolt.fill" : nil,
          compact: compact)
      }
      if let percent = state.contextUsage?.percent {
        Button {
          present(.context)
        } label: {
          ComposerContextRing(value: percent).glassBox(menu == .context ? glass.hover : .clear, radius: 6)
        }.composerControl().accessibilityLabel("Context usage").accessibilityValue("\(percent)%")
          .onHover { track(.context, over: $0) }
      }
      if running { Spacer(minLength: 2) }
      if let dictate = actions.dictate, !running {
        let active = state.dictating ?? dictating
        tool(active ? "waveform" : "mic", active ? "Stop dictation" : "Dictate", active: active) {
          close()
          editor.focus()
          dictating = !active
          dictate()
        }.disabled(!state.editable)
      }
      ComposerDeliveryControls(
        state: state, hasContent: hasContent, commandDown: commandDown,
        escapeShortcut: !focused && menu == nil && state.editable, submit: submit, stop: stop)
    }
  }

  private func modeChip(_ label: String, detail: String, remove: (() async -> Void)?) -> some View {
    Button {
      if let remove { Task { await remove() } }
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: label).font(.chatMono(10))
        if remove != nil { Image(systemName: "xmark").font(.system(size: 9)) }
      }.foregroundStyle(glass.primary).padding(.horizontal, 8).frame(height: 24)
        .glassBox(glass.accentPrimarySoft, radius: 4, stroke: glass.subtle)
    }.composerControl().fixedSize().disabled(!state.changeOptions || remove == nil)
      .help(detail).accessibilityLabel(remove == nil ? label : "Remove " + label)
      .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .leading)))
  }

  private var modelTitle: String {
    let label = state.modelLabel ?? state.currentModel?.label ?? "Model"
    if let effort = state.effortLabel ?? state.effort { return label + " · " + effort }
    return label
  }

  private func pickerButton(_ item: ComposerMenu, _ title: String, symbol: String?, compact: Bool)
    -> some View
  {
    Button {
      present(item)
    } label: {
      HStack(spacing: 4) {
        if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
        if !compact || item == .model {
          Text(verbatim: title).font(.chat(11, medium: true))
            .lineLimit(1).truncationMode(.tail)
        }
        if !running {
          Image(systemName: "chevron.down").font(.system(size: 8, weight: .medium))
            .foregroundStyle(glass.tertiary)
        }
      }.foregroundStyle(glass.secondary)
        .padding(.horizontal, compact ? 4 : 8).frame(height: 24)
        .glassBox(
          item == .permission ? glass.accentPrimarySoft : .clear, radius: 8,
          stroke: menu == item || hover == item ? glass.focus : .clear)
    }.composerControl().help(title).accessibilityLabel(item.title).accessibilityValue(title)
      .onHover { track(item, over: $0) }
  }

  private func tool(_ symbol: String, _ title: String, active: Bool = false, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 14, weight: .regular))
        .foregroundStyle(active ? glass.accent : glass.secondary)
        .frame(width: 28, height: 28).glassBox(active ? glass.active : .clear, radius: 8)
    }.composerControl().fixedSize().help(title).accessibilityLabel(title)
  }

  private var popovers: some View {
    HStack(spacing: 0) {
      if let menu {
        if menu != .permission { Spacer(minLength: 0) }
        ComposerChoices(menu: menu, state: state, actions: actions, dismiss: dismissAll)
          .frame(maxWidth: menu == .context ? 248 : menu == .permission ? 208 : 276)
          .id(menu)
          .onHover { insideContext = menu == .context && $0 }
          .background { ComposerEventRegion(outside: { if hover != menu { dismissAll() } }) }
          .transition(popupTransition)
      } else if !suggestions.isEmpty {
        ComposerSuggestions(items: suggestions, highlighted: $highlighted, insert: insert)
          .frame(maxWidth: 340)
          .background { ComposerEventRegion(outside: dismissAll) }
          .transition(popupTransition)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .alignmentGuide(.top) { $0[.bottom] + 8 }
  }

  private var popupTransition: AnyTransition {
    reduce ? .opacity : .opacity.combined(with: .offset(y: 6))
  }

  private func handleKey(_ key: ComposerKey) -> Bool {
    let choices = suggestions
    switch key {
    case .steerHead:
      if let steer = actions.steerHead { Task { await steer() } }
      return true
    case .escape:
      if menu != nil || !choices.isEmpty {
        dismissAll()
      } else if dictating {
        dictating = false
        return false
      } else if running && state.canStop {
        stop()
      } else {
        return false
      }
      return true
    case .up, .down:
      guard !choices.isEmpty else { return false }
      highlighted =
        OrcaComposerCatalog.step(from: highlighted, by: key == .up ? -1 : 1, in: choices) ?? highlighted
      return true
    case .tab where !choices.isEmpty, .submit(command: false) where !choices.isEmpty:
      guard choices.indices.contains(highlighted) else { return false }
      insert(choices[highlighted])
      return true
    case .tab: return false
    case .submit(let command):
      if menu != nil {
        dismissAll()
      } else if let delivery = state.delivery(command: command) {
        submit(delivery)
      }
      return true
    }
  }

  private func submit(_ delivery: OrcaChatDelivery) {
    guard hasContent, state.editable, editor.view?.hasMarkedText() != true else { return }
    dismissAll()
    Task { await actions.send(delivery) }
  }

  private func stop() {
    guard running, state.canStop, !state.stopping else { return }
    dismissAll()
    Task { await actions.stop() }
  }

  private func present(_ item: ComposerMenu) {
    dismissed = token
    let pin = item == .context && contextPreview
    contextPreview = false
    menu = menu == item && !pin ? nil : item
  }

  private func track(_ item: ComposerMenu, over: Bool) {
    if over { hover = item } else if hover == item { hover = nil }
  }

  private func showContextPreview() async {
    let hovering = hover == .context || insideContext
    do { try await Task.sleep(for: .milliseconds(hovering ? 180 : 230)) } catch { return }
    if hovering, menu == nil, suggestions.isEmpty {
      contextPreview = true
      menu = .context
    } else if !hovering, contextPreview {
      close()
    }
  }

  private func close() {
    contextPreview = false
    insideContext = false
    menu = nil
  }

  private func dismissAll() {
    dismissed = token
    close()
  }

  private func insert(_ command: OrcaComposerCommand) {
    // A slash lists the skills too. Only files keep a menu of their own.
    guard let candidate, command.isAvailable,
      (command.category == .file) == (candidate.category == .file), editor.insert(command, for: candidate)
    else { return }
    if command.category == .skill { actions.selectSkill(command) }
    if command == OrcaComposerCatalog.resume, candidate.isLeading { actions.openPastChats() }
    files = []
  }

  /// Act on the host's focus request once. Take the keyboard while this chat is writable, wait while
  /// it may still become writable, and retire the request when it lapses or a question owns the keyboard.
  private func claimFocus() async {
    guard let request = state.focusRequest else { return }
    var tries = 0
    while true {
      let decision = ComposerFocus.decide(
        request, handled: handledFocus, writable: writable, promptOwnsFocus: promptOwnsFocus)
      if decision == .idle { return }
      if decision == .wait {
        // A chat that becomes writable after the request lapses leaves the keyboard alone.
        do {
          try await Task.sleep(until: request.issued + ChatFocusRequest.lifetime, clock: .continuous)
        } catch { return }
        continue
      }
      if decision == .claim, editor.claimFocus() == .unavailable, tries < 6 {
        // The editor can join the window a frame after the chat appears.
        tries += 1
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        continue
      }
      handledFocus = request.id
      actions.focusHandled(request)
      return
    }
  }

  private func findFiles() async {
    guard let candidate, candidate.category == .file else { return }
    do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
    let result = await actions.files(candidate.query)
    if !Task.isCancelled, self.candidate == candidate {
      files = Array(result.filter { $0.category == .file }.prefix(16))
    }
  }
}

private struct ComposerDrop: ViewModifier {
  var importImages: (([URL]) -> Void)?
  let enabled: Bool
  @Binding var targeted: Bool
  func body(content: Content) -> some View {
    if let importImages {
      content.dropDestination(for: URL.self) { urls, _ in
        guard enabled, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        importImages(urls)
        return true
      } isTargeted: {
        targeted = enabled && $0
      }
    } else {
      content
    }
  }
}

struct ComposerSuggestions: View {
  let items: [OrcaComposerCommand]
  @Binding var highlighted: Int
  let insert: (OrcaComposerCommand) -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            Button {
              insert(item)
            } label: {
              HStack(spacing: 8) {
                Image(systemName: icon(for: item)).frame(width: 16).foregroundStyle(glass.secondary)
                Text(verbatim: item.token).font(.chatMono(11))
                  .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                if let note = item.description {
                  Text(verbatim: note).font(.chat(11)).foregroundStyle(glass.secondary).lineLimit(1)
                    .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if let reason = item.unavailableNote {
                  Text(verbatim: reason).font(.chat(11)).foregroundStyle(glass.tertiary).lineLimit(1)
                } else if index == highlighted {
                  Image(systemName: "return").font(.system(size: 10))
                }
              }.padding(.horizontal, 8).frame(height: 28).font(.system(size: 12))
                .foregroundStyle(glass.secondary).glassBox(
                  index == highlighted ? glass.active : .clear, radius: 6,
                  stroke: index == highlighted ? glass.subtle : .clear)
            }.composerControl().disabled(!item.isAvailable).help(item.unavailableReason ?? "")
              .onHover { if $0, item.isAvailable { highlighted = index } }.id(index)
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
    }.frame(height: CGFloat(min(6, items.count) * 28)).composerPopup()
  }

  private func icon(for command: OrcaComposerCommand) -> String {
    switch command.category {
    case .skill: "wand.and.stars"
    case .file: command.name.hasSuffix("/") ? "folder" : "doc"
    case .command:
      switch command.name {
      case "plan": "checklist"
      case "goal": "target"
      case "compact": "arrow.down.right.and.arrow.up.left"
      default: "terminal"
      }
    }
  }
}
