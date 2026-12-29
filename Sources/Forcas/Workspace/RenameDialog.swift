import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

@MainActor
@Observable
final class RenameForm: Equatable {
  let item: SessionRename
  var text: String {
    didSet { problem = nil }
  }
  var problem: String?
  var saving = false

  init(_ item: SessionRename) {
    self.item = item
    text = item.title
  }

  var canSave: Bool { !saving && item.accepts(text) }
  var resets: Bool { item.target.isTerminal && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  nonisolated static func == (lhs: RenameForm, rhs: RenameForm) -> Bool { lhs === rhs }
}

extension CompanionUI {
  func saveRename(_ form: RenameForm) {
    guard overlay == .rename(form), form.canSave else { return }
    let name = form.text
    form.saving = true
    form.problem = nil
    Task {
      let problem = await store.rename(form.item, to: name)
      form.saving = false
      guard overlay == .rename(form) else { return }
      if let problem { form.problem = problem } else { show(nil) }
    }
  }
}

struct RenameDialog: View {
  let ui: CompanionUI
  @Bindable var form: RenameForm
  @FocusState private var focus: Field?
  @Environment(\.allowsRuntimeRequests) private var runtime
  private enum Field { case name }

  var body: some View {
    let terminal = form.item.target.isTerminal
    CreationDialog(ui: ui, title: terminal ? "Rename Terminal" : "Rename Chat", top: 236) {
      EntryField(
        name: "Name", text: $form.text, prompt: terminal ? "Automatic" : "Name",
        isWrong: form.problem != nil, focus: $focus, id: .name
      ) { ui.saveRename(form) }
      if let problem = form.problem {
        FormProblem(text: problem)
      } else if !form.item.accepts(form.text)
        && !form.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        FormProblem(text: "Use up to 4,096 characters")
      }
    } actions: {
      ActionButton(title: "Cancel", isMain: false, width: 76) { ui.show(nil) }
      ActionButton(title: form.saving ? "Saving…" : form.resets ? "Reset" : "Save", width: 84) {
        ui.saveRename(form)
      }.disabled(!form.canSave)
    }
    .disabled(form.saving)
    .task {
      guard runtime else { return }
      focus = .name
      await Task.yield()
      guard !Task.isCancelled, focus == .name, ui.overlay == .rename(form),
        let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
        editor.string == form.item.title
      else { return }
      editor.selectAll(nil)
    }
  }
}
