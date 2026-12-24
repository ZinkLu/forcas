import ForcasChatUI
import ForcasCore
import SwiftUI

extension CompanionIcon {
  /// The color a Bot or a project was given in Orca.
  var color: Color? {
    switch self {
    case .bot(let data, let avatar, let color):
      data != nil || (avatar != nil && avatar != "bot") ? Color(avatarHex: color) : nil
    case .project(_, let color): Color(avatarHex: color)
    default: nil
    }
  }
}

/// The picture of a Bot or a project, or the icon of a host.
// elyx: controls/badge.elyx#avatar
struct Avatar: View {
  let row: CompanionRow
  var size: CGFloat = 20
  var prominent = false
  @Environment(\.glassPalette) private var glass

  private var isPhoto: Bool {
    switch row.icon {
    case .bot(.some, _, _), .project(.image, _): true
    default: false
    }
  }

  var body: some View {
    let color = row.icon.color
    IdentityGlyph(icon: row.icon, size: isPhoto ? size : 12)
      .foregroundStyle(color ?? (prominent ? glass.primary : glass.secondary))
      .frame(width: size, height: size)
      .glassBox(
        color?.opacity(0.2) ?? glass.hover, radius: 6,
        stroke: isPhoto ? .clear : color?.opacity(0.24) ?? glass.subtle)
  }
}

/// An avatar with its status in the corner. The corner is cut out around the mark, so whatever is behind
/// the avatar shows there.
// elyx: controls/badge.elyx#knockoutCutout
struct SidebarAvatar: View {
  let row: CompanionRow
  var size: CGFloat = 20
  let mark: ActivityMark

  /// The gap around a mark is 2 pt, and 1.75 pt around the smallest.
  static func cutout(_ mark: ActivityMark) -> CGFloat {
    switch mark {
    case .working: 12
    case .needsYou: 10
    case .unread: 8
    case .idle: 0
    }
  }

  var body: some View {
    let hole = Self.cutout(mark)
    // The middle of the mark lies 2 pt inside the corner.
    let corner = CGPoint(x: size - 2, y: size - 2)
    Avatar(row: row, size: size)
      .overlay {
        if hole > 0 {
          // Without a fill it has the color of the text, which is not opaque and leaves a shade behind.
          Circle().fill(.black).frame(width: hole, height: hole).position(corner).blendMode(.destinationOut)
        }
      }
      .compositingGroup()
      .overlay {
        if hole > 0 { ActivityDot(mark).position(corner) }
      }
  }
}
