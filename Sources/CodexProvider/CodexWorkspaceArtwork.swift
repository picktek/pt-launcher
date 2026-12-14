import SwiftUI

/// Original vector identity: independent glass workspace panes orbit a shared center.
struct WorkspaceArtwork: View {
  var active = false
  var compact = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var appeared = false
  @State private var floating = false
  @State private var hovering = false
  var body: some View {
    ZStack {
      ForEach(0..<3) { i in
        Ellipse().stroke(CodexPalette.accent.opacity(0.10 + Double(i) * 0.03), lineWidth: 0.65)
          .frame(width: CGFloat(220 + i * 17), height: CGFloat(84 + i * 25))
          .rotationEffect(.degrees(-26 + Double(i) * 7))
      }
      Circle().fill(CodexPalette.accent.opacity(0.65)).frame(width: 4, height: 4).offset(x: 110, y: -55)
      Circle().fill(CodexPalette.muted.opacity(0.35)).frame(width: 3, height: 3).offset(x: -110, y: 44)
      pane(letter: "R", index: 2).offset(x: 56, y: appeared || reduced ? -24 : 0)
      pane(letter: "W", index: 1).offset(x: 3, y: appeared || reduced ? -4 : 0)
      pane(letter: "P", index: 0).offset(x: -51, y: appeared || reduced ? 19 : 0)
    }
    .frame(width: 270, height: 200)
    .padding(32).drawingGroup().padding(-32)
    .scaleEffect(compact ? 0.65 : 1)
    .frame(width: compact ? 180 : 270, height: compact ? 135 : 200)
    .rotationEffect(.degrees(hovering && !reduced ? -2 : 0))
    .offset(y: active && floating && !reduced ? -3 : 0)
    .onHover { hovering = $0 }
    .animation(reduced ? nil : .spring(response: 0.55, dampingFraction: 0.78), value: hovering)
    .onAppear {
      withAnimation(reduced ? nil : .spring(response: 0.7, dampingFraction: 0.82)) {
        appeared = true
      }
      withAnimation(reduced ? nil : .easeInOut(duration: 3).repeatForever(autoreverses: true)) {
        floating = true
      }
    }.accessibilityHidden(true)
  }
  private func pane(letter: String, index: Int) -> some View {
    let fill = index == 0 ? CodexPalette.paneGraphite : index == 1 ? CodexPalette.paneFrost : CodexPalette.paneMint
    let ink = index == 0 ? Color(red: 0.72, green: 0.92, blue: 0.8) : CodexPalette.ink
    return VStack(alignment: .leading, spacing: 10) {
      Text(letter).font(.system(size: 17, weight: .medium, design: .rounded)).foregroundStyle(
        index == 0 ? Color(red: 0.12, green: 0.25, blue: 0.20) : CodexPalette.ink
      )
      .frame(width: 34, height: 34).background(
        index == 0 ? Color(red: 0.70, green: 0.90, blue: 0.77) : CodexPalette.surface.opacity(0.55),
        in: Circle()
      )
      .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.6)).padding(.bottom, 3)
      HStack(spacing: 4) {
        Capsule().fill(ink.opacity(0.50)).frame(width: 17, height: 2)
        Capsule().fill(ink.opacity(0.27)).frame(width: 24, height: 2)
      }
      Capsule().fill(ink.opacity(0.32)).frame(width: 52, height: 2)
      Capsule().fill(ink.opacity(0.19)).frame(width: 32, height: 2)
    }.padding(16).frame(width: 92, height: 130, alignment: .topLeading)
      .background(
        LinearGradient(
          colors: [fill, fill.opacity(0.86)], startPoint: .topLeading, endPoint: .bottomTrailing),
        in: RoundedRectangle(cornerRadius: 12)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12).strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.72), CodexPalette.accent.opacity(0.26)], startPoint: .topLeading,
            endPoint: .bottomTrailing), lineWidth: 0.8)
      )
      .shadow(color: Color.black.opacity(index == 0 ? 0.17 : 0.08), radius: 12, x: 3, y: 12)
      .rotation3DEffect(.degrees(-24), axis: (x: 0, y: 1, z: 0), perspective: 0.22)
      .rotationEffect(.degrees(-10))
  }
}
struct CodexBrandMark: View {
  var size: CGFloat = 25
  var body: some View {
    ZStack {
      ForEach(0..<3) { i in
        RoundedRectangle(cornerRadius: 2.5).strokeBorder(
          i == 2 ? CodexPalette.accent : CodexPalette.muted.opacity(0.45 + Double(i) * 0.12), lineWidth: 1.6
        )
        .frame(width: size * 0.54, height: size * 0.65).rotationEffect(.degrees(-8))
        .offset(x: CGFloat(i - 1) * size * 0.19, y: CGFloat(i - 1) * size * 0.15)
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}
struct AccountAvatar: View {
  let name: String
  var size: CGFloat = 42
  var tint: Int = 0
  var body: some View {
    Text(String(name.prefix(1)).uppercased()).font(
      .system(size: size * 0.41, weight: .medium, design: .rounded)
    )
    .foregroundStyle(CodexPalette.ink).frame(width: size, height: size)
    .background(
      LinearGradient(
        colors: [
          tint % 2 == 0 ? CodexPalette.paneMint : CodexPalette.paneFrost, CodexPalette.surface.opacity(0.3),
        ], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle()
    )
    .overlay(Circle().strokeBorder(CodexPalette.border.opacity(0.8), lineWidth: 0.6))
    .shadow(color: .black.opacity(0.05), radius: 3, y: 2).accessibilityHidden(true)
  }
}
