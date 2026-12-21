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
      case .clear: "⌘K"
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

struct TerminalMenuView: View {
  @Binding var menu: TerminalMenu?

  var body: some View {
    if let menu {
      GeometryReader { geometry in
        let width = min(170, geometry.size.width)
        let row = max(20, min(28, (geometry.size.height - 12) / CGFloat(TerminalMenu.Command.allCases.count)))
        let height = row * CGFloat(TerminalMenu.Command.allCases.count) + 12
        Color.clear.contentShape(Rectangle()).onTapGesture { self.menu = nil }
        VStack(spacing: 0) {
          ForEach(TerminalMenu.Command.allCases, id: \.self) { command in
            let enabled = menu.enabled(command)
            Button {
              self.menu = nil
              menu.perform(command)
            } label: {
              HStack {
                Text(verbatim: command.rawValue)
                Spacer(minLength: 4)
                Text(verbatim: command.shortcut).foregroundStyle(.white.opacity(0.57))
              }
              .font(.system(size: 12)).foregroundStyle(.white)
              .opacity(enabled ? 1 : 0.4).padding(.horizontal, 9).frame(height: row)
              .glassBox(menu.active == command ? .white.opacity(0.13) : .clear, radius: 6)
            }
            .glassControl().disabled(!enabled)
            .onHover { over in
              if over && enabled {
                self.menu?.active = command
              } else if self.menu?.active == command {
                self.menu?.active = nil
              }
            }
          }
        }
        .padding(6).frame(width: width, height: height)
        .glassBox(Color(white: 0.12), radius: 10, stroke: .white.opacity(0.18))
        .shadow(color: .black.opacity(0.3), radius: 7, y: 3)
        .offset(
          x: max(0, min(menu.origin.x, geometry.size.width - width)),
          y: max(0, min(menu.origin.y, geometry.size.height - height)))
      }
    }
  }
}
