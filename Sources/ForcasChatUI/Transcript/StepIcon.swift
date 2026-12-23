import OrcaProtocol
import SwiftUI

/// How the parts of an icon move while its step runs. The chat page uses the same numbers.
enum StepMotion {
  struct Pose: Equatable {
    var opacity = 1.0
    var scale = CGSize(width: 1, height: 1)
    var degrees = 0.0
    var offset = CGSize.zero
    var anchor = UnitPoint.center
  }

  static func icon(_ kind: ActivityStep.Kind) -> String {
    switch kind {
    case .thought: "sparkles"
    case .read: "file-text"
    case .search: "search"
    case .edit: "edit"
    case .run: "terminal"
    case .web: "port-globe"
    case .mcp: "plug"
    case .subagent: "bot"
    case .tasks: "list-checks"
    case .text: "message-square-text"
    case .compaction: "fold-vertical"
    }
  }

  /// Which shapes move, by their order in the icon. An icon without any stays still, and the wash behind
  /// it breathes.
  static func parts(_ kind: ActivityStep.Kind) -> [[Int]] {
    switch kind {
    case .thought: [[0], [1, 2], [3]]
    case .read: [[2], [3], [4]]
    case .search, .edit: [[0, 1]]
    case .run: [[0]]
    case .text: [[3], [1], [2]]
    case .compaction: [[2, 4], [1, 3]]
    case .web, .mcp, .subagent, .tasks: []
    }
  }

  static func wash(_ kind: ActivityStep.Kind, at time: Double) -> Double {
    parts(kind).isEmpty ? mix(1, 0.35, swing(time, 1.5)) : 1
  }

  static func pose(_ kind: ActivityStep.Kind, part: Int, at time: Double) -> Pose {
    var pose = Pose()
    switch kind {
    case .thought where part == 0:
      let share = swing(time, 1.6)
      let scale = mix(0.88, 1, share)
      pose.degrees = mix(-9, 9, share)
      pose.scale = CGSize(width: scale, height: scale)
    case .thought: pose.opacity = mix(1, 0.2, swing(part == 1 ? time : time + 0.8, 0.8))
    case .read:
      pose.opacity = track(cycle(time - 0.2 * Double(part), 1.35), [(0, 0.3), (0.25, 1), (0.6, 0.3)])
    case .search:
      let angle = cycle(time, 1.6) * 2 * .pi
      pose.offset = CGSize(width: cos(angle), height: sin(angle))
    case .edit:
      let share = swing(time, 0.9)
      pose.degrees = mix(-5, 4, share)
      pose.offset = CGSize(width: mix(-0.5, 0.75, share), height: mix(0.5, -0.25, share))
      pose.anchor = UnitPoint(x: 0.12, y: 0.88)
    case .run: pose.opacity = track(cycle(time, 1.2), [(0, 1), (0.45, 1), (0.7, 0.1), (0.8, 0.1), (1, 1)])
    case .text:
      let share = cycle(time - 0.2 * Double(part), 1.8)
      pose.scale.width = track(share, [(0, 0), (0.35, 1)])
      pose.opacity = track(share, [(0, 0), (0.35, 1), (0.75, 1), (1, 0)])
      pose.anchor = UnitPoint(x: 0.29, y: 0.5)
    case .compaction:
      let push: CGFloat = mix(-0.5, 1.25, swing(time, 0.8))
      pose.offset.height = part == 0 ? push : -push
    case .web, .mcp, .subagent, .tasks: break
    }
    return pose
  }

  private static func cycle(_ time: Double, _ length: Double) -> Double {
    let rest = (time / length).truncatingRemainder(dividingBy: 1)
    return rest < 0 ? rest + 1 : rest
  }

  /// There in `length` seconds and back in as many, slow at both ends.
  private static func swing(_ time: Double, _ length: Double) -> Double {
    (1 - cos(cycle(time, length * 2) * 2 * .pi)) / 2
  }

  private static func mix(_ from: Double, _ to: Double, _ share: Double) -> Double {
    from + (to - from) * share
  }

  private static func track(_ share: Double, _ stops: [(at: Double, value: Double)]) -> Double {
    guard let next = stops.firstIndex(where: { $0.at > share }) else { return stops.last?.value ?? 1 }
    guard next > 0 else { return stops[next].value }
    let from = stops[next - 1]
    let to = stops[next]
    let part = (share - from.at) / (to.at - from.at)
    return mix(from.value, to.value, part * part * (3 - 2 * part))
  }
}

/// A still icon in secondary ink. While the step runs a warm copy moves above it, and when the step ends
/// the copy fades out in place.
struct StepIcon: View {
  let kind: ActivityStep.Kind
  var isRunning = false
  var isFailed = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.pauseActivityAnimation) private var paused

  var body: some View {
    ZStack {
      DesignIcon(StepMotion.icon(kind)).foregroundStyle(isFailed ? glass.error : glass.secondary)
        .opacity(isRunning ? 0 : 1)
      if isRunning {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduce || paused)) { clock in
          moving(at: clock.date.timeIntervalSinceReferenceDate)
        }.transition(.opacity)
      }
    }.frame(width: 20, height: 20)
      .animation(reduce ? nil : .linear(duration: 0.18), value: isRunning)
      .accessibilityHidden(true)
  }

  @ViewBuilder private func moving(at time: Double) -> some View {
    let name = StepMotion.icon(kind)
    let parts = reduce ? [] : StepMotion.parts(kind)
    let still = (DesignGlyph.shapes[name] ?? []).indices.filter { index in
      !parts.contains { $0.contains(index) }
    }
    ZStack {
      RoundedRectangle(cornerRadius: 6, style: .continuous).fill(glass.needsYouSoft)
        .opacity(reduce ? 1 : StepMotion.wash(kind, at: time))
      if !still.isEmpty { DesignIcon(name, parts: still) }
      ForEach(parts.indices, id: \.self) { index in
        let pose = StepMotion.pose(kind, part: index, at: time)
        DesignIcon(name, parts: parts[index])
          .scaleEffect(pose.scale, anchor: pose.anchor)
          .rotationEffect(.degrees(pose.degrees), anchor: pose.anchor)
          .offset(pose.offset).opacity(pose.opacity)
      }
    }.foregroundStyle(glass.accentRunning)
  }
}
