import Foundation
import OrcaProtocol

/// The pictures of the pages that were read last. Orca answers with a word instead of the bytes when one of
/// them has not changed, so opening or refreshing a page again is quick.
actor VisualImageCache {
  struct Key: Hashable, Sendable {
    let connection: UUID
    let session: String
    let source: String
  }

  static let shared = VisualImageCache()
  private let limit: Int
  private var pictures: [Key: OrcaVisualImages.Picture] = [:]
  /// The one that was used last stands at the end.
  private var order: [Key] = []
  private var size = 0

  init(limit: Int = 32 * 1_048_576) { self.limit = limit }

  func picture(for key: Key) -> OrcaVisualImages.Picture? {
    guard let picture = pictures[key] else { return nil }
    order.removeAll { $0 == key }
    order.append(key)
    return picture
  }

  func keep(_ picture: OrcaVisualImages.Picture, for key: Key) {
    if let old = pictures.removeValue(forKey: key) {
      size -= old.data.count
      order.removeAll { $0 == key }
    }
    guard picture.data.count <= limit else { return }
    pictures[key] = picture
    order.append(key)
    size += picture.data.count
    while size > limit, let first = order.first {
      order.removeFirst()
      size -= pictures.removeValue(forKey: first)?.data.count ?? 0
    }
  }
}
