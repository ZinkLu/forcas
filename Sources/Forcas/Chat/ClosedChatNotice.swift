import ForcasChatUI
import ForcasCore
import SwiftUI

/// How much room the composer takes at the bottom of a chat, with what is stacked above it.
@MainActor @Observable
final class DockRoom {
  var height: CGFloat = 92
}

/// Says for six seconds that a chat or a terminal is closed. Undo brings a chat back.
// elyx: blocks/sheet-header.elyx#chatMenuClosed
struct ClosedChatNotice: View {
  let ui: CompanionUI
  let closed: ClosedChat?
  /// A terminal, a file and an empty column have none.
  let hasComposer: Bool
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  /// The space below it. Nothing in the dock is ever covered.
  static func inset(above dock: CGFloat) -> CGFloat { max(16, dock + 8) }

  var body: some View {
    ZStack {
      if let closed {
        HStack(spacing: 12) {
          Text(verbatim: closed.title).font(CompanionType.label.regular)
          if closed.canUndo {
            ActionButton(title: "Undo", isMain: false, isSmall: true, width: 48) { ui.undoClose() }
          }
        }.foregroundStyle(glass.primary).lineLimit(1).fixedSize()
          .padding(.leading, 12).padding(.trailing, closed.canUndo ? 8 : 12).frame(height: 36)
          .panelSurface().saveAnchor("closedChat", in: ui)
          .transition(.opacity).id(closed.id)
      }
    }.animation(reduce ? nil : .easeOut(duration: 0.14), value: closed?.id)
      .padding(.trailing, 16)
      .padding(.bottom, Self.inset(above: hasComposer ? ui.dock.height : 0))
      .animation(reduce ? nil : .smooth(duration: 0.22, extraBounce: 0), value: ui.dock.height)
  }
}
