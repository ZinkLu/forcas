import ForcasChatUI
import ForcasCore
import SwiftUI

/// The icon of a file or folder in the muted tint of its type.
// elyx: controls/file-icon.elyx#fileIcon
struct FileIcon: View {
  private let name: String
  private let tint: (Glass) -> Color
  private let size: CGFloat
  @Environment(\.glassPalette) private var glass

  init(kind: FileKind, size: CGFloat = 12) {
    name = kind.icon
    tint = { $0.tint(of: kind) }
    self.size = size
  }

  init(_ file: WorkspaceFile, isOpen: Bool = false, size: CGFloat = 14) {
    let kind = FileKind(name: file.name)
    name = file.isDirectory ? Self.folder(isOpen: isOpen) : kind.icon
    tint = { glass in
      guard file.isDirectory else { return glass.tint(of: kind) }
      return isOpen ? glass.fileTintFolderOpen : glass.fileTintFolder
    }
    self.size = size
  }

  static func folder(isOpen: Bool) -> String { isOpen ? "file-type-folder-open" : "file-type-folder" }

  var body: some View {
    Glyph(name, size: size).foregroundStyle(tint(glass))
  }
}

extension Glass {
  func tint(of kind: FileKind) -> Color {
    switch kind {
    case .swift: fileTintSwift
    case .typescript: fileTintTypescript
    case .react: fileTintReact
    case .javascript: fileTintJavascript
    case .json: fileTintJson
    case .markdown: fileTintMarkdown
    case .elyx: fileTintElyx
    case .shell: fileTintShell
    case .image: fileTintImage
    case .pdf: fileTintPdf
    case .video, .audio: fileTintMedia
    case .code, .config, .archive, .text, .unknown: fileTintNeutral
    }
  }
}
