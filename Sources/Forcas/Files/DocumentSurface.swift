import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

struct DocumentSurface: View {
  let document: WorkspaceDocument
  @ObservedObject var explorer: WorkspaceExplorer
  var wrapLines: Bool = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime

  var body: some View {
    Group {
      if case .text = document.content {
        VStack(spacing: 0) {
          CodeEditor(
            document: document, explorer: explorer, saveRequest: explorer.saveRequest, wrapLines: wrapLines
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Glass(scheme).code)
          EditorStatus(document: document, explorer: explorer).id(document.id)
        }
      } else {
        MediaSurface(document: document) { await explorer.binaryURL(for: document.id) }
      }
    }
    .scrollIndicators(.never, axes: [.vertical, .horizontal])
    .task(id: document.id) { if runtime { await explorer.observeDocument() } }
  }
}

extension NSScrollView {
  // PDFKit and WebKit own the clip views and keep handling wheel and trackpad events.
  func hideFileScrollers() {
    if hasVerticalScroller { hasVerticalScroller = false }
    if hasHorizontalScroller { hasHorizontalScroller = false }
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
      "sh": "Shell", "bash": "Bash", "zsh": "Zsh", "css": "CSS", "go": "Go",
      "yml": "YAML", "cpp": "C++", "hpp": "C++", "h": "C", "diff": "Diff", "patch": "Diff",
      "plist": "Property List", "m": "Objective-C", "mm": "Objective-C++", "txt": "Text", "": "Text"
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
      EditorLocationLabel(cursor: explorer.cursor)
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

private struct EditorLocationLabel: View {
  let cursor: EditorCursorState

  var body: some View {
    Text(verbatim: cursor.location).fixedSize()
  }
}
