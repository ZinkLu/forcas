import ForcasChatUI
import ForcasCore
import SwiftUI

/// One line of an open list.
struct ChoiceItem: Identifiable {
  let id: AnyHashable
  let title: String
  var icon: CompanionIcon?
  /// The icon's own color, such as the one of a worktree.
  var tint: Color?
  var isMono = false
  var note: String?
  var isNoteMono = false
  var isSelected = false
  /// One that can't be picked stays in its place, and its note says why.
  var isEnabled = true
  /// A line sets it apart from what is above it.
  var isApart = false
  /// The list goes on after it, for example with what is in a folder.
  var keepsOpen = false
  let pick: @MainActor () -> Void
}

/// The open list of a field. A window has one, and it hangs over everything else.
@MainActor
@Observable
final class InlineChoices {
  /// The field it belongs to.
  private(set) var active: String?
  /// That field in the window.
  private(set) var anchor: CGRect = .zero
  /// The line that Return picks. While it is nil, Return belongs to the field.
  var cursor: ChoiceItem.ID?
  /// The list itself in the window.
  @ObservationIgnored var frame: CGRect = .zero
  @ObservationIgnored private var picks = true
  @ObservationIgnored private var make: () -> [ChoiceItem] = { [] }

  /// Read again on every use, so an answer that comes in while the list is open shows up in it.
  var items: [ChoiceItem] { active == nil ? [] : make() }

  /// - Parameter picks: Return picks the current line at once. A field that is typed in keeps Return until
  ///   the arrows reach its list.
  func open(_ name: String, at anchor: CGRect, picks: Bool = true, items: @escaping () -> [ChoiceItem]) {
    make = items
    self.anchor = anchor
    self.picks = picks
    // An open list that gets other lines only says where it is when that changes.
    if active != name { frame = .zero }
    active = name
    cursor = picks ? items().first { $0.isSelected && $0.isEnabled }?.id : nil
  }

  /// The pointer came to a line. Below a field that is typed in it can be there by chance.
  func point(at item: ChoiceItem) {
    if picks && item.isEnabled { cursor = item.id }
  }

  func move(_ name: String, to anchor: CGRect) {
    if active == name, self.anchor != anchor { self.anchor = anchor }
  }

  func close(_ name: String? = nil) {
    guard active != nil, name == nil || name == active else { return }
    active = nil
    cursor = nil
    frame = .zero
    make = { [] }
  }

  func step(_ step: Int) {
    let rows = items.filter(\.isEnabled)
    guard !rows.isEmpty else { return }
    guard let index = rows.firstIndex(where: { $0.id == cursor }) else {
      cursor = (step > 0 ? rows.first : rows.last)?.id
      return
    }
    cursor = rows[(index + step + rows.count) % rows.count].id
  }

  /// - Returns: False when Return means something else than a line of the list.
  func confirm() -> Bool {
    guard let row = items.first(where: { $0.id == cursor && $0.isEnabled }) else { return false }
    pick(row)
    return true
  }

  func pick(_ item: ChoiceItem) {
    if item.keepsOpen { cursor = nil } else { close() }
    item.pick()
  }
}

extension EnvironmentValues {
  @Entry var inlineChoices: InlineChoices?
}

/// A line of a list or of a menu on a panel.
// elyx: blocks/new-task-panel.elyx#choiceRow
struct MenuRow: View {
  let title: String
  var icon: CompanionIcon?
  var tint: Color?
  var isMono = false
  /// It is the chosen one, or the keyboard is on it.
  var isActive = false
  var isHovered = false
  var note: String?
  var isNoteMono = false
  /// An icon at the end.
  var mark: String?
  var isEnabled = true
  @Environment(\.glassPalette) private var glass

  private var font: Font {
    let type = CompanionType.caption
    return isMono ? isActive ? type.monoBold : type.mono : isActive ? type.medium : type.regular
  }

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        if let icon { IdentityGlyph(icon: icon).foregroundStyle(tint ?? glass.agent).frame(width: 12) }
        Text(verbatim: title).font(font).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
      }.opacity(isEnabled ? 1 : 0.45)
      if let note {
        Text(verbatim: note).font(isNoteMono ? CompanionType.micro.mono : CompanionType.micro.regular)
          .foregroundStyle(isActive ? glass.inkOnGlass : glass.secondary).lineLimit(1).truncationMode(.tail)
          .layoutPriority(1)
      }
      if let mark {
        Glyph(mark).foregroundStyle(mark == "check" ? glass.primary : glass.secondary)
      }
    }.padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
      .rowSurface(selected: isActive, hovered: isHovered && isEnabled, inPanel: true)
  }
}

/// The line between the parts of a panel. The gaps of the panel stay the same above and below it.
// elyx: blocks/new-task-panel.elyx#launchPanel.divider
struct PanelRule: View {
  var inset: CGFloat = 0
  var width = CompanionLayout.hairline
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Rectangle().fill(glass.strong).frame(height: glass.increased ? 1 : width)
      .padding(.horizontal, inset).frame(height: 4)
  }
}

/// Draws the open list at its field. It can reach beyond the panel the field is in.
// elyx: blocks/new-task-panel.elyx#launchProjectWorktrees.worktreeMenu
struct ChoiceList: View {
  let choices: InlineChoices
  /// The forms behind the lines read it.
  @ObservedObject var store: CompanionStore
  let window: CGSize
  @State private var hovered: ChoiceItem.ID?

  /// More lines than this scroll.
  static let limit = 8

  static func height(rows: Int, rules: Int) -> CGFloat {
    CGFloat(min(rows, limit)) * 28 + (rows > limit ? 0 : CGFloat(rules) * 4) + 8
  }

  /// Below the field, or above it where the window ends.
  static func top(beside field: CGRect, height: CGFloat, in window: CGSize) -> CGFloat {
    let below = field.maxY + 4
    return below + height <= window.height - 8 ? below : max(8, field.minY - 4 - height)
  }

  var body: some View {
    let items = choices.items
    if !items.isEmpty {
      let height = Self.height(rows: items.count, rules: items.count(where: \.isApart))
      ScrollViewReader { reader in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(items) { item in
              if item.isApart { PanelRule() }
              row(item).id(item.id)
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .onChange(of: choices.cursor, initial: true) { _, next in
            if items.count > Self.limit, let next { reader.scrollTo(next) }
          }
      }.padding(4).frame(width: choices.anchor.width, height: height)
        .panelSurface()
        .frameInCompanion { choices.frame = $0 }
        .offset(
          x: choices.anchor.minX, y: Self.top(beside: choices.anchor, height: height, in: window)
        )
        .frame(width: window.width, height: window.height, alignment: .topLeading)
        .id(choices.active)
    }
  }

  private func row(_ item: ChoiceItem) -> some View {
    let isActive = choices.cursor.map { $0 == item.id } ?? item.isSelected
    return Button {
      choices.pick(item)
    } label: {
      MenuRow(
        title: item.title, icon: item.icon, tint: item.tint, isMono: item.isMono, isActive: isActive,
        isHovered: hovered == item.id, note: item.note, isNoteMono: item.isNoteMono,
        mark: item.isSelected ? "check" : nil, isEnabled: item.isEnabled)
    }.buttonStyle(.plain).focusEffectDisabled().allowsHitTesting(item.isEnabled)
      .accessibilityAddTraits(item.isSelected ? .isSelected : [])
      .onHover { inside in
        if inside {
          hovered = item.id
          choices.point(at: item)
        } else if hovered == item.id {
          hovered = nil
        }
      }
  }
}
