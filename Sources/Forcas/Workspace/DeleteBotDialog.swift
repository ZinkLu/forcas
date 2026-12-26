import ForcasChatUI
import ForcasCore
import SwiftUI

struct DeleteBotDialog: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let bot: ManagedBot
  @Environment(\.glassPalette) private var glass

  var body: some View {
    CreationDialog(ui: ui, title: "Delete Bot?", top: 216) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          if let row = store.snapshot.row(bot.target) { Avatar(row: row) }
          Text(verbatim: bot.bot.name).font(CompanionType.label.medium).foregroundStyle(glass.primary)
            .lineLimit(2).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
          HostTag(title: bot.host, inPanel: true).lineLimit(1).frame(maxWidth: 96, alignment: .trailing)
        }
        Text(
          "Chats will close and automations will be deleted. The folder, soul and memory will stay on disk."
        )
        .font(CompanionType.label.regular).foregroundStyle(glass.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    } actions: {
      ActionButton(title: "Cancel", isMain: false, width: 76) { ui.show(nil) }
      Button(role: .destructive) {
        ui.show(nil)
        Task { await store.deleteBot(bot) }
      } label: {
        Text("Delete Bot").font(CompanionType.label.medium).foregroundStyle(glass.error)
          .frame(width: 100, height: 32)
          .controlLens(Capsule(), fill: glass.accentErrorSoft, edge: glass.error.opacity(0.32))
          .highlightOnHover(radius: 16)
      }.glassControl().disabled(store.busy)
    }
  }
}
