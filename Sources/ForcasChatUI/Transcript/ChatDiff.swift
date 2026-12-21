import OrcaProtocol
import SwiftUI

struct PatchLines {
  struct Line {
    let raw: Substring
    let number: Int?
    let sign: Character?
  }
  var lines: [Line] = []
  var added = 0
  var deleted = 0

  init(_ patch: String) {
    var old: Int?
    var new: Int?
    for source in patch.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let header = source.hasPrefix("--- ") || source.hasPrefix("+++ ")
      var number: Int?
      var sign: Character?
      if source.hasPrefix("@@ ") {
        let bounds = source.split(separator: " ", maxSplits: 3)
        if bounds.count >= 3 {
          old = Self.start(bounds[1], prefix: "-")
          new = Self.start(bounds[2], prefix: "+")
        }
      } else if source.hasPrefix("diff --git ") || (header && old == nil) {
        old = nil
        new = nil
      } else if source.first == "+" {
        added += 1
        sign = "+"
        number = new
        new = new.map { $0 + 1 }
      } else if source.first == "-" {
        deleted += 1
        sign = "-"
        number = old
        old = old.map { $0 + 1 }
      } else if source.first == " " {
        number = new
        old = old.map { $0 + 1 }
        new = new.map { $0 + 1 }
      }
      lines.append(Line(raw: source, number: number, sign: sign))
    }
    if lines.last?.raw.isEmpty == true { lines.removeLast() }
  }

  private static func start(_ field: Substring, prefix: Character) -> Int? {
    guard field.first == prefix, let value = Int(field.dropFirst().prefix(while: \.isNumber)),
      (0...Int(Int32.max)).contains(value)
    else { return nil }
    return value
  }
}

struct ChatDiff: View {
  let path: String
  let patch: String
  let callbacks: ChatCallbacks
  var item: OrcaChatItem?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var expanded = false
  @State private var full = false
  @State private var details: ToolDetail?
  @State private var failed = false
  @State private var copied = false
  private var source: String { details?.item == item ? details?.output ?? patch : patch }
  private var hasDetail: Bool {
    if case .tool(let tool) = item?.annotation { return tool.detailID != nil && details?.item != item }
    return false
  }

  var body: some View {
    let parsed = PatchLines(source)
    let files = path.split(whereSeparator: \.isNewline).map(String.init)
    let shown = full ? parsed.lines.count : min(12, parsed.lines.count)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Button {
          withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "doc.badge.plus").font(.chat(13))
              .foregroundStyle(glass.secondary).frame(width: 16, height: 16)
            if files.count > 1 {
              Text(verbatim: "Changes · \(files.count) files").font(.chat(12, medium: true))
            } else {
              Text(verbatim: path).lineLimit(1).truncationMode(.middle).font(.chatMono(11)).help(path)
            }
            Spacer(minLength: 0)
            if !parsed.lines.isEmpty {
              Text(verbatim: "+\(parsed.added)").font(.chat(11)).foregroundStyle(glass.added)
              Text(verbatim: "−\(parsed.deleted)").font(.chat(11)).foregroundStyle(glass.deleted)
            }
            ChatChevron(expanded: expanded)
          }.frame(height: 32)
        }.glassControl().accessibilityValue(expanded ? "Expanded" : "Collapsed")
        if expanded, let open = callbacks.openFile, !path.contains(where: \.isNewline) {
          Button {
            open(path)
          } label: {
            Image(systemName: "arrow.up.forward.square").frame(width: 16, height: 24)
          }.glassControl().help("Open file").accessibilityLabel("Open file")
        }
        if expanded, !source.isEmpty {
          Button {
            callbacks.copy(source)
            copied = true
          } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 16, height: 24)
          }.glassControl().help("Copy diff").accessibilityLabel("Copy diff")
            .task(id: copied) {
              guard copied else { return }
              try? await Task.sleep(for: .seconds(1))
              if !Task.isCancelled { copied = false }
            }
        }
      }.padding(.horizontal, 12).background { Rectangle().fill(glass.sheetSubtle) }
      if expanded, files.count > 1 {
        ForEach(files.indices, id: \.self) { index in
          let file = files[index]
          Button {
            callbacks.openFile?(file)
          } label: {
            Text(verbatim: file).font(.chatMono(11)).lineLimit(1).truncationMode(.middle)
              .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading).padding(.horizontal, 12)
          }.glassControl().disabled(callbacks.openFile == nil).help(file)
        }
      }
      if expanded, shown > 0 || hasDetail {
        Rectangle().fill(glass.subtle).frame(height: 0.5)
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(0..<shown, id: \.self) { i in
            let line = parsed.lines[i]
            let added = line.sign == "+"
            let removed = line.sign == "-"
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              if let n = line.number {
                Text(verbatim: String(n)).foregroundStyle(glass.tertiary)
                  .frame(minWidth: 28, alignment: .trailing)
              }
              Text(verbatim: String(line.raw)).textSelection(.enabled)
                .foregroundStyle(added ? glass.added : removed ? glass.deleted : glass.secondary)
            }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
              .background {
                Rectangle().fill(
                  added
                    ? glass.addedBackground.opacity(0.8)
                    : removed ? glass.deletedBackground.opacity(0.8) : .clear)
              }
          }
          if failed {
            OpenInOrca(action: callbacks.openOrca).padding(8)
          } else if parsed.lines.count > 12 || hasDetail {
            Button(full ? "Show less" : "Show full diff") {
              withAnimation(reduce ? nil : disclosureSpring) { full.toggle() }
            }.glassControl().font(.chat(11)).padding(8)
          }
        }.padding(.vertical, 4).transition(.opacity)
      }
    }.font(.chatMono(10)).foregroundStyle(glass.primary)
      .clipShape(.rect(cornerRadius: expanded ? 12 : 8, style: .continuous)).glassBox(
        glass.code, radius: expanded ? 12 : 8
      )
      .task(id: full && expanded ? item : nil) {
        failed = false
        guard full, expanded, hasDetail, let item else { return }
        let result = await callbacks.viewDetails?(item)
        guard !Task.isCancelled else { return }
        details = ToolDetail(result, for: item)
        failed = details?.output == nil
      }
  }
}
