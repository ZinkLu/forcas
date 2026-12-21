import Foundation
import SwiftUI

/// Arrival is monotonic. Multiple deltas can share one journal revision.
public struct InkAppend: Equatable, Sendable {
  let count: Int
  let arrived: ContinuousClock.Instant
  public init(count: Int, arrived: ContinuousClock.Instant = .now) {
    self.count = min(96, max(0, count))
    self.arrived = arrived
  }
}

struct InkLedger: Equatable {
  struct Chunk: Hashable {
    let range: Range<Int>
    let arrived: ContinuousClock.Instant
    func progress(at now: ContinuousClock.Instant) -> Double {
      let t = min(1, max(0, arrived.duration(to: now) / Duration.milliseconds(180)))
      return 1 - (1 - t) * (1 - t) * (1 - t)
    }
  }
  private var plain: String?
  private(set) var chunks: [Chunk] = []

  /// Account for changes after inline Markdown parsing, e.g. a closing delimiter
  /// can remove characters. Those edits are replacements and never fade old text.
  func projected(_ next: String, append: InkAppend?, now: ContinuousClock.Instant) -> Self {
    guard next != plain else { return self }
    var result = Self(plain: next)
    guard let append, append.count > 0, append.arrived.duration(to: now) < .milliseconds(180) else {
      return result
    }
    let end = next.count
    var start = max(0, end - append.count)
    if let plain {
      guard next.utf8.starts(with: plain.utf8), next.utf8.count > plain.utf8.count else { return result }
      start = max(start, plain.count)
      result.chunks = chunks.filter { $0.progress(at: now) < 1 && $0.range.upperBound <= start }
    }
    if start < end {
      result.chunks.append(Chunk(range: start..<end, arrived: append.arrived))
    }
    return result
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
    for line in layout {
      for run in line {
        var copy = context
        if let chunk = run[FreshInk.self]?.chunk {
          let progress = chunk.progress(at: now)
          copy.opacity = progress
          copy.translateBy(x: 0, y: 1.5 * (1 - progress))
          if progress < 1 { copy.addFilter(.blur(radius: 1.8 * (1 - progress))) }
        }
        copy.draw(run)
      }
    }
    if let caret, let bounds = layout.last?.typographicBounds.rect {
      let bead = CGRect(x: bounds.maxX + 2, y: bounds.midY - 6.5, width: 2, height: 13)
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
  @State private var settling = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let value = inline(text)
    let plain = String(value.characters)
    let next = ledger.projected(plain, append: streaming && !reduce ? append : nil, now: .now)
    Group {
      if streaming || settling {
        let chunks = reduce ? [] : next.chunks
        TimelineView(.animation(minimumInterval: settling ? 1.0 / 60 : 1.0 / 24, paused: reduce)) { clock in
          let now = ContinuousClock.now
          let pulse = reduce ? 0.55 : 0.52 + 0.22 * sin(clock.date.timeIntervalSinceReferenceDate * 3.7)
          if #available(macOS 15.0, *) {
            marked(value, chunks: chunks)
              .textRenderer(
                InkRenderer(now: now, caret: streaming ? Glass(scheme).primary.opacity(pulse) : nil))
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
        settling = !reduce && !next.chunks.isEmpty
      }
      .task(id: next.chunks.last?.arrived) {
        guard let time = next.chunks.last?.arrived else { return }
        do {
          try await Task.sleep(until: time.advanced(by: .milliseconds(180)), clock: .continuous)
          settling = false
        } catch {}
      }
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
      painted[start..<end].foregroundColor = Glass(scheme).primary.opacity(chunk.progress(at: now))
    }
    return Text(painted)
  }
}
