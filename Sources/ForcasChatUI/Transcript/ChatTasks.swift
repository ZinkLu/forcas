import OrcaProtocol
import SwiftUI

public extension ChatRow {
  /// Look through grouped actions as well as standalone calls. Only the root conversation
  /// can change the pinned plan. Subagent plans remain available beside their tool calls.
  static func dockedTasks(in rows: [ChatRow]) -> OrcaTaskList? {
    dockedTaskItem(in: rows)?.acceptedTasks
  }

  static func dockedTaskItem(in rows: [ChatRow]) -> OrcaChatItem? {
    for row in rows.reversed() {
      let entries = row.actions.isEmpty ? [row.item] : row.actions
      for item in entries.reversed() where item.scope.agent == nil {
        guard let plan = item.acceptedTasks else { continue }
        if plan.shortened && plan.entries.isEmpty { continue }
        return plan.entries.isEmpty ? nil : item
      }
    }
    return nil
  }
}

public struct ChatTasks: View {
  let list: OrcaTaskList
  var docked = false
  @State private var expanded = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  public init(list: OrcaTaskList, docked: Bool = false) {
    self.list = list
    self.docked = docked
  }
  private var subtitle: String {
    if list.shortened { return "List shortened" }
    if list.entries.isEmpty { return "Cleared" }
    guard let current = list.current else { return "Completed" }
    return current.title
  }
  public var body: some View {
    VStack(spacing: 0) {
      Button {
        withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "checklist").font(.system(size: 12, weight: .light)).foregroundStyle(
            glass.primary
          )
          .frame(width: 16)
          Text(verbatim: "Tasks · \(list.completed)/\(list.entries.count)")
            .font(.chat(11, medium: true)).foregroundStyle(glass.primary).fixedSize()
          Text(verbatim: subtitle).font(.chat(12)).foregroundStyle(glass.secondary)
            .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.interpolate)
          if !list.entries.isEmpty {
            ChatChevron(expanded: expanded)
          }
        }.padding(.horizontal, 12).frame(height: 32)
      }.glassControl().disabled(list.entries.isEmpty)
      if expanded && !list.entries.isEmpty {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if let explanation = list.explanation {
              Text(verbatim: explanation).font(.chat(11)).foregroundStyle(glass.secondary)
                .textSelection(.enabled).padding(.horizontal, 12).padding(.bottom, 8)
            }
            ForEach(list.entries.indices, id: \.self) { id in
              let task = list.entries[id]
              Rectangle().fill(glass.subtle).frame(height: 0.5).padding(.leading, 36)
              HStack(spacing: 8) {
                Image(systemName: icon(task.state)).font(.chat(11, medium: true))
                  .foregroundStyle(task.state == .active ? glass.primary : glass.tertiary).frame(width: 16)
                Text(verbatim: task.title).font(.chat(11))
                  .foregroundStyle(task.state == .active ? glass.primary : glass.secondary)
                  .strikethrough(task.state == .completed, color: glass.tertiary)
                  .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading).help(
                    task.text)
              }.frame(minHeight: 28).padding(.horizontal, 12)
            }
          }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(
            height: min(
              docked ? 144 : 224, CGFloat(list.entries.count * 32) + (list.explanation == nil ? 0 : 32))
          )
          .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      .glassBox(glass.sheetSubtle, stroke: glass.subtle)
      .animation(reduce ? nil : .easeOut(duration: 0.18), value: list.current)
  }

  private func icon(_ state: OrcaTaskList.State) -> String {
    switch state {
    case .completed: "checkmark.circle"
    case .active: "circle.lefthalf.filled"
    case .pending: "circle"
    }
  }
}
