import ForcasChatUI
import SwiftUI

/// Kept inside the terminal surface so the panel never gives up keyboard focus to an NSMenu.
@MainActor
struct TerminalMenu {
  enum Command: String, CaseIterable {
    case copy = "Copy"
    case paste = "Paste"
    case selectAll = "Select All"
    case clear = "Clear"

    var shortcut: String {
      switch self {
      case .copy: "⌘C"
      case .paste: "⌘V"
      case .selectAll: "⌘A"
      case .clear: "⌥⌘K"
      }
    }
  }

  let origin: CGPoint
  let canCopy: Bool
  let canPaste: Bool
  var active: Command?
  var perform: (Command) -> Void

  func enabled(_ command: Command) -> Bool {
    switch command {
    case .copy: canCopy
    case .paste: canPaste
    case .selectAll, .clear: true
    }
  }

  mutating func move(_ step: Int) {
    let choices = Command.allCases.filter { enabled($0) }
    if let active, let index = choices.firstIndex(of: active) {
      self.active = choices[(index + step + choices.count) % choices.count]
    } else {
      active = step > 0 ? choices.first : choices.last
    }
  }
}

// elyx: blocks/terminal-follow.elyx#terminalContextMenu
struct TerminalMenuView: View {
  @Binding var menu: TerminalMenu?
  @Environment(\.glassPalette) private var glass

  /// Keeps the menu inside the terminal. In a very low one its rows get lower too.
  static func placed(at origin: CGPoint, in room: CGSize) -> (row: CGFloat, frame: CGRect) {
    let count = CGFloat(TerminalMenu.Command.allCases.count)
    let gaps = (count - 1) * 4 + 16
    let row = max(20, min(28, (room.height - gaps) / count))
    let size = CGSize(width: min(192, room.width), height: row * count + gaps)
    let corner = CGPoint(
      x: max(0, min(origin.x, room.width - size.width)), y: max(0, min(origin.y, room.height - size.height)))
    return (row, CGRect(origin: corner, size: size))
  }

  var body: some View {
    if let menu {
      GeometryReader { geometry in
        let place = Self.placed(at: menu.origin, in: geometry.size)
        Color.clear.contentShape(Rectangle()).onTapGesture { self.menu = nil }
        VStack(spacing: 4) {
          ForEach(TerminalMenu.Command.allCases, id: \.self) { command in
            let enabled = menu.enabled(command)
            Button {
              self.menu = nil
              menu.perform(command)
            } label: {
              HStack(spacing: 8) {
                Text(verbatim: command.rawValue).font(CompanionType.label.regular)
                  .foregroundStyle(enabled ? glass.primary : glass.disabled)
                Spacer(minLength: 0)
                Text(verbatim: command.shortcut).font(CompanionType.caption.regular)
                  .foregroundStyle(enabled ? glass.secondary : glass.disabled)
              }
              .lineLimit(1).padding(.horizontal, 8).frame(height: place.row)
              .glassBox(menu.active == command ? glass.hover : .clear)
            }
            .glassControl(disabled: 1).disabled(!enabled)
            .onHover { over in
              if over && enabled {
                self.menu?.active = command
              } else if self.menu?.active == command {
                self.menu?.active = nil
              }
            }
          }
        }
        .padding(8).frame(width: place.frame.width, height: place.frame.height)
        .panelSurface(radius: 16)
        .offset(x: place.frame.minX, y: place.frame.minY)
      }
    }
  }
}
