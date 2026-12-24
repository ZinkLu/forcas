import Foundation

/// The rows of the file tree by their place. All are equally high, so a right click and a drop need no view.
public struct FileRows: Equatable, Sendable {
  public static let height: CGFloat = 24
  /// Above the first row and below the last one.
  public static let inset: CGFloat = 8

  public let files: [WorkspaceFile]

  public init(_ files: [WorkspaceFile]) { self.files = files }

  /// Nil in the space around the rows.
  public func index(at y: CGFloat) -> Int? {
    let index = Int(((y - Self.inset) / Self.height).rounded(.down))
    return files.indices.contains(index) ? index : nil
  }

  /// Where something dropped here goes. A file stands for the folder it is in, and the space for the root.
  public func folder(at y: CGFloat) -> [String] {
    guard let index = index(at: y) else { return [] }
    let file = files[index]
    return file.isDirectory ? file.components : Array(file.components.dropLast())
  }

  /// A folder's own row and what is open below it.
  public func span(of folder: [String]) -> Range<Int> {
    guard !folder.isEmpty else { return files.indices }
    guard let start = files.firstIndex(where: { $0.components == folder }) else { return 0..<0 }
    let end = files[start...].firstIndex { !$0.components.starts(with: folder) } ?? files.endIndex
    return start..<end
  }
}
