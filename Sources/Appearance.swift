import SwiftUI

extension View {
  func insetSurface(hovered: Bool = false) -> some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    return background(Color.white.opacity(0.055), in: shape)
      .background(Color(nsColor: .controlBackgroundColor), in: shape)
      .overlay(shape.fill(Color.primary.opacity(hovered ? 0.045 : 0)).allowsHitTesting(false))
      .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false))
  }
}

struct IconButtonStyle: ButtonStyle {
  var highlight: Color = .accentColor
  var prominent = false
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let active = hovered || configuration.isPressed
    return configuration.label
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(prominent ? .white : active ? highlight : Color(nsColor: .secondaryLabelColor))
      .frame(width: 26, height: 26)
      .background(
        prominent ? highlight.opacity(configuration.isPressed ? 0.7 : hovered ? 0.88 : 1)
          : highlight.opacity(configuration.isPressed ? 0.22 : hovered ? 0.12 : 0),
        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
      )
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
  }
}
