import ForcasChatUI
import ForcasCore
import SwiftUI

/// Says at the top right why typing is paused or what the terminal still shows. While there is no frame
/// to show, the words stand in the middle instead.
// elyx: blocks/terminal-follow.elyx#terminalReconnecting.notice
struct TerminalNoticeView: View {
  let notice: TerminalNotice
  var hasFrame = true
  let retry: () -> Void
  /// Coming back usually takes a moment, and the words would only flash.
  @State private var hasWaited = false
  @Environment(\.glassPalette) private var glass

  static func icon(_ notice: TerminalNotice) -> String {
    switch notice {
    case .connecting, .reconnecting, .syncing: "refresh-cw"
    case .lost, .readOnly, .exited, .changed: "alert-circle"
    }
  }

  var body: some View {
    Group {
      if hasFrame {
        HStack(spacing: 8) {
          Glyph(Self.icon(notice))
          Text(verbatim: notice.message).font(CompanionType.label.medium)
          if let reason = notice.reason {
            Text(verbatim: reason).font(CompanionType.caption.regular).foregroundStyle(glass.terminalMuted)
          }
          if notice == .lost { button }
        }.lineLimit(1).fixedSize()
          .padding(.leading, 12).padding(.trailing, notice == .lost ? 4 : 12).frame(height: 36)
          .panelSurface(.terminal, radius: 12)
      } else {
        VStack(spacing: 12) {
          Text(verbatim: notice.message).font(CompanionType.caption.regular).opacity(0.76)
          if notice == .lost { button }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.foregroundStyle(glass.terminalInk)
      .accessibilityElement(children: .combine)
      .opacity(!notice.isBrief || hasWaited ? 1 : 0)
      .task(id: notice.isBrief) {
        guard notice.isBrief, !hasWaited else { return }
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        withAnimation(.easeOut(duration: 0.12)) { hasWaited = true }
      }
  }

  private var button: some View {
    Button(action: retry) {
      Text(verbatim: "Reconnect").font(CompanionType.caption.medium)
        .frame(width: 84, height: 28).highlightOnHover()
        .glassBox(glass.terminalControl, stroke: glass.terminalOverlayEdge)
    }.glassControl()
  }
}
