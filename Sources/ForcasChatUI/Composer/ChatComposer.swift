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
  @State private var dropping = false
  @State private var handledFocus: Int?
  @State private var menuKeys = ComposerMenuKeys()
  /// The past chat that Return opens. Nil: the first one.
  @State private var pastChat: String?
  /// Where the harness control and the ring begin, and how wide the composer is. Their panels open above
  /// them, but stay inside.
  @State private var anchors: [ComposerMenu: CGFloat] = [:]
  @State private var width: CGFloat = 0
  private static let space = "composer"
  private var promptOwnsFocus = false
  private var running: Bool { state.working && !state.waiting }
  private var spring: Animation? { reduce ? nil : .spring(response: 0.22, dampingFraction: 0.88) }
  private var attached: Bool { !state.images.isEmpty || !state.textAttachments.isEmpty }
  private var hasContent: Bool {
    // The words after `/resume` search. They are no message.
    state.pastChats == nil && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attached)
  }
  private var candidate: ComposerToken? {
    guard focused, state.editable, menu == nil, state.pastChats == nil, dismissed != token else {
      return nil
    }
    return token
  }
  private var suggestions: [OrcaComposerCommand] {
    guard let candidate else { return [] }
    return candidate.category == .file ? files : candidate.filter(state.availableCommands)
  }

  private var listsCommands: Bool { candidate.map { $0.category != .file } ?? false }
  /// The menu of an Agent that has not answered yet says so, instead of staying away.
  private var awaitsCommands: Bool {
    listsCommands && state.commandsLoading && state.availableCommands.isEmpty
  }

  /// What `⌘W` closes first.
  private enum OpenPanel { case menu, list, pastChats }
  private var openPanel: OpenPanel? {
    if menu != nil { return contextPreview ? nil : .menu }
    if state.pastChats != nil { return .pastChats }
    return suggestions.isEmpty && !awaitsCommands ? nil : .list
  }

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
        if active { close() }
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
      }
    }.padding(12)
      .background {
        Color.clear.contentShape(.rect(cornerRadius: 16, style: .continuous)).onTapGesture {
          close()
          editor.focus()
        }
      }
      .liquidGlass(
        in: RoundedRectangle(cornerRadius: 16, style: .continuous),
        interactive: false,
        focused: focused || dropping,
        fallback: .composer(focused: focused || dropping)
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
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      .overlay(alignment: .topLeading) { popovers }
      .coordinateSpace(.named(Self.space))
  }

  public var body: some View {
    content
      .animation(spring, value: menu)
      .animation(spring, value: openPanel)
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
      .onChange(of: openPanel, initial: true) { old, panel in
        switch panel {
        case .menu, .list: actions.menuChanged { dismissAll() }
        case .pastChats: actions.menuChanged { actions.closePastChats() }
        // A composer that appears has nothing to take back.
        case nil: if old != nil { actions.menuChanged(nil) }
        }
      }
      .onDisappear { actions.menuChanged(nil) }
      .onChange(of: state.contextUsage == nil) { _, hidden in
        // The ring leaves with its reading. Don't strand its panel or a hover it can no longer end.
        guard hidden else { return }
        if hover == .context { hover = nil }
        if menu == .context { close() }
      }
      .onChange(of: state.availableCommands) { old, new in
        guard let token, token.category != .file else { return }
        highlighted =
          ComposerSuggestions.follow(highlighted, from: token.filter(old), to: token.filter(new))
          ?? preferredRow(for: token)
      }
      .onChange(of: state.pastChats == nil) { pastChat = nil }
      .task(id: menu == .harness) { if menu == .harness { await actions.openHarness() } }
      .task(id: candidate) { await findFiles() }
      .task(id: listsCommands) { if listsCommands { await actions.followCommands() } }
      .task(id: hover == .context || insideContext) { await showContextPreview() }
      .task(id: focusKey) { await claimFocus() }
  }

  private func toolbar(compact: Bool) -> some View {
    ComposerToolbarLayout {
      Button(action: actions.attach) {
        DesignIcon("paperclip").foregroundStyle(glass.secondary).frame(width: 28, height: 28)
      }.composerControl().fixedSize().help("Attach image").accessibilityLabel("Attach image")
        .disabled(!state.canAttach || !state.editable)
      if let mode = state.currentOptions.permission {
        permissionButton(mode, compact: compact)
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
      if state.catalog != nil || state.modelLabel != nil || state.harness != nil {
        HarnessControl(state: state, isOpen: menu == .harness, icon: actions.agentIcon) { present(.harness) }
          .onHover { track(.harness, over: $0) }
          .modifier(ComposerAnchor(space: Self.space) { anchors[.harness] = $0 })
      }
      if let percent = state.contextUsage?.percent {
        Button {
          present(.context)
        } label: {
          ComposerContextRing(value: percent).glassBox(menu == .context ? glass.hover : .clear, radius: 6)
        }.composerControl().accessibilityLabel("Context usage").accessibilityValue("\(percent)%")
          .onHover { track(.context, over: $0) }
          .modifier(ComposerAnchor(space: Self.space) { anchors[.context] = $0 })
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
        if remove != nil { DesignIcon("x-close").foregroundStyle(glass.secondary) }
      }.foregroundStyle(glass.primary).padding(.horizontal, 8).frame(height: 24)
        .glassBox(glass.accentPrimarySoft, radius: 8)
    }.composerControl().fixedSize().disabled(!state.changeOptions || remove == nil)
      .help(detail).accessibilityLabel(remove == nil ? label : "Remove " + label)
      .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .leading)))
  }

  private func permissionButton(_ mode: String, compact: Bool) -> some View {
    let title = permissionLabel(mode)
    return Button {
      present(.permission)
    } label: {
      HStack(spacing: 4) {
        if mode == "accept-edits" || mode == "full-access" {
          Image(systemName: permissionIcon(mode)).font(.system(size: 11)).foregroundStyle(glass.secondary)
        } else {
          DesignIcon("shield").foregroundStyle(glass.secondary)
        }
        if !compact {
          Text(verbatim: title).font(.chat(11, medium: true)).lineLimit(1).truncationMode(.tail)
        }
        // Its room stays while a turn runs, so nothing after it moves.
        DesignIcon("chevron-down").foregroundStyle(glass.secondary).opacity(running ? 0.45 : 1)
      }.foregroundStyle(glass.primary)
        .padding(.horizontal, compact ? 4 : 8).frame(height: 24)
        .glassBox(
          glass.accentPrimarySoft, radius: 8,
          stroke: menu == .permission || hover == .permission ? glass.focus : .clear)
    }.composerControl().help(title).accessibilityLabel(ComposerMenu.permission.title)
      .accessibilityValue(title).onHover { track(.permission, over: $0) }
  }

  /// The left edge of a panel: on its control, but never past the composer's right side.
  static func edge(_ anchor: CGFloat, panel: CGFloat, in width: CGFloat) -> CGFloat {
    max(0, min(anchor, width - panel))
  }

  private var popovers: some View {
    ZStack(alignment: .bottomLeading) {
      if let menu {
        let size: CGFloat =
          switch menu {
          case .permission: 208
          case .harness: HarnessPanel.width
          case .context: 248
          }
        Group {
          if menu == .harness {
            HarnessPanel(state: state, actions: actions, keys: menuKeys, dismiss: dismissAll)
          } else {
            ComposerChoices(menu: menu, state: state, actions: actions, dismiss: dismissAll)
          }
        }
        .frame(width: size)
        .id(menu)
        .onHover { insideContext = menu == .context && $0 }
        .background { ComposerEventRegion(outside: { if hover != menu { dismissAll() } }) }
        .padding(.leading, Self.edge(anchors[menu] ?? 0, panel: size, in: width))
        .transition(popupTransition)
      } else if let chats = state.pastChats {
        PastChatsPanel(chats: chats, highlighted: $pastChat, actions: actions, open: openPastChat)
          .transition(popupTransition)
      } else if !suggestions.isEmpty || awaitsCommands {
        ComposerSuggestions(
          title: ComposerSuggestions.title(candidate), items: suggestions, highlighted: $highlighted,
          insert: insert
        )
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
    if menu != nil, menuKeys.handle(key) { return true }
    if menu == nil, let chats = state.pastChats, let isHandled = handlePastChats(key, chats) {
      return isHandled
    }
    let choices = suggestions
    switch key {
    case .steerHead:
      if let steer = actions.steerHead { Task { await steer() } }
      return true
    case .escape:
      if menu != nil || !choices.isEmpty || awaitsCommands {
        dismissAll()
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

  /// - Returns: Nil when the key means what it always does.
  private func handlePastChats(_ key: ComposerKey, _ chats: ComposerPastChats) -> Bool? {
    switch key {
    case .escape: actions.closePastChats()
    case .up, .down: pastChat = PastChatsPanel.step(pastChat, by: key == .up ? -1 : 1, in: chats.rows)
    case .tab, .submit(command: false):
      if let row = PastChatsPanel.row(pastChat, in: chats.rows) { openPastChat(row.id) }
    case .submit: break
    case .steerHead: return nil
    }
    return true
  }

  private func openPastChat(_ id: String) {
    guard let chats = state.pastChats, chats.opening == nil, chats.rows.contains(where: { $0.id == id })
    else { return }
    Task { await actions.openPastChat(id) }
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
    let isOpening = menu != item || pin
    if isOpening, state.pastChats != nil { actions.closePastChats() }
    // The arrow keys and Return reach the panel through the text view. Taking the keyboard closes menus.
    if isOpening, item == .harness { editor.focus() }
    close()
    if isOpening { menu = item }
  }

  private func track(_ item: ComposerMenu, over: Bool) {
    if over { hover = item } else if hover == item { hover = nil }
  }

  private func showContextPreview() async {
    let hovering = hover == .context || insideContext
    do { try await Task.sleep(for: .milliseconds(hovering ? 180 : 230)) } catch { return }
    if hovering, menu == nil, openPanel == nil {
      contextPreview = true
      menu = .context
    } else if !hovering, contextPreview {
      close()
    }
  }

  private func close() {
    // A question nobody can see is a no.
    if menu == .harness, state.harness?.question != nil { actions.dismissAgentQuestion() }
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

  private func claimFocus() async {
    guard let request = state.focusRequest,
      await ComposerFocus.settle(
        request, handled: handledFocus, writable: writable, promptOwnsFocus: promptOwnsFocus, editor: editor)
    else { return }
    handledFocus = request.id
    actions.focusHandled(request)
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

/// Keep the delivery buttons together at the trailing edge. Even the icon-only permission
/// variant can run out of space in a narrow pane, so wrap when a single row cannot fit.
private struct ComposerToolbarLayout: Layout {
  private let rowHeight: CGFloat = 28
  private let gap: CGFloat = 4

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(subviews, width: proposal.width ?? .infinity)
    return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.last?.maxY ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
      view.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.midY),
        anchor: .leading, proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
    var widths = subviews.map { $0.sizeThatFits(.unspecified).width }
    // Try truncating the model label before wrapping. Allow two extra gaps before delivery.
    let excess = widths.reduce(0, +) + CGFloat(widths.count + 1) * gap - width
    if excess > 0 {
      for index in subviews.indices where widths[index] > excess {
        let proposed = widths[index] - excess
        if subviews[index].sizeThatFits(.init(width: proposed, height: rowHeight)).width <= proposed {
          widths[index] = proposed
          break
        }
      }
    }
    var x: CGFloat = 0
    var y: CGFloat = 0
    return subviews.indices.map { index in
      let delivery = index == subviews.indices.last
      let itemWidth = widths[index]
      if delivery { x += 2 * gap }
      if x > 0, x + itemWidth > width {
        x = 0
        y += rowHeight + gap
      }
      if delivery, width.isFinite { x = max(0, width - itemWidth) }
      defer { x += itemWidth + gap }
      return CGRect(x: x, y: y, width: itemWidth, height: rowHeight)
    }
  }
}

/// Tells where a control begins, so its panel can open above it.
private struct ComposerAnchor: ViewModifier {
  let space: String
  let changed: (CGFloat) -> Void

  func body(content: Content) -> some View {
    content.onGeometryChange(for: CGFloat.self) { [space] in
      $0.frame(in: .named(space)).minX
    } action: {
      changed($0)
    }
  }
}
