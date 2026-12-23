import OrcaProtocol
import SwiftUI

struct UserBubble: View {
  let text: String
  let row: ChatRow
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var localExpanded = false
  @State private var overflows = false
  @Environment(\.chatDisclosures) private var disclosures
  @Environment(\.isCompactChat) private var isCompact
  @State private var hovering = false
  @State private var copied = false

  static func canRewind(_ row: ChatRow, _ callbacks: ChatCallbacks) -> Bool {
    let item = row.item
    return callbacks.submissionProblems[item.origin] == nil && item.scope.agent == nil
      && item.detail.sender == nil && item.detail.userOrigin == nil
      && item.annotation == .plain && !item.detail.restricted
      && row.images.allSatisfy {
        if case .path = $0.source { return true }
        return false
      }
  }
  private var rewindable: Bool { Self.canRewind(row, callbacks) }

  var body: some View {
    let references = ChatReferences(text, editing: false)
    let rest = references.body
    let key = DisclosureKey.user(row.id)
    let expanded = disclosures?.wrappedValue[key] ?? localExpanded
    let long = rest.utf16.count > 600 || rest.filter(\.isNewline).count >= 8
    VStack(alignment: .leading, spacing: 8) {
      if !references.parts.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 4) {
            ForEach(Array(references.parts.enumerated()), id: \.offset) { _, token in
              Text(verbatim: token.title).font(.chatMono(10))
                .foregroundStyle(token.skill ? glass.secondary : glass.primary)
                .padding(.horizontal, 8).frame(height: 20)
                .glassBox(
                  token.skill ? glass.sheet : glass.accent.opacity(0.055), radius: 4,
                  stroke: token.skill ? glass.subtle : .clear
                )
                .textSelection(.enabled)
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      }
      if !rest.isEmpty {
        ChatMarkdownView(text: rest, assistant: false, streaming: false, callbacks: callbacks)
          .fixedSize(horizontal: false, vertical: true)
          .onGeometryChange(for: Bool.self) {
            $0.size.height > 176
          } action: {
            overflows = $0
          }
          .frame(maxHeight: long && !expanded ? 176 : nil, alignment: .top)
          .clipped()
      }
      if long && overflows {
        Button(expanded ? "Show less" : "Show more") {
          withAnimation(reduce ? nil : disclosureSpring) {
            if let disclosures { disclosures.wrappedValue[key] = !expanded } else { localExpanded.toggle() }
          }
        }.glassControl().font(.chat(11)).foregroundStyle(glass.secondary)
      }
      if !row.images.isEmpty { ChatGallery(images: row.images, callbacks: callbacks) }
    }.font(.chat(13)).foregroundStyle(glass.primary)
      .padding(.vertical, 8).padding(.horizontal, 12)
      .frame(maxWidth: isCompact ? 296 : references.parts.isEmpty && !long ? 388 : 456, alignment: .leading)
      .glassBox(glass.sheetHover, radius: 12)
      .overlay(alignment: .bottomTrailing) {
        if hovering {
          HStack(spacing: 8) {
            if row.item.observedAt > 0 {
              Text(Date(timeIntervalSince1970: row.item.observedAt / 1000), style: .time)
                .monospacedDigit()
            }
            Button {
              callbacks.copy(text)
              copied = true
            } label: {
              Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 20, height: 20)
            }.glassControl().accessibilityLabel("Copy").help("Copy")
            if rewindable {
              Button(action: rewind) {
                Image(systemName: "arrow.uturn.backward").frame(width: 20, height: 20)
              }.glassControl().accessibilityLabel(rewindTitle).help(rewindTitle)
            }
          }.font(.chat(10)).foregroundStyle(glass.secondary)
            .padding(.horizontal, 8).frame(height: 24)
            .glassBox(glass.overlay, radius: 8, stroke: glass.strong).offset(x: -4, y: 8)
            .transition(.opacity)
        }
      }
      .onHover { inside in
        withAnimation(reduce ? nil : .easeOut(duration: 0.12)) { hovering = inside }
        if !inside { copied = false }
      }
      .contextMenu {
        Button("Copy") { callbacks.copy(text) }
        if rewindable { Button(rewindTitle, action: rewind) }
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
  private static func hasRewind(_ row: ChatRow, _ callbacks: ChatCallbacks) -> Bool {
    callbacks.rewind != nil && callbacks.rewindableItems?.contains(row.item.origin) != false
  }
  static func rewindTitle(_ callbacks: ChatCallbacks, for row: ChatRow) -> String {
    hasRewind(row, callbacks) ? "Rewind…" : "Rewind in Orca ↗"
  }
  static func rewind(_ row: ChatRow, _ callbacks: ChatCallbacks) {
    if hasRewind(row, callbacks), let action = callbacks.rewind {
      action(row.item)
    } else {
      callbacks.openOrca()
    }
  }
  private var rewindTitle: String { Self.rewindTitle(callbacks, for: row) }
  private func rewind() { Self.rewind(row, callbacks) }
}
