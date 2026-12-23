import Foundation
import SwiftUI

/// Arrival is monotonic. Multiple deltas can share one journal revision.
public struct InkAppend: Equatable, Sendable {
  let count: Int
  let arrived: ContinuousClock.Instant
  public init(count: Int, arrived: ContinuousClock.Instant = .now) {
    self.count = max(0, count)
    self.arrived = arrived
  }
}

/// Which characters still fade in. One batch is cut into a few parts whose starts are spread over the time
/// until the next batch, so the edge moves evenly and never types letter by letter.
struct InkLedger: Equatable {
  static let fade = Duration.milliseconds(180)
  static let batch = Duration.milliseconds(60)

  struct Chunk: Hashable {
    let range: Range<Int>
    let arrived: ContinuousClock.Instant
    func progress(at now: ContinuousClock.Instant) -> Double {
      min(1, max(0, arrived.duration(to: now) / InkLedger.fade))
    }
  }
  private var plain: String?
  private(set) var chunks: [Chunk] = []

  /// When the last part is fully there.
  var end: ContinuousClock.Instant? { chunks.last?.arrived.advanced(by: Self.fade) }

  /// Account for changes after inline Markdown parsing, e.g. a closing delimiter
  /// can remove characters. Those edits are replacements and never fade old text.
  func projected(_ next: String, append: InkAppend?, now: ContinuousClock.Instant) -> Self {
    guard next != plain else { return self }
    var result = Self(plain: next)
    guard let append, append.count > 0, append.arrived.duration(to: now) < Self.fade else {
      return result
    }
    let end = next.count
    var start = max(0, end - append.count)
    if let plain {
      guard next.utf8.starts(with: plain.utf8), next.utf8.count > plain.utf8.count else { return result }
      start = max(start, plain.count)
      result.chunks = chunks.filter { $0.progress(at: now) < 1 && $0.range.upperBound <= start }
    }
    result.chunks += Self.parts(start..<max(start, end), arrived: append.arrived)
    return result
  }

  private static func parts(_ range: Range<Int>, arrived: ContinuousClock.Instant) -> [Chunk] {
    let count = min(6, (range.count + 7) / 8)
    return (0..<count).map { index in
      let from = range.lowerBound + range.count * index / count
      let to = range.lowerBound + range.count * (index + 1) / count
      return Chunk(range: from..<to, arrived: arrived.advanced(by: batch * index / count))
    }
  }
}

@available(macOS 15.0, *)
private struct FreshInk: TextAttribute {
  let chunk: InkLedger.Chunk
}

@available(macOS 15.0, *)
private struct InkRenderer: TextRenderer {
  let now: ContinuousClock.Instant
  let caret: Color?
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    /// Where the words that can be seen end. The caret is never ahead of them.
    var edge: CGRect?
    for line in layout {
      for run in line {
        var copy = context
        let shown = run[FreshInk.self]?.chunk.progress(at: now) ?? 1
        copy.opacity = shown
        copy.draw(run)
        if shown > 0 { edge = run.typographicBounds.rect }
      }
    }
    if let caret, let bounds = edge {
      let bead = CGRect(x: bounds.maxX + 2, y: bounds.midY - 6, width: 2, height: 12)
      context.fill(Path(roundedRect: bead, cornerRadius: 1), with: .color(caret))
    }
  }
  var displayPadding: EdgeInsets { .init(top: 2, leading: 0, bottom: 2, trailing: 4) }
}

struct InkText: View {
  let text: String
  let streaming: Bool
  var append: InkAppend?
  var reserveCaret = true
  @State private var ledger = InkLedger()
  /// Something fades, so the text is drawn on every frame. Otherwise it stands still.
  @State private var isFading = false
  @State private var ended: ContinuousClock.Instant?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.glassPalette) private var glass

  private struct Fade: Equatable {
    let last: ContinuousClock.Instant?
    let ended: ContinuousClock.Instant?
  }

  var body: some View {
    let value = inline(text)
    let plain = String(value.characters)
    let next = ledger.projected(plain, append: streaming && !reduce ? append : nil, now: .now)
    Group {
      if streaming || isFading {
        let chunks = reduce ? [] : next.chunks
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduce || !isFading)) { _ in
          let now = ContinuousClock.now
          if #available(macOS 15.0, *) {
            marked(value, chunks: chunks)
              .textRenderer(InkRenderer(now: now, caret: caret(at: now)))
          } else {
            legacy(value, chunks: chunks, now: now)
          }
        }
      } else {
        Text(value).textSelection(.enabled)
      }
    }.lineSpacing(1).fixedSize(horizontal: false, vertical: true)
      .padding(.trailing, reserveCaret ? 4 : 0)
      .onChange(of: plain, initial: true) { _, _ in
        ledger = next
        if !reduce && !next.chunks.isEmpty { isFading = true }
      }
      .onChange(of: streaming) { _, streaming in
        ended = streaming || reduce ? nil : .now
        if ended != nil { isFading = true }
      }
      .task(id: Fade(last: next.chunks.last?.arrived, ended: ended)) {
        let ends = [next.end, ended?.advanced(by: InkLedger.fade)].compactMap { $0 }
        guard let last = ends.max() else { return }
        do {
          try await Task.sleep(until: last, clock: .continuous)
          isFading = false
        } catch {}
      }
  }

  /// It fades once the text is whole.
  private func caret(at now: ContinuousClock.Instant) -> Color? {
    guard !reduce else { return nil }
    if streaming { return glass.secondary.opacity(0.52) }
    guard let ended else { return nil }
    return glass.secondary.opacity(0.52 * (1 - min(1, max(0, ended.duration(to: now) / InkLedger.fade))))
  }

  @available(macOS 15.0, *)
  private func marked(_ value: AttributedString, chunks: [InkLedger.Chunk]) -> Text {
    var text = Text("")
    let chars = value.characters
    var cursor = chars.startIndex
    for chunk in chunks {
      let start = chars.index(chars.startIndex, offsetBy: chunk.range.lowerBound)
      let end = chars.index(start, offsetBy: chunk.range.count)
      let stable = Text(AttributedString(value[cursor..<start]))
      let tail = Text(AttributedString(value[start..<end])).customAttribute(FreshInk(chunk: chunk))
      text = Text("\(text)\(stable)\(tail)")
      cursor = end
    }
    return Text("\(text)\(Text(AttributedString(value[cursor...])))")
  }

  private func legacy(_ value: AttributedString, chunks: [InkLedger.Chunk], now: ContinuousClock.Instant)
    -> Text
  {
    var painted = value
    for chunk in chunks {
      let start = painted.characters.index(painted.startIndex, offsetBy: chunk.range.lowerBound)
      let end = painted.characters.index(start, offsetBy: chunk.range.count)
      painted[start..<end].foregroundColor = glass.primary.opacity(chunk.progress(at: now))
    }
    return Text(painted)
  }
}
