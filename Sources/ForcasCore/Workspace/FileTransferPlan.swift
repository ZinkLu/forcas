import Darwin
import Foundation
import OrcaProtocol

/// Names for files that cross between two computers.
enum TransferName {
  /// `a.md`, then `a copy.md`, `a copy 2.md`. A name that starts with its only dot has no extension.
  static func candidate(_ name: String, _ number: Int) -> String {
    number == 0 ? name : fitted(name, suffix: number == 1 ? " copy" : " copy \(number)")
  }

  /// A name that says nothing about its folder and hides nothing from the reader.
  static func safe(_ name: String) -> String {
    let kept: String.UnicodeScalarView = name.unicodeScalars.filter { scalar in
      switch scalar.properties.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator: false
      default: scalar != "/" && scalar != "\\" && !scalar.properties.isBidiControl
      }
    }
    let result = fitted(String(kept), suffix: "")
    return ["", ".", ".."].contains(result) ? "untitled" : result
  }

  /// Equal for names that most disks can't keep apart. Swift already compares composed and decomposed
  /// letters as one.
  static func key(_ name: String) -> String { name.lowercased() }

  /// The first name that is still free in one folder. It is taken from then on.
  static func claim(_ name: String, in taken: inout Set<String>) -> String {
    var number = 0
    while !taken.insert(key(candidate(name, number))).inserted { number += 1 }
    return candidate(name, number)
  }

  /// No file system takes more than 255 bytes, so the part before the extension gets shorter.
  private static func fitted(_ name: String, suffix: String) -> String {
    let limit = 255 - suffix.utf8.count
    var stem = name[...]
    var ending = name[name.endIndex...]
    if let dot = name.lastIndex(of: "."), dot > name.startIndex, name[dot...].utf8.count < limit {
      stem = name[..<dot]
      ending = name[dot...]
    }
    while stem.utf8.count + ending.utf8.count > limit { stem.removeLast() }
    return stem + suffix + ending
  }
}

/// What one upload may hold.
enum UploadLimit {
  static let items = 256
  static let file: Int64 = 2 * 1024 * 1024 * 1024
  static let total: Int64 = 8 * 1024 * 1024 * 1024
}

/// Everything below the files and folders that were dropped, measured before anything is sent.
struct UploadSurvey: Sendable {
  struct Item: Sendable {
    let url: URL
    /// The place of its folder in `items`. Nil for something that was dropped itself.
    let parent: Int?
    let name: String
    /// Nil for a folder.
    let size: Int64?
  }

  /// A folder always comes before what it holds.
  private(set) var items: [Item] = []
  /// Links are never followed: one could lead anywhere on this Mac.
  private(set) var links = 0
  private(set) var bytes: Int64 = 0

  static func read(_ urls: [URL]) async throws -> UploadSurvey {
    guard urls.count <= UploadLimit.items else { throw OrcaTransferProblem.tooMany }
    var survey = UploadSurvey()
    var waiting: [(url: URL, parent: Int?)] = urls.map { ($0, nil) }
    var next = 0
    while next < waiting.count {
      try Task.checkCancellation()
      let (url, parent) = waiting[next]
      next += 1
      guard let folder = try survey.add(url, parent: parent) else { continue }
      let contents = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
      waiting += contents.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { ($0, folder) }
    }
    return survey
  }

  /// - Returns: The place of a folder, whose contents come next.
  private mutating func add(_ url: URL, parent: Int?) throws -> Int? {
    guard url.lastPathComponent != ".DS_Store" else { return nil }
    let info = try FileManager.default.attributesOfItem(atPath: url.path)
    // macOS hands out decomposed letters. Names typed on the host are composed.
    let name = TransferName.safe(url.lastPathComponent.precomposedStringWithCanonicalMapping)
    switch info[.type] as? FileAttributeType {
    case .typeDirectory?:
      items.append(.init(url: url, parent: parent, name: name, size: nil))
      return items.count - 1
    case .typeRegular?:
      let size = (info[.size] as? NSNumber)?.int64Value ?? 0
      guard size <= UploadLimit.file else { throw OrcaTransferProblem.tooLarge }
      bytes += size
      guard bytes <= UploadLimit.total else { throw OrcaTransferProblem.tooMuch }
      items.append(.init(url: url, parent: parent, name: name, size: size))
    case .typeSymbolicLink?: links += 1
    default: break
    }
    return nil
  }
}

/// A file on this Mac, read piece by piece. It has to stay the file that was opened.
final class LocalUploadSource: OrcaUploadSource {
  let size: Int64
  private let file: Int32
  private let opened: Version

  private struct Version: Equatable {
    let size: Int64
    let seconds: Int
    let nanoseconds: Int

    init(_ file: Int32) throws {
      var info = Darwin.stat()
      guard fstat(file, &info) == 0 else { throw OrcaTransferProblem(errno: errno) }
      guard info.st_mode & S_IFMT == S_IFREG else { throw OrcaTransferProblem.missing }
      size = Int64(info.st_size)
      seconds = info.st_mtimespec.tv_sec
      nanoseconds = info.st_mtimespec.tv_nsec
    }
  }

  init(_ url: URL) throws {
    // A pipe that took the file's place would block an ordinary open for good.
    let file = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard file >= 0 else { throw OrcaTransferProblem(errno: errno) }
    do { opened = try Version(file) } catch {
      _ = Darwin.close(file)
      throw error
    }
    self.file = file
    size = opened.size
  }

  deinit { _ = Darwin.close(file) }

  func read(from offset: Int64, count: Int) async throws -> Data {
    var data = Data(count: count)
    var filled = 0
    while filled < count {
      let read = data.withUnsafeMutableBytes { buffer in
        guard let base = buffer.baseAddress else { return 0 }
        return pread(file, base + filled, count - filled, off_t(offset + Int64(filled)))
      }
      if read < 0, errno == EINTR { continue }
      guard read >= 0 else { throw OrcaTransferProblem(errno: errno) }
      guard read > 0 else { throw OrcaTransferProblem.changed }
      filled += read
    }
    guard try Version(file) == opened else { throw OrcaTransferProblem.changed }
    return data
  }
}

/// A file being downloaded. Its pieces arrive in any order.
final class LandingFile: Sendable {
  private let file: Int32

  /// Never opens a file that is already there.
  init(creating url: URL) throws {
    file = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
    guard file >= 0 else { throw OrcaTransferProblem(errno: errno) }
    Quarantine.mark(url)
  }

  deinit { _ = Darwin.close(file) }

  func write(_ data: Data, at offset: Int64) throws {
    var written = 0
    while written < data.count {
      let count = data.withUnsafeBytes { buffer in
        guard let base = buffer.baseAddress else { return 0 }
        return pwrite(file, base + written, data.count - written, off_t(offset + Int64(written)))
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { throw OrcaTransferProblem(errno: count == 0 ? ENOSPC : errno) }
      written += count
    }
  }
}

/// The mark macOS puts on everything that came over a network. It checks such a file before the first start.
enum Quarantine {
  static let name = "com.apple.quarantine"

  /// A disk without extended attributes keeps no mark. Browsers accept that too.
  static func mark(_ url: URL) {
    // The flags say "downloaded", then follow the time and the app.
    let value = Array("0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));Forcas;".utf8)
    _ = setxattr(url.path, name, value, value.count, 0, XATTR_NOFOLLOW)
  }
}

/// Where a download ends up.
public enum DownloadDestination: Equatable, Sendable {
  /// Under its own name, or the next free copy of it.
  case folder(URL)
  /// Under a name the person or macOS chose. Only the save panel may replace a file there.
  case file(URL, replacing: Bool)

  public static var downloads: DownloadDestination { .folder(.downloadsDirectory) }

  private var folder: URL {
    switch self {
    case .folder(let url): url
    case .file(let url, _): url.deletingLastPathComponent()
    }
  }

  /// A new folder on the same disk, so that the last step only changes a name.
  func makeStage() async throws -> URL {
    do {
      return try FileManager.default.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
    } catch { throw Self.problem(error) }
  }

  /// Nil when the disk does not say.
  func freeSpace() async -> Int64? {
    var folder = folder
    // A URL remembers its last answer.
    folder.removeAllCachedResourceValues()
    let info = try? folder.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
    ])
    // Some disks count nothing for important use.
    let space = max(
      info?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(info?.volumeAvailableCapacity ?? 0))
    return space > 0 ? space : nil
  }

  /// Moves a finished download out of its stage.
  func settle(_ item: URL, named name: String) async throws -> URL {
    switch self {
    case .folder(let folder):
      for number in 0..<10_000 {
        let target = folder.appendingPathComponent(TransferName.candidate(name, number))
        do {
          try FileManager.default.moveItem(at: item, to: target)
          return target
        } catch CocoaError.fileWriteFileExists { continue } catch { throw Self.problem(error) }
      }
      throw OrcaTransferProblem.nameTaken
    case .file(let target, let replacing):
      // Finder may be waiting for exactly this file.
      var refusal: NSError?
      var failure: (any Error)?
      NSFileCoordinator().coordinate(
        writingItemAt: target, options: replacing ? .forReplacing : [], error: &refusal
      ) { url in
        do {
          if replacing {
            guard Darwin.rename(item.path, url.path) == 0 else { throw OrcaTransferProblem(errno: errno) }
          } else {
            try FileManager.default.moveItem(at: item, to: url)
          }
        } catch { failure = error }
      }
      if let error = failure ?? refusal { throw Self.problem(error) }
      return target
    }
  }

  private static func problem(_ error: any Error) -> OrcaTransferProblem {
    let problem = OrcaTransferProblem(error)
    // The download itself is there, so it is the folder that is gone.
    return problem == .missing ? .folderMissing : problem
  }
}

extension OrcaTransferProblem {
  init(errno code: Int32) {
    self =
      switch code {
      case ENOENT, ENOTDIR, ELOOP: .missing
      case EACCES, EPERM, EROFS: .noPermission
      case ENOSPC, EDQUOT: .noSpace
      case EEXIST: .nameTaken
      default: .other(detail: nil)
      }
  }
}
