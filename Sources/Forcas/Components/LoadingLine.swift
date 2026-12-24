import ForcasChatUI
import SwiftUI

/// Moves while nobody knows how long something takes. It waits a moment, so quick answers don't flash.
// elyx: blocks/file-drawer.elyx#fileLoadingBar
struct LoadingLine: View {
  var label = "Loading file"
  var height: CGFloat = 2
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visible = false
  @State private var moving = false

  var body: some View {
    GeometryReader { proxy in
      let width = proxy.size.width
      Capsule().fill(glass.track)
        .overlay(alignment: .leading) {
          Capsule().fill(glass.tertiary)
            .frame(width: width * 0.35)
            .offset(x: width * (reduceMotion ? 0.325 : moving ? 1 : -0.35))
        }.clipped()
    }.frame(height: height).opacity(visible ? 1 : 0)
      .accessibilityLabel(label).allowsHitTesting(false)
      .task {
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        visible = true
        if !reduceMotion {
          withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { moving = true }
        }
      }
  }
}
