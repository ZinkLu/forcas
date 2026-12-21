import ForcasChatUI
import ForcasCore
import SwiftUI

struct DocumentSurface: View {
  let document: WorkspaceDocument
  @ObservedObject var explorer: WorkspaceExplorer
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime

  var body: some View {
    Group {
      if case .text = document.content {
        VStack(spacing: 0) {
          CodeEditor(document: document, explorer: explorer, saveRequest: explorer.saveRequest)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Glass(scheme).code)
          EditorStatus(document: document, explorer: explorer).id(document.id)
        }
      } else {
        MediaSurface(document: document) { await explorer.binaryURL(for: document.id) }
      }
    }.task(id: document.id) { if runtime { await explorer.observeDocument() } }
  }
}

private struct EditorStatus: View {
  let document: WorkspaceDocument
  @ObservedObject var explorer: WorkspaceExplorer
  @Environment(\.colorScheme) private var scheme
  @State private var saved: UUID?

  private var language: String {
    [
      "js": "JavaScript", "ts": "TypeScript", "tsx": "TSX", "jsx": "JSX", "swift": "Swift",
      "json": "JSON", "html": "HTML", "py": "Python", "rs": "Rust", "md": "Markdown",
      "sh": "Shell", "css": "CSS", "go": "Go", "txt": "Text", "": "Text"
    ][document.suffix] ?? document.suffix.uppercased()
  }

  var body: some View {
    let glass = Glass(scheme)
    HStack(spacing: 12) {
      Text(verbatim: language + " · UTF-8").lineLimit(1)
      Spacer(minLength: 4)
      if explorer.saving {
        Text("Saving…")
      } else if explorer.dirty {
        Button {
          explorer.saveRequest &+= 1
        } label: {
          HStack(spacing: 5) {
            Circle().fill(glass.warning).frame(width: 6, height: 6)
            Text("⌘S")
          }.padding(.horizontal, 6).frame(height: 20).highlightOnHover(radius: 5)
        }.glassControl().help("Save Changes").accessibilityLabel("Save Changes")
      } else if saved != nil {
        Text("Saved")
      }
      Text(verbatim: explorer.location).fixedSize()
    }.padding(.horizontal, 16).frame(height: 28).font(CompanionType.micro.mono)
      .foregroundStyle(glass.tertiary).background(glass.sheet)
      .overlay(alignment: .top) { Rectangle().fill(glass.subtle).frame(height: 0.5) }
      .onReceive(explorer.$saving.dropFirst()) { saving in
        saved = !saving && explorer.issue == nil && !explorer.dirty ? UUID() : nil
      }
      .task(id: saved) {
        guard saved != nil else { return }
        do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
        saved = nil
      }
  }
}
