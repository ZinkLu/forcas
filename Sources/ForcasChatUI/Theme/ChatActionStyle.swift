import SwiftUI

/// Flat action surface for use inside cards, menus and glass panels.
public struct ChatActionStyle: ButtonStyle {
  public enum Size: Sendable {
    case regular, compact
    public var height: CGFloat { self == .regular ? 28 : 24 }
  }
  let size: Size
  let prominent: Bool
  let destructive: Bool
  @Environment(\.glassPalette) private var glass
  @Environment(\.isEnabled) private var enabled
  @Environment(\.submittingDecision) private var submitting

  public init(_ size: Size = .regular, prominent: Bool = false, destructive: Bool = false) {
    self.size = size
    self.prominent = prominent
    self.destructive = destructive
  }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.chat(size == .regular ? 12 : 11, medium: true))
      .foregroundStyle(prominent ? glass.inverted : destructive ? glass.error : glass.primary)
      .lineLimit(1).truncationMode(.tail)
      .padding(.horizontal, size == .regular ? 12 : 8).frame(height: size.height)
      .background(prominent ? glass.inkButton : glass.raised, in: Capsule(style: .continuous))
      .overlay {
        Capsule(style: .continuous).strokeBorder(glass.glassEdge, lineWidth: glass.increased ? 1 : 0.5)
      }
      .contentShape(Capsule(style: .continuous))
      .opacity(submitting ? 1 : !enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
  }
}

extension EnvironmentValues {
  @Entry var submittingDecision = false
}

struct DecisionAppearance: Equatable {
  let submitting: Bool
  var opacity: Double { submitting ? 0.45 : 1 }
  var showsStatus: Bool { !submitting }
}

extension View {
  func decisionSurface(_ glass: Glass, submitting: Bool = false) -> some View {
    glassBox(glass.sheet, radius: 12, stroke: glass.needsYouBorder, width: 1)
      .environment(\.submittingDecision, submitting)
      .allowsHitTesting(!submitting)
      .opacity(DecisionAppearance(submitting: submitting).opacity)
  }
}

struct OpenInOrca: View {
  var size: ChatActionStyle.Size = .compact
  let action: () -> Void

  var body: some View {
    Button("Open in Orca", action: action).buttonStyle(ChatActionStyle(size)).fixedSize()
  }
}

let disclosureSpring = Animation.spring(response: 0.22, dampingFraction: 0.9)

struct ChatChevron: View {
  let expanded: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Image(systemName: "chevron.right").font(.system(size: 9))
      .frame(width: 12, height: 12)
      .rotationEffect(.degrees(expanded ? 90 : 0))
      .foregroundStyle(glass.tertiary).accessibilityHidden(true)
  }
}
